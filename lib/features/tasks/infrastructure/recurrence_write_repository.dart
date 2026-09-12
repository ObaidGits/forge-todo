import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/transaction_scope.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/features/tasks/domain/recurrence/recurrence_schedule_version.dart';
import 'package:forge/features/tasks/domain/recurrence/task_occurrence.dart';
import 'package:forge/features/tasks/infrastructure/recurrence_mapper.dart';

/// A materialized occurrence row projection used inside a command body.
final class OccurrenceRecord {
  const OccurrenceRecord({
    required this.id,
    required this.taskId,
    required this.scheduleVersionId,
    required this.originalScheduleVersionId,
    required this.occurrenceKey,
    required this.status,
    required this.generatedVersion,
    this.occurrenceDueAtUtc,
    this.occurrenceTimezone,
  });

  final String id;
  final String taskId;
  final String scheduleVersionId;
  final String originalScheduleVersionId;
  final LocalDate occurrenceKey;
  final OccurrenceStatus status;
  final int generatedVersion;
  final int? occurrenceDueAtUtc;
  final String? occurrenceTimezone;
}

/// The most recent occurrence event of a task, used for undo.
final class OccurrenceEventRecord {
  const OccurrenceEventRecord({
    required this.id,
    required this.occurrenceId,
    required this.eventKind,
    required this.supersedesId,
  });

  final String id;
  final String occurrenceId;
  final OccurrenceEventKind eventKind;
  final String? supersedesId;
}

/// Transaction-scoped write access to the recurrence tables (R-TASK-005,
/// R-TASK-006, R-TASK-007).
///
/// Created per transaction by the unit of work and resolved from the session
/// repository set inside a command body (design.md §5). All schedule versions
/// and occurrence events are immutable once written; only the
/// `task_occurrences` status projection is updated in place.
final class RecurrenceWriteRepository {
  RecurrenceWriteRepository(this.db, this.scope);

  final ForgeSchemaDatabase db;
  final TransactionScope scope;

  Future<void> insertScheduleVersion(
    RecurrenceScheduleVersion version, {
    required String profileId,
    required String taskId,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    await db
        .into(db.recurrenceRules)
        .insert(
          RecurrenceMapper.toInsert(
            version,
            profileId: profileId,
            taskId: taskId,
            nowUtc: nowUtc,
          ),
        );
  }

  Future<RecurrenceScheduleVersion?> findScheduleVersion(
    String profileId,
    String versionId,
  ) async {
    scope.ensureActive();
    final RecurrenceRuleRow? row =
        await (db.select(db.recurrenceRules)..where(
              (RecurrenceRules r) =>
                  r.profileId.equals(profileId) & r.id.equals(versionId),
            ))
            .getSingleOrNull();
    return row == null ? null : RecurrenceMapper.versionFromRow(row);
  }

  /// The open (non-closed) tail schedule version of a task's series, or null
  /// when the task has no recurrence.
  Future<RecurrenceScheduleVersion?> findOpenScheduleVersion(
    String profileId,
    String taskId,
  ) async {
    scope.ensureActive();
    final RecurrenceRuleRow? row =
        await (db.select(db.recurrenceRules)
              ..where(
                (RecurrenceRules r) =>
                    r.profileId.equals(profileId) &
                    r.taskId.equals(taskId) &
                    r.closedAtOccurrenceKey.isNull(),
              )
              ..orderBy(<OrderClauseGenerator<RecurrenceRules>>[
                (RecurrenceRules r) => OrderingTerm.desc(r.version),
              ])
              ..limit(1))
            .getSingleOrNull();
    return row == null ? null : RecurrenceMapper.versionFromRow(row);
  }

  Future<void> closeScheduleVersion(
    String profileId,
    String versionId,
    LocalDate closedAtOccurrenceKey,
    int nowUtc,
  ) async {
    scope.ensureActive();
    await (db.update(db.recurrenceRules)..where(
          (RecurrenceRules r) =>
              r.profileId.equals(profileId) & r.id.equals(versionId),
        ))
        .write(
          RecurrenceRulesCompanion(
            closedAtOccurrenceKey: Value<String?>(closedAtOccurrenceKey.iso),
            updatedAtUtc: Value<int>(nowUtc),
          ),
        );
  }

  /// The set of occurrence keys that must be skipped by the base pattern when
  /// resolving occurrences: exceptions ("this occurrence" delete) and overrides
  /// ("this occurrence" edit). Completed occurrences are real and excluded here.
  Future<Set<LocalDate>> exceptionKeys(String profileId, String taskId) async {
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT occurrence_key FROM task_occurrences '
          'WHERE profile_id = ? AND task_id = ? '
          "AND status IN ('skipped', 'overridden')",
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            Variable<String>(taskId),
          ],
        )
        .get();
    return rows
        .map(
          (QueryRow r) => LocalDate.parse(r.data['occurrence_key'] as String),
        )
        .toSet();
  }

  Future<void> insertOccurrence({
    required String profileId,
    required String id,
    required String taskId,
    required String scheduleVersionId,
    required String originalScheduleVersionId,
    required LocalDate occurrenceKey,
    required OccurrenceStatus status,
    required int nowUtc,
    int? occurrenceDueAtUtc,
    String? occurrenceTimezone,
  }) async {
    scope.ensureActive();
    await db
        .into(db.taskOccurrences)
        .insert(
          TaskOccurrencesCompanion.insert(
            id: id,
            profileId: profileId,
            taskId: taskId,
            scheduleVersionId: scheduleVersionId,
            originalScheduleVersionId: originalScheduleVersionId,
            occurrenceKey: occurrenceKey.iso,
            status: status.wire,
            occurrenceDueAtUtc: Value<int?>(occurrenceDueAtUtc),
            occurrenceTimezone: Value<String?>(occurrenceTimezone),
            createdAtUtc: nowUtc,
            updatedAtUtc: nowUtc,
          ),
        );
  }

  Future<OccurrenceRecord?> findOpenOccurrence(
    String profileId,
    String taskId,
  ) async {
    scope.ensureActive();
    final TaskOccurrenceRow? row =
        await (db.select(db.taskOccurrences)
              ..where(
                (TaskOccurrences o) =>
                    o.profileId.equals(profileId) &
                    o.taskId.equals(taskId) &
                    o.status.equals(OccurrenceStatus.open.wire),
              )
              ..orderBy(<OrderClauseGenerator<TaskOccurrences>>[
                (TaskOccurrences o) => OrderingTerm.asc(o.occurrenceKey),
              ])
              ..limit(1))
            .getSingleOrNull();
    return row == null ? null : _toRecord(row);
  }

  Future<OccurrenceRecord?> findOccurrenceByKey(
    String profileId,
    String taskId,
    LocalDate occurrenceKey,
  ) async {
    scope.ensureActive();
    final TaskOccurrenceRow? row =
        await (db.select(db.taskOccurrences)..where(
              (TaskOccurrences o) =>
                  o.profileId.equals(profileId) &
                  o.taskId.equals(taskId) &
                  o.occurrenceKey.equals(occurrenceKey.iso),
            ))
            .getSingleOrNull();
    return row == null ? null : _toRecord(row);
  }

  Future<OccurrenceRecord?> findOccurrenceById(
    String profileId,
    String occurrenceId,
  ) async {
    scope.ensureActive();
    final TaskOccurrenceRow? row =
        await (db.select(db.taskOccurrences)..where(
              (TaskOccurrences o) =>
                  o.profileId.equals(profileId) & o.id.equals(occurrenceId),
            ))
            .getSingleOrNull();
    return row == null ? null : _toRecord(row);
  }

  /// Re-points an existing occurrence at a successor schedule version (used by
  /// a "this and future" split when the effective key was already
  /// materialized), refreshing its status and due projection.
  Future<void> repointOccurrence({
    required String profileId,
    required String occurrenceId,
    required String scheduleVersionId,
    required OccurrenceStatus status,
    required int nowUtc,
    int? occurrenceDueAtUtc,
    String? occurrenceTimezone,
  }) async {
    scope.ensureActive();
    await (db.update(db.taskOccurrences)..where(
          (TaskOccurrences o) =>
              o.profileId.equals(profileId) & o.id.equals(occurrenceId),
        ))
        .write(
          TaskOccurrencesCompanion(
            scheduleVersionId: Value<String>(scheduleVersionId),
            status: Value<String>(status.wire),
            occurrenceDueAtUtc: Value<int?>(occurrenceDueAtUtc),
            occurrenceTimezone: Value<String?>(occurrenceTimezone),
            updatedAtUtc: Value<int>(nowUtc),
          ),
        );
  }

  Future<void> setOccurrenceStatus({
    required String profileId,
    required String occurrenceId,
    required OccurrenceStatus status,
    required int nowUtc,
    bool bumpGeneratedVersion = false,
  }) async {
    scope.ensureActive();
    if (bumpGeneratedVersion) {
      await db.customStatement(
        'UPDATE task_occurrences SET status = ?, '
        'generated_version = generated_version + 1, updated_at_utc = ? '
        'WHERE profile_id = ? AND id = ?',
        <Object?>[status.wire, nowUtc, profileId, occurrenceId],
      );
      return;
    }
    await (db.update(db.taskOccurrences)..where(
          (TaskOccurrences o) =>
              o.profileId.equals(profileId) & o.id.equals(occurrenceId),
        ))
        .write(
          TaskOccurrencesCompanion(
            status: Value<String>(status.wire),
            updatedAtUtc: Value<int>(nowUtc),
          ),
        );
  }

  Future<void> appendOccurrenceEvent({
    required String profileId,
    required String id,
    required String occurrenceId,
    required OccurrenceEventKind eventKind,
    required int payloadVersion,
    required int nowUtc,
    String? commandId,
    String? payload,
    String? supersedesId,
  }) async {
    scope.ensureActive();
    await db
        .into(db.taskOccurrenceEvents)
        .insert(
          TaskOccurrenceEventsCompanion.insert(
            id: id,
            profileId: profileId,
            occurrenceId: occurrenceId,
            commandId: Value<String?>(commandId),
            eventKind: eventKind.wire,
            payload: Value<String?>(payload),
            payloadVersion: payloadVersion,
            occurredAtUtc: nowUtc,
            supersedesId: Value<String?>(supersedesId),
          ),
        );
  }

  /// The most recent non-superseded occurrence event across a task's
  /// occurrences, used to compute the target of an undo.
  Future<OccurrenceEventRecord?> latestOccurrenceEvent(
    String profileId,
    String taskId,
  ) async {
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT e.id AS id, e.occurrence_id AS occurrence_id, '
          'e.event_kind AS event_kind, e.supersedes_id AS supersedes_id '
          'FROM task_occurrence_events e '
          'JOIN task_occurrences o '
          '  ON o.profile_id = e.profile_id AND o.id = e.occurrence_id '
          'WHERE e.profile_id = ? AND o.task_id = ? '
          'ORDER BY e.occurred_at_utc DESC, e.id DESC LIMIT 1',
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            Variable<String>(taskId),
          ],
        )
        .get();
    if (rows.isEmpty) {
      return null;
    }
    final Map<String, Object?> data = rows.single.data;
    return OccurrenceEventRecord(
      id: data['id'] as String,
      occurrenceId: data['occurrence_id'] as String,
      eventKind: OccurrenceEventKind.fromWire(data['event_kind'] as String),
      supersedesId: data['supersedes_id'] as String?,
    );
  }

  OccurrenceRecord _toRecord(TaskOccurrenceRow row) => OccurrenceRecord(
    id: row.id,
    taskId: row.taskId,
    scheduleVersionId: row.scheduleVersionId,
    originalScheduleVersionId: row.originalScheduleVersionId,
    occurrenceKey: LocalDate.parse(row.occurrenceKey),
    status: OccurrenceStatus.fromWire(row.status),
    generatedVersion: row.generatedVersion,
    occurrenceDueAtUtc: row.occurrenceDueAtUtc,
    occurrenceTimezone: row.occurrenceTimezone,
  );

  // ---- replication writers -----------------------------------------------

  /// Writes a replicated recurrence_rule row.
  ///
  /// A schedule version is immutable in every respect but one:
  /// `closed_at_occurrence_key` is set when a "this and future" edit closes the
  /// version and appends a successor. So this is an insert with a single-column
  /// upsert rather than `INSERT OR IGNORE`. Ignoring the conflict left the
  /// predecessor OPEN on every receiving device, `findOpenScheduleVersion`
  /// resolved to the superseded rule, and the split did not take effect there.
  ///
  /// The close is only ever applied forward (`IS NULL` guard), so re-delivery of
  /// the original open version cannot reopen a closed one.
  Future<void> upsertReplicatedRule({
    required String profileId,
    required String id,
    required String taskId,
    required String seriesId,
    required int version,
    required String effectiveOccurrenceKey,
    required String? closedAtOccurrenceKey,
    required String frequency,
    required int interval,
    required String startDate,
    required String timezoneId,
    required String? byWeekdays,
    required String? byMonthDays,
    required int? timeOfDaySeconds,
    required int? countLimit,
    required String? untilDate,
    required String? predecessorId,
    required int strategyVersion,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    await db.customStatement(
      'INSERT INTO recurrence_rules '
      '(id, profile_id, task_id, series_id, version, '
      'effective_occurrence_key, closed_at_occurrence_key, frequency, '
      'interval, start_date, timezone_id, by_weekdays, by_month_days, '
      'time_of_day_seconds, count_limit, until_date, predecessor_id, '
      'strategy_version, created_at_utc, updated_at_utc) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) '
      'ON CONFLICT(id) DO UPDATE SET '
      'closed_at_occurrence_key = excluded.closed_at_occurrence_key, '
      'updated_at_utc = excluded.updated_at_utc '
      'WHERE recurrence_rules.closed_at_occurrence_key IS NULL '
      'AND excluded.closed_at_occurrence_key IS NOT NULL',
      <Object?>[
        id,
        profileId,
        taskId,
        seriesId,
        version,
        effectiveOccurrenceKey,
        closedAtOccurrenceKey,
        frequency,
        interval,
        startDate,
        timezoneId,
        byWeekdays,
        byMonthDays,
        timeOfDaySeconds,
        countLimit,
        untilDate,
        predecessorId,
        strategyVersion,
        nowUtc,
        nowUtc,
      ],
    );
  }

  /// Writes a replicated task_occurrence row, converging on the occurrence's
  /// NATURAL key `(profile_id, task_id, occurrence_key)`.
  ///
  /// `task_occurrences` carries two unique indexes — `(profile_id, id)` and
  /// `(profile_id, task_id, occurrence_key)` — so a plain id-keyed upsert is
  /// not enough. Two devices that materialize the same occurrence key while
  /// offline mint different uuids for it, and an id-keyed insert then violates
  /// `ux_task_occurrences_key`. `INSERT OR IGNORE` hid that by dropping the
  /// remote row, which left the occurrence's status permanently divergent.
  ///
  /// Resolution (Policy A, last-writer-wins on state, deterministic on
  /// identity):
  ///
  ///  * no local row for the key → insert with the remote id;
  ///  * local row with the same id → update the mutable projection columns;
  ///  * local row with a DIFFERENT id → both devices materialized the key
  ///    independently. The surviving id is `min(localId, remoteId)`. Comparing
  ///    lexicographically is what makes this converge: every device applies the
  ///    same rule to the same pair regardless of the order the two ids reach
  ///    it, so no device can settle on an id another device discarded. Adopting
  ///    "whatever arrived last" instead would leave A holding B's id and B
  ///    holding A's, forever.
  ///
  /// When the local id loses, dependent `task_occurrence_events` rows are
  /// re-pointed at the surviving id before the rename so the composite foreign
  /// key never dangles.
  Future<void> upsertReplicatedOccurrence({
    required String profileId,
    required String id,
    required String taskId,
    required String scheduleVersionId,
    required String originalScheduleVersionId,
    required String occurrenceKey,
    required String status,
    required int generatedVersion,
    required int? occurrenceDueAtUtc,
    required String? occurrenceTimezone,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    final String? existingId = await _occurrenceIdForKey(
      profileId,
      taskId,
      occurrenceKey,
    );
    if (existingId != null && existingId != id) {
      final String winner = existingId.compareTo(id) <= 0 ? existingId : id;
      if (winner != existingId) {
        // The remote id wins: carry the local event history across before
        // renaming, otherwise the events' composite FK would dangle.
        await db.customStatement(
          'UPDATE task_occurrence_events SET occurrence_id = ? '
          'WHERE profile_id = ? AND occurrence_id = ?',
          <Object?>[winner, profileId, existingId],
        );
        await db.customStatement(
          'UPDATE task_occurrences SET id = ? WHERE profile_id = ? AND id = ?',
          <Object?>[winner, profileId, existingId],
        );
      }
      await _updateReplicatedOccurrence(
        profileId: profileId,
        id: winner,
        scheduleVersionId: scheduleVersionId,
        originalScheduleVersionId: originalScheduleVersionId,
        status: status,
        generatedVersion: generatedVersion,
        occurrenceDueAtUtc: occurrenceDueAtUtc,
        occurrenceTimezone: occurrenceTimezone,
        nowUtc: nowUtc,
      );
      return;
    }
    await db.customStatement(
      'INSERT INTO task_occurrences '
      '(id, profile_id, task_id, schedule_version_id, '
      'original_schedule_version_id, occurrence_key, status, '
      'generated_version, occurrence_due_at_utc, occurrence_timezone, '
      'created_at_utc, updated_at_utc) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) '
      'ON CONFLICT(id) DO UPDATE SET '
      'schedule_version_id = excluded.schedule_version_id, '
      'original_schedule_version_id = excluded.original_schedule_version_id, '
      'status = excluded.status, '
      'generated_version = excluded.generated_version, '
      'occurrence_due_at_utc = excluded.occurrence_due_at_utc, '
      'occurrence_timezone = excluded.occurrence_timezone, '
      'updated_at_utc = excluded.updated_at_utc',
      <Object?>[
        id,
        profileId,
        taskId,
        scheduleVersionId,
        originalScheduleVersionId,
        occurrenceKey,
        status,
        generatedVersion,
        occurrenceDueAtUtc,
        occurrenceTimezone,
        nowUtc,
        nowUtc,
      ],
    );
  }

  Future<void> _updateReplicatedOccurrence({
    required String profileId,
    required String id,
    required String scheduleVersionId,
    required String originalScheduleVersionId,
    required String status,
    required int generatedVersion,
    required int? occurrenceDueAtUtc,
    required String? occurrenceTimezone,
    required int nowUtc,
  }) async {
    await db.customStatement(
      'UPDATE task_occurrences SET schedule_version_id = ?, '
      'original_schedule_version_id = ?, status = ?, generated_version = ?, '
      'occurrence_due_at_utc = ?, occurrence_timezone = ?, updated_at_utc = ? '
      'WHERE profile_id = ? AND id = ?',
      <Object?>[
        scheduleVersionId,
        originalScheduleVersionId,
        status,
        generatedVersion,
        occurrenceDueAtUtc,
        occurrenceTimezone,
        nowUtc,
        profileId,
        id,
      ],
    );
  }

  Future<String?> _occurrenceIdForKey(
    String profileId,
    String taskId,
    String occurrenceKey,
  ) async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT id FROM task_occurrences '
          'WHERE profile_id = ? AND task_id = ? AND occurrence_key = ?',
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            Variable<String>(taskId),
            Variable<String>(occurrenceKey),
          ],
        )
        .get();
    return rows.isEmpty ? null : rows.single.data['id'] as String;
  }

  /// True when the owning task row exists locally. `recurrence_rules` and
  /// `task_occurrences` both carry a composite FK onto `(profile_id, task_id)`.
  Future<bool> taskExists(String profileId, String taskId) =>
      _exists('tasks', profileId, taskId);

  /// True when the referenced schedule version exists locally.
  /// `task_occurrences.schedule_version_id` carries a composite FK onto it.
  Future<bool> scheduleVersionExists(String profileId, String versionId) =>
      _exists('recurrence_rules', profileId, versionId);

  /// True when a replicated child row may reference [occurrenceId].
  ///
  /// `task_occurrence_events` has a composite foreign key onto
  /// `task_occurrences`. SQLite's `OR IGNORE` conflict algorithm does **not**
  /// apply to foreign-key constraints, so inserting an event whose parent has
  /// not been materialized locally raises and aborts the entire pull page
  /// rather than skipping one row. The applier checks first instead.
  Future<bool> occurrenceExists(String profileId, String occurrenceId) =>
      _exists('task_occurrences', profileId, occurrenceId);

  /// Row-presence probe for the three recurrence FK parents. [table] is only
  /// ever one of this class's own private literals, never caller-supplied, so no
  /// identifier interpolation reaches user input.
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

  /// Writes a replicated task_occurrence_event row. Idempotent
  /// (INSERT OR IGNORE): events are immutable once written.
  Future<void> insertReplicatedOccurrenceEvent({
    required String profileId,
    required String id,
    required String occurrenceId,
    required String eventKind,
    required String? payload,
    required int payloadVersion,
    required int occurredAtUtc,
    required String? supersedesId,
  }) async {
    scope.ensureActive();
    // `task_occurrence_events` has no `logical_id` column — an occurrence event
    // is identified by its own id and superseded through `supersedes_id`. Naming
    // one here raised "no such column" and aborted the whole pull page.
    await db.customStatement(
      'INSERT OR IGNORE INTO task_occurrence_events '
      '(id, profile_id, occurrence_id, event_kind, payload, '
      'payload_version, occurred_at_utc, supersedes_id) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
      <Object?>[
        id,
        profileId,
        occurrenceId,
        eventKind,
        payload,
        payloadVersion,
        occurredAtUtc,
        supersedesId,
      ],
    );
  }
}
