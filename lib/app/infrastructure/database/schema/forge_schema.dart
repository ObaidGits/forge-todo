import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema_tables.dart';
import 'package:forge/features/fitness/infrastructure/fitness_tables.dart';
import 'package:forge/features/focus/infrastructure/focus_tables.dart';
import 'package:forge/features/goals/infrastructure/goals_tables.dart';
import 'package:forge/features/goals/infrastructure/roadmap_tables.dart';
import 'package:forge/features/habits/infrastructure/habits_tables.dart';
import 'package:forge/features/learning/infrastructure/learning_tables.dart';
import 'package:forge/features/notes/infrastructure/attachments_table.dart';
import 'package:forge/features/notes/infrastructure/notes_tables.dart';
import 'package:forge/features/notifications/infrastructure/reminders_table.dart';
import 'package:forge/features/planner/infrastructure/planner_tables.dart';
import 'package:forge/features/search/infrastructure/search_fts.dart';
import 'package:forge/features/search/infrastructure/search_tables.dart';
import 'package:forge/features/tasks/infrastructure/recurrence_tables.dart';
import 'package:forge/features/tasks/infrastructure/tasks_table.dart';

export 'package:forge/app/infrastructure/database/schema/forge_schema_tables.dart';
export 'package:forge/features/fitness/infrastructure/fitness_tables.dart';
export 'package:forge/features/focus/infrastructure/focus_tables.dart';
export 'package:forge/features/goals/infrastructure/goals_tables.dart';
export 'package:forge/features/goals/infrastructure/roadmap_tables.dart';
export 'package:forge/features/habits/infrastructure/habits_tables.dart';
export 'package:forge/features/learning/infrastructure/learning_tables.dart';
export 'package:forge/features/notes/infrastructure/attachments_table.dart';
export 'package:forge/features/notes/infrastructure/notes_tables.dart';
export 'package:forge/features/notifications/infrastructure/reminders_table.dart';
export 'package:forge/features/planner/infrastructure/planner_tables.dart';
export 'package:forge/features/search/infrastructure/search_tables.dart';
export 'package:forge/features/tasks/infrastructure/recurrence_tables.dart';
export 'package:forge/features/tasks/infrastructure/tasks_table.dart';

part 'forge_schema.g.dart';

/// The Forge core-schema database.
///
/// The declarative table definitions live in `forge_schema_tables.dart`; they
/// are DSL consumed by the drift code generator and are re-exported here for
/// convenience. This file owns the runtime database class.
///
/// The database lives behind the infrastructure boundary (`EncryptedStore`).
/// The concrete encrypted opener is deferred pending ADR-0001; the schema is
/// opened on any [QueryExecutor] — an in-memory native database in tests, and
/// an encrypted executor in production once the provider is accepted.
@DriftDatabase(
  tables: <Type>[
    Profiles,
    Devices,
    LifeAreas,
    Tags,
    EntityTags,
    EntityLinks,
    Settings,
    CommitLog,
    CommandReceipts,
    PendingCommandJournal,
    ActivityEvents,
    ProjectionDirty,
    OutboxMutations,
    SyncProfileLinks,
    ReplicationManifest,
    SyncCursors,
    SyncConflicts,
    AppliedOperations,
    AggregateCache,
    FileJournal,
    SchemaMetadata,
    // Feature-owned domain tables share the one database for transactions;
    // ownership is enforced by the feature repositories (design.md §4).
    Tasks,
    // Recurring-task series: immutable schedule versions plus append-only
    // occurrence history (R-TASK-005, R-TASK-006, R-TASK-007).
    RecurrenceRules,
    TaskOccurrences,
    TaskOccurrenceEvents,
    // Unified search index content tables (the FTS5 virtual table is created by
    // DDL in onCreate because Drift has no virtual-table DSL).
    FtsRowids,
    SearchDocuments,
    // Unified MVP reminder model shared by every aggregate type
    // (R-NOTIFY-001; polymorphic owner validated by the owner registry).
    Reminders,
    // Canonical Markdown notes, the encrypted draft journal, and the outgoing
    // wiki-link set (R-NOTE-001..005). Additive at schema v3.
    Notes,
    NoteDrafts,
    NoteLinks,
    // Managed encrypted attachments: an inherited-area child of a note whose
    // encrypted content lives outside SQLite under a generated path token with
    // a wrapped per-file DEK (R-NOTE-006, R-SEC-002). Additive at schema v11.
    Attachments,
    // Area-scoped planning records: one record per (profile, area, kind,
    // period_key) with named daily sections, references, and the single
    // immutable factual close plus append-only adjustments (R-PLAN-001..004).
    // Additive at schema v4.
    PlanningPeriods,
    PlanningEntries,
    PlanningCloseEvents,
    PlanningCloseItems,
    PlanningCloseAdjustments,
    // Goals feature (Wave 6). A goal is a top-level direct-area owner with an
    // optional roadmap (schema task 6.2), milestones, canonical note reference,
    // tags, and a manual/derived progress strategy (R-GOAL-001, R-GOAL-002,
    // R-GOAL-004, R-GOAL-007). Milestones are inherited-area children.
    Goals,
    Milestones,
    // Roadmap feature (Wave 6, task 6.2). A roadmap details a single goal and
    // owns ordered sections; sections own ordered topics; topics own checklist
    // items. Topics are the only weighted derived-progress leaves (R-GOAL-003,
    // R-GOAL-004, R-GOAL-005). All four are inherited-area children.
    Roadmaps,
    RoadmapSections,
    RoadmapTopics,
    ChecklistItems,
    // Learning feature (Wave 5). A Learning Resource (internal `courses`) is a
    // top-level direct-area owner; its ordered items, append-only versioned
    // study sessions, and immutable study-session lifecycle events are
    // inherited-area children (R-LEARN-001..005, R-FOCUS-005). Additive at
    // schema v7.
    Courses,
    LearningItems,
    StudySessions,
    StudySessionEvents,
    // Habits feature (Wave 6, task 7.1). A habit is a top-level direct-area
    // owner defined by a chain of immutable schedule/target versions; its
    // deterministic occurrences, append-only versioned check-ins, and pause
    // spans are inherited-area children (R-HABIT-001..007). Additive at schema
    // v9.
    Habits,
    HabitSchedules,
    HabitOccurrences,
    HabitCheckins,
    HabitPauses,
    // Focus feature (Wave 6, task 7.3). A focus session is a top-level
    // direct-area owner carrying anchored timer truth (wall + monotonic
    // anchors, boot id, accumulated duration) and a visible status projection;
    // its projected work/pause intervals and append-only lifecycle/correction
    // events are inherited-area children (R-FOCUS-001..006). Additive at
    // schema v10.
    FocusSessions,
    FocusIntervals,
    FocusEvents,
    // Fitness feature (Wave 9, task 10.1). Workout templates and sessions and
    // body-weight measurements are top-level direct-area owners; their
    // exercises, sets, and template exercises are inherited-area children.
    // Weight/distance/body-weight columns preserve the entered value/unit and
    // carry a canonical amount for computation (R-FIT-001, R-FIT-002,
    // R-FIT-004, R-FIT-005). Additive at schema v12.
    WorkoutTemplates,
    TemplateExercises,
    WorkoutSessions,
    ExerciseLogs,
    SetLogs,
    BodyMeasurements,
    // Optional water tracking (Wave 9, task 10.2). A water event is a
    // top-level direct-area owner; it preserves the entered value/unit
    // (ml/l/fl oz/...) and carries a canonical microlitre amount. Water
    // tracking is optional and disabled by default; the toggle is a local
    // non-sync `settings` row (R-FIT-003). Additive at schema v13.
    WaterEvents,
  ],
)
class ForgeSchemaDatabase extends _$ForgeSchemaDatabase {
  ForgeSchemaDatabase(super.executor);

  /// The current core schema version. Increments monotonically; every released
  /// encrypted schema snapshot is immutable and checksum-pinned (data-model §5).
  ///
  /// v2 adds the additive `reminders` table (task 4.5, R-NOTIFY-001). v3 adds
  /// the additive `notes`, `note_drafts` and `note_links` tables (task 5.1,
  /// R-NOTE-001..005). v4 adds the additive planner tables (`planning_periods`,
  /// `planning_entries`, `planning_close_events`, `planning_close_items`,
  /// `planning_close_adjustments`) (task 5.4, R-PLAN-001..004). v5 adds the
  /// additive `note_links.resolution` column so ambiguous/unresolved wiki-links
  /// are modelled explicitly (task 5.2, R-NOTE-003). v6 adds the additive
  /// `goals` and `milestones` tables (task 6.1, R-GOAL-001, R-GOAL-002,
  /// R-GOAL-004, R-GOAL-007). v7 adds the additive learning tables (`courses`,
  /// `learning_items`, `study_sessions`, `study_session_events`) (task 6.4,
  /// R-LEARN-001..005, R-FOCUS-005). v8 adds the additive roadmap tables
  /// (`roadmaps`, `roadmap_sections`, `roadmap_topics`, `checklist_items`)
  /// (task 6.2, R-GOAL-003, R-GOAL-004, R-GOAL-005). v9 adds the additive habit
  /// tables (`habits`, `habit_schedules`, `habit_occurrences`,
  /// `habit_checkins`, `habit_pauses`) (task 7.1, R-HABIT-001..007). v10 adds
  /// the additive focus tables (`focus_sessions`, `focus_intervals`,
  /// `focus_events`) (task 7.3, R-FOCUS-001..006). v11 adds the additive
  /// `attachments` table for managed encrypted attachments (task 10.3,
  /// R-NOTE-006, R-SEC-002). v12 adds the additive fitness tables
  /// (`workout_templates`, `template_exercises`, `workout_sessions`,
  /// `exercise_logs`, `set_logs`, `body_measurements`) (task 10.1, R-FIT-001,
  /// R-FIT-002, R-FIT-004, R-FIT-005). Every change is purely additive: fresh
  /// stores create the tables/columns in `onCreate`; an existing store gains
  /// them transactionally in `onUpgrade`.
  /// v13 adds the additive `water_events` table for optional,
  /// disabled-by-default water tracking (task 10.2, R-FIT-003). v14 widens the
  /// `reminders` owner_type/category CHECK constraints to admit the `workout`
  /// owner so V1 workout reminders share the one reminder model (task 10.5,
  /// R-NOTIFY-001); the reminders table is recreated in place preserving every
  /// existing row.
  /// v15 adds the additive nullable `profiles.avatar_url` column recording the
  /// account avatar URL the identity provider returns at sign-in (R-SYNC-001).
  /// It stores a URL, never image bytes, and stays device-local — `profiles` is
  /// local-only and every device receives the same URL from the provider on its
  /// own sign-in. Existing rows read null and every reader falls back to initials.
  ///
  /// v16 relaxes `ux_life_areas_name` and `ux_tags_name` from UNIQUE to ordinary
  /// indexes (R-SYNC-004). Two offline devices can each create a "Health" area or
  /// tag; both are real rows with different ids, and a unique index made the
  /// second un-appliable — which aborts the entire pull page, so one name
  /// collision would silence sync for every other entity too. Uniqueness is still
  /// enforced at command time (`findIdByNormalizedName`), so a user still cannot
  /// create a duplicate on one device; only a duplicate that *arrived* from
  /// another device is now admitted, and the user merges the two when they notice.
  /// No row is rewritten and no data is dropped.
  ///
  /// v18/v19 repair legacy stores that were stamped with a released schema
  /// version before the baseline sync tables, their later columns, and their
  /// indexes reached the device. The repair is additive and
  /// introspection-driven: missing tables are created from the current Drift
  /// definitions, missing columns are added, missing indexes are created, and
  /// every existing row remains untouched (tasks 3.2, 3.3, 9.1, 12.6;
  /// R-SYNC-002, R-SYNC-003, R-SYNC-005, R-SYNC-006, NFR-MAIN-004,
  /// NFR-REL-001, NFR-REL-002).
  ///
  /// v19 exists because v18 was incomplete in a way that could not be observed
  /// from a table/column check: `m.createTable` creates a table *and* its
  /// indexes, but a table that already existed only had columns added, so its
  /// unique indexes stayed missing. Every sync upsert targets a conflict set
  /// (`ON CONFLICT(profile_id, backend)`, `DoNothing(target: …)`), and SQLite
  /// resolves that target against a PRIMARY KEY or UNIQUE index — with none
  /// present it raises `ON CONFLICT clause does not match any PRIMARY KEY or
  /// UNIQUE constraint`, which names no table and no column. v18 therefore
  /// classified it as a generic unavailable store and repaired nothing
  /// (ADR-0006).
  @override
  int get schemaVersion => 19;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (Migrator m) async {
      await m.createAll();
      // The FTS5 external-content search index is a virtual table over
      // `search_documents` (design.md §14); create it after its content table.
      await SearchFts.create(this);
    },
    onUpgrade: (Migrator m, int from, int to) async {
      // Repair sync storage before historical migrations touch it. Affected
      // stores report v17 despite lacking `outbox_mutations`, so the v17 data
      // repair below would otherwise fail before the repair could heal the
      // schema.
      if (from < 19) {
        await repairSyncStorage(m);
      }

      // Additive-only migration path (data-model §5.3). Each step creates the
      // tables introduced at that version; no existing row is rewritten.
      if (from < 2) {
        await m.createTable(reminders);
      }
      if (from < 3) {
        await m.createTable(notes);
        await m.createTable(noteDrafts);
        await m.createTable(noteLinks);
      }
      if (from < 4) {
        await m.createTable(planningPeriods);
        await m.createTable(planningEntries);
        await m.createTable(planningCloseEvents);
        await m.createTable(planningCloseItems);
        await m.createTable(planningCloseAdjustments);
      }
      if (from >= 3 && from < 5) {
        // Additive column for explicit wiki-link resolution state
        // (task 5.2, R-NOTE-003). Existing rows default to `unresolved`;
        // rows that already carry a resolved target are backfilled so the
        // `resolution`/`target_note_id` invariant holds before any read.
        //
        // Guarded on `from >= 3`: when upgrading from a pre-notes baseline
        // (v1/v2) the `from < 3` block above creates `note_links` from the
        // CURRENT table definition, which already includes `resolution`.
        // Running addColumn there would raise "duplicate column name" and abort
        // the whole additive migration, so the column is added only for the
        // v3/v4 baselines that genuinely predate it (NFR-MAIN-004).
        await m.addColumn(noteLinks, noteLinks.resolution);
        await customStatement(
          "UPDATE note_links SET resolution = 'resolved' "
          'WHERE target_note_id IS NOT NULL',
        );
      }
      if (from < 6) {
        // Additive goals + milestones tables (task 6.1, R-GOAL-001..007).
        await m.createTable(goals);
        await m.createTable(milestones);
      }
      if (from < 7) {
        // Additive learning tables (task 6.4, R-LEARN-001..005, R-FOCUS-005).
        await m.createTable(courses);
        await m.createTable(learningItems);
        await m.createTable(studySessions);
        await m.createTable(studySessionEvents);
      }
      if (from < 8) {
        // Additive roadmap tables (task 6.2, R-GOAL-003, R-GOAL-004,
        // R-GOAL-005).
        await m.createTable(roadmaps);
        await m.createTable(roadmapSections);
        await m.createTable(roadmapTopics);
        await m.createTable(checklistItems);
      }
      if (from < 9) {
        // Additive habit tables (task 7.1, R-HABIT-001..007).
        await m.createTable(habits);
        await m.createTable(habitSchedules);
        await m.createTable(habitOccurrences);
        await m.createTable(habitCheckins);
        await m.createTable(habitPauses);
      }
      if (from < 10) {
        // Additive focus tables (task 7.3, R-FOCUS-001..006).
        await m.createTable(focusSessions);
        await m.createTable(focusIntervals);
        await m.createTable(focusEvents);
      }
      if (from < 11) {
        // Additive managed-attachments table (task 10.3, R-NOTE-006,
        // R-SEC-002).
        await m.createTable(attachments);
      }
      if (from < 12) {
        // Additive fitness tables (task 10.1, R-FIT-001, R-FIT-002,
        // R-FIT-004, R-FIT-005).
        await m.createTable(workoutTemplates);
        await m.createTable(templateExercises);
        await m.createTable(workoutSessions);
        await m.createTable(exerciseLogs);
        await m.createTable(setLogs);
        await m.createTable(bodyMeasurements);
      }
      if (from < 13) {
        // Additive optional water-tracking table (task 10.2, R-FIT-003).
        await m.createTable(waterEvents);
      }
      if (from < 14) {
        // Widen the reminders owner_type/category CHECK constraints to admit
        // the `workout` owner (task 10.5, R-NOTIFY-001). SQLite cannot ALTER a
        // CHECK in place, so the table is recreated from its current Dart
        // definition and every existing row is copied verbatim; the column set
        // is unchanged, so no value is transformed and no reminder is lost.
        await m.alterTable(TableMigration(reminders));
      }
      if (from < 15) {
        // Additive nullable account avatar URL (R-SYNC-001). `profiles` exists
        // at every baseline — it is the installation root created in the
        // original schema — so unlike the note_links case this needs no
        // `from >= n` guard: there is no upgrade path on which the table was
        // just created from a definition that already has the column.
        await m.addColumn(profiles, profiles.avatarUrl);
      }
      if (from < 16) {
        // Relax the life-area and tag name uniqueness from a database
        // constraint to an ordinary lookup index (R-SYNC-004).
        //
        // Dropped rather than altered because SQLite cannot change an index's
        // uniqueness in place. Nothing is rewritten: the same columns and the
        // same partial predicate are re-created without UNIQUE, so every existing
        // row and every query plan that used the index is unaffected.
        //
        // `IF EXISTS` / `IF NOT EXISTS` because a store created fresh at v16 has
        // already built `ix_*` in `onCreate` and never had the `ux_*` form.
        await customStatement('DROP INDEX IF EXISTS ux_life_areas_name');
        await customStatement('DROP INDEX IF EXISTS ux_tags_name');
        await customStatement(
          'CREATE INDEX IF NOT EXISTS ix_life_areas_name '
          'ON life_areas (profile_id, normalized_name) '
          'WHERE deleted_at_utc IS NULL',
        );
        await customStatement(
          'CREATE INDEX IF NOT EXISTS ix_tags_name '
          'ON tags (profile_id, normalized_name) WHERE deleted_at_utc IS NULL',
        );
      }
      if (from < 17) {
        // Repair outbox rows a shipped producer bug left permanently
        // undeliverable (R-SYNC-002).
        //
        // `learning_resource` was never a replicated entity type. Rows stamped
        // with it fail `PushEnvelopeBuilder`'s manifest check on every single
        // attempt, so the group stays `pending` for good: the account screen
        // shows "Linked · needs attention" and a change count that never falls,
        // forever, on any device that ran the affected build. Fixing the
        // producer stops NEW bad rows and cannot repair queued ones — nothing
        // else drains them.
        //
        // Only the TYPE STRING was wrong. The payload was always the `course`
        // row shape, built by the same producer, so renaming the type recovers
        // the change intact rather than discarding it.
        //
        // `focus_session` rows from the same era need no repair: that type is
        // replicated as of this version, so they simply become deliverable.
        await customStatement(
          "UPDATE outbox_mutations SET entity_type = 'course' "
          "WHERE entity_type = 'learning_resource'",
        );
      }
    },
    beforeOpen: (OpeningDetails details) async {
      // Foreign keys are enabled (data-model §1). Enforce before any read.
      await customStatement('PRAGMA foreign_keys = ON');
    },
  );

  /// Brings local sync storage back into conformance with the current
  /// definitions, additively (ADR-0005, ADR-0006).
  ///
  /// Idempotent and safe to run on a healthy store: every step is guarded by an
  /// existence check or `IF NOT EXISTS`. No table is rebuilt, no row is
  /// deleted, and no existing value is rewritten.
  ///
  /// Repair failure aborts the migration. Silently skipping a failed DDL step
  /// is unsafe: Drift would still stamp v19, so that device would never retry
  /// the repair and would remain permanently wedged. The database runtime's
  /// migration safety generation preserves the pre-upgrade store and routes an
  /// open failure into Recovery Mode; that is the correct fail-closed boundary.
  Future<void> repairSyncStorage(Migrator m) async {
    final Set<String> tables = await _objectNames('table');

    for (final MapEntry<String, TableInfo<Table, Object?>> entry
        in _syncTables.entries) {
      if (!tables.contains(entry.key)) {
        // Indexes are repaired explicitly below. `Migrator.createTable` creates
        // the table entity; treating index creation as implicit was v18's bug.
        await m.createTable(entry.value);
      }
    }

    for (final MapEntry<String, Map<String, String>> table
        in _syncTableColumns.entries) {
      if (!await _tableExists(table.key)) {
        throw StateError('Sync repair could not create ${table.key}.');
      }
      final Set<String> present = await _columnNames(table.key);
      for (final MapEntry<String, String> column in table.value.entries) {
        if (!present.contains(column.key)) {
          await customStatement(
            'ALTER TABLE "${table.key}" '
            'ADD COLUMN "${column.key}" ${column.value}',
          );
        }
      }
    }

    // Indexes last. This is the step v18 omitted and every sync conflict-target
    // upsert depends on. A UNIQUE index that cannot be created (for example due
    // to duplicate legacy rows) aborts safely rather than discarding either row.
    for (final MapEntry<String, String> index in _syncIndexes.entries) {
      final String table = index.key.split('|').first;
      if (!await _tableExists(table)) {
        throw StateError('Sync repair index has no table: ${index.key}.');
      }
      await customStatement(index.value);
    }
  }

  Future<Set<String>> _objectNames(String type) async {
    final List<QueryRow> rows = await customSelect(
      'SELECT name FROM sqlite_master WHERE type = ?',
      variables: <Variable<Object>>[Variable<String>(type)],
    ).get();
    return rows
        .map((QueryRow row) => row.data['name'] as String?)
        .whereType<String>()
        .toSet();
  }

  Future<bool> _tableExists(String name) async {
    final QueryRow? row = await customSelect(
      'SELECT 1 AS present FROM sqlite_master '
      "WHERE type = 'table' AND name = ? LIMIT 1",
      variables: <Variable<Object>>[Variable<String>(name)],
    ).getSingleOrNull();
    return row != null;
  }

  Future<Set<String>> _columnNames(String table) async {
    final List<QueryRow> rows = await customSelect(
      'PRAGMA table_info("$table")',
    ).get();
    return rows
        .map((QueryRow row) => row.data['name'] as String?)
        .whereType<String>()
        .toSet();
  }

  Map<String, TableInfo<Table, Object?>> get _syncTables =>
      <String, TableInfo<Table, Object?>>{
        'outbox_mutations': outboxMutations,
        'sync_profile_links': syncProfileLinks,
        'replication_manifest': replicationManifest,
        'sync_cursors': syncCursors,
        'sync_conflicts': syncConflicts,
        'applied_operations': appliedOperations,
      };
}

/// Column declarations for the additive sync-storage repair.
///
/// Spelled out as SQL rather than derived from the Drift columns because a
/// legacy table can be missing a NOT NULL column, and `Migrator.addColumn`
/// refuses those: SQLite requires a default for a NOT NULL column added to a
/// table that may already hold rows. The defaults below are inert placeholders
/// that let the column exist so the table becomes readable again.
const Map<String, Map<String, String>> _syncTableColumns =
    <String, Map<String, String>>{
      'outbox_mutations': <String, String>{
        'profile_id': "TEXT NOT NULL DEFAULT ''",
        'group_id': "TEXT NOT NULL DEFAULT ''",
        'group_index': 'INTEGER NOT NULL DEFAULT 0',
        'group_count': 'INTEGER NOT NULL DEFAULT 1',
        'entity_type': "TEXT NOT NULL DEFAULT ''",
        'entity_id': "TEXT NOT NULL DEFAULT ''",
        'op_kind': "TEXT NOT NULL DEFAULT 'patch'",
        'changed_fields': 'TEXT NULL',
        'base_row_version': 'INTEGER NULL',
        'base_field_versions': 'TEXT NULL',
        'snapshot_epoch': 'INTEGER NOT NULL DEFAULT 0',
        'payload': "TEXT NOT NULL DEFAULT '{}'",
        'retry_count': 'INTEGER NOT NULL DEFAULT 0',
        'next_attempt_utc': 'INTEGER NOT NULL DEFAULT 0',
        'state': "TEXT NOT NULL DEFAULT 'pending'",
        'created_at_utc': 'INTEGER NOT NULL DEFAULT 0',
        'updated_at_utc': 'INTEGER NOT NULL DEFAULT 0',
      },
      'sync_profile_links': <String, String>{
        'owner_user_id': "TEXT NOT NULL DEFAULT ''",
        'remote_profile_id': "TEXT NOT NULL DEFAULT ''",
        'state': "TEXT NOT NULL DEFAULT 'linked'",
        'account_fingerprint': 'TEXT NULL',
        'linked_at_utc': 'INTEGER NULL',
        'updated_at_utc': 'INTEGER NOT NULL DEFAULT 0',
      },
      'replication_manifest': <String, String>{
        'replication_class': "TEXT NOT NULL DEFAULT 'replicated'",
        'transform': 'TEXT NULL',
        'tombstone_policy': 'TEXT NULL',
        'introduced_version': 'INTEGER NOT NULL DEFAULT 1',
        'retired_version': 'INTEGER NULL',
      },
      'sync_cursors': <String, String>{
        'device_id': 'TEXT NULL',
        'epoch': 'INTEGER NOT NULL DEFAULT 0',
        'cursor': 'TEXT NULL',
        'server_seq': 'INTEGER NULL',
        'bootstrap_generation': 'TEXT NULL',
        'bootstrap_state': 'TEXT NULL',
        'updated_at_utc': 'INTEGER NOT NULL DEFAULT 0',
      },
      'sync_conflicts': <String, String>{
        'profile_id': "TEXT NOT NULL DEFAULT ''",
        'remote_artifact_id': "TEXT NOT NULL DEFAULT ''",
        'entity_type': "TEXT NOT NULL DEFAULT ''",
        'entity_id': "TEXT NOT NULL DEFAULT ''",
        'fields': "TEXT NOT NULL DEFAULT ''",
        'base_snapshot': 'TEXT NULL',
        'local_snapshot': 'TEXT NULL',
        'remote_snapshot': 'TEXT NULL',
        'policy': "TEXT NOT NULL DEFAULT ''",
        'status': "TEXT NOT NULL DEFAULT 'open'",
        'resolution': 'TEXT NULL',
        'retained_until_utc': 'INTEGER NULL',
        'created_at_utc': 'INTEGER NOT NULL DEFAULT 0',
        'resolved_at_utc': 'INTEGER NULL',
      },
      'applied_operations': <String, String>{
        'change_id': "TEXT NOT NULL DEFAULT ''",
        'checksum': "TEXT NOT NULL DEFAULT ''",
        'applied_at_utc': 'INTEGER NOT NULL DEFAULT 0',
        'epoch': 'INTEGER NOT NULL DEFAULT 0',
      },
    };

/// Index statements for the additive sync-storage repair, keyed
/// `<table>|<index>` so the table can be existence-checked first.
///
/// Covers both halves of what an index is for here. The `ix_*` entries restore
/// query performance. The `ux_*` entries restore *correctness*: they are the
/// conflict targets every sync upsert names, and without one SQLite rejects the
/// statement outright rather than degrading (ADR-0006).
///
/// The identity indexes duplicate a declared PRIMARY KEY. That is deliberate —
/// a legacy table may have been created without one, and `ALTER TABLE` cannot
/// add a primary key, so a unique index over the same columns is the additive
/// way to give `ON CONFLICT` a target it can resolve.
const Map<String, String> _syncIndexes = <String, String>{
  'outbox_mutations|ux_outbox_identity':
      'CREATE UNIQUE INDEX IF NOT EXISTS ux_outbox_identity '
      'ON outbox_mutations (operation_id)',
  'outbox_mutations|idx_outbox_ready':
      'CREATE INDEX IF NOT EXISTS idx_outbox_ready ON outbox_mutations '
      '(profile_id, state, next_attempt_utc, operation_id)',
  'outbox_mutations|ix_outbox_group':
      'CREATE INDEX IF NOT EXISTS ix_outbox_group ON outbox_mutations '
      '(profile_id, group_id, group_index)',
  'outbox_mutations|ix_outbox_entity':
      'CREATE INDEX IF NOT EXISTS ix_outbox_entity ON outbox_mutations '
      '(profile_id, entity_type, entity_id)',
  'sync_profile_links|ux_sync_links_local':
      'CREATE UNIQUE INDEX IF NOT EXISTS ux_sync_links_local '
      'ON sync_profile_links (local_profile_id, backend)',
  'sync_profile_links|ux_sync_links_remote':
      'CREATE UNIQUE INDEX IF NOT EXISTS ux_sync_links_remote '
      'ON sync_profile_links (backend, owner_user_id, remote_profile_id)',
  'replication_manifest|ux_replication_manifest':
      'CREATE UNIQUE INDEX IF NOT EXISTS ux_replication_manifest '
      'ON replication_manifest (protocol_version, entity_type, field)',
  'sync_cursors|ux_sync_cursors_identity':
      'CREATE UNIQUE INDEX IF NOT EXISTS ux_sync_cursors_identity '
      'ON sync_cursors (profile_id, backend)',
  'sync_conflicts|ux_sync_conflicts_artifact':
      'CREATE UNIQUE INDEX IF NOT EXISTS ux_sync_conflicts_artifact '
      'ON sync_conflicts (profile_id, remote_artifact_id)',
  'sync_conflicts|ux_sync_conflicts_identity':
      'CREATE UNIQUE INDEX IF NOT EXISTS ux_sync_conflicts_identity '
      'ON sync_conflicts (id)',
  'sync_conflicts|ix_sync_conflicts_open':
      'CREATE INDEX IF NOT EXISTS ix_sync_conflicts_open ON sync_conflicts '
      '(profile_id, status, created_at_utc)',
  'sync_conflicts|ix_sync_conflicts_entity':
      'CREATE INDEX IF NOT EXISTS ix_sync_conflicts_entity ON sync_conflicts '
      '(profile_id, entity_type, entity_id)',
  'applied_operations|ux_applied_operations_identity':
      'CREATE UNIQUE INDEX IF NOT EXISTS ux_applied_operations_identity '
      'ON applied_operations (profile_id, backend, operation_id)',
};
