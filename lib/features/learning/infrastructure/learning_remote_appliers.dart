/// Typed remote appliers for the learning feature (R-LEARN-001..005,
/// R-SYNC-002, R-SYNC-003, R-SYNC-004).
///
/// `course` rows are mutable and soft-deleted; `learning_item` rows have hard
/// delete; `study_session_event` rows are append-only (INSERT OR IGNORE).
///
/// `study_session` rows are append-only in their FACTS but carry one mutable
/// projection column, `is_current`, which a correction flips on the superseded
/// version. That column is therefore not copied off the wire at all — it is
/// re-derived from `(logical_id, version)` after every insert; see
/// `LearningWriteRepository.insertReplicatedSession`.
library;

import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/learning/infrastructure/learning_write_repository.dart';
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

String _enumOr(Object? value, Set<String> allowed, String fallback) {
  final String? c = _str(value);
  return c != null && allowed.contains(c) ? c : fallback;
}

int _max1(int v) => v < 1 ? 1 : v;

// ---------------------------------------------------------------------------
// course applier
// ---------------------------------------------------------------------------

/// Applies replicated `course` changes.
final class CourseApplier implements RemoteApplier {
  const CourseApplier(this.profileId);

  final ProfileId profileId;

  static const Set<String> _resourceTypes = <String>{
    'course',
    'book',
    'playlist',
    'article',
    'other',
  };

  static const Set<String> _statuses = <String>{
    'active',
    'completed',
    'on_hold',
    'archived',
  };

  static const Set<String> _progressModes = <String>{'derived', 'manual'};

  @override
  String get entityType => 'course';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    final LearningWriteRepository repo = tx.repositories
        .resolve<LearningWriteRepository>();

    if (change.tombstone || change.kind == SyncOperationKind.delete) {
      await repo.tombstoneCourse(
        profileId: profileId.value,
        id: change.entityId,
        deletedAtUtc: change.serverSeq.value,
      );
      return;
    }

    final Map<String, Object?> p = change.payload;
    final String? lifeAreaId = _str(p['life_area_id']);
    if (lifeAreaId == null) {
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
    final String progressMode = _enumOr(
      p['progress_mode'],
      _progressModes,
      'derived',
    );
    int? manualPermille = _int(p['manual_permille']);
    if (progressMode == 'manual') {
      if (manualPermille == null) {
        manualPermille = 0;
      } else if (manualPermille < 0) {
        manualPermille = 0;
      } else if (manualPermille > 1000) {
        manualPermille = 1000;
      }
    } else {
      manualPermille = null;
    }
    final int stamp = change.serverSeq.value;
    await repo.upsertReplicatedCourse(
      profileId: profileId.value,
      id: _str(p['id']) ?? change.entityId,
      lifeAreaId: lifeAreaId,
      title: _str(p['title']) ?? '',
      resourceType: _enumOr(p['resource_type'], _resourceTypes, 'other'),
      sourceUri: _str(p['source_uri']),
      creator: _str(p['creator']),
      status: _enumOr(p['status'], _statuses, 'active'),
      progressMode: progressMode,
      manualProgressPermille: manualPermille,
      noteId: _str(p['note_id']),
      rank: _str(p['rank']) ?? 'zz',
      revision: _max1(_int(p['revision']) ?? 1),
      nowUtc: stamp,
    );
  }
}

// ---------------------------------------------------------------------------
// learning_item applier
// ---------------------------------------------------------------------------

/// Applies replicated `learning_item` changes. Hard-delete on tombstone.
final class LearningItemApplier implements RemoteApplier {
  const LearningItemApplier(this.profileId);

  final ProfileId profileId;

  static const Set<String> _itemTypes = <String>{
    'section',
    'lesson',
    'video',
    'chapter',
    'article',
    'exercise',
    'other',
  };

  @override
  String get entityType => 'learning_item';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    final LearningWriteRepository repo = tx.repositories
        .resolve<LearningWriteRepository>();

    if (change.tombstone || change.kind == SyncOperationKind.delete) {
      await repo.deleteReplicatedItem(
        profileId: profileId.value,
        id: change.entityId,
      );
      return;
    }

    final Map<String, Object?> p = change.payload;
    final String? courseId = _str(p['course_id']);
    if (courseId == null) {
      return;
    }
    final String id = _str(p['id']) ?? change.entityId;
    final String? parentId = _str(p['parent_id']);
    // parent_id != id constraint
    final String? repairedParent = parentId == id ? null : parentId;
    int? durationSec = _int(p['duration_sec']);
    if (durationSec != null && durationSec < 0) {
      durationSec = 0;
    }
    // Both composite FKs — onto `courses` and onto `learning_items` for the
    // grouping section — are outside what OR IGNORE covers, so an item that
    // outran either parent would raise and roll the whole pull page back.
    if (!await repo.courseExists(profileId.value, courseId)) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: id,
        parentDescription: 'course',
      );
    }
    if (repairedParent != null &&
        !await repo.itemExists(profileId.value, repairedParent)) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: id,
        parentDescription: 'learning_item',
      );
    }
    await repo.upsertReplicatedItem(
      profileId: profileId.value,
      id: id,
      courseId: courseId,
      parentId: repairedParent,
      title: _str(p['title']) ?? '',
      itemType: _enumOr(p['item_type'], _itemTypes, 'other'),
      sourceUri: _str(p['source_uri']),
      durationSec: durationSec,
      completedAtUtc: _int(p['completed_at_utc']),
      rank: _str(p['rank']) ?? 'zz',
      nowUtc: change.serverSeq.value,
    );
  }
}

// ---------------------------------------------------------------------------
// study_session applier
// ---------------------------------------------------------------------------

/// Applies replicated `study_session` changes (append-only, INSERT OR IGNORE).
final class StudySessionApplier implements RemoteApplier {
  const StudySessionApplier(this.profileId);

  final ProfileId profileId;

  @override
  String get entityType => 'study_session';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    if (change.tombstone || change.kind == SyncOperationKind.delete) {
      return;
    }
    final Map<String, Object?> p = change.payload;
    final String? courseId = _str(p['course_id']);
    final String? logicalId = _str(p['logical_id']);
    if (courseId == null || logicalId == null) {
      return;
    }
    final int startedAtUtc =
        _int(p['started_at_utc']) ?? change.serverSeq.value;
    int endedAtUtc = _int(p['ended_at_utc']) ?? startedAtUtc;
    // ended_at_utc >= started_at_utc repair
    if (endedAtUtc < startedAtUtc) {
      endedAtUtc = startedAtUtc;
    }
    int durationSec = _int(p['duration_sec']) ?? 0;
    if (durationSec < 0) {
      durationSec = 0;
    }
    final int version = _max1(_int(p['version']) ?? 1);
    final LearningWriteRepository repo = tx.repositories
        .resolve<LearningWriteRepository>();
    final String id = _str(p['id']) ?? change.entityId;
    final String? itemId = _str(p['item_id']);
    final String? supersedesId = _str(p['supersedes_id']);
    // `study_sessions` carries three composite FKs — course, item, and the prior
    // version it supersedes — and none is covered by OR IGNORE, so a session
    // ahead of any of them would raise and roll the whole pull page back.
    if (!await repo.courseExists(profileId.value, courseId)) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: id,
        parentDescription: 'course',
      );
    }
    if (itemId != null && !await repo.itemExists(profileId.value, itemId)) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: id,
        parentDescription: 'learning_item',
      );
    }
    if (supersedesId != null &&
        !await repo.sessionExists(profileId.value, supersedesId)) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: id,
        parentDescription: 'study_session',
      );
    }
    await repo.insertReplicatedSession(
      profileId: profileId.value,
      id: id,
      courseId: courseId,
      logicalId: logicalId,
      startedAtUtc: startedAtUtc,
      endedAtUtc: endedAtUtc,
      durationSec: durationSec,
      itemId: itemId,
      focusSessionId: _str(p['focus_session_id']),
      note: _str(p['note']),
      version: version,
      supersedesId: supersedesId,
      nowUtc: change.serverSeq.value,
    );
  }
}

// ---------------------------------------------------------------------------
// study_session_event applier
// ---------------------------------------------------------------------------

/// Applies replicated `study_session_event` changes (append-only, INSERT OR
/// IGNORE).
final class StudySessionEventApplier implements RemoteApplier {
  const StudySessionEventApplier(this.profileId);

  final ProfileId profileId;

  static const Set<String> _eventKinds = <String>{
    'logged',
    'corrected',
    'undone',
  };

  @override
  String get entityType => 'study_session_event';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    if (change.tombstone || change.kind == SyncOperationKind.delete) {
      return;
    }
    final Map<String, Object?> p = change.payload;
    final String? sessionId = _str(p['session_id']);
    final String? logicalId = _str(p['logical_id']);
    if (sessionId == null || logicalId == null) {
      return;
    }
    final LearningWriteRepository repo = tx.repositories
        .resolve<LearningWriteRepository>();
    // `study_session_events` carries a composite FK onto `study_sessions`, and
    // SQLite's OR IGNORE conflict algorithm does not cover foreign keys, so an
    // event that outran its session row would raise and roll the whole pull page
    // back instead of skipping one row.
    if (!await repo.sessionExists(profileId.value, sessionId)) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: _str(p['id']) ?? change.entityId,
        parentDescription: 'study_session',
      );
    }
    await repo.insertReplicatedSessionEvent(
      profileId: profileId.value,
      id: _str(p['id']) ?? change.entityId,
      sessionId: sessionId,
      logicalId: logicalId,
      eventKind: _enumOr(p['event_kind'], _eventKinds, 'logged'),
      payload: _str(p['payload']),
      payloadVersion: _max1(_int(p['payload_version']) ?? 1),
      occurredAtUtc: _int(p['occurred_at_utc']) ?? change.serverSeq.value,
      supersedesId: _str(p['supersedes_id']),
    );
  }
}

/// The learning feature's typed remote appliers, in parent-before-child order.
List<RemoteApplier> learningRemoteAppliers(ProfileId profileId) =>
    <RemoteApplier>[
      CourseApplier(profileId),
      LearningItemApplier(profileId),
      StudySessionApplier(profileId),
      StudySessionEventApplier(profileId),
    ];
