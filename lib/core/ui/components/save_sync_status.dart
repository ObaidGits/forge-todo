/// The shared save/sync status presentation contract for the Tranche A
/// surfaces (`UXR-FBK-001`, `UXR-FBK-002`, `UXR-A11Y-005`).
///
/// This is the single, consistent view model every migrated surface uses to
/// surface save + sync feedback. It deliberately keeps **local save state**
/// (the device source of truth) and **remote sync state** (cloud replication)
/// on two separate axes so the UI can present them distinctly and never imply
/// that a failed sync lost local work (`UXR-FBK-002`).
///
/// The mapping to [StatusIndicatorViewState] centralizes the feedback
/// hierarchy: routine states (saved / unsaved / saving / local-only / pending /
/// synced) map to the quiet [StatusKind]s that [StatusIndicator] renders
/// **without** a live region, while only the non-routine failure and conflict
/// states break the silence with a single polite announcement (`UXR-FBK-001`,
/// `UXR-A11Y-005`). Because [StatusIndicator] derives its live-region flag from
/// [StatusIndicatorViewState.isRoutine], the "routine save/sync churn never
/// enters a live region" invariant holds for every surface that renders through
/// this contract.
///
/// It is presentation-only: it holds no controllers, performs no side effects,
/// and receives already-localized strings from the route/controller layer.
library;

import 'package:flutter/foundation.dart';
import 'package:forge/core/ui/components/status_indicator.dart';

/// The local (on-device) save state — the canonical source of truth, presented
/// distinctly from any remote sync state (`UXR-FBK-002`).
enum LocalSaveState {
  /// All edits are committed to the local store; nothing is pending.
  saved,

  /// The editor holds uncommitted edits (dirty) not yet flushed.
  dirty,

  /// An edit is actively being written/journaled.
  saving,

  /// The record changed underneath the editor; both copies are preserved.
  conflict,

  /// A local save failed; the entered text is retained and Retry is offered.
  failed,
}

/// The remote sync state — always additive to, and never a substitute for, the
/// local source of truth (`UXR-FBK-002`).
enum RemoteSyncState {
  /// No sync is configured; work is local canonical projection only.
  localOnly,

  /// A local change is queued/pending remote sync.
  pending,

  /// The last sync completed successfully.
  synced,

  /// A remote sync attempt failed; local work remains safe.
  error,

  /// A sync conflict needs resolution; no copy has been overwritten.
  conflict,
}

/// Already-localized strings for the five [LocalSaveState] presentations
/// (`UXR-LOC-001`). The controller/route layer supplies these.
@immutable
final class LocalSaveStatusStrings {
  const LocalSaveStatusStrings({
    required this.saved,
    required this.dirty,
    required this.saving,
    required this.conflict,
    required this.failed,
    this.resolveAction,
    this.retryAction,
  });

  /// Label for [LocalSaveState.saved] (e.g. "Saved").
  final String saved;

  /// Label for [LocalSaveState.dirty] (e.g. "Unsaved changes").
  final String dirty;

  /// Label for [LocalSaveState.saving] (e.g. "Saving…").
  final String saving;

  /// Label for [LocalSaveState.conflict] (e.g. "Editing conflict").
  final String conflict;

  /// Label for [LocalSaveState.failed] (e.g. "Couldn't save").
  final String failed;

  /// Detail-action label offered on the conflict state (e.g. "Resolve").
  final String? resolveAction;

  /// Detail-action label offered on the failure state (e.g. "Retry").
  final String? retryAction;
}

/// Already-localized strings for the [RemoteSyncState] presentations
/// (`UXR-LOC-001`).
@immutable
final class RemoteSyncStatusStrings {
  const RemoteSyncStatusStrings({
    required this.localOnly,
    required this.pending,
    required this.synced,
    required this.error,
    required this.conflict,
    this.detailAction,
  });

  /// Label for [RemoteSyncState.localOnly] (e.g. "Saved on this device").
  final String localOnly;

  /// Label for [RemoteSyncState.pending] (e.g. "Saved on this device, sync
  /// pending").
  final String pending;

  /// Label for [RemoteSyncState.synced] (e.g. "Synced").
  final String synced;

  /// Label for [RemoteSyncState.error] (e.g. "Sync needs attention").
  final String error;

  /// Label for [RemoteSyncState.conflict] (e.g. "Sync conflict").
  final String conflict;

  /// Detail-action label offered on the non-routine sync states (e.g. "View
  /// details" / "Resolve").
  final String? detailAction;
}

/// Maps a [LocalSaveState] to the quiet/announcing [StatusIndicatorViewState]
/// the shared [StatusIndicator] renders.
///
/// The routine states map to silent [StatusKind]s; only [LocalSaveState.failed]
/// and [LocalSaveState.conflict] map to announcing kinds and carry a detail
/// action (`UXR-FBK-001`, `UXR-A11Y-005`).
StatusIndicatorViewState localSaveStatusViewState(
  LocalSaveState state,
  LocalSaveStatusStrings strings,
) {
  return switch (state) {
    LocalSaveState.saved => StatusIndicatorViewState(
      kind: StatusKind.localSaved,
      label: strings.saved,
    ),
    LocalSaveState.dirty => StatusIndicatorViewState(
      kind: StatusKind.pending,
      label: strings.dirty,
    ),
    LocalSaveState.saving => StatusIndicatorViewState(
      kind: StatusKind.pending,
      label: strings.saving,
    ),
    LocalSaveState.conflict => StatusIndicatorViewState(
      kind: StatusKind.conflict,
      label: strings.conflict,
      detailActionLabel: strings.resolveAction,
    ),
    LocalSaveState.failed => StatusIndicatorViewState(
      kind: StatusKind.syncError,
      label: strings.failed,
      detailActionLabel: strings.retryAction,
    ),
  };
}

/// Maps a [RemoteSyncState] to the quiet/announcing [StatusIndicatorViewState]
/// the shared [StatusIndicator] renders.
///
/// The routine states (local-only / pending / synced) map to silent
/// [StatusKind]s; only [RemoteSyncState.error] and [RemoteSyncState.conflict]
/// announce (`UXR-FBK-001`, `UXR-A11Y-005`). An optional [pendingCount] surfaces
/// the queued-operation count without changing the routine silence.
StatusIndicatorViewState remoteSyncStatusViewState(
  RemoteSyncState state,
  RemoteSyncStatusStrings strings, {
  int? pendingCount,
}) {
  return switch (state) {
    RemoteSyncState.localOnly => StatusIndicatorViewState(
      kind: StatusKind.localSaved,
      label: strings.localOnly,
    ),
    RemoteSyncState.pending => StatusIndicatorViewState(
      kind: StatusKind.pending,
      label: strings.pending,
      count: pendingCount,
    ),
    RemoteSyncState.synced => StatusIndicatorViewState(
      kind: StatusKind.localSaved,
      label: strings.synced,
    ),
    RemoteSyncState.error => StatusIndicatorViewState(
      kind: StatusKind.syncError,
      label: strings.error,
      detailActionLabel: strings.detailAction,
    ),
    RemoteSyncState.conflict => StatusIndicatorViewState(
      kind: StatusKind.conflict,
      label: strings.conflict,
      detailActionLabel: strings.detailAction,
    ),
  };
}

/// A small callback-backed [StatusIndicatorIntents] so surfaces can wire the
/// detail/retry actions without each declaring a bespoke intents class. Unset
/// callbacks are no-ops, matching the quiet routine states that expose no
/// action.
final class CallbackStatusIndicatorIntents implements StatusIndicatorIntents {
  const CallbackStatusIndicatorIntents({this.onDetails, this.onRetry});

  /// Invoked when the user opens the detail for [StatusIndicatorIntents].
  final void Function(StatusKind kind)? onDetails;

  /// Invoked when the user asks to retry the failed operation.
  final void Function(StatusKind kind)? onRetry;

  @override
  void detailsRequested(StatusKind kind) => onDetails?.call(kind);

  @override
  void retryRequested(StatusKind kind) => onRetry?.call(kind);
}
