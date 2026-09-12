import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/transaction_scope.dart';
import 'package:forge/features/focus/domain/focus_event.dart';
import 'package:forge/features/focus/domain/focus_interval.dart';
import 'package:forge/features/focus/domain/focus_link.dart';
import 'package:forge/features/focus/domain/focus_session.dart';
import 'package:forge/features/focus/infrastructure/focus_mapper.dart';

/// The `boot_session_id` stamped on a session that arrived by replication.
///
/// `boot_session_id` names the device boot a session's monotonic anchor is
/// measured against. A replicated session has no such boot here, so it gets this
/// sentinel instead of a plausible-looking value: the elapsed-time policy
/// compares boot ids and falls back to wall clock when they differ, which is the
/// correct reading for a session another device is timing (R-FOCUS-002). A real
/// boot id is never empty, so this can never collide with one.
const String kReplicatedFocusBootSessionId = 'remote';

/// Transaction-scoped write access to the focus tables (R-FOCUS-001..005).
///
/// Created per transaction by the unit of work and resolved from the session
/// repository set inside a command body (design.md §5). The shared [scope]
/// rejects any use after the owning transaction completes. Session rows carry
/// the timer truth and visible status projection; intervals and events are
/// append-only (only interval end/timestamps are filled when a segment closes).
final class FocusWriteRepository {
  FocusWriteRepository(this.db, this.scope);

  final ForgeSchemaDatabase db;
  final TransactionScope scope;

  /// Owner tables that exist and can be existence-validated for a link target.
  /// Every release-present link kind is checked against its profile-scoped
  /// owner table so a link to a missing or cross-profile entity is rejected
  /// (R-FOCUS-001, R-GEN-002). The habits owner table exists as of Wave 6, so
  /// habit links are now existence-validated like the others.
  static const Map<FocusLinkType, String> _linkOwnerTable =
      <FocusLinkType, String>{
        FocusLinkType.task: 'tasks',
        FocusLinkType.learningResource: 'courses',
        FocusLinkType.goal: 'goals',
        FocusLinkType.habit: 'habits',
      };

  // ---- sessions -----------------------------------------------------------

  Future<FocusSession?> findSession(String profileId, String sessionId) async {
    scope.ensureActive();
    final FocusSessionRow? row =
        await (db.select(db.focusSessions)..where(
              (FocusSessions s) =>
                  s.profileId.equals(profileId) & s.id.equals(sessionId),
            ))
            .getSingleOrNull();
    return row == null ? null : FocusMapper.sessionFromRow(row);
  }

  /// The single open (running or paused) session for [profileId], or null.
  Future<FocusSession?> findOpenSession(String profileId) async {
    scope.ensureActive();
    final FocusSessionRow? row =
        await (db.select(db.focusSessions)..where(
              (FocusSessions s) =>
                  s.profileId.equals(profileId) &
                  s.deletedAtUtc.isNull() &
                  s.status.isIn(<String>['running', 'paused']),
            ))
            .getSingleOrNull();
    return row == null ? null : FocusMapper.sessionFromRow(row);
  }

  Future<void> insertSession(FocusSession session) async {
    scope.ensureActive();
    await db
        .into(db.focusSessions)
        .insert(FocusMapper.sessionToInsert(session));
  }

  Future<void> updateSession(FocusSession session) async {
    scope.ensureActive();
    await (db.update(db.focusSessions)..where(
          (FocusSessions s) =>
              s.profileId.equals(session.profileId.value) &
              s.id.equals(session.id.value),
        ))
        .write(FocusMapper.sessionToUpdate(session));
  }

  /// True when a link target exists for [profileId]. Returns true without a
  /// lookup for target types whose owner table is not yet present.
  Future<bool> linkTargetExists(String profileId, FocusLink link) async {
    scope.ensureActive();
    final String? table = _linkOwnerTable[link.type];
    if (table == null) {
      return true;
    }
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT 1 FROM $table WHERE profile_id = ? AND id = ? LIMIT 1',
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            Variable<String>(link.targetId),
          ],
        )
        .get();
    return rows.isNotEmpty;
  }

  // ---- intervals ----------------------------------------------------------

  /// The single open interval for [profileId] (end is null), or null.
  Future<FocusInterval?> findOpenInterval(String profileId) async {
    scope.ensureActive();
    final FocusIntervalRow? row =
        await (db.select(db.focusIntervals)..where(
              (FocusIntervals i) =>
                  i.profileId.equals(profileId) & i.endedAtUtc.isNull(),
            ))
            .getSingleOrNull();
    return row == null ? null : FocusMapper.intervalFromRow(row);
  }

  Future<void> insertInterval(FocusInterval interval) async {
    scope.ensureActive();
    await db
        .into(db.focusIntervals)
        .insert(FocusMapper.intervalToInsert(interval));
  }

  /// Closes an open interval by stamping its end. The interval's start facts
  /// are never touched (R-FOCUS-003 immutable projection).
  Future<void> closeInterval({
    required String profileId,
    required String intervalId,
    required int endedAtUtc,
    int? monotonicEndMicros,
  }) async {
    scope.ensureActive();
    await (db.update(db.focusIntervals)..where(
          (FocusIntervals i) =>
              i.profileId.equals(profileId) & i.id.equals(intervalId),
        ))
        .write(
          FocusIntervalsCompanion(
            endedAtUtc: Value<int>(endedAtUtc),
            monotonicEndMicros: Value<int?>(monotonicEndMicros),
          ),
        );
  }

  /// Whether inserting a closed interval spanning `[startUtc, endUtc)` would
  /// overlap any existing interval for [profileId] (R-FOCUS-003 no-overlap).
  /// Touching boundaries (end == start) do not count as overlap.
  Future<bool> wouldOverlap({
    required String profileId,
    required int startUtc,
    required int endUtc,
  }) async {
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT 1 FROM focus_intervals WHERE profile_id = ? '
          'AND started_at_utc < ? '
          'AND (ended_at_utc IS NULL OR ended_at_utc > ?) LIMIT 1',
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            Variable<int>(endUtc),
            Variable<int>(startUtc),
          ],
        )
        .get();
    return rows.isNotEmpty;
  }

  // ---- events -------------------------------------------------------------

  Future<void> insertEvent(FocusEvent event) async {
    scope.ensureActive();
    await db.into(db.focusEvents).insert(FocusMapper.eventToInsert(event));
  }

  // ---- replication writers -----------------------------------------------

  /// True when the session's owning life area exists locally.
  ///
  /// `focus_sessions` has a composite foreign key onto
  /// `(profile_id, life_area_id)`, and SQLite's `OR IGNORE` conflict algorithm
  /// does not cover foreign keys — so a session that outran its area would raise
  /// and roll back the whole pull page rather than skip one row.
  Future<bool> lifeAreaExists(String profileId, String lifeAreaId) async {
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT 1 FROM life_areas WHERE profile_id = ? AND id = ? LIMIT 1',
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            Variable<String>(lifeAreaId),
          ],
        )
        .get();
    return rows.isNotEmpty;
  }

  /// Writes a replicated focus_session row (last-writer-wins on the mutable
  /// projection columns).
  ///
  /// Two things this must handle that a plain upsert does not:
  ///
  ///  * **The device-local timer anchors.** `wall_anchor_utc`,
  ///    `monotonic_anchor_micros` and `boot_session_id` are NOT NULL but are
  ///    manifest-local-only, so they never arrive. They are derived here instead:
  ///    the boot id is a fixed marker that cannot equal any real local boot, so
  ///    the resume reconciler treats a session from elsewhere as a foreign boot
  ///    and falls back to wall clock rather than measuring against a monotonic
  ///    epoch this device never had (R-FOCUS-002).
  ///  * **`ux_focus_sessions_open`.** At most one running/paused session may
  ///    exist per profile. Two devices that each start a session offline both
  ///    hold one, and the incoming row would violate that partial unique index
  ///    and abort the page. The local open session is closed to `completed`
  ///    first: the later change wins the "live" slot (Policy A), and `completed`
  ///    rather than `cancelled` keeps the time the user actually accumulated
  ///    instead of discarding it.
  Future<void> upsertReplicatedSession({
    required String profileId,
    required String id,
    required String lifeAreaId,
    required String? linkTargetType,
    required String? linkTargetId,
    required String mode,
    required String? preset,
    required int? plannedDurationSec,
    required String status,
    required int accumulatedDurationSec,
    required int startedAtUtc,
    required int? endedAtUtc,
    required int revision,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    if (status == 'running' || status == 'paused') {
      await db.customStatement(
        "UPDATE focus_sessions SET status = 'completed', "
        'ended_at_utc = COALESCE(ended_at_utc, ?), updated_at_utc = ? '
        'WHERE profile_id = ? AND id <> ? '
        "AND status IN ('running', 'paused') AND deleted_at_utc IS NULL",
        <Object?>[nowUtc, nowUtc, profileId, id],
      );
    }
    await db.customStatement(
      'INSERT INTO focus_sessions '
      '(id, profile_id, life_area_id, link_target_type, link_target_id, mode, '
      'preset, planned_duration_sec, status, wall_anchor_utc, '
      'monotonic_anchor_micros, boot_session_id, accumulated_duration_sec, '
      'started_at_utc, ended_at_utc, revision, created_at_utc, updated_at_utc) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?, ?, ?, ?, ?, ?) '
      'ON CONFLICT(id) DO UPDATE SET '
      'life_area_id = excluded.life_area_id, '
      'link_target_type = excluded.link_target_type, '
      'link_target_id = excluded.link_target_id, '
      'mode = excluded.mode, preset = excluded.preset, '
      'planned_duration_sec = excluded.planned_duration_sec, '
      'status = excluded.status, '
      'accumulated_duration_sec = excluded.accumulated_duration_sec, '
      'started_at_utc = excluded.started_at_utc, '
      'ended_at_utc = excluded.ended_at_utc, '
      'revision = excluded.revision, '
      'updated_at_utc = excluded.updated_at_utc, deleted_at_utc = NULL',
      <Object?>[
        id,
        profileId,
        lifeAreaId,
        linkTargetType,
        linkTargetId,
        mode,
        preset,
        plannedDurationSec,
        status,
        startedAtUtc,
        kReplicatedFocusBootSessionId,
        accumulatedDurationSec,
        startedAtUtc,
        endedAtUtc,
        revision,
        nowUtc,
        nowUtc,
      ],
    );
  }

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

  /// Soft-deletes a replicated focus session. Idempotent.
  Future<void> tombstoneReplicatedSession({
    required String profileId,
    required String id,
    required int deletedAtUtc,
  }) async {
    scope.ensureActive();
    await db.customStatement(
      'UPDATE focus_sessions SET deleted_at_utc = ?, updated_at_utc = ? '
      'WHERE profile_id = ? AND id = ?',
      <Object?>[deletedAtUtc, deletedAtUtc, profileId, id],
    );
  }

  /// Writes a replicated focus_event row. Idempotent (INSERT OR IGNORE).
  ///
  /// The focus_events table carries session lifecycle events. The producer
  /// stamps these as `entityType = 'focus_event'` (after the producer fix in
  /// `focus_command_service_drift.dart`).
  Future<void> insertReplicatedEvent({
    required String profileId,
    required String id,
    required String sessionId,
    required String eventKind,
    required int occurredAtUtc,
    required int payloadVersion,
    required String? payload,
    required String? supersedesId,
  }) async {
    scope.ensureActive();
    // `supersedes_id` is replicated: a `corrected` or `undone` event only means
    // something relative to the event it replaces, and dropping the link left the
    // receiving device unable to tell a correction from an independent second
    // lifecycle event.
    await db.customStatement(
      'INSERT OR IGNORE INTO focus_events '
      '(id, profile_id, session_id, event_kind, wall_at_utc, '
      'boot_session_id, payload, payload_version, occurred_at_utc, '
      'supersedes_id) '
      "VALUES (?, ?, ?, ?, ?, '', ?, ?, ?, ?)",
      <Object?>[
        id,
        profileId,
        sessionId,
        eventKind,
        occurredAtUtc,
        payload,
        payloadVersion,
        occurredAtUtc,
        supersedesId,
      ],
    );
  }
}
