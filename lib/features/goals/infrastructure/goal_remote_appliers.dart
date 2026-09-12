/// Typed remote appliers for the goals feature (R-GOAL-001, R-GOAL-007,
/// R-SYNC-002, R-SYNC-003, R-SYNC-004).
///
/// `goal` rows are mutable and soft-deleted. `milestone` rows are mutable and
/// soft-deleted. Both appliers are idempotent and last-writer-wins.
library;

import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/goals/infrastructure/goal_write_repository.dart';
import 'package:forge/features/goals/infrastructure/roadmap_write_repository.dart';
import 'package:forge/features/sync/application/remote_applier.dart';

// ---------------------------------------------------------------------------
// goal codec
// ---------------------------------------------------------------------------

/// Decoded `goal` wire fields.
final class GoalReplicationRow {
  const GoalReplicationRow({
    required this.id,
    required this.lifeAreaId,
    required this.title,
    required this.outcomeMd,
    required this.status,
    required this.targetDate,
    required this.progressMode,
    required this.manualProgress,
    required this.noteId,
    required this.archivedAtUtc,
    required this.rank,
    required this.revision,
  });

  final String id;
  final String lifeAreaId;
  final String title;
  final String? outcomeMd;
  final String status;
  final String? targetDate;
  final String progressMode;
  final double? manualProgress;
  final String? noteId;
  final int? archivedAtUtc;
  final String rank;
  final int revision;
}

/// Reads and repairs replicated `goal` payloads.
abstract final class GoalReplicationPayload {
  static const Set<String> _statuses = <String>{
    'active',
    'on_hold',
    'achieved',
    'abandoned',
  };

  static const Set<String> _progressModes = <String>{'manual', 'derived'};

  static GoalReplicationRow? from(
    Map<String, Object?> payload,
    String fallbackId,
  ) {
    final String id = _str(payload['id']) ?? fallbackId;
    final String? lifeAreaId = _str(payload['life_area_id']);
    if (lifeAreaId == null) {
      return null;
    }
    final String progressMode = _enumOr(
      payload['progress_mode'],
      _progressModes,
      'derived',
    );
    double? manualProgress = _double(payload['manual_progress']);
    // Repair cross-field: manual → value 0..1 required; derived → null
    if (progressMode == 'manual') {
      if (manualProgress == null) {
        manualProgress = 0.0;
      } else if (manualProgress < 0.0) {
        manualProgress = 0.0;
      } else if (manualProgress > 1.0) {
        manualProgress = 1.0;
      }
    } else {
      manualProgress = null;
    }
    return GoalReplicationRow(
      id: id,
      lifeAreaId: lifeAreaId,
      title: _str(payload['title']) ?? '',
      outcomeMd: _str(payload['outcome_md']),
      status: _enumOr(payload['status'], _statuses, 'active'),
      targetDate: _str(payload['target_date']),
      progressMode: progressMode,
      manualProgress: manualProgress,
      noteId: _str(payload['note_id']),
      archivedAtUtc: _int(payload['archived_at_utc']),
      rank: _str(payload['rank']) ?? 'zz',
      revision: _max1(_int(payload['revision']) ?? 1),
    );
  }

  static String _enumOr(Object? value, Set<String> allowed, String fallback) {
    final String? c = _str(value);
    return c != null && allowed.contains(c) ? c : fallback;
  }

  static String? _str(Object? value) =>
      value is String && value.isNotEmpty ? value : null;

  static int? _int(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  static double? _double(Object? value) {
    if (value is double) return value;
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value);
    return null;
  }

  static int _max1(int v) => v < 1 ? 1 : v;
}

// ---------------------------------------------------------------------------
// milestone codec
// ---------------------------------------------------------------------------

/// Decoded `milestone` wire fields.
final class MilestoneReplicationRow {
  const MilestoneReplicationRow({
    required this.id,
    required this.goalId,
    required this.title,
    required this.targetDate,
    required this.completedAtUtc,
    required this.rank,
    required this.revision,
  });

  final String id;
  final String goalId;
  final String title;
  final String? targetDate;
  final int? completedAtUtc;
  final String rank;
  final int revision;
}

/// Reads replicated `milestone` payloads.
abstract final class MilestoneReplicationPayload {
  static MilestoneReplicationRow? from(
    Map<String, Object?> payload,
    String fallbackId,
  ) {
    final String id = _str(payload['id']) ?? fallbackId;
    final String? goalId = _str(payload['goal_id']);
    if (goalId == null) {
      return null;
    }
    return MilestoneReplicationRow(
      id: id,
      goalId: goalId,
      title: _str(payload['title']) ?? '',
      targetDate: _str(payload['target_date']),
      completedAtUtc: _int(payload['completed_at_utc']),
      rank: _str(payload['rank']) ?? 'zz',
      revision: _max1(_int(payload['revision']) ?? 1),
    );
  }

  static String? _str(Object? value) =>
      value is String && value.isNotEmpty ? value : null;

  static int? _int(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  static int _max1(int v) => v < 1 ? 1 : v;
}

// ---------------------------------------------------------------------------
// Appliers
// ---------------------------------------------------------------------------

/// Applies replicated `goal` changes.
final class GoalApplier implements RemoteApplier {
  const GoalApplier(this.profileId);

  final ProfileId profileId;

  @override
  String get entityType => 'goal';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    final GoalWriteRepository repo = tx.repositories
        .resolve<GoalWriteRepository>();

    if (change.tombstone || change.kind == SyncOperationKind.delete) {
      await repo.tombstoneReplicated(
        profileId: profileId.value,
        id: change.entityId,
        deletedAtUtc: change.serverSeq.value,
      );
      return;
    }

    final GoalReplicationRow? row = GoalReplicationPayload.from(
      change.payload,
      change.entityId,
    );
    if (row == null) {
      return;
    }
    // Composite FK onto `life_areas (profile_id, id)`; OR IGNORE does not cover
    // foreign keys, so an unguarded write rolled the whole page back and aborted a
    // first-device staged merge permanently. Defer instead.
    if (!await repo.lifeAreaExists(profileId.value, row.lifeAreaId)) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: change.entityId,
        parentDescription: 'life_area',
      );
    }
    final int stamp = change.serverSeq.value;
    await repo.upsertReplicated(
      profileId: profileId.value,
      id: row.id,
      lifeAreaId: row.lifeAreaId,
      title: row.title,
      outcomeMd: row.outcomeMd,
      status: row.status,
      targetDate: row.targetDate,
      progressMode: row.progressMode,
      manualProgress: row.manualProgress,
      noteId: row.noteId,
      archivedAtUtc: row.archivedAtUtc,
      rank: row.rank,
      revision: row.revision,
      nowUtc: stamp,
    );
  }
}

/// Applies replicated `milestone` changes.
final class MilestoneApplier implements RemoteApplier {
  const MilestoneApplier(this.profileId);

  final ProfileId profileId;

  @override
  String get entityType => 'milestone';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    final GoalWriteRepository repo = tx.repositories
        .resolve<GoalWriteRepository>();

    if (change.tombstone || change.kind == SyncOperationKind.delete) {
      await repo.tombstoneMilestone(
        profileId: profileId.value,
        id: change.entityId,
        deletedAtUtc: change.serverSeq.value,
      );
      return;
    }

    final MilestoneReplicationRow? row = MilestoneReplicationPayload.from(
      change.payload,
      change.entityId,
    );
    if (row == null) {
      return;
    }
    await repo.upsertReplicatedMilestone(
      profileId: profileId.value,
      id: row.id,
      goalId: row.goalId,
      title: row.title,
      targetDate: row.targetDate,
      completedAtUtc: row.completedAtUtc,
      rank: row.rank,
      revision: row.revision,
      nowUtc: change.serverSeq.value,
    );
  }
}

/// The goals feature's typed remote appliers.
List<RemoteApplier> goalRemoteAppliers(ProfileId profileId) => <RemoteApplier>[
  GoalApplier(profileId),
  MilestoneApplier(profileId),
  RoadmapApplier(profileId),
  RoadmapSectionApplier(profileId),
  RoadmapTopicApplier(profileId),
  ChecklistItemApplier(profileId),
];

// ---------------------------------------------------------------------------
// roadmap appliers
// ---------------------------------------------------------------------------

bool _isDelete(RemoteChange change) =>
    change.tombstone || change.kind == SyncOperationKind.delete;

int _stamp(RemoteChange c) => c.serverSeq.value;

String? _str(Object? v) => v is String && v.isNotEmpty ? v : null;
int? _int(Object? v) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v);
  return null;
}

double _double(Object? v, double fallback) {
  if (v is num) return v.toDouble();
  if (v is String) {
    final double? d = double.tryParse(v);
    if (d != null) return d;
  }
  return fallback;
}

const Set<String> _roadmapStatuses = <String>{
  'active',
  'completed',
  'archived',
};

// Must match `roadmap_topics.status` exactly. An earlier version admitted
// `on_hold` — which the table's CHECK rejects, so a topic in that state raised
// and aborted the whole pull page — and omitted `archived`/`cancelled`, silently
// reopening topics the user had abandoned and putting them back into the derived
// progress denominator.
const Set<String> _topicStatuses = <String>{
  'open',
  'in_progress',
  'completed',
  'archived',
  'cancelled',
};

/// `revision >= 1` is a CHECK on all four roadmap tables, and every writer is a
/// plain INSERT ... ON CONFLICT rather than INSERT OR IGNORE, so an unclamped
/// zero raises and aborts the page instead of skipping one row.
int _revision(Object? v) {
  final int r = _int(v) ?? 1;
  return r < 1 ? 1 : r;
}

String _enumOr(Object? v, Set<String> allowed, String fallback) {
  final String? s = _str(v);
  return s != null && allowed.contains(s) ? s : fallback;
}

/// Applies replicated `roadmap` changes.
final class RoadmapApplier implements RemoteApplier {
  const RoadmapApplier(this.profileId);
  final ProfileId profileId;

  @override
  String get entityType => 'roadmap';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    final RoadmapWriteRepository repo = tx.repositories
        .resolve<RoadmapWriteRepository>();
    if (_isDelete(change)) {
      await repo.tombstoneReplicatedRoadmap(
        profileId: profileId.value,
        id: change.entityId,
        deletedAtUtc: _stamp(change),
      );
      return;
    }
    final Map<String, Object?> p = change.payload;
    final String? goalId = _str(p['goal_id']);
    if (goalId == null) return;
    await repo.upsertReplicatedRoadmap(
      profileId: profileId.value,
      id: change.entityId,
      goalId: goalId,
      title: _str(p['title']) ?? '',
      status: _enumOr(p['status'], _roadmapStatuses, 'active'),
      targetDate: _str(p['target_date']),
      revision: _revision(p['revision']),
      nowUtc: _stamp(change),
    );
  }
}

/// Applies replicated `roadmap_section` changes.
final class RoadmapSectionApplier implements RemoteApplier {
  const RoadmapSectionApplier(this.profileId);
  final ProfileId profileId;

  @override
  String get entityType => 'roadmap_section';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    final RoadmapWriteRepository repo = tx.repositories
        .resolve<RoadmapWriteRepository>();
    if (_isDelete(change)) {
      await repo.tombstoneReplicatedSection(
        profileId: profileId.value,
        id: change.entityId,
        deletedAtUtc: _stamp(change),
      );
      return;
    }
    final Map<String, Object?> p = change.payload;
    final String? roadmapId = _str(p['roadmap_id']);
    if (roadmapId == null) return;
    await repo.upsertReplicatedSection(
      profileId: profileId.value,
      id: change.entityId,
      roadmapId: roadmapId,
      title: _str(p['title']) ?? '',
      rank: _str(p['rank']) ?? 'zz',
      revision: _revision(p['revision']),
      nowUtc: _stamp(change),
    );
  }
}

/// Applies replicated `roadmap_topic` changes.
final class RoadmapTopicApplier implements RemoteApplier {
  const RoadmapTopicApplier(this.profileId);
  final ProfileId profileId;

  @override
  String get entityType => 'roadmap_topic';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    final RoadmapWriteRepository repo = tx.repositories
        .resolve<RoadmapWriteRepository>();
    if (_isDelete(change)) {
      await repo.tombstoneReplicatedTopic(
        profileId: profileId.value,
        id: change.entityId,
        deletedAtUtc: _stamp(change),
      );
      return;
    }
    final Map<String, Object?> p = change.payload;
    final String? sectionId = _str(p['section_id']);
    if (sectionId == null) return;
    // A topic is the only weighted progress leaf, and the table requires a
    // nonnegative weight and a nonnegative estimate. A negative value would
    // raise, so it is floored: a negative contribution to a progress ratio has
    // no meaning the user could have intended.
    final double weight = _double(p['weight'], 1.0);
    final int? estimateSec = _int(p['estimate_sec']);
    await repo.upsertReplicatedTopic(
      profileId: profileId.value,
      id: change.entityId,
      sectionId: sectionId,
      title: _str(p['title']) ?? '',
      status: _enumOr(p['status'], _topicStatuses, 'open'),
      weight: weight < 0 ? 0 : weight,
      estimateSec: estimateSec == null || estimateSec < 0 ? null : estimateSec,
      noteId: _str(p['note_id']),
      completedAtUtc: _int(p['completed_at_utc']),
      rank: _str(p['rank']) ?? 'zz',
      revision: _revision(p['revision']),
      nowUtc: _stamp(change),
    );
  }
}

/// Applies replicated `checklist_item` changes.
final class ChecklistItemApplier implements RemoteApplier {
  const ChecklistItemApplier(this.profileId);
  final ProfileId profileId;

  @override
  String get entityType => 'checklist_item';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    final RoadmapWriteRepository repo = tx.repositories
        .resolve<RoadmapWriteRepository>();
    if (_isDelete(change)) {
      await repo.tombstoneReplicatedChecklistItem(
        profileId: profileId.value,
        id: change.entityId,
        deletedAtUtc: _stamp(change),
      );
      return;
    }
    final Map<String, Object?> p = change.payload;
    final String? topicId = _str(p['roadmap_topic_id']);
    if (topicId == null) return;
    await repo.upsertReplicatedChecklistItem(
      profileId: profileId.value,
      id: change.entityId,
      topicId: topicId,
      text: _str(p['text']) ?? '',
      checkedAtUtc: _int(p['checked_at_utc']),
      rank: _str(p['rank']) ?? 'zz',
      revision: _revision(p['revision']),
      nowUtc: _stamp(change),
    );
  }
}
