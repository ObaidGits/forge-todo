/// Composition seams and view state for content sealing (R-SYNC-007).
///
/// The service and gate are constructed in the composition root, so these
/// providers default to null and the pre-sealing app is unaffected.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/features/sync/application/account_sync_facade.dart';
import 'package:forge/features/sync/application/content_sealing_gate.dart';
import 'package:forge/features/sync/application/sync_content_key_service.dart';
import 'package:forge/features/sync/domain/crypto/content_seal_transition.dart';
import 'package:forge/features/sync/domain/crypto/sync_key_recovery.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_trust_disclosure.dart';
import 'package:forge/features/sync/presentation/sync_providers.dart';

/// The content key lifecycle service. Null until wired.
final Provider<SyncContentKeyService?> contentKeyServiceProvider =
    Provider<SyncContentKeyService?>((Ref ref) => null);

/// The live sealing gate shared with the sync engine. Null until wired.
final Provider<ContentSealingGate?> contentSealingGateProvider =
    Provider<ContentSealingGate?>((Ref ref) => null);

/// Whether this account has ever completed a sync.
///
/// This is the **measurement** that decides whether enabling sealing leaves
/// cleartext history behind. `lastSuccessAtUtcMicros` is a durable fact recorded by
/// the sync engine, so it answers the question directly rather than by inference:
/// an account that has never synced successfully has nothing on the server, so
/// sealing from that point covers everything.
///
/// ## Why the link state, and not "last successful sync"
///
/// `SyncStatus.lastSuccessAtUtcMicros` looks like the obvious signal and is the
/// wrong one: it is session state, set when a sync succeeds *this run*. On a fresh
/// launch it is null even for an account that has synced for months — so it would
/// answer "no history" for an account whose entire history is sitting readable on
/// the server. That is an error in the reassuring direction, which is the one that
/// matters.
///
/// The **link state** is durable across launches (it is restored during bootstrap)
/// and supports the conservative reading this needs: a device that is not linked
/// has certainly never pushed for this account, while a linked device is assumed to
/// have. A linked account that genuinely never synced is then warned unnecessarily —
/// the harmless direction of being wrong.
///
/// A build with no backend configured is `false` and provably so: it has no
/// transport at all.
final Provider<bool> accountHasSyncedBeforeProvider = Provider<bool>((Ref ref) {
  final AccountSyncFacade? sync = ref.watch(supabaseSyncServiceProvider);
  if (sync == null) {
    return false;
  }
  return sync.status.value.linkState == SyncLinkState.linked;
});

/// Where the sealing surface currently is.
enum ContentSealingStage {
  /// Sync sealing is not wired in this build.
  unavailable,

  /// Never enabled: offer to turn it on.
  off,

  /// Enabled but the key is not in memory: ask for the passphrase or code.
  locked,

  /// Enabled and unlocked.
  active,

  /// Just enabled: the recovery code is on screen and must be acknowledged.
  showingRecoveryCode,
}

/// The sealing surface's view state.
///
/// [recoveryCode] is held only while [stage] is
/// [ContentSealingStage.showingRecoveryCode] and is dropped on acknowledgement —
/// it is never persisted, because a code stored beside the wrapped blobs would not
/// be an independent second recovery path.
final class ContentSealingViewState {
  const ContentSealingViewState({
    required this.stage,
    this.recoveryCode,
    this.errorMessage,
    this.busy = false,
    this.transition = ContentSealTransition.freshAccount,
  });

  static const ContentSealingViewState unavailable = ContentSealingViewState(
    stage: ContentSealingStage.unavailable,
  );

  final ContentSealingStage stage;
  final SyncRecoveryCode? recoveryCode;
  final String? errorMessage;
  final bool busy;

  /// Whether the server's copy matches the chosen model. Drives the honest
  /// "history is still readable" warning rather than a blanket success message.
  final ContentSealTransition transition;

  /// The disclosure that matches the *effective* trust model.
  ///
  /// Deliberately keyed on [ContentSealTransition.mayClaimContentProtected] rather
  /// than on whether sealing is switched on: an account with sealed new writes and
  /// cleartext history must not be shown the sealed disclosure, because that
  /// disclosure asserts the operator cannot read the content — which is still false
  /// for everything uploaded before the switch.
  SyncTrustDisclosure get disclosure => transition.mayClaimContentProtected
      ? SyncTrustDisclosure.sealedContent
      : SyncTrustDisclosure.current;

  bool get isEnabled =>
      stage == ContentSealingStage.locked ||
      stage == ContentSealingStage.active ||
      stage == ContentSealingStage.showingRecoveryCode;

  ContentSealingViewState copyWith({
    ContentSealingStage? stage,
    SyncRecoveryCode? recoveryCode,
    String? errorMessage,
    bool? busy,
    ContentSealTransition? transition,
    bool clearRecoveryCode = false,
    bool clearError = false,
  }) => ContentSealingViewState(
    stage: stage ?? this.stage,
    recoveryCode: clearRecoveryCode
        ? null
        : (recoveryCode ?? this.recoveryCode),
    errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    busy: busy ?? this.busy,
    transition: transition ?? this.transition,
  );
}
