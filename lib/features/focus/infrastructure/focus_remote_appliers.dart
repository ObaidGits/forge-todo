/// Typed remote appliers for the focus feature (R-FOCUS-001..006,
/// R-SYNC-002, R-SYNC-003, R-SYNC-004).
///
/// Two entities, and the difference matters: `focus_sessions` is the mutable
/// status/duration projection (upsert, last-writer-wins), while `focus_events` is
/// the append-only lifecycle log (INSERT OR IGNORE).
///
/// The session applier exists because for a long time nothing could apply a
/// session at all. `focus_session` was not a replicated type, so pushing one
/// failed the manifest check on every attempt; restamping the producer's payload
/// `focus_event` got it past that check and straight into this file's event
/// applier, which requires `session_id` and returned early without it. Sessions
/// were dropped in silence. Both halves — the manifest entry and this applier —
/// are needed for the session payload to land.
library;

import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/focus/infrastructure/focus_write_repository.dart';
import 'package:forge/features/sync/application/remote_applier.dart';

// ---------------------------------------------------------------------------
// focus_session applier
// ---------------------------------------------------------------------------

/// Applies replicated `focus_session` changes.
///
/// The payload is repaired to satisfy the table's CHECK constraints before it is
/// written. Every one of these would otherwise be rejected by SQLite and abort
/// the entire pull page, taking unrelated entities on that page with it.
final class FocusSessionApplier implements RemoteApplier {
  const FocusSessionApplier(this.profileId);

  final ProfileId profileId;

  static const Set<String> _modes = <String>{'count_up', 'interval'};
  static const Set<String> _statuses = <String>{
    'running',
    'paused',
    'completed',
    'cancelled',
  };
  static const Set<String> _linkTypes = <String>{
    'task',
    'course',
    'goal',
    'habit',
  };

  @override
  String get entityType => 'focus_session';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    final FocusWriteRepository repo = tx.repositories
        .resolve<FocusWriteRepository>();

    if (change.tombstone || change.kind == SyncOperationKind.delete) {
      await repo.tombstoneReplicatedSession(
        profileId: profileId.value,
        id: change.entityId,
        deletedAtUtc: change.serverSeq.value,
      );
      return;
    }

    final Map<String, Object?> p = change.payload;
    final String? lifeAreaId = _str(p['life_area_id']);
    if (lifeAreaId == null) {
      // `life_area_id` is NOT NULL and foreign-keyed: a payload without one
      // identifies no valid row. Skipped rather than thrown so one malformed
      // change cannot abort a page carrying unrelated entities.
      return;
    }
    if (!await repo.lifeAreaExists(profileId.value, lifeAreaId)) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: change.entityId,
        parentDescription: 'life_area',
      );
    }

    final String mode = _enumOr(p['mode'], _modes, 'count_up');
    final int? planned = _int(p['planned_duration_sec']);
    // An interval session carries a positive planned duration and a count-up
    // session carries none. A payload that disagrees is made self-consistent by
    // trusting the DURATION, since that is the number the user chose: a positive
    // duration means interval, its absence means count-up.
    final bool interval = mode == 'interval' && planned != null && planned > 0;
    // A link is all-or-nothing: both columns present or both absent.
    final String? linkType = _str(p['link_target_type']);
    final String? linkId = _str(p['link_target_id']);
    final bool linked =
        linkType != null && linkId != null && _linkTypes.contains(linkType);

    final String status = _enumOr(p['status'], _statuses, 'completed');
    final int accumulated = _int(p['accumulated_duration_sec']) ?? 0;
    // `ended_at_utc` must be present for a finished session and absent for a
    // live one, or the visible state and the timestamp contradict each other.
    final bool finished = status == 'completed' || status == 'cancelled';
    final int startedAtUtc =
        _int(p['started_at_utc']) ?? change.serverSeq.value;
    final int? endedAtUtc = finished
        ? (_int(p['ended_at_utc']) ?? startedAtUtc)
        : null;

    await repo.upsertReplicatedSession(
      profileId: profileId.value,
      id: change.entityId,
      lifeAreaId: lifeAreaId,
      linkTargetType: linked ? linkType : null,
      linkTargetId: linked ? linkId : null,
      mode: interval ? 'interval' : 'count_up',
      preset: _str(p['preset']),
      plannedDurationSec: interval ? planned : null,
      status: status,
      // The column rejects a negative accumulation.
      accumulatedDurationSec: accumulated < 0 ? 0 : accumulated,
      startedAtUtc: startedAtUtc,
      endedAtUtc: endedAtUtc,
      revision: _max1(_int(p['revision']) ?? 1),
      // The server sequence, so two devices hold identical rows and a replay
      // changes nothing.
      nowUtc: change.serverSeq.value,
    );
  }
}

// ---------------------------------------------------------------------------
// focus_event applier
// ---------------------------------------------------------------------------

/// Applies replicated `focus_event` changes (append-only, INSERT OR IGNORE).
final class FocusEventApplier implements RemoteApplier {
  const FocusEventApplier(this.profileId);

  final ProfileId profileId;

  static const Set<String> _eventKinds = <String>{
    'started',
    'paused',
    'resumed',
    'ended',
    'cancelled',
    'corrected',
    'undone',
  };

  @override
  String get entityType => 'focus_event';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    if (change.tombstone || change.kind == SyncOperationKind.delete) {
      return;
    }
    final Map<String, Object?> p = change.payload;
    final String? sessionId = _str(p['session_id']);
    if (sessionId == null) {
      return;
    }
    final FocusWriteRepository repo = tx.repositories
        .resolve<FocusWriteRepository>();
    await repo.insertReplicatedEvent(
      profileId: profileId.value,
      id: _str(p['id']) ?? change.entityId,
      sessionId: sessionId,
      eventKind: _enumOr(p['event_kind'], _eventKinds, 'started'),
      occurredAtUtc: _int(p['occurred_at_utc']) ?? change.serverSeq.value,
      payloadVersion: _max1(_int(p['payload_version']) ?? 1),
      payload: _str(p['payload']),
      supersedesId: _str(p['supersedes_id']),
    );
  }
}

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

/// The focus feature's typed remote appliers, in parent-before-child order:
/// an event's composite foreign key points at its session.
List<RemoteApplier> focusRemoteAppliers(ProfileId profileId) => <RemoteApplier>[
  FocusSessionApplier(profileId),
  FocusEventApplier(profileId),
];
