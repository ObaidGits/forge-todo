/// The non-blocking, discoverable sync status surface (R-SYNC-005) plus the
/// authenticated-account state machine (R-SYNC-001).
///
/// Sync status is an acceleration/observability projection: it never blocks
/// local content. It exposes pending work, last success, current error,
/// open conflicts, whether a retention/epoch reset is required, and whether a
/// manual retry is available.
library;

import 'package:forge/features/sync/domain/sync_identity.dart';

/// A stable, presentation-safe classification of the current sync error, if
/// any. Mirrors the domain failure taxonomy without leaking transport details.
enum SyncErrorKind {
  none,
  network,
  authentication,
  conflict,

  /// The device's epoch is stale or its cursor expired; a bootstrap/reset is
  /// required before further push/pull.
  retentionOrEpochReset,
  server,

  /// The backend is reachable and the account authenticated, but the Forge
  /// schema and its RPCs have not been installed on it (the migrations under
  /// `supabase/migrations/` were never applied, or the `forge` schema is not in
  /// the project's exposed-schemas list).
  ///
  /// Distinct from [unexpected] because it is not a fault: sign-in itself
  /// succeeded and the fix is a one-time server setup step the surface can name.
  configuration,
  unexpected,
}

/// The stage a running sync has reached (R-SYNC-005).
///
/// A single boolean "busy" flag cannot say whether a slow sync is uploading or
/// downloading, so a stall looks identical to progress. Naming the stage is what
/// lets the surface show movement that corresponds to real work instead of an
/// animation that spins regardless.
enum SyncPhase {
  /// Nothing is running.
  idle,

  /// Collecting the queued groups, before the first request.
  preparing,

  /// Uploading queued local changes.
  pushing,

  /// Downloading and applying remote changes.
  pulling,

  /// Settling: refreshing counts after the exchange completed.
  finishing,
}

/// Live progress of the sync currently running.
final class SyncActivity {
  const SyncActivity({
    required this.phase,
    this.pushedGroups = 0,
    this.totalGroups = 0,
    this.appliedChanges = 0,
    this.pulledPages = 0,
  });

  /// The inert activity used whenever no sync is running.
  const SyncActivity.idle()
    : phase = SyncPhase.idle,
      pushedGroups = 0,
      totalGroups = 0,
      appliedChanges = 0,
      pulledPages = 0;

  final SyncPhase phase;

  /// Groups uploaded so far in this run.
  final int pushedGroups;

  /// Groups this run set out to upload. Zero when nothing was queued.
  final int totalGroups;

  /// Remote changes applied so far in this run.
  final int appliedChanges;

  /// Pull pages consumed so far in this run.
  final int pulledPages;

  bool get isRunning => phase != SyncPhase.idle;

  /// Upload progress in `0.0..1.0`, or null when the total is not yet known.
  ///
  /// Null is meaningful: it is the signal to show an indeterminate indicator
  /// rather than a bar sitting at zero, which reads as "stuck".
  double? get pushFraction =>
      totalGroups == 0 ? null : (pushedGroups / totalGroups).clamp(0.0, 1.0);

  /// Whether a determinate indicator can be shown for the current phase. Pull
  /// length is not known in advance — the server reports `hasMore` page by page —
  /// so pulling is always indeterminate.
  bool get isDeterminate => phase == SyncPhase.pushing && totalGroups > 0;

  SyncActivity copyWith({
    SyncPhase? phase,
    int? pushedGroups,
    int? totalGroups,
    int? appliedChanges,
    int? pulledPages,
  }) => SyncActivity(
    phase: phase ?? this.phase,
    pushedGroups: pushedGroups ?? this.pushedGroups,
    totalGroups: totalGroups ?? this.totalGroups,
    appliedChanges: appliedChanges ?? this.appliedChanges,
    pulledPages: pulledPages ?? this.pulledPages,
  );
}

/// Whether the linked runtime can currently reach its configured transport.
enum SyncConnectivity { unknown, online, offline }

/// Whether the latest bounded pull proved this device reached remote head.
enum SyncInboundCompleteness { unknown, complete, incomplete }

/// Durable inbound repair state read from local cursor recovery metadata.
enum SyncRecoveryState {
  none,
  retryableGap,
  recovering,
  bootstrapRequired,
  unreadable,
}

/// The five plain-language linked states required by the sync design.
enum SyncConvergenceState {
  savingLocally,
  syncing,
  upToDate,
  offlineWillRetry,
  needsAction,
}

/// One fresh, durable read of outbound, inbound, and conflict facts.
final class SyncDurableConvergenceFacts {
  const SyncDurableConvergenceFacts({
    required this.isFresh,
    this.pendingGroupCount = 0,
    this.inFlightGroupCount = 0,
    this.failedAcknowledgementCount = 0,
    this.firstUnappliedServerSeq,
    this.recoveryState = SyncRecoveryState.none,
    this.openUserResolvableConflictCount = 0,
  }) : assert(pendingGroupCount >= 0),
       assert(inFlightGroupCount >= 0),
       assert(failedAcknowledgementCount >= 0),
       assert(openUserResolvableConflictCount >= 0);

  const SyncDurableConvergenceFacts.unknown()
    : isFresh = false,
      pendingGroupCount = 0,
      inFlightGroupCount = 0,
      failedAcknowledgementCount = 0,
      firstUnappliedServerSeq = null,
      recoveryState = SyncRecoveryState.none,
      openUserResolvableConflictCount = 0;

  static const Object _unchanged = Object();

  final bool isFresh;
  final int pendingGroupCount;
  final int inFlightGroupCount;
  final int failedAcknowledgementCount;
  final int? firstUnappliedServerSeq;
  final SyncRecoveryState recoveryState;
  final int openUserResolvableConflictCount;

  bool get hasPendingGroups => pendingGroupCount > 0;

  bool get hasInFlightGroups => inFlightGroupCount > 0;

  bool get hasFailedAcknowledgement => failedAcknowledgementCount > 0;

  bool get hasUnappliedInbound => firstUnappliedServerSeq != null;

  bool get hasRecoveryWork => recoveryState != SyncRecoveryState.none;

  bool get hasUserResolvableConflict => openUserResolvableConflictCount > 0;

  bool get hasBlockingWork =>
      hasPendingGroups ||
      hasInFlightGroups ||
      hasFailedAcknowledgement ||
      hasUnappliedInbound ||
      hasRecoveryWork ||
      hasUserResolvableConflict;

  bool get provesNoBlockingWork => isFresh && !hasBlockingWork;

  SyncDurableConvergenceFacts copyWith({
    bool? isFresh,
    int? pendingGroupCount,
    int? inFlightGroupCount,
    int? failedAcknowledgementCount,
    Object? firstUnappliedServerSeq = _unchanged,
    SyncRecoveryState? recoveryState,
    int? openUserResolvableConflictCount,
  }) => SyncDurableConvergenceFacts(
    isFresh: isFresh ?? this.isFresh,
    pendingGroupCount: pendingGroupCount ?? this.pendingGroupCount,
    inFlightGroupCount: inFlightGroupCount ?? this.inFlightGroupCount,
    failedAcknowledgementCount:
        failedAcknowledgementCount ?? this.failedAcknowledgementCount,
    firstUnappliedServerSeq: identical(firstUnappliedServerSeq, _unchanged)
        ? this.firstUnappliedServerSeq
        : firstUnappliedServerSeq as int?,
    recoveryState: recoveryState ?? this.recoveryState,
    openUserResolvableConflictCount:
        openUserResolvableConflictCount ?? this.openUserResolvableConflictCount,
  );
}

/// An immutable snapshot of sync status for the UI (R-SYNC-005).
/// Whether the live inbound channel — the socket that tells this device another
/// device changed something — is actually up.
///
/// This exists because its failure is silent by design. A live channel is pure
/// acceleration: if it never connects, sync still converges on the periodic and
/// foreground exchange, so nothing breaks and nothing complains. That is correct
/// behaviour and a terrible diagnostic, because "instant sync is enabled" and
/// "instant sync has never once worked" look identical from the outside.
///
/// The two ways it silently stays down are both server-side and neither is
/// visible from the client: Realtime can be switched off at the project level, or
/// row-level security on the change feed can refuse the subscribing role. Naming
/// the state is what lets a surface say "using periodic updates" instead of
/// implying an instant path that does not exist (the ADR-0004 rule: never claim a
/// capability that was never observed).
enum SyncLiveChannel {
  /// No attempt has resolved yet — before sign-in, or the socket is still
  /// negotiating. Never reported as a fault.
  unknown,

  /// The server confirmed the subscription. Changes on another device arrive in
  /// about a second.
  connected,

  /// No live channel. Sync still works, on the periodic and foreground schedule.
  unavailable,
}

final class SyncStatus {
  static const Object _unchanged = Object();

  const SyncStatus({
    required this.linkState,
    required this.pendingOperationCount,
    required this.openConflictCount,
    required this.error,
    this.lastSuccessAtUtcMicros,
    this.currentErrorCode,
    this.activity = const SyncActivity.idle(),
    this.durableFacts = const SyncDurableConvergenceFacts.unknown(),
    this.inboundCompleteness = SyncInboundCompleteness.unknown,
    this.connectivity = SyncConnectivity.unknown,
    this.liveChannel = SyncLiveChannel.unknown,
  });

  /// The signed-out, inert status used before any account is linked.
  factory SyncStatus.signedOut() => const SyncStatus(
    linkState: SyncLinkState.signedOut,
    pendingOperationCount: 0,
    openConflictCount: 0,
    error: SyncErrorKind.none,
  );

  final SyncLinkState linkState;

  /// Distinct local entities still waiting for durable acknowledgement.
  final int pendingOperationCount;

  final int openConflictCount;
  final SyncErrorKind error;

  /// Last instant at which a complete exchange plus fresh durable read proved
  /// convergence. Incomplete runs preserve the prior value and never set one.
  final int? lastSuccessAtUtcMicros;

  /// A stable, presentation-safe error code for the current error, or null.
  final String? currentErrorCode;

  /// Live progress of the sync currently running, or the idle activity.
  final SyncActivity activity;

  /// Fresh durable local facts used by every convergence claim.
  final SyncDurableConvergenceFacts durableFacts;

  /// Remote-head proof from the latest bounded exchange.
  final SyncInboundCompleteness inboundCompleteness;

  final SyncConnectivity connectivity;

  /// Whether the live inbound channel is up. Never affects correctness — only
  /// how quickly a change made elsewhere shows up here.
  final SyncLiveChannel liveChannel;

  /// Whether a sync is running right now.
  bool get isSyncing => activity.isRunning;

  bool get hasPending =>
      pendingOperationCount > 0 ||
      durableFacts.hasPendingGroups ||
      durableFacts.hasInFlightGroups;

  bool get hasConflicts =>
      openConflictCount > 0 || durableFacts.hasUserResolvableConflict;

  /// The only predicate allowed to support an "Up to date" claim.
  bool get isUpToDate =>
      linkState.canExchange &&
      connectivity == SyncConnectivity.online &&
      !isSyncing &&
      error == SyncErrorKind.none &&
      inboundCompleteness == SyncInboundCompleteness.complete &&
      durableFacts.provesNoBlockingWork &&
      !hasConflicts;

  /// One of the five linked convergence states, or null for authentication
  /// states that are intentionally rendered separately.
  SyncConvergenceState? get convergenceState {
    if (!linkState.canExchange) {
      return null;
    }
    if (hasConflicts || error == SyncErrorKind.conflict) {
      return SyncConvergenceState.needsAction;
    }
    if (connectivity == SyncConnectivity.offline) {
      return SyncConvergenceState.offlineWillRetry;
    }
    if (isSyncing ||
        durableFacts.hasInFlightGroups ||
        durableFacts.hasRecoveryWork) {
      return SyncConvergenceState.syncing;
    }
    if (isUpToDate) {
      return SyncConvergenceState.upToDate;
    }
    return SyncConvergenceState.savingLocally;
  }

  /// Whether a retention/epoch reset (bootstrap) is required before sync can
  /// resume (R-SYNC-005 "retention/epoch reset").
  bool get requiresReset =>
      error == SyncErrorKind.retentionOrEpochReset ||
      durableFacts.recoveryState == SyncRecoveryState.bootstrapRequired;

  /// Whether a manual retry is offered. It remains secondary recovery control,
  /// never evidence that an incomplete state is converged.
  bool get canRetry =>
      linkState.canExchange &&
      !requiresReset &&
      (error != SyncErrorKind.none ||
          hasPending ||
          durableFacts.hasFailedAcknowledgement ||
          durableFacts.hasUnappliedInbound);

  /// Applies one status projection. [successAtUtcMicros] is accepted only when
  /// every convergence predicate is true after the fresh facts are installed.
  SyncStatus projectConvergence({
    required SyncDurableConvergenceFacts durableFacts,
    required SyncInboundCompleteness inboundCompleteness,
    required SyncConnectivity connectivity,
    required SyncActivity activity,
    required int pendingOperationCount,
    required SyncErrorKind error,
    required String? currentErrorCode,
    int? successAtUtcMicros,
  }) {
    final SyncStatus projected = copyWith(
      pendingOperationCount: pendingOperationCount,
      openConflictCount: durableFacts.openUserResolvableConflictCount,
      error: error,
      currentErrorCode: currentErrorCode,
      activity: activity,
      durableFacts: durableFacts,
      inboundCompleteness: inboundCompleteness,
      connectivity: connectivity,
    );
    if (!projected.isUpToDate || successAtUtcMicros == null) {
      return projected;
    }
    return projected.copyWith(lastSuccessAtUtcMicros: successAtUtcMicros);
  }

  SyncStatus copyWith({
    SyncLinkState? linkState,
    int? pendingOperationCount,
    int? openConflictCount,
    SyncErrorKind? error,
    Object? lastSuccessAtUtcMicros = _unchanged,
    Object? currentErrorCode = _unchanged,
    SyncActivity? activity,
    SyncDurableConvergenceFacts? durableFacts,
    SyncInboundCompleteness? inboundCompleteness,
    SyncConnectivity? connectivity,
    SyncLiveChannel? liveChannel,
  }) => SyncStatus(
    linkState: linkState ?? this.linkState,
    pendingOperationCount: pendingOperationCount ?? this.pendingOperationCount,
    openConflictCount: openConflictCount ?? this.openConflictCount,
    error: error ?? this.error,
    lastSuccessAtUtcMicros: identical(lastSuccessAtUtcMicros, _unchanged)
        ? this.lastSuccessAtUtcMicros
        : lastSuccessAtUtcMicros as int?,
    currentErrorCode: identical(currentErrorCode, _unchanged)
        ? this.currentErrorCode
        : currentErrorCode as String?,
    activity: activity ?? this.activity,
    durableFacts: durableFacts ?? this.durableFacts,
    inboundCompleteness: inboundCompleteness ?? this.inboundCompleteness,
    connectivity: connectivity ?? this.connectivity,
    liveChannel: liveChannel ?? this.liveChannel,
  );
}
