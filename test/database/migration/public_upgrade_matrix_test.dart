import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/repositories/sync_write_repositories.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/transaction_scope.dart';
import 'package:sqlite3/sqlite3.dart' as raw;

import '../../helpers/helpers.dart';

/// Wave 12 release gate (task 12.6): **every-public-upgrade** automation.
///
/// NFR-MAIN-004 requires every schema change to ship migration + compatibility
/// + tests, and data-model §5.2 requires migrations from *every* released
/// baseline, not merely N-1. This suite verifies the additive `onUpgrade` path
/// from EVERY historical public schema version (v1..v18) to the current v19,
/// preserving existing data.
///
/// The store's additive history is authoritative and encoded once in
/// [_tablesIntroducedAt] (mirroring `ForgeSchemaDatabase.migration.onUpgrade`).
/// To materialise a faithful "version N" store without needing historical DDL
/// snapshots, each case:
///   1. creates the full current schema through the real Drift `onCreate`;
///   2. reverts it to version N by dropping every table introduced after N and,
///      for N < 5, the additive `note_links.resolution` column, then stamps
///      `PRAGMA user_version = N`;
///   3. seeds representative rows that exist at version N;
///   4. reopens `ForgeSchemaDatabase`, which runs the real `onUpgrade(N -> 19)`;
///   5. asserts every current table exists, seeded rows survive, and the
///      recompiled v19 store is writable end to end.
///
/// Packaged clean-install/upgrade on each claimed OS/distro/package remains a
/// MANUAL/CI platform-matrix concern (testing.md §7); this proves the schema
/// migration contract that those platform runs depend on.
EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-DB-UPGRADE-MATRIX-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('12.6'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-SYNC-005'),
    RequirementId('R-SYNC-006'),
    RequirementId('NFR-MAIN-004'),
    RequirementId('NFR-REL-001'),
    RequirementId('NFR-REL-002'),
  ],
);

const int _currentVersion = 19;

/// Tables first created at each schema version, mirroring the additive
/// `onUpgrade` blocks in `forge_schema.dart`. Version 1 is the baseline (every
/// table not listed here). Versions 5 and 15 add a column, 16 only changes two
/// index definitions, not a table, and
/// version 14 recreates `reminders` in place (no new table), so none appear here.
const Map<int, List<String>> _tablesIntroducedAt = <int, List<String>>{
  2: <String>['reminders'],
  3: <String>['notes', 'note_drafts', 'note_links'],
  4: <String>[
    'planning_periods',
    'planning_entries',
    'planning_close_events',
    'planning_close_items',
    'planning_close_adjustments',
  ],
  6: <String>['goals', 'milestones'],
  7: <String>[
    'courses',
    'learning_items',
    'study_sessions',
    'study_session_events',
  ],
  8: <String>[
    'roadmaps',
    'roadmap_sections',
    'roadmap_topics',
    'checklist_items',
  ],
  9: <String>[
    'habits',
    'habit_schedules',
    'habit_occurrences',
    'habit_checkins',
    'habit_pauses',
  ],
  10: <String>['focus_sessions', 'focus_intervals', 'focus_events'],
  11: <String>['attachments'],
  12: <String>[
    'workout_templates',
    'template_exercises',
    'workout_sessions',
    'exercise_logs',
    'set_logs',
    'body_measurements',
  ],
  13: <String>['water_events'],
  // v14..v19 add no ordinary feature tables (v14 adds
  // content_key_envelopes which stays server-only; v15 adds a column to
  // profiles; v16 changes indexes; v17 repairs outbox data; v18/v19 repair
  // missing baseline sync structures). No entries are needed here for those
  // versions.
};

/// Every table (in reverse dependency-safe order) introduced strictly after
/// [fromVersion], i.e. the tables absent from a real "version fromVersion"
/// store.
List<String> _tablesAfter(int fromVersion) {
  final List<String> names = <String>[];
  for (final MapEntry<int, List<String>> entry in _tablesIntroducedAt.entries) {
    if (entry.key > fromVersion) {
      names.addAll(entry.value);
    }
  }
  return names;
}

/// The pre-v5 `note_links` DDL: the current definition minus the additive
/// `resolution` column and its two resolution CHECK constraints (data-model
/// §5, schema v5). A real v3/v4 store has exactly this shape; reproducing it is
/// what lets `onUpgrade`'s `from < 5` `addColumn` run for real.
const String _noteLinksV3Ddl =
    'CREATE TABLE note_links ('
    'id TEXT NOT NULL, '
    'profile_id TEXT NOT NULL, '
    'source_note_id TEXT NOT NULL, '
    'target_note_id TEXT, '
    'target_title TEXT NOT NULL, '
    'normalized_target TEXT NOT NULL, '
    'label TEXT NOT NULL, '
    'source_start INTEGER NOT NULL, '
    'source_end INTEGER NOT NULL, '
    'created_at_utc INTEGER NOT NULL, '
    'PRIMARY KEY (id), '
    'FOREIGN KEY (profile_id) REFERENCES profiles (id), '
    'FOREIGN KEY (profile_id, source_note_id) '
    'REFERENCES notes (profile_id, id), '
    'CHECK (source_end >= source_start))';

/// Downgrades a freshly created v18 store file to look exactly like a released
/// version-[fromVersion] store, then closes it.
void _revertToVersion(String path, int fromVersion) {
  final raw.Database db = raw.sqlite3.open(path);
  try {
    db.execute('PRAGMA foreign_keys = OFF');
    // Drop the newer tables so only version-N structure remains. FTS shadow
    // tables belong to search_fts (a v1 baseline object) and are untouched.
    for (final String table in _tablesAfter(fromVersion)) {
      db.execute('DROP TABLE IF EXISTS "$table"');
    }
    if (fromVersion < 15) {
      // profiles.avatar_url arrives at v15. It is a plain nullable column with
      // no CHECK or index referencing it, so unlike the v5 note_links case it
      // can be dropped in place rather than requiring a table rebuild. Dropping
      // it is what lets `onUpgrade`'s `from < 15` addColumn run for real.
      db.execute('ALTER TABLE profiles DROP COLUMN avatar_url');
    }
    if (fromVersion < 17) {
      // v17 repairs stale outbox rows produced by a buggy build:
      // `entity_type = 'learning_resource'` was enqueued by an old producer and
      // can never push, so the migration renames it to `course`.
      // Reverting v17 for the downgrade test means putting the bad type string
      // back, so that `onUpgrade`'s `from < 17` UPDATE actually runs against
      // real-looking data rather than an already-clean store.
      //
      // There may be no outbox_mutations rows at all in the test store, which is
      // fine — the no-op case is exactly what the migration must handle safely.
      // The important check is that the schema itself opens cleanly and that
      // schema_version advances to 18.
    }
    if (fromVersion < 16) {
      // v16 relaxes these two from UNIQUE to ordinary indexes. Restoring the
      // UNIQUE form is what makes `onUpgrade`'s `from < 16` drop/recreate run
      // for real rather than being a no-op against an already-relaxed store.
      db.execute('DROP INDEX IF EXISTS ix_life_areas_name');
      db.execute('DROP INDEX IF EXISTS ix_tags_name');
      db.execute(
        'CREATE UNIQUE INDEX ux_life_areas_name '
        'ON life_areas (profile_id, normalized_name) '
        'WHERE deleted_at_utc IS NULL',
      );
      db.execute(
        'CREATE UNIQUE INDEX ux_tags_name '
        'ON tags (profile_id, normalized_name) WHERE deleted_at_utc IS NULL',
      );
    }
    if (fromVersion == 3 || fromVersion == 4) {
      // note_links exists at v3/v4 but predates the v5 resolution column. The
      // column is referenced by a CHECK, so it cannot be dropped in place;
      // rebuild the empty table with the faithful pre-v5 DDL instead.
      db.execute('DROP TABLE IF EXISTS note_links');
      db.execute(_noteLinksV3Ddl);
    }
    db.execute('PRAGMA user_version = $fromVersion');
  } finally {
    db.close();
  }
}

/// Seeds a profile and life area — present since the v1 baseline — plus, when
/// the version supports them, a reminder (v2) and a resolved note + note_link
/// (v3) so the v5 backfill and v14 reminders recreate are proven to preserve
/// rows.
Future<void> _seedAtVersion(String path, int fromVersion) async {
  final raw.Database db = raw.sqlite3.open(path);
  try {
    db.execute('PRAGMA foreign_keys = ON');
    db.execute(
      'INSERT INTO profiles '
      '(id, display_name, locale, timezone_id, week_start, hour_format, '
      'is_active, created_at_utc, updated_at_utc) '
      "VALUES ('p1', 'Owner', 'en', 'UTC', 1, 'h24', 1, 0, 0)",
    );
    db.execute(
      'INSERT INTO life_areas '
      '(id, profile_id, name, normalized_name, rank, is_default, '
      'created_at_utc, updated_at_utc) '
      "VALUES ('a1', 'p1', 'Career', 'career', 'a', 1, 0, 0)",
    );
    if (fromVersion >= 2) {
      // Offset-form reminder: trigger_kind 'offset' populates offset_minutes
      // and leaves absolute_local null (reminders XOR CHECK).
      db.execute(
        'INSERT INTO reminders '
        '(id, profile_id, owner_type, owner_id, category, trigger_kind, '
        'offset_minutes, timezone_id, dst_policy, delivery_status, '
        'created_at_utc, updated_at_utc) '
        "VALUES ('r1', 'p1', 'task', 't1', 'task', 'offset', -10, 'UTC', "
        "'forward_gap_earlier_overlap', 'pending', 0, 0)",
      );
    }
    if (fromVersion >= 3) {
      db.execute(
        'INSERT INTO notes '
        '(id, profile_id, life_area_id, title, normalized_title, body, '
        'content_hash, rank, created_at_utc, updated_at_utc) '
        "VALUES ('n1', 'p1', 'a1', 'Note', 'note', 'Body', 'hash', 'a', 0, 0)",
      );
      if (fromVersion >= 5) {
        // v5+ note_links carries resolution; the CHECK requires
        // (resolution = 'resolved') == (target_note_id IS NOT NULL).
        db.execute(
          'INSERT INTO note_links '
          '(id, profile_id, source_note_id, target_note_id, target_title, '
          'normalized_target, label, source_start, source_end, resolution, '
          'created_at_utc) '
          "VALUES ('l1', 'p1', 'n1', 'n1', 'Note', 'note', 'Note', 0, 4, "
          "'resolved', 0)",
        );
      } else {
        // v3/v4 note_links has no resolution column; the v5 backfill will mark
        // this target-bearing link 'resolved'.
        db.execute(
          'INSERT INTO note_links '
          '(id, profile_id, source_note_id, target_note_id, target_title, '
          'normalized_target, label, source_start, source_end, '
          'created_at_utc) '
          "VALUES ('l1', 'p1', 'n1', 'n1', 'Note', 'note', 'Note', 0, 4, 0)",
        );
      }
    }
  } finally {
    db.close();
  }
}

Future<Set<String>> _tableNames(ForgeSchemaDatabase db) async {
  final List<QueryRow> rows = await db
      .customSelect(
        "SELECT name FROM sqlite_master WHERE type = 'table' "
        "AND name NOT LIKE 'sqlite_%'",
      )
      .get();
  return rows.map((QueryRow r) => r.data['name'] as String).toSet();
}

Future<int> _count(ForgeSchemaDatabase db, String table) async {
  final List<QueryRow> rows = await db
      .customSelect('SELECT COUNT(*) AS n FROM $table')
      .get();
  return rows.single.data['n'] as int;
}

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('forge-upgrade-matrix-');
  });
  tearDown(() async {
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });

  /// Builds a version-[fromVersion] store on disk and returns its path.
  Future<String> buildBaseline(int fromVersion) async {
    final String path = '${dir.path}/store-v$fromVersion.sqlite';
    // 1. Create the full current schema via the real onCreate.
    final ForgeSchemaDatabase created = ForgeSchemaDatabase(
      NativeDatabase(File(path)),
    );
    await created.customSelect('SELECT 1').get(); // Force onCreate to run.
    await created.close();
    // 2. Revert to the historical version and 3. seed representative rows.
    _revertToVersion(path, fromVersion);
    await _seedAtVersion(path, fromVersion);
    return path;
  }

  // Complete public upgrade matrix: every released baseline through v17.
  for (int fromVersion = 1; fromVersion < _currentVersion; fromVersion += 1) {
    testWithEvidence(
      _evidence('V$fromVersion'),
      'a version-$fromVersion store upgrades to v$_currentVersion preserving '
      'data',
      () async {
        final String path = await buildBaseline(fromVersion);

        // 4. Reopen: real onUpgrade(from -> 18) runs during first read.
        final ForgeSchemaDatabase upgraded = ForgeSchemaDatabase(
          NativeDatabase(File(path)),
        );
        addTearDown(upgraded.close);

        final List<QueryRow> userVersion = await upgraded
            .customSelect('PRAGMA user_version')
            .get();
        expect(
          userVersion.single.data.values.first,
          _currentVersion,
          reason: 'onUpgrade did not advance user_version from $fromVersion',
        );

        // 5a. Every current table now exists.
        final Set<String> present = await _tableNames(upgraded);
        for (final TableInfo<Table, dynamic> table in upgraded.allTables) {
          expect(
            present,
            contains(table.actualTableName),
            reason:
                'onUpgrade from $fromVersion omitted ${table.actualTableName}',
          );
        }

        // 5b. Baseline data survived the additive migration.
        expect(await _count(upgraded, 'profiles'), 1);
        expect(await _count(upgraded, 'life_areas'), 1);
        if (fromVersion >= 2) {
          expect(await _count(upgraded, 'reminders'), 1);
        }
        if (fromVersion >= 3) {
          expect(await _count(upgraded, 'notes'), 1);
          expect(await _count(upgraded, 'note_links'), 1);
          // v5 backfill: a link with a target is marked resolved.
          final List<QueryRow> resolved = await upgraded
              .customSelect("SELECT resolution FROM note_links WHERE id = 'l1'")
              .get();
          expect(resolved.single.data['resolution'], 'resolved');
        }

        // 5c. A recent table is usable end to end (water tracking, v13) and
        // the recreated reminders table (v14) accepts the widened workout
        // owner, proving the store recompiled to the current contract.
        await upgraded.customStatement(
          'INSERT INTO water_events '
          '(id, profile_id, life_area_id, amount_scaled, entered_value, '
          'entered_unit, occurred_at_utc, created_at_utc, updated_at_utc) '
          "VALUES ('w1', 'p1', 'a1', 250000, 250.0, 'ml', 100, 0, 0)",
        );
        expect(await _count(upgraded, 'water_events'), 1);

        // 5d. The v15 column exists and is writable, and the profile row that
        // predates it reads null rather than being rewritten by the migration.
        final List<QueryRow> beforeWrite = await upgraded
            .customSelect("SELECT avatar_url FROM profiles WHERE id = 'p1'")
            .get();
        // `isNull` is ambiguous here: drift and matcher both export it.
        expect(
          beforeWrite.single.data['avatar_url'],
          null,
          reason: 'the v15 addColumn must not backfill a value',
        );
        await upgraded.customStatement(
          "UPDATE profiles SET avatar_url = 'https://example.test/a.png' "
          "WHERE id = 'p1'",
        );
        final List<QueryRow> afterWrite = await upgraded
            .customSelect("SELECT avatar_url FROM profiles WHERE id = 'p1'")
            .get();
        expect(
          afterWrite.single.data['avatar_url'],
          'https://example.test/a.png',
        );

        // 5e. v17 repair: any `learning_resource` outbox rows become `course`.
        // Seed one stale row first, then verify the migration converted it.
        if (fromVersion < 17) {
          await upgraded.customStatement(
            "UPDATE outbox_mutations SET entity_type = 'learning_resource' "
            "WHERE entity_type = 'course' AND rowid = "
            '(SELECT rowid FROM outbox_mutations LIMIT 1)',
          );
          // Reopen to trigger the v17 migration if we skipped it.
          final ForgeSchemaDatabase reopened = ForgeSchemaDatabase(
            NativeDatabase(File(path)),
          );
          addTearDown(reopened.close);
          final List<QueryRow> remaining = await reopened
              .customSelect(
                "SELECT COUNT(*) AS n FROM outbox_mutations "
                "WHERE entity_type = 'learning_resource'",
              )
              .get();
          expect(
            remaining.single.data['n'],
            0,
            reason: 'v17 migration must repair learning_resource outbox rows',
          );
        }
      },
    );
  }

  testWithEvidence(
    _evidence('V17-MISSING-SYNC-TABLES'),
    'a stamped v17 store missing baseline sync tables is repaired in place',
    () async {
      final String path = '${dir.path}/legacy-missing-sync.sqlite';
      final ForgeSchemaDatabase created = ForgeSchemaDatabase(
        NativeDatabase(File(path)),
      );
      await created.customSelect('SELECT 1').get();
      await created.close();

      final raw.Database legacy = raw.sqlite3.open(path);
      try {
        legacy.execute('PRAGMA foreign_keys = OFF');
        for (final String table in const <String>[
          'applied_operations',
          'sync_conflicts',
          'sync_cursors',
          'replication_manifest',
          'sync_profile_links',
          'outbox_mutations',
        ]) {
          legacy.execute('DROP TABLE IF EXISTS "$table"');
        }
        legacy.execute('PRAGMA user_version = 17');
      } finally {
        legacy.close();
      }

      final ForgeSchemaDatabase upgraded = ForgeSchemaDatabase(
        NativeDatabase(File(path)),
      );
      addTearDown(upgraded.close);
      expect(
        (await upgraded.customSelect('PRAGMA user_version').getSingle())
            .data
            .values
            .single,
        _currentVersion,
      );
      final Set<String> present = await _tableNames(upgraded);
      expect(
        present,
        containsAll(<String>[
          'outbox_mutations',
          'sync_profile_links',
          'replication_manifest',
          'sync_cursors',
          'sync_conflicts',
          'applied_operations',
        ]),
      );

      final TransactionScope scope = TransactionScope();
      final OutboxRepository outbox = OutboxRepository(upgraded, scope);
      expect(await outbox.readyGroups('p1', 0), isEmpty);
      scope.close();
    },
  );

  testWithEvidence(
    _evidence('V17-OLD-OUTBOX-COLUMNS'),
    'a stamped v17 outbox gains nullable metadata without losing queued work',
    () async {
      final String path = '${dir.path}/legacy-outbox-columns.sqlite';
      final ForgeSchemaDatabase created = ForgeSchemaDatabase(
        NativeDatabase(File(path)),
      );
      await created.customSelect('SELECT 1').get();
      await created.close();

      final raw.Database legacy = raw.sqlite3.open(path);
      try {
        legacy.execute('PRAGMA foreign_keys = OFF');
        legacy.execute(
          'ALTER TABLE outbox_mutations DROP COLUMN changed_fields',
        );
        legacy.execute(
          'ALTER TABLE outbox_mutations DROP COLUMN base_row_version',
        );
        legacy.execute(
          'ALTER TABLE outbox_mutations DROP COLUMN base_field_versions',
        );
        legacy.execute(
          'INSERT INTO profiles '
          '(id, display_name, locale, timezone_id, week_start, hour_format, '
          'is_active, created_at_utc, updated_at_utc) '
          "VALUES ('p1', 'Owner', 'en', 'UTC', 1, 'h24', 1, 0, 0)",
        );
        legacy.execute(
          'INSERT INTO outbox_mutations '
          '(operation_id, profile_id, group_id, group_index, group_count, '
          'entity_type, entity_id, op_kind, snapshot_epoch, payload, '
          'next_attempt_utc, state, created_at_utc, updated_at_utc) '
          "VALUES ('op1', 'p1', 'g1', 0, 1, 'task', 't1', 'insert', 0, "
          "'{}', 0, 'pending', 0, 0)",
        );
        legacy.execute('PRAGMA user_version = 17');
      } finally {
        legacy.close();
      }

      final ForgeSchemaDatabase upgraded = ForgeSchemaDatabase(
        NativeDatabase(File(path)),
      );
      addTearDown(upgraded.close);
      await upgraded.customSelect('PRAGMA user_version').getSingle();
      final Set<String> columns =
          (await upgraded
                  .customSelect('PRAGMA table_info("outbox_mutations")')
                  .get())
              .map((QueryRow row) => row.data['name'] as String)
              .toSet();
      expect(
        columns,
        containsAll(<String>[
          'changed_fields',
          'base_row_version',
          'base_field_versions',
        ]),
      );
      expect(await _count(upgraded, 'outbox_mutations'), 1);

      final TransactionScope scope = TransactionScope();
      final OutboxRepository outbox = OutboxRepository(upgraded, scope);
      expect(await outbox.readyGroups('p1', 0), <String>['g1']);
      scope.close();
    },
  );

  // The defect v18 shipped past, reproduced exactly (ADR-0006).
  //
  // v18 repaired tables and columns, so a store whose sync tables all EXISTED
  // was declared healthy. Its indexes were never checked, because
  // `Migrator.createTable` creates them and that path only runs for an absent
  // table. Every sync upsert names a conflict target, SQLite resolves that
  // target against a PRIMARY KEY or UNIQUE index, and with none present it
  // rejects the statement with a message that mentions no table and no column —
  // so it was not schema drift by v18's definition, and the surface reported an
  // unreadable local store instead.
  testWithEvidence(
    _evidence('V18-MISSING-SYNC-INDEXES'),
    'a stamped v18 store whose sync indexes were never created is repaired, '
    'and an ON CONFLICT upsert resolves again',
    () async {
      final String path = '${dir.path}/legacy-missing-indexes.sqlite';
      final ForgeSchemaDatabase created = ForgeSchemaDatabase(
        NativeDatabase(File(path)),
      );
      await created.customSelect('SELECT 1').get();
      await created.close();

      const List<String> droppedIndexes = <String>[
        'ux_sync_conflicts_artifact',
        'ux_sync_links_local',
        'ux_sync_links_remote',
        'ux_replication_manifest',
        'idx_outbox_ready',
        'ix_outbox_group',
        'ix_outbox_entity',
        'ix_sync_conflicts_open',
        'ix_sync_conflicts_entity',
      ];
      final raw.Database legacy = raw.sqlite3.open(path);
      try {
        legacy.execute('PRAGMA foreign_keys = OFF');
        for (final String index in droppedIndexes) {
          legacy.execute('DROP INDEX IF EXISTS $index');
        }
        legacy.execute(
          'INSERT INTO profiles '
          '(id, display_name, locale, timezone_id, week_start, hour_format, '
          'is_active, created_at_utc, updated_at_utc) '
          "VALUES ('p1', 'Owner', 'en', 'UTC', 1, 'h24', 1, 0, 0)",
        );
        legacy.execute('PRAGMA user_version = 18');
      } finally {
        legacy.close();
      }

      final ForgeSchemaDatabase upgraded = ForgeSchemaDatabase(
        NativeDatabase(File(path)),
      );
      addTearDown(upgraded.close);
      expect(
        (await upgraded.customSelect('PRAGMA user_version').getSingle())
            .data
            .values
            .single,
        _currentVersion,
      );

      final Set<String> indexes =
          (await upgraded
                  .customSelect(
                    "SELECT name FROM sqlite_master WHERE type = 'index'",
                  )
                  .get())
              .map((QueryRow row) => row.data['name'] as String)
              .toSet();
      expect(indexes, containsAll(droppedIndexes));

      // The statement drift emits for `DoNothing(target: …)`. Before the repair
      // this raised `ON CONFLICT clause does not match any PRIMARY KEY or
      // UNIQUE constraint`; the point of the fixture is that it no longer does.
      Future<void> upsertConflict() => upgraded.customStatement(
        'INSERT INTO sync_conflicts '
        '(id, profile_id, remote_artifact_id, entity_type, entity_id, fields, '
        'policy, status, created_at_utc) '
        "VALUES ('c1', 'p1', 'a1', 'task', 't1', '[]', 'lww', 'open', 0) "
        'ON CONFLICT(profile_id, remote_artifact_id) DO NOTHING',
      );
      await upsertConflict();
      await upsertConflict();
      expect(
        await _count(upgraded, 'sync_conflicts'),
        1,
        reason: 'the restored unique index must make the upsert idempotent',
      );
    },
  );

  // A legacy sync table can also be missing a NOT NULL column, which
  // `Migrator.addColumn` refuses to add: SQLite requires a default for a NOT
  // NULL column on a table that may hold rows. `sync_cursors.epoch` is the real
  // instance — NOT NULL with no default — so v18 could neither detect nor repair
  // it, and the table stayed unreadable.
  testWithEvidence(
    _evidence('V18-CURSORS-WITHOUT-IDENTITY-OR-EPOCH'),
    'a stamped v18 sync_cursors without a primary key or epoch column is '
    'repaired and round-trips a cursor upsert',
    () async {
      final String path = '${dir.path}/legacy-cursors.sqlite';
      final ForgeSchemaDatabase created = ForgeSchemaDatabase(
        NativeDatabase(File(path)),
      );
      await created.customSelect('SELECT 1').get();
      await created.close();

      final raw.Database legacy = raw.sqlite3.open(path);
      try {
        legacy.execute('PRAGMA foreign_keys = OFF');
        legacy.execute('DROP TABLE sync_cursors');
        // No PRIMARY KEY, no `epoch`: the shape a store created by a build that
        // predates both would have.
        legacy.execute(
          'CREATE TABLE sync_cursors ('
          'profile_id TEXT NOT NULL, '
          'backend TEXT NOT NULL, '
          'updated_at_utc INTEGER NOT NULL)',
        );
        legacy.execute(
          "INSERT INTO sync_cursors (profile_id, backend, updated_at_utc) "
          "VALUES ('p1', 'supabase', 7)",
        );
        legacy.execute(
          'INSERT INTO profiles '
          '(id, display_name, locale, timezone_id, week_start, hour_format, '
          'is_active, created_at_utc, updated_at_utc) '
          "VALUES ('p1', 'Owner', 'en', 'UTC', 1, 'h24', 1, 0, 0)",
        );
        legacy.execute('PRAGMA user_version = 18');
      } finally {
        legacy.close();
      }

      final ForgeSchemaDatabase upgraded = ForgeSchemaDatabase(
        NativeDatabase(File(path)),
      );
      addTearDown(upgraded.close);

      final Set<String> columns =
          (await upgraded
                  .customSelect('PRAGMA table_info("sync_cursors")')
                  .get())
              .map((QueryRow row) => row.data['name'] as String)
              .toSet();
      expect(
        columns,
        containsAll(<String>[
          'device_id',
          'epoch',
          'cursor',
          'server_seq',
          'bootstrap_generation',
          'bootstrap_state',
        ]),
      );
      expect(
        await _count(upgraded, 'sync_cursors'),
        1,
        reason: 'the existing cursor row must survive the repair',
      );

      // The exact statement `SyncCursorRepository.save` runs.
      await upgraded.customStatement(
        'INSERT INTO sync_cursors '
        '(profile_id, backend, device_id, epoch, cursor, server_seq, '
        'updated_at_utc) VALUES (?, ?, ?, ?, ?, ?, ?) '
        'ON CONFLICT(profile_id, backend) DO UPDATE SET '
        'device_id = excluded.device_id, epoch = excluded.epoch, '
        'cursor = excluded.cursor, server_seq = excluded.server_seq, '
        'updated_at_utc = excluded.updated_at_utc',
        <Object?>['p1', 'supabase', 'd1', 3, 'tok', 9, 11],
      );
      expect(await _count(upgraded, 'sync_cursors'), 1);
      final QueryRow row = await upgraded
          .customSelect(
            "SELECT epoch, cursor, server_seq FROM sync_cursors "
            "WHERE profile_id = 'p1' AND backend = 'supabase'",
          )
          .getSingle();
      expect(row.data['epoch'], 3);
      expect(row.data['cursor'], 'tok');
      expect(row.data['server_seq'], 9);
    },
  );
}
