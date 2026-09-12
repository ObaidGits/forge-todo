import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/transaction_scope.dart';
import 'package:forge/features/learning/domain/learning_item.dart';
import 'package:forge/features/learning/domain/learning_resource.dart';
import 'package:forge/features/learning/domain/study_session.dart';
import 'package:forge/features/learning/infrastructure/learning_mapper.dart';

/// Transaction-scoped write access to the learning tables (R-LEARN-001..005).
///
/// Created per transaction by the unit of work and resolved from the session
/// repository set inside a command body (design.md §5). The shared [scope]
/// rejects any use after the owning transaction completes. Study-session
/// version rows and lifecycle events are append-only; only the `is_current`
/// projection flag of a prior version is flipped when a correction supersedes
/// it.
final class LearningWriteRepository {
  LearningWriteRepository(this.db, this.scope);

  final ForgeSchemaDatabase db;
  final TransactionScope scope;

  // ---- courses / Learning Resources --------------------------------------

  Future<LearningResource?> findResource(
    String profileId,
    String resourceId,
  ) async {
    scope.ensureActive();
    final CourseRow? row =
        await (db.select(db.courses)..where(
              (Courses c) =>
                  c.profileId.equals(profileId) & c.id.equals(resourceId),
            ))
            .getSingleOrNull();
    return row == null ? null : LearningMapper.resourceFromRow(row);
  }

  Future<void> insertResource(LearningResource resource) async {
    scope.ensureActive();
    await db.into(db.courses).insert(LearningMapper.resourceToInsert(resource));
  }

  Future<void> updateResource(LearningResource resource) async {
    scope.ensureActive();
    await (db.update(db.courses)..where(
          (Courses c) =>
              c.profileId.equals(resource.profileId.value) &
              c.id.equals(resource.id.value),
        ))
        .write(LearningMapper.resourceToUpdate(resource));
  }

  Future<List<String>> activeResourceIds(String profileId) async {
    scope.ensureActive();
    final List<CourseRow> rows =
        await (db.select(db.courses)..where(
              (Courses c) =>
                  c.profileId.equals(profileId) & c.deletedAtUtc.isNull(),
            ))
            .get();
    return rows.map((CourseRow r) => r.id).toList(growable: false);
  }

  // ---- learning_items -----------------------------------------------------

  Future<LearningItem?> findItem(String profileId, String itemId) async {
    scope.ensureActive();
    final LearningItemRow? row =
        await (db.select(db.learningItems)..where(
              (LearningItems i) =>
                  i.profileId.equals(profileId) & i.id.equals(itemId),
            ))
            .getSingleOrNull();
    return row == null ? null : LearningMapper.itemFromRow(row);
  }

  Future<List<LearningItem>> itemsOf(String profileId, String courseId) async {
    scope.ensureActive();
    final List<LearningItemRow> rows =
        await (db.select(db.learningItems)
              ..where(
                (LearningItems i) =>
                    i.profileId.equals(profileId) & i.courseId.equals(courseId),
              )
              ..orderBy(<OrderClauseGenerator<LearningItems>>[
                (LearningItems i) => OrderingTerm.asc(i.rank),
                (LearningItems i) => OrderingTerm.asc(i.id),
              ]))
            .get();
    return rows.map(LearningMapper.itemFromRow).toList(growable: false);
  }

  Future<void> insertItem(LearningItem item) async {
    scope.ensureActive();
    await db.into(db.learningItems).insert(LearningMapper.itemToInsert(item));
  }

  Future<void> updateItem(LearningItem item) async {
    scope.ensureActive();
    await (db.update(db.learningItems)..where(
          (LearningItems i) =>
              i.profileId.equals(item.profileId) & i.id.equals(item.id),
        ))
        .write(LearningMapper.itemToUpdate(item));
  }

  /// The highest existing item rank in a resource, used to append at the end.
  Future<String?> lastItemRank(String profileId, String courseId) async {
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT rank FROM learning_items '
          'WHERE profile_id = ? AND course_id = ? '
          'ORDER BY rank DESC, id DESC LIMIT 1',
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            Variable<String>(courseId),
          ],
        )
        .get();
    return rows.isEmpty ? null : rows.single.data['rank'] as String;
  }

  // ---- study_sessions -----------------------------------------------------

  /// The current version row of a logical session, or null when none is
  /// current (e.g. an unknown logical id).
  Future<StudySession?> currentSession(
    String profileId,
    String logicalId,
  ) async {
    scope.ensureActive();
    final StudySessionRow? row =
        await (db.select(db.studySessions)..where(
              (StudySessions s) =>
                  s.profileId.equals(profileId) &
                  s.logicalId.equals(logicalId) &
                  s.isCurrent.equals(true),
            ))
            .getSingleOrNull();
    return row == null ? null : LearningMapper.sessionFromRow(row);
  }

  Future<void> insertSession(StudySession session) async {
    scope.ensureActive();
    await db
        .into(db.studySessions)
        .insert(LearningMapper.sessionToInsert(session));
  }

  /// Clears the `is_current` projection flag on a prior version row when a
  /// correction supersedes it. The row's immutable facts are untouched.
  Future<void> clearCurrent(String profileId, String sessionRowId) async {
    scope.ensureActive();
    await (db.update(db.studySessions)..where(
          (StudySessions s) =>
              s.profileId.equals(profileId) & s.id.equals(sessionRowId),
        ))
        .write(const StudySessionsCompanion(isCurrent: Value<bool>(false)));
  }

  Future<void> insertSessionEvent(StudySessionEvent event) async {
    scope.ensureActive();
    await db
        .into(db.studySessionEvents)
        .insert(LearningMapper.eventToInsert(event));
  }

  // ---- replication writers -----------------------------------------------

  /// Upserts a replicated course row (last-writer-wins).
  Future<void> upsertReplicatedCourse({
    required String profileId,
    required String id,
    required String lifeAreaId,
    required String title,
    required String resourceType,
    required String? sourceUri,
    required String? creator,
    required String status,
    required String progressMode,
    required int? manualProgressPermille,
    required String? noteId,
    required String rank,
    required int revision,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    await db.customStatement(
      'INSERT INTO courses '
      '(id, profile_id, life_area_id, title, resource_type, source_uri, '
      'creator, status, progress_mode, manual_progress_permille, note_id, '
      'rank, revision, created_at_utc, updated_at_utc) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) '
      'ON CONFLICT(id) DO UPDATE SET '
      'life_area_id = excluded.life_area_id, '
      'title = excluded.title, '
      'resource_type = excluded.resource_type, '
      'source_uri = excluded.source_uri, '
      'creator = excluded.creator, '
      'status = excluded.status, '
      'progress_mode = excluded.progress_mode, '
      'manual_progress_permille = excluded.manual_progress_permille, '
      'note_id = excluded.note_id, '
      'rank = excluded.rank, '
      'revision = excluded.revision, '
      'updated_at_utc = excluded.updated_at_utc, '
      'deleted_at_utc = NULL',
      <Object?>[
        id,
        profileId,
        lifeAreaId,
        title,
        resourceType,
        sourceUri,
        creator,
        status,
        progressMode,
        manualProgressPermille,
        noteId,
        rank,
        revision,
        nowUtc,
        nowUtc,
      ],
    );
  }

  /// Soft-deletes a replicated course. Idempotent.
  Future<void> tombstoneCourse({
    required String profileId,
    required String id,
    required int deletedAtUtc,
  }) async {
    scope.ensureActive();
    await db.customStatement(
      'UPDATE courses SET deleted_at_utc = ?, updated_at_utc = ? '
      'WHERE profile_id = ? AND id = ?',
      <Object?>[deletedAtUtc, deletedAtUtc, profileId, id],
    );
  }

  /// Upserts a replicated learning_item row. INSERT OR IGNORE on conflict
  /// (items are immutable once created locally; physical delete is separate).
  Future<void> upsertReplicatedItem({
    required String profileId,
    required String id,
    required String courseId,
    required String? parentId,
    required String title,
    required String itemType,
    required String? sourceUri,
    required int? durationSec,
    required int? completedAtUtc,
    required String rank,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    await db.customStatement(
      'INSERT OR IGNORE INTO learning_items '
      '(id, profile_id, course_id, parent_id, title, item_type, '
      'source_uri, duration_sec, completed_at_utc, rank, '
      'created_at_utc, updated_at_utc) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      <Object?>[
        id,
        profileId,
        courseId,
        parentId,
        title,
        itemType,
        sourceUri,
        durationSec,
        completedAtUtc,
        rank,
        nowUtc,
        nowUtc,
      ],
    );
  }

  /// Hard-deletes a replicated learning_item by id. Idempotent.
  Future<void> deleteReplicatedItem({
    required String profileId,
    required String id,
  }) async {
    scope.ensureActive();
    await db.customStatement(
      'DELETE FROM learning_items WHERE profile_id = ? AND id = ?',
      <Object?>[profileId, id],
    );
  }

  /// True when the owning life area exists locally.
  ///
  /// This table carries a composite FK onto `life_areas (profile_id, id)`, and
  /// SQLite's `OR IGNORE` conflict algorithm does not cover foreign keys — so a
  /// row that outran its area raises a bare `SqliteException` and rolls back the
  /// whole page instead of deferring one row. In a first-device staged merge that
  /// rollback aborts the entire bootstrap, permanently, because the same row is
  /// replayed on every retry (measured on-device as
  /// `sync.bootstrap.activate.RemoteChangeApplyException.<type>.SqliteException`).
  Future<bool> lifeAreaExists(String profileId, String lifeAreaId) =>
      _exists('life_areas', profileId, lifeAreaId);

  /// True when the owning course row exists locally. `learning_items` and
  /// `study_sessions` both carry a composite FK onto `(profile_id, course_id)`.
  Future<bool> courseExists(String profileId, String courseId) =>
      _exists('courses', profileId, courseId);

  /// True when the referenced item exists locally. `learning_items.parent_id`
  /// and `study_sessions.item_id` both carry a composite FK onto it.
  Future<bool> itemExists(String profileId, String itemId) =>
      _exists('learning_items', profileId, itemId);

  /// True when a `study_sessions` version row exists locally.
  ///
  /// This is the foreign-key probe for a replicated `study_session_event` and for
  /// a correction's own `supersedes_id`. Neither composite FK is covered by
  /// `OR IGNORE`, so a child applied ahead of its session row raises and aborts
  /// the whole pull page.
  Future<bool> sessionExists(String profileId, String sessionRowId) =>
      _exists('study_sessions', profileId, sessionRowId);

  /// Row-presence probe for the learning FK parents. [table] is only ever one of
  /// this class's own private literals, never caller-supplied, so no identifier
  /// interpolation reaches user input.
  Future<bool> _exists(String table, String profileId, String id) async {
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT 1 FROM $table WHERE profile_id = ? AND id = ? LIMIT 1',
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            Variable<String>(id),
          ],
        )
        .get();
    return rows.isNotEmpty;
  }

  /// Writes a replicated study_session row. Idempotent.
  ///
  /// The substantive facts are immutable, so a row this device already has is
  /// never rewritten. `is_current` is the exception: it is a pure projection of
  /// the replicated facts — the newest version of a logical session is the
  /// current one — and `ux_study_sessions_current` admits exactly one such row
  /// per logical session.
  ///
  /// So the flag is DERIVED here rather than copied from the payload. Copying it
  /// cannot work in either direction: plain `INSERT OR IGNORE` made the incoming
  /// corrected version collide with the local still-current version 1 and be
  /// silently dropped (a duration the user fixed on one device never reached the
  /// other), while writing `excluded.is_current` on conflict made a re-delivered
  /// page raise as it re-asserted the superseded version as current.
  ///
  /// The winner is `(version DESC, id ASC)`, which stays deterministic when two
  /// devices independently mint the same version number, and the losers are
  /// cleared BEFORE the winner is set so the index never sees two current rows.
  Future<void> insertReplicatedSession({
    required String profileId,
    required String id,
    required String courseId,
    required String logicalId,
    required int startedAtUtc,
    required int endedAtUtc,
    required int durationSec,
    required String? itemId,
    required String? focusSessionId,
    required String? note,
    required int version,
    required String? supersedesId,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    await db.customStatement(
      'INSERT OR IGNORE INTO study_sessions '
      '(id, profile_id, course_id, logical_id, item_id, focus_session_id, '
      'started_at_utc, ended_at_utc, duration_sec, note, version, '
      'supersedes_id, is_current, created_at_utc) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?)',
      <Object?>[
        id,
        profileId,
        courseId,
        logicalId,
        itemId,
        focusSessionId,
        startedAtUtc,
        endedAtUtc,
        durationSec,
        note,
        version,
        supersedesId,
        nowUtc,
      ],
    );
    await _reprojectCurrentVersion(profileId, logicalId);
  }

  /// Recomputes which version row of [logicalId] carries `is_current = 1`.
  ///
  /// The insert above always lands `is_current = 0`, because a payload claiming
  /// to be current would violate `ux_study_sessions_current` against the version
  /// this device already holds — and the incoming row is the one SQLite would
  /// discard.
  Future<void> _reprojectCurrentVersion(
    String profileId,
    String logicalId,
  ) async {
    const String winner =
        'SELECT id FROM study_sessions WHERE profile_id = ? '
        'AND logical_id = ? ORDER BY version DESC, id ASC LIMIT 1';
    // Losers first: setting the winner while a stale row still claims to be
    // current would trip the partial unique index mid-statement.
    await db.customStatement(
      'UPDATE study_sessions SET is_current = 0 WHERE profile_id = ? '
      'AND logical_id = ? AND id <> ($winner)',
      <Object?>[profileId, logicalId, profileId, logicalId],
    );
    await db.customStatement(
      'UPDATE study_sessions SET is_current = 1 WHERE profile_id = ? '
      'AND logical_id = ? AND id = ($winner)',
      <Object?>[profileId, logicalId, profileId, logicalId],
    );
  }

  /// The current epoch stamped on outbox operations. Falls back to `0` before a
  /// sync profile link exists.
  Future<int> currentEpoch(String profileId) async {
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT COALESCE(MAX(epoch), 0) AS e FROM sync_cursors '
          'WHERE profile_id = ?',
          variables: <Variable<Object>>[Variable<String>(profileId)],
        )
        .get();
    return rows.single.data['e'] as int;
  }

  /// Writes a replicated study_session_event row. Idempotent (INSERT OR IGNORE).
  Future<void> insertReplicatedSessionEvent({
    required String profileId,
    required String id,
    required String sessionId,
    required String logicalId,
    required String eventKind,
    required String? payload,
    required int payloadVersion,
    required int occurredAtUtc,
    required String? supersedesId,
  }) async {
    scope.ensureActive();
    await db.customStatement(
      'INSERT OR IGNORE INTO study_session_events '
      '(id, profile_id, session_id, logical_id, event_kind, payload, '
      'payload_version, occurred_at_utc, supersedes_id) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
      <Object?>[
        id,
        profileId,
        sessionId,
        logicalId,
        eventKind,
        payload,
        payloadVersion,
        occurredAtUtc,
        supersedesId,
      ],
    );
  }
}
