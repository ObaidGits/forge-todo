/// The plain-language vocabulary for the five linked convergence states
/// (bugfix clauses 1.14, 2.7; design "Truthful Status and Plain-Language UI").
///
/// A linked account may say only one of these five things. The old headline was
/// derived from the *link* state and said "Linked" or "Linked · needs
/// attention", which is neither honest about what sync is doing nor actionable:
/// a repairable internal failure and a genuine semantic conflict produced the
/// same sentence. The domain decides which state holds
/// (`SyncStatus.convergenceState`); this file only names it.
///
/// The strings live here as presentation constants so the surface has one seam.
/// Their localized counterparts are proposed as the `syncState*` message keys
/// named on each constant; swapping a constant for its `AppLocalizations`
/// getter is a one-line change per state and needs no other edit.
///
/// Requirements: 1.14, 2.7, 2.14, 3.7. Canonical: R-GEN-001, R-HOME-005,
/// R-SYNC-005, NFR-UX-001. Task 3.11.
library;

import 'package:forge/features/sync/domain/sync_state.dart';

abstract final class SyncConvergenceLabels {
  /// A local commit or enqueue is settling. Proposed key `syncStateSavingLocally`.
  static const String savingLocally = 'Saving locally';

  /// A bounded exchange or inbound repair is active. Proposed key
  /// `syncStateSyncing`.
  static const String syncing = 'Syncing';

  /// Nothing eligible is pending, in flight, unapplied, reset, or unacknowledged.
  /// Proposed key `syncStateUpToDate`.
  static const String upToDate = 'Up to date';

  /// Local work is safe and automatic retry is pending. Proposed key
  /// `syncStateOfflineWillRetry`.
  static const String offlineWillRetry = 'Offline—will retry';

  /// Reserved for a genuine user-resolvable semantic conflict or an
  /// account-identity ambiguity. Proposed key `syncStateNeedsAction`.
  static const String needsAction = 'Needs action';

  /// The headline for [state].
  static String of(SyncConvergenceState state) => switch (state) {
    SyncConvergenceState.savingLocally => savingLocally,
    SyncConvergenceState.syncing => syncing,
    SyncConvergenceState.upToDate => upToDate,
    SyncConvergenceState.offlineWillRetry => offlineWillRetry,
    SyncConvergenceState.needsAction => needsAction,
  };
}
