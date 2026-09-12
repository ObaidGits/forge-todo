import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/transaction_scope.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/features/habits/domain/habit.dart';
import 'package:forge/features/habits/domain/habit_checkin.dart';
import 'package:forge/features/habits/domain/habit_occurrence_key.dart';
import 'package:forge/features/habits/domain/habit_occurrence_status.dart';
import 'package:forge/features/habits/domain/habit_schedule_version.dart';
import 'package:forge/features/habits/infrastructure/habit_mapper.dart';

/// A materialized occurrence row projection used inside a command body.
final class HabitOccurrenceRecord {
  const HabitOccurrenceRecord({
    required this.id,
    required this.habitId,
    required this.scheduleVersionId,
    required this.occurrenceKey,
    required this.anchorDate,
    required this.status,
    required this.normalizedTotal,
    required this.isPaused,
    this.closedAtUtc,
    this.sourceCommitSeq,
  });

  final String id;
  final String habitId;
  final String scheduleVersionId;
  final String occurrenceKey;
  final LocalDate anchorDate;
  final HabitOccurrenceStatus status;
  final int normalizedTotal;
  final bool isPaused;
  final int? closedAtUtc;

  /// The commit that last advanced this projection. Carried so a replication
  /// producer can describe the row it just wrote rather than guessing the value,
  /// which is what keeps two converged devices agreeing on the column.
  final int? sourceCommitSeq;
}

/// A current (non-superseded) check-in row projection.
///
/// Carries the whole replicated row, not just the projection inputs, because a
/// correction has to enqueue the superseded record's flipped `is_current` as a
/// replication op. The applier rejects a payload without `habit_id`,
/// `occurrence_id` and `logical_id`, so a producer holding only the projection
/// fields could not describe that row and the other device would keep counting a
/// retracted observation.
final class HabitCheckinRecord {
  const HabitCheckinRecord({
    required this.id,
    required this.logicalId,
    required this.kind,
    required this.normalizedValue,
    required this.habitId,
    required this.occurrenceId,
    required this.rawValue,
    required this.rawUnit,
    required this.rawNormalizedValue,
    required this.note,
    required this.recordedAtUtc,
    required this.version,
    required this.supersedesId,
    required this.isCurrent,
  });

  final String id;
  final String logicalId;
  final HabitCheckinKind kind;

  /// The normalized amount with null read as zero, which is what the projection
  /// policy consumes.
  final int normalizedValue;

  final String habitId;
  final String occurrenceId;
  final double? rawValue;
  final String? rawUnit;

  /// The stored normalized amount, preserving null so replication does not
  /// invent a zero for a boolean observation.
  final int? rawNormalizedValue;
  final String? note;
  final int recordedAtUtc;
  final int version;
  final String? supersedesId;
  final bool isCurrent;
}

/// Transaction-scoped write access to the habit tables (R-HABIT-001..007).
///
/// Created per transaction by the unit of work and resolved from the session
/// repository set inside a command body (design.md §5). Schedule versions and
/// check-in records are immutable once written; the `habit_occurrences` status
/// projection is updated in place, and a check-in correction supersedes rather
/// than rewrites a prior observation.
final class HabitWriteRepository {
  HabitWriteRepository(this.db, this.scope);

  final ForgeSchemaDatabase db;
  final TransactionScope scope;

  // ---- habits -------------------------------------------------------------

  Future<void> insertHabit(Habit habit, {required String profileId}) async {
    scope.ensureActive();
    await db
        .into(db.habits)
        .insert(HabitMapper.habitToInsert(habit, profileId: profileId));
  }

  Future<Habit?> findHabit(String profileId, String habitId) async {
    scope.ensureActive();
    final HabitRow? row =
        await (db.select(db.habits)..where(
              (Habits h) =>
                  h.profileId.equals(profileId) & h.id.equals(habitId),
            ))
            .getSingleOrNull();
    return row == null ? null : HabitMapper.habitFromRow(row);
  }

  /// Every current (non-tombstoned) habit id for [profileId], used by the
  /// unified-search source rebuild path to regenerate `search_documents` from
  /// authoritative rows (R-SEARCH-001). Archived habits remain searchable, so
  /// only soft-deleted rows are excluded.
  Future<List<String>> activeHabitIds(String profileId) async {
    scope.ensureActive();
    final List<HabitRow> rows =
        await (db.select(db.habits)
              ..where(
                (Habits h) =>
                    h.profileId.equals(profileId) & h.deletedAtUtc.isNull(),
              )
              ..orderBy(<OrderClauseGenerator<Habits>>[
                (Habits h) => OrderingTerm.asc(h.id),
              ]))
            .get();
    return rows.map((HabitRow r) => r.id).toList(growable: false);
  }

  Future<void> updateHabit(Habit habit, {required String profileId}) async {
    scope.ensureActive();
    await (db.update(db.habits)..where(
          (Habits h) =>
              h.profileId.equals(profileId) & h.id.equals(habit.id.value),
        ))
        .write(
          HabitsCompanion(
            title: Value<String>(habit.title),
            currentScheduleVersionId: Value<String>(
              habit.currentScheduleVersionId,
            ),
            status: Value<String>(habit.status.wire),
            pausedAtUtc: Value<int?>(habit.pausedAtUtc),
            rank: Value<String>(habit.rank),
            revision: Value<int>(habit.revision),
            updatedAtUtc: Value<int>(habit.updatedAtUtc),
            deletedAtUtc: Value<int?>(habit.deletedAtUtc),
          ),
        );
  }

  // ---- schedule versions --------------------------------------------------

  Future<void> insertScheduleVersion(
    HabitScheduleVersion version, {
    required String profileId,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    await db
        .into(db.habitSchedules)
        .insert(
          HabitMapper.versionToInsert(
            version,
            profileId: profileId,
            nowUtc: nowUtc,
          ),
        );
  }

  Future<HabitScheduleVersion?> findScheduleVersion(
    String profileId,
    String versionId,
  ) async {
    scope.ensureActive();
    final HabitScheduleRow? row =
        await (db.select(db.habitSchedules)..where(
              (HabitSchedules s) =>
                  s.profileId.equals(profileId) & s.id.equals(versionId),
            ))
            .getSingleOrNull();
    return row == null ? null : HabitMapper.versionFromRow(row);
  }

  /// The open (non-closed) tail schedule version of a habit, or null.
  Future<HabitScheduleVersion?> findOpenScheduleVersion(
    String profileId,
    String habitId,
  ) async {
    scope.ensureActive();
    final HabitScheduleRow? row =
        await (db.select(db.habitSchedules)
              ..where(
                (HabitSchedules s) =>
                    s.profileId.equals(profileId) &
                    s.habitId.equals(habitId) &
                    s.closedAtOccurrenceKey.isNull(),
              )
              ..orderBy(<OrderClauseGenerator<HabitSchedules>>[
                (HabitSchedules s) => OrderingTerm.desc(s.version),
              ])
              ..limit(1))
            .getSingleOrNull();
    return row == null ? null : HabitMapper.versionFromRow(row);
  }

  /// The immutable schedule version governing occurrences whose anchor is
  /// [anchor]: the newest version whose effective key is `<= anchor` and whose
  /// close bound (if any) is strictly after [anchor].
  Future<HabitScheduleVersion?> findVersionEffectiveAt(
    String profileId,
    String habitId,
    LocalDate anchor,
  ) async {
    scope.ensureActive();
    final HabitScheduleRow? row =
        await (db.select(db.habitSchedules)
              ..where(
                (HabitSchedules s) =>
                    s.profileId.equals(profileId) &
                    s.habitId.equals(habitId) &
                    s.effectiveOccurrenceKey.isSmallerOrEqualValue(anchor.iso) &
                    (s.closedAtOccurrenceKey.isNull() |
                        s.closedAtOccurrenceKey.isBiggerThanValue(anchor.iso)),
              )
              ..orderBy(<OrderClauseGenerator<HabitSchedules>>[
                (HabitSchedules s) => OrderingTerm.desc(s.version),
              ])
              ..limit(1))
            .getSingleOrNull();
    return row == null ? null : HabitMapper.versionFromRow(row);
  }

  Future<void> closeScheduleVersion(
    String profileId,
    String versionId,
    LocalDate closedAtOccurrenceKey,
    int nowUtc,
  ) async {
    scope.ensureActive();
    await (db.update(db.habitSchedules)..where(
          (HabitSchedules s) =>
              s.profileId.equals(profileId) & s.id.equals(versionId),
        ))
        .write(
          HabitSchedulesCompanion(
            closedAtOccurrenceKey: Value<String?>(closedAtOccurrenceKey.iso),
            updatedAtUtc: Value<int>(nowUtc),
          ),
        );
  }

  // ---- occurrences --------------------------------------------------------

  Future<void> insertOccurrence({
    required String profileId,
    required String id,
    required String habitId,
    required String scheduleVersionId,
    required HabitOccurrenceKey occurrenceKey,
    required HabitOccurrenceStatus status,
    required int nowUtc,
    int normalizedTotal = 0,
    bool isPaused = false,
    int? closedAtUtc,
    int? sourceCommitSeq,
  }) async {
    scope.ensureActive();
    await db
        .into(db.habitOccurrences)
        .insert(
          HabitOccurrencesCompanion.insert(
            id: id,
            profileId: profileId,
            habitId: habitId,
            scheduleVersionId: scheduleVersionId,
            occurrenceKey: occurrenceKey.value,
            anchorDate: occurrenceKey.anchor.iso,
            status: status.wire,
            normalizedTotal: Value<int>(normalizedTotal),
            isPaused: Value<bool>(isPaused),
            closedAtUtc: Value<int?>(closedAtUtc),
            sourceCommitSeq: Value<int?>(sourceCommitSeq),
            createdAtUtc: nowUtc,
            updatedAtUtc: nowUtc,
          ),
        );
  }

  Future<HabitOccurrenceRecord?> findOccurrenceByKey(
    String profileId,
    String habitId,
    String occurrenceKey,
  ) async {
    scope.ensureActive();
    final HabitOccurrenceRow? row =
        await (db.select(db.habitOccurrences)..where(
              (HabitOccurrences o) =>
                  o.profileId.equals(profileId) &
                  o.habitId.equals(habitId) &
                  o.occurrenceKey.equals(occurrenceKey),
            ))
            .getSingleOrNull();
    return row == null ? null : _toOccurrenceRecord(row);
  }

  Future<HabitOccurrenceRecord?> findOccurrenceById(
    String profileId,
    String occurrenceId,
  ) async {
    scope.ensureActive();
    final HabitOccurrenceRow? row =
        await (db.select(db.habitOccurrences)..where(
              (HabitOccurrences o) =>
                  o.profileId.equals(profileId) & o.id.equals(occurrenceId),
            ))
            .getSingleOrNull();
    return row == null ? null : _toOccurrenceRecord(row);
  }

  Future<void> updateOccurrenceProjection({
    required String profileId,
    required String occurrenceId,
    required HabitOccurrenceStatus status,
    required int normalizedTotal,
    required int nowUtc,
    bool? isPaused,
    int? closedAtUtc,
    bool clearClosedAt = false,
    int? sourceCommitSeq,
  }) async {
    scope.ensureActive();
    await (db.update(db.habitOccurrences)..where(
          (HabitOccurrences o) =>
              o.profileId.equals(profileId) & o.id.equals(occurrenceId),
        ))
        .write(
          HabitOccurrencesCompanion(
            status: Value<String>(status.wire),
            normalizedTotal: Value<int>(normalizedTotal),
            isPaused: isPaused == null
                ? const Value<bool>.absent()
                : Value<bool>(isPaused),
            closedAtUtc: clearClosedAt
                ? const Value<int?>(null)
                : (closedAtUtc == null
                      ? const Value<int?>.absent()
                      : Value<int?>(closedAtUtc)),
            sourceCommitSeq: sourceCommitSeq == null
                ? const Value<int?>.absent()
                : Value<int?>(sourceCommitSeq),
            updatedAtUtc: Value<int>(nowUtc),
          ),
        );
  }

  // ---- check-ins ----------------------------------------------------------

  /// Appends an immutable check-in record. When [supersedesId] is set, the
  /// superseded record's `is_current` flag is cleared in the same transaction
  /// so exactly one current record survives per logical observation.
  Future<void> appendCheckin({
    required String profileId,
    required String id,
    required String habitId,
    required String occurrenceId,
    required String logicalId,
    required HabitCheckinKind kind,
    required int version,
    required int nowUtc,
    double? rawValue,
    String? rawUnit,
    int? normalizedValue,
    String? note,
    String? supersedesId,
  }) async {
    scope.ensureActive();
    if (supersedesId != null) {
      await (db.update(db.habitCheckins)..where(
            (HabitCheckins c) =>
                c.profileId.equals(profileId) & c.id.equals(supersedesId),
          ))
          .write(const HabitCheckinsCompanion(isCurrent: Value<bool>(false)));
    }
    await db
        .into(db.habitCheckins)
        .insert(
          HabitCheckinsCompanion.insert(
            id: id,
            profileId: profileId,
            habitId: habitId,
            occurrenceId: occurrenceId,
            logicalId: logicalId,
            eventKind: kind.wire,
            rawValue: Value<double?>(rawValue),
            rawUnit: Value<String?>(rawUnit),
            normalizedValue: Value<int?>(normalizedValue),
            note: Value<String?>(note),
            recordedAtUtc: nowUtc,
            version: version,
            supersedesId: Value<String?>(supersedesId),
            isCurrent: true,
            createdAtUtc: nowUtc,
          ),
        );
  }

  /// The current (non-superseded) observations for an occurrence, ordered by
  /// record time.
  Future<List<HabitCheckinRecord>> currentCheckins(
    String profileId,
    String occurrenceId,
  ) async {
    scope.ensureActive();
    final List<HabitCheckinRow> rows =
        await (db.select(db.habitCheckins)
              ..where(
                (HabitCheckins c) =>
                    c.profileId.equals(profileId) &
                    c.occurrenceId.equals(occurrenceId) &
                    c.isCurrent.equals(true),
              )
              ..orderBy(<OrderClauseGenerator<HabitCheckins>>[
                (HabitCheckins c) => OrderingTerm.asc(c.recordedAtUtc),
              ]))
            .get();
    return rows.map(_toCheckinRecord).toList(growable: false);
  }

  /// The current check-in for a logical observation id, or null.
  Future<HabitCheckinRecord?> findCurrentCheckinByLogical(
    String profileId,
    String logicalId,
  ) async {
    scope.ensureActive();
    final HabitCheckinRow? row =
        await (db.select(db.habitCheckins)..where(
              (HabitCheckins c) =>
                  c.profileId.equals(profileId) &
                  c.logicalId.equals(logicalId) &
                  c.isCurrent.equals(true),
            ))
            .getSingleOrNull();
    return row == null ? null : _toCheckinRecord(row);
  }

  /// The occurrence a logical observation's current check-in belongs to, or
  /// null when no current record exists for [logicalId].
  Future<HabitOccurrenceRecord?> findOccurrenceForLogicalCheckin(
    String profileId,
    String logicalId,
  ) async {
    scope.ensureActive();
    final HabitCheckinRow? checkin =
        await (db.select(db.habitCheckins)..where(
              (HabitCheckins c) =>
                  c.profileId.equals(profileId) &
                  c.logicalId.equals(logicalId) &
                  c.isCurrent.equals(true),
            ))
            .getSingleOrNull();
    if (checkin == null) {
      return null;
    }
    return findOccurrenceById(profileId, checkin.occurrenceId);
  }

  // ---- pauses -------------------------------------------------------------

  Future<void> insertPause({
    required String profileId,
    required String id,
    required String habitId,
    required LocalDate startDate,
    required int nowUtc,
    LocalDate? endDate,
    String? reason,
  }) async {
    scope.ensureActive();
    await db
        .into(db.habitPauses)
        .insert(
          HabitPausesCompanion.insert(
            id: id,
            profileId: profileId,
            habitId: habitId,
            startDate: startDate.iso,
            endDate: Value<String?>(endDate?.iso),
            reason: Value<String?>(reason),
            createdAtUtc: nowUtc,
          ),
        );
  }

  /// Whether an active pause span of [habitId] covers [anchor].
  Future<bool> isAnchorPaused(
    String profileId,
    String habitId,
    LocalDate anchor,
  ) async {
    scope.ensureActive();
    final HabitPauseRow? row =
        await (db.select(db.habitPauses)
              ..where(
                (HabitPauses p) =>
                    p.profileId.equals(profileId) &
                    p.habitId.equals(habitId) &
                    p.startDate.isSmallerOrEqualValue(anchor.iso) &
                    (p.endDate.isNull() |
                        p.endDate.isBiggerOrEqualValue(anchor.iso)),
              )
              ..limit(1))
            .getSingleOrNull();
    return row != null;
  }

  HabitCheckinRecord _toCheckinRecord(HabitCheckinRow row) =>
      HabitCheckinRecord(
        id: row.id,
        logicalId: row.logicalId,
        kind: HabitCheckinKind.fromWire(row.eventKind),
        normalizedValue: row.normalizedValue ?? 0,
        habitId: row.habitId,
        occurrenceId: row.occurrenceId,
        rawValue: row.rawValue,
        rawUnit: row.rawUnit,
        rawNormalizedValue: row.normalizedValue,
        note: row.note,
        recordedAtUtc: row.recordedAtUtc,
        version: row.version,
        supersedesId: row.supersedesId,
        isCurrent: row.isCurrent,
      );

  HabitOccurrenceRecord _toOccurrenceRecord(HabitOccurrenceRow row) =>
      HabitOccurrenceRecord(
        id: row.id,
        habitId: row.habitId,
        scheduleVersionId: row.scheduleVersionId,
        occurrenceKey: row.occurrenceKey,
        anchorDate: LocalDate.parse(row.anchorDate),
        status: HabitOccurrenceStatus.fromWire(row.status),
        normalizedTotal: row.normalizedTotal,
        isPaused: row.isPaused,
        closedAtUtc: row.closedAtUtc,
        sourceCommitSeq: row.sourceCommitSeq,
      );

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

  // ---- replication writers -----------------------------------------------

  /// Upserts a replicated habit row (last-writer-wins).
  ///
  /// `current_schedule_version_id` is owned by the schedule applier; this
  /// method does not touch it on conflict update so a schedule change arriving
  /// on a different page does not stomp the habit's pointer.
  Future<void> upsertReplicatedHabit({
    required String profileId,
    required String id,
    required String lifeAreaId,
    required String title,
    required String status,
    required int? pausedAtUtc,
    required String rank,
    required int revision,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    // On insert: current_schedule_version_id is set to '' as a placeholder;
    // the schedule applier will set it via insertReplicatedSchedule.
    // On conflict update: leave current_schedule_version_id unchanged.
    await db.customStatement(
      'INSERT INTO habits '
      '(id, profile_id, life_area_id, title, current_schedule_version_id, '
      'status, paused_at_utc, rank, revision, created_at_utc, updated_at_utc)'
      " VALUES (?, ?, ?, ?, '', ?, ?, ?, ?, ?, ?) "
      'ON CONFLICT(id) DO UPDATE SET '
      'life_area_id = excluded.life_area_id, '
      'title = excluded.title, '
      'status = excluded.status, '
      'paused_at_utc = excluded.paused_at_utc, '
      'rank = excluded.rank, '
      'revision = excluded.revision, '
      'updated_at_utc = excluded.updated_at_utc, '
      'deleted_at_utc = NULL',
      <Object?>[
        id,
        profileId,
        lifeAreaId,
        title,
        status,
        pausedAtUtc,
        rank,
        revision,
        nowUtc,
        nowUtc,
      ],
    );
  }

  /// Soft-deletes a replicated habit. Idempotent.
  Future<void> tombstoneHabit({
    required String profileId,
    required String id,
    required int deletedAtUtc,
  }) async {
    scope.ensureActive();
    await db.customStatement(
      'UPDATE habits SET deleted_at_utc = ?, updated_at_utc = ? '
      'WHERE profile_id = ? AND id = ?',
      <Object?>[deletedAtUtc, deletedAtUtc, profileId, id],
    );
  }

  /// Writes a replicated habit_schedule row. Also sets the owning habit's
  /// `current_schedule_version_id` when this is an open (non-closed) version and
  /// the habit row exists.
  ///
  /// A schedule version is immutable except for one transition: editing "this and
  /// future" closes it. The conflict clause therefore accepts exactly that — an
  /// open row learning its close key — and nothing else, so the pattern that
  /// generated past occurrences can never be rewritten. Pure `INSERT OR IGNORE`
  /// would drop the close, and the receiving device would keep resolving the
  /// superseded version as the live one and go on generating the old cadence.
  Future<void> insertReplicatedSchedule({
    required String profileId,
    required String id,
    required String habitId,
    required int version,
    required String effectiveOccurrenceKey,
    required String? closedAtOccurrenceKey,
    required String frequency,
    required String scheduleKind,
    required int interval,
    required String? weekdays,
    required String? monthDays,
    required int weekStart,
    required String timezoneId,
    required String startDate,
    required String targetKind,
    required int? targetValue,
    required String? unit,
    required String? displayUnit,
    required int ruleVersion,
    required String? predecessorId,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    await db.customStatement(
      'INSERT OR IGNORE INTO habit_schedules '
      '(id, profile_id, habit_id, version, predecessor_id, '
      'effective_occurrence_key, closed_at_occurrence_key, frequency, '
      'schedule_kind, interval, weekdays, month_days, week_start, '
      'timezone_id, start_date, target_kind, target_value, unit, '
      'display_unit, rule_version, created_at_utc, updated_at_utc) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, '
      '?, ?, ?) '
      'ON CONFLICT(id) DO UPDATE SET '
      'closed_at_occurrence_key = excluded.closed_at_occurrence_key, '
      'updated_at_utc = excluded.updated_at_utc '
      'WHERE habit_schedules.closed_at_occurrence_key IS NULL '
      'AND excluded.closed_at_occurrence_key IS NOT NULL',
      <Object?>[
        id,
        profileId,
        habitId,
        version,
        predecessorId,
        effectiveOccurrenceKey,
        closedAtOccurrenceKey,
        frequency,
        scheduleKind,
        interval,
        weekdays,
        monthDays,
        weekStart,
        timezoneId,
        startDate,
        targetKind,
        targetValue,
        unit,
        displayUnit,
        ruleVersion,
        nowUtc,
        nowUtc,
      ],
    );
    // Re-derive the habit's pointer from the chain rather than from this one
    // row: it must name the open TAIL version, which is what
    // `findOpenScheduleVersion` resolves and what occurrence generation reads.
    //
    // Naming the row just written was wrong for the replay a schedule edit
    // produces — predecessor-close then successor-insert. The close leaves the
    // pointer on the now-closed predecessor, and the successor's insert could not
    // move it because the previous condition only matched an empty pointer or one
    // already equal to the tail. The habit stayed pinned to the superseded
    // version, so the receiving device kept generating the old cadence.
    //
    // The `EXISTS` guard keeps the pointer untouched while every known version is
    // closed: overwriting it with NULL would violate the NOT NULL column, and
    // pointing at a closed version is not something this writer may invent.
    await db.customStatement(
      'UPDATE habits SET current_schedule_version_id = '
      '  (SELECT id FROM habit_schedules '
      '   WHERE profile_id = ? AND habit_id = ? '
      '   AND closed_at_occurrence_key IS NULL '
      '   ORDER BY version DESC, id DESC LIMIT 1), '
      'updated_at_utc = ? '
      'WHERE profile_id = ? AND id = ? AND EXISTS '
      '  (SELECT 1 FROM habit_schedules '
      '   WHERE profile_id = ? AND habit_id = ? '
      '   AND closed_at_occurrence_key IS NULL)',
      <Object?>[
        profileId,
        habitId,
        nowUtc,
        profileId,
        habitId,
        profileId,
        habitId,
      ],
    );
  }

  /// True when the owning habit row exists locally. Every other habit table
  /// carries a composite FK onto `(profile_id, habit_id)`.
  /// True when the owning life area exists locally. Composite FK onto
  /// `life_areas (profile_id, id)`, not covered by `OR IGNORE`.
  Future<bool> lifeAreaExists(String profileId, String lifeAreaId) =>
      _exists('life_areas', profileId, lifeAreaId);

  Future<bool> habitExists(String profileId, String habitId) =>
      _exists('habits', profileId, habitId);

  /// True when the referenced schedule version exists locally.
  /// `habit_occurrences.schedule_version_id` carries a composite FK onto it.
  Future<bool> scheduleVersionExists(String profileId, String versionId) =>
      _exists('habit_schedules', profileId, versionId);

  /// True when a replicated check-in may reference [occurrenceId].
  Future<bool> occurrenceExists(String profileId, String occurrenceId) =>
      _exists('habit_occurrences', profileId, occurrenceId);

  /// True when the superseded check-in a correction links to exists locally.
  /// `habit_checkins.supersedes_id` is a composite FK onto the same table.
  Future<bool> checkinExists(String profileId, String checkinId) =>
      _exists('habit_checkins', profileId, checkinId);

  /// Row-presence probe for the habit FK parents.
  ///
  /// SQLite's `OR IGNORE` conflict algorithm does **not** apply to FOREIGN KEY
  /// constraints, so a child row written before its parent raises and rolls back
  /// the whole pull page instead of skipping one row. The appliers check first.
  /// [table] is only ever one of this class's own private literals, never
  /// caller-supplied, so no identifier interpolation reaches user input.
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

  /// Writes a replicated habit_occurrence row, converging on the occurrence's
  /// NATURAL key `(profile_id, habit_id, occurrence_key)`.
  ///
  /// The row is a mutable projection, not a fact: `updateOccurrenceProjection`
  /// rewrites `status`, `normalized_total` and `closed_at_utc` in place every
  /// time a check-in lands. `INSERT OR IGNORE` would therefore keep the very
  /// first snapshot forever — a habit ticked on the phone would stay `open` on
  /// the laptop even though the check-in row itself arrived. Hence a real
  /// `DO UPDATE` (last-writer-wins on the projection columns).
  ///
  /// The id-keyed upsert alone is not enough either. `habit_occurrences` carries
  /// a second unique index on `(profile_id, habit_id, occurrence_key)`, and two
  /// devices that materialize the same day while offline mint different uuids for
  /// it, so an id-keyed insert violates `ux_habit_occurrences_key`. The surviving
  /// id is `min(localId, remoteId)`: comparing lexicographically is what makes
  /// this converge, because every device applies the same rule to the same pair
  /// no matter which order the two ids reach it. Dependent `habit_checkins` rows
  /// are carried across to the surviving id so their composite FK never dangles.
  Future<void> upsertReplicatedOccurrence({
    required String profileId,
    required String id,
    required String habitId,
    required String scheduleVersionId,
    required String occurrenceKey,
    required String anchorDate,
    required String status,
    required int normalizedTotal,
    required bool isPaused,
    required int? closedAtUtc,
    required int? sourceCommitSeq,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    final String? existingId = await _occurrenceIdForKey(
      profileId,
      habitId,
      occurrenceKey,
    );
    if (existingId != null && existingId != id) {
      final String winner = existingId.compareTo(id) <= 0 ? existingId : id;
      if (winner != existingId) {
        // The remote id wins, so the local row has to hand its check-in history
        // over. Foreign keys are immediate, so the surviving parent must exist
        // BEFORE the children are re-pointed and the loser may only go once it has
        // no children: renaming the row in place (either statement first) raises
        // instead. The loser's natural key is parked on its own id first, because
        // `ux_habit_occurrences_key` would otherwise reject the second row for the
        // same day.
        await db.customStatement(
          'UPDATE habit_occurrences SET occurrence_key = ? '
          'WHERE profile_id = ? AND id = ?',
          <Object?>[existingId, profileId, existingId],
        );
        await db.customStatement(
          'INSERT INTO habit_occurrences '
          '(id, profile_id, habit_id, schedule_version_id, occurrence_key, '
          'anchor_date, status, normalized_total, is_paused, closed_at_utc, '
          'source_commit_seq, created_at_utc, updated_at_utc) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
          <Object?>[
            winner,
            profileId,
            habitId,
            scheduleVersionId,
            occurrenceKey,
            anchorDate,
            status,
            normalizedTotal,
            isPaused ? 1 : 0,
            closedAtUtc,
            sourceCommitSeq,
            nowUtc,
            nowUtc,
          ],
        );
        await db.customStatement(
          'UPDATE habit_checkins SET occurrence_id = ? '
          'WHERE profile_id = ? AND occurrence_id = ?',
          <Object?>[winner, profileId, existingId],
        );
        await db.customStatement(
          'DELETE FROM habit_occurrences WHERE profile_id = ? AND id = ?',
          <Object?>[profileId, existingId],
        );
        return;
      }
      await db.customStatement(
        'UPDATE habit_occurrences SET schedule_version_id = ?, '
        'anchor_date = ?, status = ?, normalized_total = ?, is_paused = ?, '
        'closed_at_utc = ?, source_commit_seq = ?, updated_at_utc = ? '
        'WHERE profile_id = ? AND id = ?',
        <Object?>[
          scheduleVersionId,
          anchorDate,
          status,
          normalizedTotal,
          isPaused ? 1 : 0,
          closedAtUtc,
          sourceCommitSeq,
          nowUtc,
          profileId,
          winner,
        ],
      );
      return;
    }
    await db.customStatement(
      'INSERT INTO habit_occurrences '
      '(id, profile_id, habit_id, schedule_version_id, occurrence_key, '
      'anchor_date, status, normalized_total, is_paused, closed_at_utc, '
      'source_commit_seq, created_at_utc, updated_at_utc) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) '
      'ON CONFLICT(id) DO UPDATE SET '
      'schedule_version_id = excluded.schedule_version_id, '
      'anchor_date = excluded.anchor_date, '
      'status = excluded.status, '
      'normalized_total = excluded.normalized_total, '
      'is_paused = excluded.is_paused, '
      'closed_at_utc = excluded.closed_at_utc, '
      'source_commit_seq = excluded.source_commit_seq, '
      'updated_at_utc = excluded.updated_at_utc',
      <Object?>[
        id,
        profileId,
        habitId,
        scheduleVersionId,
        occurrenceKey,
        anchorDate,
        status,
        normalizedTotal,
        isPaused ? 1 : 0,
        closedAtUtc,
        sourceCommitSeq,
        nowUtc,
        nowUtc,
      ],
    );
  }

  Future<String?> _occurrenceIdForKey(
    String profileId,
    String habitId,
    String occurrenceKey,
  ) async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT id FROM habit_occurrences '
          'WHERE profile_id = ? AND habit_id = ? AND occurrence_key = ?',
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            Variable<String>(habitId),
            Variable<String>(occurrenceKey),
          ],
        )
        .get();
    return rows.isEmpty ? null : rows.single.data['id'] as String;
  }

  /// Writes a replicated habit_checkin row.
  ///
  /// An observation is an immutable fact, so on conflict the insert leaves every
  /// observed column alone and updates only `is_current` — the one column the
  /// local writer rewrites, when a correction supersedes this record. Plain
  /// `INSERT OR IGNORE` would drop that flip and both records would stay current,
  /// so the corrected value and the value it replaced would both be counted.
  ///
  /// Writing `is_current = 1` first clears any other current record for the same
  /// logical observation. `ux_habit_checkins_current` is unique per
  /// `(profile_id, logical_id)` where `is_current = 1`, and unlike a foreign key
  /// a unique-index violation IS suppressed by `OR IGNORE` — which is exactly how
  /// a duplicate current record used to be dropped in silence.
  Future<void> upsertReplicatedCheckin({
    required String profileId,
    required String id,
    required String habitId,
    required String occurrenceId,
    required String logicalId,
    required String eventKind,
    required double? rawValue,
    required String? rawUnit,
    required int? normalizedValue,
    required String? note,
    required int recordedAtUtc,
    required int version,
    required String? supersedesId,
    required bool isCurrent,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    if (isCurrent) {
      await db.customStatement(
        'UPDATE habit_checkins SET is_current = 0 '
        'WHERE profile_id = ? AND logical_id = ? AND id <> ?',
        <Object?>[profileId, logicalId, id],
      );
    }
    await db.customStatement(
      'INSERT INTO habit_checkins '
      '(id, profile_id, habit_id, occurrence_id, logical_id, event_kind, '
      'raw_value, raw_unit, normalized_value, note, recorded_at_utc, '
      'version, supersedes_id, is_current, created_at_utc) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) '
      'ON CONFLICT(id) DO UPDATE SET is_current = excluded.is_current',
      <Object?>[
        id,
        profileId,
        habitId,
        occurrenceId,
        logicalId,
        eventKind,
        rawValue,
        rawUnit,
        normalizedValue,
        note,
        recordedAtUtc,
        version,
        supersedesId,
        isCurrent ? 1 : 0,
        nowUtc,
      ],
    );
  }

  /// Writes a replicated habit_pause row. Idempotent (INSERT OR IGNORE).
  ///
  /// `INSERT OR IGNORE` and not an upsert because a pause span is genuinely
  /// append-only: [insertPause] is the only writer in this class and no code path
  /// updates a span once written. A span decides which occurrences were
  /// ineligible for a streak, so accepting a later rewrite would retroactively
  /// change past consistency numbers.
  Future<void> insertReplicatedPause({
    required String profileId,
    required String id,
    required String habitId,
    required String startDate,
    required String? endDate,
    required String? reason,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    await db.customStatement(
      'INSERT OR IGNORE INTO habit_pauses '
      '(id, profile_id, habit_id, start_date, end_date, reason, '
      'created_at_utc) '
      'VALUES (?, ?, ?, ?, ?, ?, ?)',
      <Object?>[id, profileId, habitId, startDate, endDate, reason, nowUtc],
    );
  }
}
