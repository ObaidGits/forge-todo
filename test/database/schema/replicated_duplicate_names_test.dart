/// Names that collide across devices must be storable (schema v16, R-SYNC-004).
///
/// ## Why the constraint had to go
///
/// Two devices, both offline, both create a life area called "Health". They are
/// two real rows with different ids. When they meet, one of them has to be
/// written on each device — and `ux_life_areas_name` made that impossible.
///
/// The cost was not a rejected row. `RemoteApplierRegistry.applyAll` aborts the
/// whole page if any change fails, so a single duplicate name would have stopped
/// every other entity on that page from syncing too, indefinitely. A local
/// constraint that predates sync was silently deciding that replication could not
/// converge.
///
/// This is the standard resolution for last-writer-wins replication: identity is
/// the id, not the display name. Duplicates are admitted and the user merges them
/// when they notice, rather than the database refusing data it was given.
///
/// ## What must NOT be relaxed
///
/// Only the two *display-name* indexes. The constraints that encode a genuine
/// invariant or a natural key stay, and are asserted here so a later change
/// cannot quietly widen the relaxation:
///
///  * one default life area per profile — a real invariant, converged by
///    last-writer-wins in the applier instead;
///  * the `entity_links` tuple and the `entity_tags` primary key — natural keys,
///    where a "duplicate" genuinely is the same link and an upsert is idempotent.
///
/// **Validates: Requirements R-SYNC-004, R-GEN-002**
library;

import 'package:drift/drift.dart' show QueryRow;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:sqlite3/sqlite3.dart';

import '../../helpers/evidence.dart';
import 'schema_test_database.dart';

const String _profileId = 'profile-1';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-DB-DUPNAMES-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-004'),
    RequirementId('R-GEN-002'),
  ],
);

void main() {
  final Matcher throwsSqlite = throwsA(isA<SqliteException>());
  late ForgeSchemaDatabase db;

  setUp(() async {
    db = openSchemaDatabase();
    await insertProfile(db, id: _profileId);
  });

  tearDown(() => db.close());

  Future<void> insertArea(
    String id, {
    String normalized = 'health',
    bool isDefault = false,
  }) => db.customStatement(
    'INSERT INTO life_areas '
    '(id, profile_id, name, normalized_name, rank, is_default, '
    'created_at_utc, updated_at_utc) VALUES (?, ?, ?, ?, ?, ?, 0, 0)',
    <Object?>[id, _profileId, 'Health', normalized, 'a$id', isDefault ? 1 : 0],
  );

  Future<void> insertTag(String id, {String normalized = 'urgent'}) =>
      db.customStatement(
        'INSERT INTO tags '
        '(id, profile_id, normalized_name, display_name, created_at_utc, '
        'updated_at_utc) VALUES (?, ?, ?, ?, 0, 0)',
        <Object?>[id, _profileId, normalized, 'Urgent'],
      );

  Future<int> countOf(String table) async {
    final List<QueryRow> rows = await db
        .customSelect('SELECT COUNT(*) AS n FROM $table')
        .get();
    return rows.single.data['n']! as int;
  }

  group('two devices that independently chose the same name', () {
    testWithEvidence(
      _evidence('001'),
      'then two life areas with the same normalized name coexist',
      () async {
        await insertArea('area-from-laptop');

        // The decisive assertion: before v16 this threw, which aborted the whole
        // pull page and stopped unrelated entities from syncing.
        await insertArea('area-from-mobile');

        expect(await countOf('life_areas'), 2);
      },
    );

    testWithEvidence(
      _evidence('002'),
      'then two tags with the same normalized name coexist',
      () async {
        await insertTag('tag-from-laptop');

        await insertTag('tag-from-mobile');

        expect(await countOf('tags'), 2);
      },
    );

    testWithEvidence(
      _evidence('003'),
      'then re-applying the same row id is still rejected as a duplicate',
      () async {
        // Relaxing the NAME index must not have relaxed identity. An applier
        // relies on the primary key to make an upsert idempotent.
        await insertArea('area-1');

        await expectLater(insertArea('area-1'), throwsSqlite);
      },
    );
  });

  group('the invariants that must survive', () {
    testWithEvidence(
      _evidence('004'),
      'then two default life areas are still rejected',
      () async {
        await insertArea('area-1', normalized: 'health', isDefault: true);

        // Kept as a database constraint on purpose: "exactly one default" is a
        // real invariant, not a display detail. The applier converges it by
        // clearing the other flag (last writer wins) rather than by inserting a
        // second default.
        await expectLater(
          insertArea('area-2', normalized: 'work', isDefault: true),
          throwsSqlite,
        );
      },
    );

    testWithEvidence(
      _evidence('005'),
      'then a duplicate entity_tags attachment is still rejected',
      () async {
        await insertTag('tag-1');
        Future<void> attach() => db.customStatement(
          'INSERT INTO entity_tags '
          '(profile_id, entity_type, entity_id, tag_id, created_at_utc) '
          'VALUES (?, ?, ?, ?, 0)',
          <Object?>[_profileId, 'task', 'task-1', 'tag-1'],
        );
        await attach();

        // A natural key: the same tag on the same entity twice is the same fact,
        // so the applier upserts on it and stays idempotent.
        await expectLater(attach(), throwsSqlite);
      },
    );

    testWithEvidence(
      _evidence('006'),
      'then a duplicate entity_links tuple is still rejected',
      () async {
        Future<void> link(String id) => db.customStatement(
          'INSERT INTO entity_links '
          '(id, profile_id, from_type, from_id, relation, to_type, to_id, '
          'rank, created_at_utc) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0)',
          <Object?>[
            id,
            _profileId,
            'task',
            'task-1',
            'relates_to',
            'note',
            'note-1',
            'a0',
          ],
        );
        await link('link-from-laptop');

        // Also a natural key — a different `id` for the same tuple is still the
        // same link, which is why the applier keys its upsert on the tuple.
        await expectLater(link('link-from-mobile'), throwsSqlite);
      },
    );
  });
}
