/// Drives the content sealing surface (R-SYNC-007).
///
/// Every operation funnels through [_run], which serialises work behind a busy
/// flag. Argon2id at production cost takes real time, so without that a second tap
/// would start a concurrent derivation and the two could resolve out of order —
/// leaving the surface claiming unlocked while the gate holds the other key.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/sync/application/content_sealing_gate.dart';
import 'package:forge/features/sync/application/sync_content_key_service.dart';
import 'package:forge/features/sync/domain/crypto/content_seal_transition.dart';
import 'package:forge/features/sync/domain/crypto/sync_content_cipher.dart';
import 'package:forge/features/sync/domain/crypto/sync_key_recovery.dart';
import 'package:forge/features/sync/presentation/content_sealing_providers.dart';

/// The sealing surface controller.
final AsyncNotifierProvider<ContentSealingController, ContentSealingViewState>
contentSealingControllerProvider =
    AsyncNotifierProvider<ContentSealingController, ContentSealingViewState>(
      ContentSealingController.new,
    );

final class ContentSealingController
    extends AsyncNotifier<ContentSealingViewState> {
  SyncContentKeyService? _service;
  ContentSealingGate? _gate;

  @override
  Future<ContentSealingViewState> build() async {
    _service = ref.watch(contentKeyServiceProvider);
    _gate = ref.watch(contentSealingGateProvider);
    final SyncContentKeyService? service = _service;
    final ContentSealingGate? gate = _gate;
    if (service == null || gate == null) {
      return ContentSealingViewState.unavailable;
    }
    if (!await service.isEnabled) {
      // A device that has never sealed may still be joining an account that has.
      // Adopting the published set is what lets the recovery code work here at all.
      final bool adopted = await service.adoptPublishedEnvelopes();
      if (!adopted) {
        return const ContentSealingViewState(stage: ContentSealingStage.off);
      }
      gate.markEnabledForAccount();
    }

    // Restore the key the OS secret store remembers, so a relaunch does not ask
    // for the passphrase again. A failed restore leaves the gate sealed-but-locked,
    // which blocks pushing rather than downgrading it.
    if (!gate.isSealing) {
      final SyncContentKey? cached = await service.restoreCachedKey();
      if (cached != null) {
        gate.unlock(service.sealerFor(cached));
      }
    }

    return ContentSealingViewState(
      stage: gate.isSealing
          ? ContentSealingStage.active
          : ContentSealingStage.locked,
      // The recorded measurement from the moment sealing was enabled, not a guess
      // reconstructed afterwards.
      transition: ContentSealTransition(
        sealingEnabled: true,
        serverHasUnsealedRows: await service.sealedOverExistingSync,
        serverHasSealedRows: true,
      ),
    );
  }

  /// Turns sealing on and surfaces the recovery code for acknowledgement.
  ///
  /// [accountHasSyncedBefore] is measured by the caller — it is the difference
  /// between "sealed from the first push" and "sealed over readable history", and
  /// only the latter must keep warning the user.
  Future<void> enable(
    String passphrase, {
    required bool accountHasSyncedBefore,
  }) => _run((
    SyncContentKeyService service,
    ContentSealingGate gate,
    ContentSealingViewState current,
  ) async {
    final Result<ContentSealingEnabled> result = await service.enable(
      passphrase: passphrase,
      accountHasSyncedBefore: accountHasSyncedBefore,
    );
    return switch (result) {
      Failed<ContentSealingEnabled>(:final Failure failure) => current.copyWith(
        errorMessage: failure.redactedCause ?? 'Could not enable encryption.',
        busy: false,
      ),
      Success<ContentSealingEnabled>(value: final ContentSealingEnabled ok) =>
        _activate(gate, ok.key, current).copyWith(
          stage: ContentSealingStage.showingRecoveryCode,
          recoveryCode: ok.recoveryCode,
          // Built from the measurement, not an assumption: an account sealed
          // from its very first push has no cleartext history to warn about, and
          // warning anyway would train the user to ignore the warning.
          transition: ContentSealTransition(
            sealingEnabled: true,
            serverHasUnsealedRows: accountHasSyncedBefore,
            serverHasSealedRows: true,
          ),
          busy: false,
          clearError: true,
        ),
    };
  });

  /// Unlocks with the user's passphrase.
  Future<void> unlockWithPassphrase(String passphrase) => _unlock(
    (SyncContentKeyService service) => service.unlockWithPassphrase(passphrase),
  );

  /// Unlocks with the one-time recovery code.
  Future<void> unlockWithRecoveryCode(String code) => _unlock(
    (SyncContentKeyService service) => service.unlockWithRecoveryCode(code),
  );

  /// Acknowledges that the recovery code has been stored, and drops it.
  void acknowledgeRecoveryCode() {
    final ContentSealingViewState? current = state.value;
    if (current == null) {
      return;
    }
    state = AsyncData<ContentSealingViewState>(
      current.copyWith(
        stage: ContentSealingStage.active,
        clearRecoveryCode: true,
      ),
    );
  }

  /// Issues a fresh recovery code, invalidating the previous one.
  Future<void> reissueRecoveryCode(String passphrase) => _run((
    SyncContentKeyService service,
    ContentSealingGate gate,
    ContentSealingViewState current,
  ) async {
    final Result<SyncRecoveryCode> result = await service.reissueRecoveryCode(
      passphrase: passphrase,
    );
    return switch (result) {
      Failed<SyncRecoveryCode>(:final Failure failure) => current.copyWith(
        errorMessage: failure.redactedCause ?? 'Could not issue a new code.',
        busy: false,
      ),
      Success<SyncRecoveryCode>(value: final SyncRecoveryCode code) =>
        current.copyWith(
          stage: ContentSealingStage.showingRecoveryCode,
          recoveryCode: code,
          busy: false,
          clearError: true,
        ),
    };
  });

  /// Changes the passphrase, keeping the same content key.
  Future<void> rotatePassphrase({
    required String current,
    required String replacement,
  }) => _run((
    SyncContentKeyService service,
    ContentSealingGate gate,
    ContentSealingViewState view,
  ) async {
    final Result<void> result = await service.rotatePassphrase(
      currentPassphrase: current,
      newPassphrase: replacement,
    );
    return switch (result) {
      Failed<void>(:final Failure failure) => view.copyWith(
        errorMessage:
            failure.redactedCause ?? 'Could not change the passphrase.',
        busy: false,
      ),
      Success<void>() => view.copyWith(busy: false, clearError: true),
    };
  });

  /// Drops the key from memory for this session without disabling sealing.
  ///
  /// The next push then blocks rather than downgrading, which is the point.
  Future<void> lock() async {
    final ContentSealingViewState? current = state.value;
    _gate?.lock();
    // Clearing the cache too, or "Lock key" would be undone by the next launch —
    // a control that silently does not stick is worse than no control.
    await _service?.forgetCachedKey();
    if (current != null) {
      state = AsyncData<ContentSealingViewState>(
        current.copyWith(
          stage: ContentSealingStage.locked,
          clearRecoveryCode: true,
        ),
      );
    }
  }

  Future<void> _unlock(
    Future<Result<SyncContentKey>> Function(SyncContentKeyService) unlock,
  ) => _run((
    SyncContentKeyService service,
    ContentSealingGate gate,
    ContentSealingViewState current,
  ) async {
    final Result<SyncContentKey> result = await unlock(service);
    return switch (result) {
      Failed<SyncContentKey>(:final Failure failure) => current.copyWith(
        errorMessage: failure.redactedCause ?? 'Could not unlock.',
        busy: false,
      ),
      Success<SyncContentKey>(value: final SyncContentKey key) => _activate(
        gate,
        key,
        current,
      ).copyWith(busy: false, clearError: true),
    };
  });

  /// Makes sealing live for this session by handing the gate a sealer over [key].
  ContentSealingViewState _activate(
    ContentSealingGate gate,
    SyncContentKey key,
    ContentSealingViewState current,
  ) {
    // The sealer is built by the application service, not here: a presentation
    // layer that reached for the concrete cipher would import infrastructure,
    // which the architecture gate forbids.
    gate.unlock(_service!.sealerFor(key));
    return current.copyWith(stage: ContentSealingStage.active);
  }

  /// Serialises one operation behind the busy flag.
  Future<void> _run(
    Future<ContentSealingViewState> Function(
      SyncContentKeyService service,
      ContentSealingGate gate,
      ContentSealingViewState current,
    )
    body,
  ) async {
    final SyncContentKeyService? service = _service;
    final ContentSealingGate? gate = _gate;
    final ContentSealingViewState? current = state.value;
    if (service == null || gate == null || current == null || current.busy) {
      // A second tap during a deliberately slow Argon2id derivation is dropped
      // rather than queued; two concurrent derivations could resolve out of order
      // and leave the surface disagreeing with the gate.
      return;
    }
    state = AsyncData<ContentSealingViewState>(
      current.copyWith(busy: true, clearError: true),
    );
    state = AsyncData<ContentSealingViewState>(
      await body(service, gate, current),
    );
  }
}
