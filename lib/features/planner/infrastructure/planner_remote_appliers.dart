/// Typed remote appliers for the planner feature (R-PLAN-001..004,
/// R-SYNC-002, R-SYNC-003, R-SYNC-004).
///
/// `planning_period` rows are mutable and soft-deleted. `planning_entry` rows
/// are hard-deleted. `planning_close_event`, `planning_close_item`, and
/// `planning_close_adjustment` rows are immutable (INSERT OR IGNORE).
library;

import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/planner/infrastructure/planner_write_repository.dart';
import 'package:forge/features/sync/application/remote_applier.dart';

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

String? _str(Object? value) =>
    value is String && value.isNotEmpty ? value : null;

int? _int(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value);
  return null;
}

bool? _bool(Object? value) {
  if (value is bool) return value;
  if (value is int) return value != 0;
  if (value is String) return value == '1' || value == 'true';
  return null;
}

String _enumOr(Object? value, Set<String> allowed, String fallback) {
  final String? c = _str(value);
  return c != null && allowed.contains(c) ? c : fallback;
}

int _max1(int v) => v < 1 ? 1 : v;
int _max0(int v) => v < 0 ? 0 : v;

// ---------------------------------------------------------------------------
// planning_period applier
// ---------------------------------------------------------------------------

/// Applies replicated `planning_period` changes.
final class PlanningPeriodApplier implements RemoteApplier {
  const PlanningPeriodApplier(this.profileId);

  final ProfileId profileId;

  static const Set<String> _kinds = <String>{'day', 'week', 'month'};

  @override
  String get entityType => 'planning_period';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    final PlannerWriteRepository repo = tx.repositories
        .resolve<PlannerWriteRepository>();

    if (change.tombstone || change.kind == SyncOperationKind.delete) {
      await repo.tombstonePeriod(
        profileId: profileId.value,
        id: change.entityId,
        deletedAtUtc: change.serverSeq.value,
      );
      return;
    }

    final Map<String, Object?> p = change.payload;
    final String? lifeAreaId = _str(p['life_area_id']);
    final String? periodKey = _str(p['period_key']);
    if (lifeAreaId == null || periodKey == null) {
      return;
    }
    // Composite FK onto `life_areas (profile_id, id)`. SQLite's OR IGNORE does not
    // cover foreign keys, so a row that outran its area raised a bare
    // SqliteException and rolled the whole page back — which, in a first-device
    // staged merge, aborts the entire bootstrap permanently because the same row is
    // replayed on every retry. Deferring lets the registry retry once a sibling
    // installs the area, exactly as the focus, notes and tasks appliers do.
    if (!await repo.lifeAreaExists(profileId.value, lifeAreaId)) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: change.entityId,
        parentDescription: 'life_area',
      );
    }
    final String kind = _enumOr(p['kind'], _kinds, 'day');
    // Day-only section repair
    String? morningPlanMd = _str(p['morning_plan_md']);
    String? dailyPlanMd = _str(p['daily_plan_md']);
    String? eveningReflectionMd = _str(p['evening_reflection_md']);
    String? eveningPromptsJson = _str(p['evening_prompts_json']);
    // Week/month-only section repair
    String? planIntentionMd = _str(p['plan_intention_md']);
    String? reflectionMd = _str(p['reflection_md']);
    if (kind != 'day') {
      morningPlanMd = null;
      dailyPlanMd = null;
      eveningReflectionMd = null;
      eveningPromptsJson = null;
    }
    if (kind == 'day') {
      planIntentionMd = null;
      reflectionMd = null;
    }
    final int stamp = change.serverSeq.value;
    await repo.upsertReplicatedPeriod(
      profileId: profileId.value,
      id: _str(p['id']) ?? change.entityId,
      lifeAreaId: lifeAreaId,
      kind: kind,
      periodKey: periodKey,
      morningPlanMd: morningPlanMd,
      dailyPlanMd: dailyPlanMd,
      eveningReflectionMd: eveningReflectionMd,
      eveningPromptsJson: eveningPromptsJson,
      planIntentionMd: planIntentionMd,
      reflectionMd: reflectionMd,
      promptVersion: _max1(_int(p['prompt_version']) ?? 1),
      revision: _max1(_int(p['revision']) ?? 1),
      nowUtc: stamp,
    );
  }
}

// ---------------------------------------------------------------------------
// planning_entry applier
// ---------------------------------------------------------------------------

/// Applies replicated `planning_entry` changes. Hard-delete on tombstone.
final class PlanningEntryApplier implements RemoteApplier {
  const PlanningEntryApplier(this.profileId);

  final ProfileId profileId;

  static const Set<String> _entityTypes = <String>{
    'task',
    'goal',
    'habit',
    'note',
  };

  static const Set<String> _roles = <String>{'planned', 'carry'};

  @override
  String get entityType => 'planning_entry';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    final PlannerWriteRepository repo = tx.repositories
        .resolve<PlannerWriteRepository>();

    if (change.tombstone || change.kind == SyncOperationKind.delete) {
      await repo.deleteReplicatedEntry(
        profileId: profileId.value,
        id: change.entityId,
      );
      return;
    }

    final Map<String, Object?> p = change.payload;
    final String? periodId = _str(p['period_id']);
    final String? entId = _str(p['entity_id']);
    if (periodId == null || entId == null) {
      return;
    }
    final String role = _enumOr(p['role'], _roles, 'planned');
    final String? carriedFromEntryId = _str(p['carried_from_entry_id']);
    // carry ↔ carried_from_entry_id not null repair
    final String? repairedCarried;
    final String repairedRole;
    if (role == 'carry' && carriedFromEntryId == null) {
      // Can't be carry without a source — demote to planned.
      repairedRole = 'planned';
      repairedCarried = null;
    } else if (role == 'planned' && carriedFromEntryId != null) {
      // planned entries must not have a carry relation.
      repairedRole = 'planned';
      repairedCarried = null;
    } else {
      repairedRole = role;
      repairedCarried = carriedFromEntryId;
    }
    final String id = _str(p['id']) ?? change.entityId;
    // Two composite FKs, neither covered by OR IGNORE: the owning period, and for
    // a carry entry the source entry it was carried from.
    if (!await repo.periodExists(profileId.value, periodId)) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: id,
        parentDescription: 'planning_period',
      );
    }
    if (repairedCarried != null &&
        !await repo.entryExists(profileId.value, repairedCarried)) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: id,
        parentDescription: 'planning_entry',
      );
    }
    await repo.upsertReplicatedEntry(
      profileId: profileId.value,
      id: id,
      periodId: periodId,
      entityType: _enumOr(p['entity_type'], _entityTypes, 'task'),
      entityId: entId,
      role: repairedRole,
      carriedFromEntryId: repairedCarried,
      rank: _str(p['rank']) ?? 'zz',
      nowUtc: change.serverSeq.value,
    );
  }
}

// ---------------------------------------------------------------------------
// planning_close_event applier
// ---------------------------------------------------------------------------

/// Applies replicated `planning_close_event` changes (immutable, INSERT OR
/// IGNORE).
final class PlanningCloseEventApplier implements RemoteApplier {
  const PlanningCloseEventApplier(this.profileId);

  final ProfileId profileId;

  @override
  String get entityType => 'planning_close_event';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    if (change.tombstone || change.kind == SyncOperationKind.delete) {
      return;
    }
    final Map<String, Object?> p = change.payload;
    final String? periodId = _str(p['period_id']);
    if (periodId == null) {
      return;
    }
    final String id = _str(p['id']) ?? change.entityId;
    final int eligibleCount = _max0(_int(p['eligible_count']) ?? 0);
    int completedCount = _max0(_int(p['completed_count']) ?? 0);
    int missedCount = _max0(_int(p['missed_count']) ?? 0);
    int carriedCount = _max0(_int(p['carried_count']) ?? 0);
    // Repair: completed <= eligible
    if (completedCount > eligibleCount) {
      completedCount = eligibleCount;
    }
    // Repair: missed <= eligible
    if (missedCount > eligibleCount) {
      missedCount = eligibleCount;
    }
    // Repair: carried <= missed
    if (carriedCount > missedCount) {
      carriedCount = missedCount;
    }
    final PlannerWriteRepository repo = tx.repositories
        .resolve<PlannerWriteRepository>();
    // The composite FK onto `planning_periods` is not covered by OR IGNORE, so a
    // close that outran its period would abort the page.
    if (!await repo.periodExists(profileId.value, periodId)) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: id,
        parentDescription: 'planning_period',
      );
    }
    await repo.insertReplicatedCloseEvent(
      profileId: profileId.value,
      id: id,
      periodId: periodId,
      closedAtUtc: _int(p['closed_at_utc']) ?? change.serverSeq.value,
      boundaryUtc: _int(p['boundary_utc']) ?? change.serverSeq.value,
      metricPolicyVersion: _max1(_int(p['metric_policy_version']) ?? 1),
      eligibleCount: eligibleCount,
      completedCount: completedCount,
      missedCount: missedCount,
      carriedCount: carriedCount,
      eligibleRootHash: _str(p['eligible_root_hash']) ?? '',
      completedRootHash: _str(p['completed_root_hash']) ?? '',
      nowUtc: change.serverSeq.value,
    );
  }
}

// ---------------------------------------------------------------------------
// planning_close_item applier
// ---------------------------------------------------------------------------

/// The producer half of [PlanningCloseItemApplier].
abstract final class PlanningCloseItemReplicationPayload {
  /// The replication payload for one captured close item.
  ///
  /// Keys are column names, matching what [PlanningCloseItemApplier] reads. The
  /// table has no `id` column — its identity is
  /// `(profile_id, close_event_id, entity_type, entity_id)` — so the applier
  /// never falls back to `change.entityId` for anything and a payload with a
  /// mis-spelled key would land as a different item rather than the same one.
  static Map<String, Object?> encode({
    required String closeEventId,
    required String entityType,
    required String entityId,
    required bool? isPlanned,
    required bool? isDue,
    required String? taskDueDate,
    required String status,
    required String? sourceEventId,
  }) => <String, Object?>{
    'close_event_id': closeEventId,
    'entity_type': entityType,
    'entity_id': entityId,
    'is_planned': isPlanned,
    'is_due': isDue,
    'task_due_date': taskDueDate,
    'status': status,
    'source_event_id': sourceEventId,
  };

  /// The outbox entity id for a close item.
  ///
  /// The row has no single-column key, and the same entity can appear once as a
  /// task and once as a habit occurrence within one close, so the composite
  /// identity has to be spelled out. A bare `entityId` would make two distinct
  /// items look like one operation on the same row.
  static String entityKey({
    required String closeEventId,
    required String entityType,
    required String entityId,
  }) => '$closeEventId/$entityType/$entityId';
}

/// Applies replicated `planning_close_item` changes (immutable, INSERT OR
/// IGNORE). Composite PK: (profile_id, close_event_id, entity_type, entity_id).
final class PlanningCloseItemApplier implements RemoteApplier {
  const PlanningCloseItemApplier(this.profileId);

  final ProfileId profileId;

  static const Set<String> _entityTypes = <String>{'task', 'habit_occurrence'};

  @override
  String get entityType => 'planning_close_item';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    if (change.tombstone || change.kind == SyncOperationKind.delete) {
      return;
    }
    final Map<String, Object?> p = change.payload;
    final String? closeEventId = _str(p['close_event_id']);
    final String? entityId = _str(p['entity_id']);
    if (closeEventId == null || entityId == null) {
      return;
    }
    final PlannerWriteRepository repo = tx.repositories
        .resolve<PlannerWriteRepository>();
    // `planning_close_items` has a composite FK onto `planning_close_events`, and
    // SQLite's OR IGNORE does not cover foreign keys, so an item that outran its
    // close event would raise and roll back the whole pull page.
    if (!await repo.closeEventExists(profileId.value, closeEventId)) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: PlanningCloseItemReplicationPayload.entityKey(
          closeEventId: closeEventId,
          entityType: _enumOr(p['entity_type'], _entityTypes, 'task'),
          entityId: entityId,
        ),
        parentDescription: 'planning_close_event',
      );
    }
    await repo.insertReplicatedCloseItem(
      profileId: profileId.value,
      closeEventId: closeEventId,
      entityType: _enumOr(p['entity_type'], _entityTypes, 'task'),
      entityId: entityId,
      isPlanned: _bool(p['is_planned']),
      isDue: _bool(p['is_due']),
      taskDueDate: _str(p['task_due_date']),
      status: _str(p['status']) ?? '',
      sourceEventId: _str(p['source_event_id']),
      nowUtc: change.serverSeq.value,
    );
  }
}

// ---------------------------------------------------------------------------
// planning_close_adjustment applier
// ---------------------------------------------------------------------------

/// Applies replicated `planning_close_adjustment` changes (append-only, INSERT
/// OR IGNORE).
final class PlanningCloseAdjustmentApplier implements RemoteApplier {
  const PlanningCloseAdjustmentApplier(this.profileId);

  final ProfileId profileId;

  static const Set<String> _kinds = <String>{
    'source_correction',
    'policy_recomputation',
  };

  @override
  String get entityType => 'planning_close_adjustment';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    if (change.tombstone || change.kind == SyncOperationKind.delete) {
      return;
    }
    final Map<String, Object?> p = change.payload;
    final String? closeEventId = _str(p['close_event_id']);
    if (closeEventId == null) {
      return;
    }
    final String id = _str(p['id']) ?? change.entityId;
    final PlannerWriteRepository repo = tx.repositories
        .resolve<PlannerWriteRepository>();
    // The composite FK onto `planning_close_events` is not covered by OR IGNORE.
    if (!await repo.closeEventExists(profileId.value, closeEventId)) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: id,
        parentDescription: 'planning_close_event',
      );
    }
    await repo.insertReplicatedAdjustment(
      profileId: profileId.value,
      id: id,
      closeEventId: closeEventId,
      kind: _enumOr(p['kind'], _kinds, 'source_correction'),
      metricPolicyVersion: _max1(_int(p['metric_policy_version']) ?? 1),
      affectedEntityType: _str(p['affected_entity_type']),
      affectedEntityId: _str(p['affected_entity_id']),
      affectedMetric: _str(p['affected_metric']),
      priorClassification: _str(p['prior_classification']),
      currentClassification: _str(p['current_classification']),
      delta: _int(p['delta']),
      derivedSummaryJson: _str(p['derived_summary_json']),
      derivedRootHash: _str(p['derived_root_hash']),
      // When the correction was appended is a fact about the originating device,
      // and adjustments are ordered by it. Restamping it with the server sequence
      // — which is what happened while the producer omitted the key — puts the
      // whole audit trail on a different, receive-order timeline.
      occurredAtUtc: _int(p['occurred_at_utc']) ?? change.serverSeq.value,
      nowUtc: change.serverSeq.value,
    );
  }
}

/// The planner feature's typed remote appliers.
List<RemoteApplier> plannerRemoteAppliers(ProfileId profileId) =>
    <RemoteApplier>[
      PlanningPeriodApplier(profileId),
      PlanningEntryApplier(profileId),
      PlanningCloseEventApplier(profileId),
      PlanningCloseItemApplier(profileId),
      PlanningCloseAdjustmentApplier(profileId),
    ];
