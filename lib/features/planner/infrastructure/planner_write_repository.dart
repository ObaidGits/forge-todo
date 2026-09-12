import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/transaction_scope.dart';
import 'package:forge/features/planner/domain/planning_close.dart';
import 'package:forge/features/planner/domain/planning_entry.dart';
import 'package:forge/features/planner/domain/planning_period.dart';
import 'package:forge/features/planner/domain/planning_period_kind.dart';
import 'package:forge/features/planner/infrastructure/planner_mapper.dart';

/// Transaction-scoped write access to the planner tables (R-PLAN-001..004).
///
/// Created per transaction by the unit of work and resolved from the session
/// repository set inside a command body (design.md §5). The shared [scope]
/// rejects any use after the owning transaction completes. Factual close events
/// and close items/adjustments are immutable once written; only
/// `planning_periods` rows are updated in place.
final class PlannerWriteRepository {
  PlannerWriteRepository(this.db, this.scope);

  final ForgeSchemaDatabase db;
  final TransactionScope scope;

  // ---- planning_periods ---------------------------------------------------

  Future<PlanningPeriod?> findPeriodByKey(
    String profileId, {
    required String lifeAreaId,
    required PlanningPeriodKind kind,
    required String periodKey,
  }) async {
    scope.ensureActive();
    final PlanningPeriodRow? row =
        await (db.select(db.planningPeriods)..where(
              (PlanningPeriods p) =>
                  p.profileId.equals(profileId) &
                  p.lifeAreaId.equals(lifeAreaId) &
                  p.kind.equals(kind.wire) &
                  p.periodKey.equals(periodKey),
            ))
            .getSingleOrNull();
    return row == null ? null : PlannerMapper.periodFromRow(row);
  }

  Future<PlanningPeriod?> findPeriodById(
    String profileId,
    String periodId,
  ) async {
    scope.ensureActive();
    final PlanningPeriodRow? row =
        await (db.select(db.planningPeriods)..where(
              (PlanningPeriods p) =>
                  p.profileId.equals(profileId) & p.id.equals(periodId),
            ))
            .getSingleOrNull();
    return row == null ? null : PlannerMapper.periodFromRow(row);
  }

  Future<void> insertPeriod(PlanningPeriod period) async {
    scope.ensureActive();
    await db
        .into(db.planningPeriods)
        .insert(PlannerMapper.periodToInsert(period));
  }

  Future<void> updatePeriod(PlanningPeriod period) async {
    scope.ensureActive();
    await (db.update(db.planningPeriods)..where(
          (PlanningPeriods p) =>
              p.profileId.equals(period.profileId.value) &
              p.id.equals(period.id.value),
        ))
        .write(PlannerMapper.periodToUpdate(period));
  }

  // ---- planning_entries ---------------------------------------------------

  Future<PlanningEntry?> findEntry(String profileId, String entryId) async {
    scope.ensureActive();
    final PlanningEntryRow? row =
        await (db.select(db.planningEntries)..where(
              (PlanningEntries e) =>
                  e.profileId.equals(profileId) & e.id.equals(entryId),
            ))
            .getSingleOrNull();
    return row == null ? null : PlannerMapper.entryFromRow(row);
  }

  Future<List<PlanningEntry>> entriesOf(
    String profileId,
    String periodId,
  ) async {
    scope.ensureActive();
    final List<PlanningEntryRow> rows =
        await (db.select(db.planningEntries)
              ..where(
                (PlanningEntries e) =>
                    e.profileId.equals(profileId) & e.periodId.equals(periodId),
              )
              ..orderBy(<OrderClauseGenerator<PlanningEntries>>[
                (PlanningEntries e) => OrderingTerm.asc(e.rank),
                (PlanningEntries e) => OrderingTerm.asc(e.id),
              ]))
            .get();
    return rows.map(PlannerMapper.entryFromRow).toList(growable: false);
  }

  Future<void> insertEntry(PlanningEntry entry, {String? addedEventId}) async {
    scope.ensureActive();
    await db
        .into(db.planningEntries)
        .insert(PlannerMapper.entryToInsert(entry, addedEventId: addedEventId));
  }

  Future<void> deleteEntry(String profileId, String entryId) async {
    scope.ensureActive();
    await (db.delete(db.planningEntries)..where(
          (PlanningEntries e) =>
              e.profileId.equals(profileId) & e.id.equals(entryId),
        ))
        .go();
  }

  /// The highest existing entry rank in a period, used to append at the end.
  Future<String?> lastEntryRank(String profileId, String periodId) async {
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT rank FROM planning_entries '
          'WHERE profile_id = ? AND period_id = ? '
          'ORDER BY rank DESC, id DESC LIMIT 1',
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            Variable<String>(periodId),
          ],
        )
        .get();
    return rows.isEmpty ? null : rows.single.data['rank'] as String;
  }

  // ---- planning_close_events / items / adjustments ------------------------

  Future<PlanningCloseEvent?> findCloseByPeriod(
    String profileId,
    String periodId,
  ) async {
    scope.ensureActive();
    final PlanningCloseEventRow? row =
        await (db.select(db.planningCloseEvents)..where(
              (PlanningCloseEvents c) =>
                  c.profileId.equals(profileId) & c.periodId.equals(periodId),
            ))
            .getSingleOrNull();
    return row == null ? null : PlannerMapper.closeFromRow(row);
  }

  Future<void> insertCloseEvent(PlanningCloseEvent event) async {
    scope.ensureActive();
    await db
        .into(db.planningCloseEvents)
        .insert(
          PlanningCloseEventsCompanion.insert(
            id: event.id,
            profileId: event.profileId,
            periodId: event.periodId,
            closedAtUtc: event.closedAtUtc,
            boundaryUtc: event.boundaryUtc,
            metricPolicyVersion: event.metricPolicyVersion,
            sourceCommitSeq: event.sourceCommitSeq,
            eligibleCount: event.eligibleCount,
            completedCount: event.completedCount,
            missedCount: event.missedCount,
            carriedCount: event.carriedCount,
            eligibleRootHash: event.eligibleRootHash,
            completedRootHash: event.completedRootHash,
            createdAtUtc: event.createdAtUtc,
          ),
        );
  }

  Future<void> insertCloseItem(
    PlanningCloseItem item, {
    required int nowUtc,
  }) async {
    scope.ensureActive();
    await db
        .into(db.planningCloseItems)
        .insert(
          PlanningCloseItemsCompanion.insert(
            profileId: item.profileId,
            closeEventId: item.closeEventId,
            entityType: item.entityType,
            entityId: item.entityId,
            isPlanned: Value<bool?>(item.isPlanned),
            isDue: Value<bool?>(item.isDue),
            taskDueDate: Value<String?>(item.taskDueDate),
            status: item.status,
            sourceEventId: Value<String?>(item.sourceEventId),
            createdAtUtc: nowUtc,
          ),
        );
  }

  Future<void> insertAdjustment(PlanningCloseAdjustment adjustment) async {
    scope.ensureActive();
    await db
        .into(db.planningCloseAdjustments)
        .insert(
          PlanningCloseAdjustmentsCompanion.insert(
            id: adjustment.id,
            profileId: adjustment.profileId,
            closeEventId: adjustment.closeEventId,
            kind: adjustment.kind.wire,
            sourceCommandId: Value<String?>(adjustment.sourceCommandId),
            sourceEventId: Value<String?>(adjustment.sourceEventId),
            sourceCommitSeq: Value<int?>(adjustment.sourceCommitSeq),
            reason: Value<String?>(adjustment.reason),
            affectedEntityType: Value<String?>(adjustment.affectedEntityType),
            affectedEntityId: Value<String?>(adjustment.affectedEntityId),
            affectedMetric: Value<String?>(adjustment.affectedMetric),
            priorClassification: Value<String?>(adjustment.priorClassification),
            currentClassification: Value<String?>(
              adjustment.currentClassification,
            ),
            delta: Value<int?>(adjustment.delta),
            metricPolicyVersion: adjustment.metricPolicyVersion,
            derivedSummaryJson: Value<String?>(adjustment.derivedSummaryJson),
            derivedRootHash: Value<String?>(adjustment.derivedRootHash),
            occurredAtUtc: adjustment.occurredAtUtc,
            supersedesId: Value<String?>(adjustment.supersedesId),
            createdAtUtc: adjustment.createdAtUtc,
          ),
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

  // ---- replication writers -----------------------------------------------

  /// True when the owning period exists locally. `planning_entries` and
  /// `planning_close_events` both carry a composite FK onto
  /// `(profile_id, period_id)`.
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

  Future<bool> periodExists(String profileId, String periodId) =>
      _exists('planning_periods', profileId, periodId);

  /// True when the close event a child row references exists locally.
  /// `planning_close_items` and `planning_close_adjustments` both carry a
  /// composite FK onto `(profile_id, close_event_id)`.
  Future<bool> closeEventExists(String profileId, String closeEventId) =>
      _exists('planning_close_events', profileId, closeEventId);

  /// True when the entry a carry links back to exists locally.
  /// `planning_entries.carried_from_entry_id` is a composite FK onto the same
  /// table.
  Future<bool> entryExists(String profileId, String entryId) =>
      _exists('planning_entries', profileId, entryId);

  /// Row-presence probe for the planner FK parents.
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

  /// Upserts a replicated planning_period row, converging on the record's
  /// NATURAL key `(profile_id, life_area_id, kind, period_key)`.
  ///
  /// An id-keyed upsert alone is not enough. `planning_periods` carries a second
  /// unique index, `ux_planning_periods_key`, and a planning record's identity
  /// *is* that natural key: two devices that save the same week offline mint
  /// different uuids for it, so an id-keyed insert violates the index and aborts
  /// the whole pull page. A duplicate natural key is not a transient fault, so
  /// bounded retry could never clear it and the receiving device could never
  /// converge (bugfix clauses 1.8, 2.6, 2.8; tasks 3.8, 3.16).
  ///
  /// Resolution mirrors [PlannerWriteRepository]'s siblings
  /// `upsertReplicatedOccurrence` and `upsertReplicatedNoteLink`: the surviving
  /// id is `min(localId, remoteId)`. Comparing lexicographically is what
  /// converges — every device applies the same rule to the same pair whatever
  /// order the two ids reach it in — and the loser's dependent
  /// `planning_entries`/`planning_close_events` rows are carried across to the
  /// winner first so no composite foreign key ever dangles.
  ///
  /// One shape is deliberately NOT merged: two duplicate periods that each
  /// already carry a factual close. `planning_close_events` is immutable and
  /// unique per period, so the loser's close could only be re-pointed by
  /// dropping an accepted fact. That case falls through to the plain upsert,
  /// which surfaces the local constraint as a typed retryable stop with redacted
  /// evidence and a durable recovery record — an honest reported blocker rather
  /// than an unproven repair that discards data (clauses 2.8, 3.3).
  Future<void> upsertReplicatedPeriod({
    required String profileId,
    required String id,
    required String lifeAreaId,
    required String kind,
    required String periodKey,
    required String? morningPlanMd,
    required String? dailyPlanMd,
    required String? eveningReflectionMd,
    required String? eveningPromptsJson,
    required String? planIntentionMd,
    required String? reflectionMd,
    required int promptVersion,
    required int revision,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    final String? existingId = await _periodIdForNaturalKey(
      profileId: profileId,
      lifeAreaId: lifeAreaId,
      kind: kind,
      periodKey: periodKey,
    );
    String survivingId = id;
    String? mergedLoserId;
    if (existingId != null && existingId != id) {
      final bool localWins = existingId.compareTo(id) <= 0;
      final String winner = localWins ? existingId : id;
      final String loser = localWins ? id : existingId;
      if (await _canMergePeriods(profileId, winner: winner, loser: loser)) {
        // The loser's natural key is parked on its own id first, because
        // `ux_planning_periods_key` would otherwise reject the winner carrying
        // the same key.
        await db.customStatement(
          'UPDATE planning_periods SET period_key = ? '
          'WHERE profile_id = ? AND id = ?',
          <Object?>[loser, profileId, loser],
        );
        survivingId = winner;
        mergedLoserId = loser;
      }
    }
    await db.customStatement(
      'INSERT INTO planning_periods '
      '(id, profile_id, life_area_id, kind, period_key, morning_plan_md, '
      'daily_plan_md, evening_reflection_md, evening_prompts_json, '
      'plan_intention_md, reflection_md, prompt_version, revision, '
      'created_at_utc, updated_at_utc) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) '
      'ON CONFLICT(id) DO UPDATE SET '
      'life_area_id = excluded.life_area_id, '
      'kind = excluded.kind, '
      'period_key = excluded.period_key, '
      'morning_plan_md = excluded.morning_plan_md, '
      'daily_plan_md = excluded.daily_plan_md, '
      'evening_reflection_md = excluded.evening_reflection_md, '
      'evening_prompts_json = excluded.evening_prompts_json, '
      'plan_intention_md = excluded.plan_intention_md, '
      'reflection_md = excluded.reflection_md, '
      'prompt_version = excluded.prompt_version, '
      'revision = excluded.revision, '
      'updated_at_utc = excluded.updated_at_utc, '
      'deleted_at_utc = NULL',
      <Object?>[
        survivingId,
        profileId,
        lifeAreaId,
        kind,
        periodKey,
        morningPlanMd,
        dailyPlanMd,
        eveningReflectionMd,
        eveningPromptsJson,
        planIntentionMd,
        reflectionMd,
        promptVersion,
        revision,
        nowUtc,
        nowUtc,
      ],
    );
    final String? loser = mergedLoserId;
    if (loser != null) {
      // Everything that referenced the loser moves to the winner before the
      // loser row may go: composite foreign keys are immediate, so the surviving
      // parent has to exist first and the loser may only be removed once nothing
      // points at it.
      await _mergeLosingPeriodInto(
        profileId,
        loser: loser,
        winner: survivingId,
      );
    }
  }

  /// The id currently holding one planning record's natural key, or null.
  Future<String?> _periodIdForNaturalKey({
    required String profileId,
    required String lifeAreaId,
    required String kind,
    required String periodKey,
  }) async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT id FROM planning_periods WHERE profile_id = ? '
          'AND life_area_id = ? AND kind = ? AND period_key = ? LIMIT 1',
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            Variable<String>(lifeAreaId),
            Variable<String>(kind),
            Variable<String>(periodKey),
          ],
        )
        .get();
    return rows.isEmpty ? null : rows.single.read<String>('id');
  }

  /// Whether the two duplicate periods can be merged without dropping a fact.
  ///
  /// The single blocker is a factual close on both sides: `planning_close_events`
  /// is immutable and unique per period, so one of the two accepted closes would
  /// have to be discarded. Everything else is a mutable projection or a
  /// re-pointable reference.
  Future<bool> _canMergePeriods(
    String profileId, {
    required String winner,
    required String loser,
  }) async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT COUNT(DISTINCT period_id) AS n '
          'FROM planning_close_events '
          'WHERE profile_id = ? AND period_id IN (?, ?)',
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            Variable<String>(winner),
            Variable<String>(loser),
          ],
        )
        .get();
    return rows.single.read<int>('n') < 2;
  }

  /// Carries the loser period's children over to the winner and removes it.
  ///
  /// A loser entry whose reference tuple the winner already holds is the same
  /// planning fact recorded twice, so `ux_planning_entries_reference` forbids
  /// both. The surviving twin keeps the fact, any carry relation that pointed at
  /// the duplicate is re-pointed at that twin, and only then is the duplicate
  /// removed — the same "re-point children at the winner of a merged duplicate
  /// parent" rule applied one level down.
  Future<void> _mergeLosingPeriodInto(
    String profileId, {
    required String loser,
    required String winner,
  }) async {
    final List<QueryRow> duplicates = await db
        .customSelect(
          'SELECT l.id AS loser_id, w.id AS winner_id '
          'FROM planning_entries l JOIN planning_entries w '
          'ON w.profile_id = l.profile_id AND w.period_id = ? '
          'AND w.entity_type = l.entity_type AND w.entity_id = l.entity_id '
          'AND w.role = l.role '
          'WHERE l.profile_id = ? AND l.period_id = ?',
          variables: <Variable<Object>>[
            Variable<String>(winner),
            Variable<String>(profileId),
            Variable<String>(loser),
          ],
        )
        .get();
    for (final QueryRow duplicate in duplicates) {
      final String loserEntry = duplicate.read<String>('loser_id');
      final String winnerEntry = duplicate.read<String>('winner_id');
      await db.customStatement(
        'UPDATE planning_entries SET carried_from_entry_id = ? '
        'WHERE profile_id = ? AND carried_from_entry_id = ?',
        <Object?>[winnerEntry, profileId, loserEntry],
      );
      await db.customStatement(
        'DELETE FROM planning_entries WHERE profile_id = ? AND id = ?',
        <Object?>[profileId, loserEntry],
      );
    }
    await db.customStatement(
      'UPDATE planning_entries SET period_id = ? '
      'WHERE profile_id = ? AND period_id = ?',
      <Object?>[winner, profileId, loser],
    );
    await db.customStatement(
      'UPDATE planning_close_events SET period_id = ? '
      'WHERE profile_id = ? AND period_id = ?',
      <Object?>[winner, profileId, loser],
    );
    await db.customStatement(
      'DELETE FROM planning_periods WHERE profile_id = ? AND id = ?',
      <Object?>[profileId, loser],
    );
  }

  /// Soft-deletes a replicated planning_period. Idempotent.
  Future<void> tombstonePeriod({
    required String profileId,
    required String id,
    required int deletedAtUtc,
  }) async {
    scope.ensureActive();
    await db.customStatement(
      'UPDATE planning_periods SET deleted_at_utc = ?, updated_at_utc = ? '
      'WHERE profile_id = ? AND id = ?',
      <Object?>[deletedAtUtc, deletedAtUtc, profileId, id],
    );
  }

  /// Upserts a replicated planning_entry row (last-writer-wins).
  Future<void> upsertReplicatedEntry({
    required String profileId,
    required String id,
    required String periodId,
    required String entityType,
    required String entityId,
    required String role,
    required String? carriedFromEntryId,
    required String rank,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    await db.customStatement(
      'INSERT INTO planning_entries '
      '(id, profile_id, period_id, entity_type, entity_id, role, '
      'carried_from_entry_id, rank, created_at_utc, updated_at_utc) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?) '
      'ON CONFLICT(id) DO UPDATE SET '
      'period_id = excluded.period_id, '
      'entity_type = excluded.entity_type, '
      'entity_id = excluded.entity_id, '
      'role = excluded.role, '
      'carried_from_entry_id = excluded.carried_from_entry_id, '
      'rank = excluded.rank, '
      'updated_at_utc = excluded.updated_at_utc',
      <Object?>[
        id,
        profileId,
        periodId,
        entityType,
        entityId,
        role,
        carriedFromEntryId,
        rank,
        nowUtc,
        nowUtc,
      ],
    );
  }

  /// Hard-deletes a replicated planning_entry by id. Idempotent.
  Future<void> deleteReplicatedEntry({
    required String profileId,
    required String id,
  }) async {
    scope.ensureActive();
    await db.customStatement(
      'DELETE FROM planning_entries WHERE profile_id = ? AND id = ?',
      <Object?>[profileId, id],
    );
  }

  /// Writes a replicated planning_close_event. Idempotent (INSERT OR IGNORE).
  Future<void> insertReplicatedCloseEvent({
    required String profileId,
    required String id,
    required String periodId,
    required int closedAtUtc,
    required int boundaryUtc,
    required int metricPolicyVersion,
    required int eligibleCount,
    required int completedCount,
    required int missedCount,
    required int carriedCount,
    required String eligibleRootHash,
    required String completedRootHash,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    await db.customStatement(
      'INSERT OR IGNORE INTO planning_close_events '
      '(id, profile_id, period_id, closed_at_utc, boundary_utc, '
      'metric_policy_version, source_commit_seq, eligible_count, '
      'completed_count, missed_count, carried_count, '
      'eligible_root_hash, completed_root_hash, created_at_utc) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      <Object?>[
        id,
        profileId,
        periodId,
        closedAtUtc,
        boundaryUtc,
        metricPolicyVersion,
        nowUtc,
        eligibleCount,
        completedCount,
        missedCount,
        carriedCount,
        eligibleRootHash,
        completedRootHash,
        nowUtc,
      ],
    );
  }

  /// Writes a replicated planning_close_item row. Idempotent (INSERT OR IGNORE).
  ///
  /// `INSERT OR IGNORE` and not an upsert because a close item is genuinely
  /// immutable: [insertCloseItem] is the only writer in this class, no code path
  /// updates one, and `closePeriod` rejects a second close of the same period, so
  /// the row is written exactly once. It records what the period looked like at
  /// the moment it closed; a real correction is an appended adjustment.
  Future<void> insertReplicatedCloseItem({
    required String profileId,
    required String closeEventId,
    required String entityType,
    required String entityId,
    required bool? isPlanned,
    required bool? isDue,
    required String? taskDueDate,
    required String status,
    required String? sourceEventId,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    await db.customStatement(
      'INSERT OR IGNORE INTO planning_close_items '
      '(profile_id, close_event_id, entity_type, entity_id, is_planned, '
      'is_due, task_due_date, status, source_event_id, created_at_utc) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      <Object?>[
        profileId,
        closeEventId,
        entityType,
        entityId,
        isPlanned == null ? null : (isPlanned ? 1 : 0),
        isDue == null ? null : (isDue ? 1 : 0),
        taskDueDate,
        status,
        sourceEventId,
        nowUtc,
      ],
    );
  }

  /// Writes a replicated planning_close_adjustment row. Idempotent (INSERT OR
  /// IGNORE).
  Future<void> insertReplicatedAdjustment({
    required String profileId,
    required String id,
    required String closeEventId,
    required String kind,
    required int metricPolicyVersion,
    required String? affectedEntityType,
    required String? affectedEntityId,
    required String? affectedMetric,
    required String? priorClassification,
    required String? currentClassification,
    required int? delta,
    required String? derivedSummaryJson,
    required String? derivedRootHash,
    required int occurredAtUtc,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    await db.customStatement(
      'INSERT OR IGNORE INTO planning_close_adjustments '
      '(id, profile_id, close_event_id, kind, metric_policy_version, '
      'affected_entity_type, affected_entity_id, affected_metric, '
      'prior_classification, current_classification, delta, '
      'derived_summary_json, derived_root_hash, occurred_at_utc, '
      'created_at_utc) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      <Object?>[
        id,
        profileId,
        closeEventId,
        kind,
        metricPolicyVersion,
        affectedEntityType,
        affectedEntityId,
        affectedMetric,
        priorClassification,
        currentClassification,
        delta,
        derivedSummaryJson,
        derivedRootHash,
        occurredAtUtc,
        nowUtc,
      ],
    );
  }
}
