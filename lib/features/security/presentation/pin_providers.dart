/// Presentation seams and controller for the optional PIN app lock
/// (`R-SEC-006` over the `R-SEC-001` [KeyVaultMachine]).
///
/// The PIN screens are a thin presentation layer over the already-provisioned
/// [KeyVaultMachine]. They never mint a key and never create a second vault:
///
///   * Setting/replacing a PIN on an available `pinFallback` vault re-wraps the
///     *existing* key via the machine's [ChangePassphrase] transition
///     ([Argon2idParameters.pinV1]). It never calls [CreateVault] on an
///     existing store.
///   * Entering a PIN dispatches [UnlockWithPassphrase]; on release the shared
///     [AppLockGate] session is marked unlocked. Wrong entries fail closed at
///     the machine's bounded retry limit ([VaultRetryLimited]).
///   * Changing a PIN requires the current PIN (verified through an
///     unlock/[ChangePassphrase] round trip); an incorrect current PIN leaves
///     the existing PIN in effect.
///   * If ciphertext exists but no key can be released, the machine enters
///     [VaultRecoveryRequired] and the UI routes to Recovery Mode — never a
///     replacement key (`R-SEC-001`).
///
/// The machine itself is wired at the composition root; the default seam is
/// `null` so the local-first build without a configured vault degrades to an
/// honest "unavailable" state rather than blocking.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/security/app_lock.dart';
import 'package:forge/core/security/key_vault_machine.dart';
import 'package:forge/core/security/key_vault_ports.dart';

/// The shared session [AppLockGate] the PIN surfaces mark unlocked on a
/// successful entry (R-SEC-003/006).
///
/// This is a security-owned composition seam so the PIN presentation never
/// imports another feature's presentation for the gate. It defaults to a
/// standalone, unconfigured gate that keeps the surfaces self-contained; the
/// composition root (`main.dart`) overrides it with the one shared gate
/// instance so PIN unlock, inbound-capture gating, and the biometric controller
/// all observe the same session.
final Provider<AppLockGate> pinAppLockGateProvider = Provider<AppLockGate>(
  (Ref ref) => AppLockGate(elapsed: () => Duration.zero),
);

/// The required PIN shape: 4–12 numeric digits (`R-SEC-006`).
final RegExp _pinPattern = RegExp(r'^[0-9]{4,12}$');

/// Whether [pin] is an acceptable PIN for set/change: exactly 4–12 all-numeric
/// digits and nothing else.
bool isValidPin(String pin) => _pinPattern.hasMatch(pin);

/// The production [KeyVaultMachine] the PIN surfaces operate over. Defaults to
/// `null` (no configured vault in this build) so the surfaces degrade to an
/// honest "unavailable" state; the composition root overrides it on platforms
/// that custody a machine-backed vault.
final Provider<KeyVaultMachine?> keyVaultMachineProvider =
    Provider<KeyVaultMachine?>((Ref ref) => null);

/// The user-visible phase of the PIN app lock, derived from the machine state.
enum PinLockPhase {
  /// No machine-backed vault is wired in this build; PIN lock is unavailable.
  unavailable,

  /// A vault exists but no PIN protection is configured yet.
  notConfigured,

  /// A PIN is configured and the key is not currently released — entry needed.
  locked,

  /// Too many wrong entries: the machine failed closed and will not release.
  retryLimited,

  /// A PIN is configured and the key is currently released (session open).
  unlocked,

  /// Ciphertext exists but no key can be released — Recovery Mode (`R-SEC-001`).
  recovery,
}

/// Immutable projection of the PIN lock the screens render from.
final class PinLockState {
  const PinLockState({
    required this.phase,
    this.remainingAttempts,
    this.recoveryReason,
  });

  final PinLockPhase phase;

  /// Remaining PIN attempts before the vault fails closed, when [phase] is
  /// [PinLockPhase.locked]; null otherwise.
  final int? remainingAttempts;

  /// The fail-closed recovery reason when [phase] is [PinLockPhase.recovery].
  final VaultRecoveryReason? recoveryReason;

  /// Whether a PIN protection is currently configured on the vault.
  bool get isConfigured => switch (phase) {
    PinLockPhase.locked ||
    PinLockPhase.retryLimited ||
    PinLockPhase.unlocked => true,
    PinLockPhase.unavailable ||
    PinLockPhase.notConfigured ||
    PinLockPhase.recovery => false,
  };
}

/// Why a set/replace-PIN attempt resolved the way it did.
enum PinSetStatus {
  /// The existing key was re-wrapped under the new PIN.
  success,

  /// The entered PIN was not 4–12 numeric digits.
  invalidFormat,

  /// No available `pinFallback` vault to re-wrap (never minted here).
  unavailable,

  /// Ciphertext exists but no key can be released; route to Recovery Mode.
  recoveryRequired,

  /// The vault rejected the re-wrap.
  rejected,
}

/// Why a PIN entry attempt resolved the way it did.
enum PinEntryStatus {
  /// The key was released and the session marked unlocked.
  unlocked,

  /// A wrong PIN; see [PinEntryOutcome.remainingAttempts].
  incorrect,

  /// The retry limit was reached; the vault will not release (fail closed).
  retryLimited,

  /// Ciphertext exists but no key can be released; route to Recovery Mode.
  recoveryRequired,

  /// No lockable vault is available to unlock.
  unavailable,
}

/// The result of a PIN entry attempt, carrying the remaining-attempt count for
/// the [PinEntryStatus.incorrect] case.
final class PinEntryOutcome {
  const PinEntryOutcome(this.status, {this.remainingAttempts});

  final PinEntryStatus status;
  final int? remainingAttempts;
}

/// Why a change-PIN attempt resolved the way it did.
enum PinChangeStatus {
  /// The current PIN was verified and the key re-wrapped under the new PIN.
  success,

  /// The new PIN was not 4–12 numeric digits.
  invalidFormat,

  /// The current PIN was wrong; the existing PIN stays in effect.
  incorrectCurrent,

  /// The retry limit was reached while verifying the current PIN.
  retryLimited,

  /// Ciphertext exists but no key can be released; route to Recovery Mode.
  recoveryRequired,

  /// No available `pinFallback` vault to change.
  unavailable,

  /// The vault rejected the re-wrap.
  rejected,
}

/// Bridges the PIN screens to the [KeyVaultMachine] and the shared
/// [AppLockGate]. Holds no cryptographic logic; every key operation is a
/// machine transition and the no-mint / fail-closed invariants live there.
final class PinLockController extends Notifier<PinLockState> {
  @override
  PinLockState build() {
    final KeyVaultMachine? machine = ref.watch(keyVaultMachineProvider);
    return _derive(machine);
  }

  KeyVaultMachine? get _machine => ref.read(keyVaultMachineProvider);
  AppLockGate get _gate => ref.read(pinAppLockGateProvider);

  PinLockState _derive(KeyVaultMachine? machine) {
    if (machine == null) {
      return const PinLockState(phase: PinLockPhase.unavailable);
    }
    final VaultState state = machine.state;
    return switch (state) {
      VaultLocked(:final material, :final failedAttempts)
          when material.protection == VaultProtection.pinFallback =>
        PinLockState(
          phase: PinLockPhase.locked,
          remainingAttempts: (machine.maxPassphraseAttempts - failedAttempts)
              .clamp(0, machine.maxPassphraseAttempts),
        ),
      VaultRetryLimited(:final material)
          when material.protection == VaultProtection.pinFallback =>
        const PinLockState(
          phase: PinLockPhase.retryLimited,
          remainingAttempts: 0,
        ),
      VaultAvailable(:final material)
          when material.protection == VaultProtection.pinFallback =>
        const PinLockState(phase: PinLockPhase.unlocked),
      VaultRecoveryRequired(:final reason) => PinLockState(
        phase: PinLockPhase.recovery,
        recoveryReason: reason,
      ),
      VaultAbsent() => const PinLockState(phase: PinLockPhase.notConfigured),
      _ => const PinLockState(phase: PinLockPhase.notConfigured),
    };
  }

  void _refresh() => state = _derive(_machine);

  /// Whether a PIN protection is configured on the current vault.
  bool get isConfigured => state.isConfigured;

  /// Sets or replaces the PIN by re-wrapping the *existing* key on an available
  /// `pinFallback` vault. Never mints a key or creates a second vault.
  PinSetStatus setOrReplacePin(String pin) {
    final KeyVaultMachine? machine = _machine;
    if (machine == null) {
      return PinSetStatus.unavailable;
    }
    if (!isValidPin(pin)) {
      return PinSetStatus.invalidFormat;
    }
    final VaultState current = machine.state;
    if (current is VaultRecoveryRequired) {
      return PinSetStatus.recoveryRequired;
    }
    // Only re-wrap an available `pinFallback` vault; the machine cannot change
    // an existing store's protection kind, and it must never mint a new key.
    if (current is! VaultAvailable ||
        current.material.protection != VaultProtection.pinFallback) {
      return PinSetStatus.unavailable;
    }
    final VaultActionResult result = machine.dispatch(
      ChangePassphrase(pin, parameters: Argon2idParameters.pinV1),
    );
    _refresh();
    if (result is VaultStateChanged && result.state is VaultAvailable) {
      _gate
        ..configure()
        ..markUnlocked();
      return PinSetStatus.success;
    }
    if (machine.state is VaultRecoveryRequired) {
      return PinSetStatus.recoveryRequired;
    }
    return PinSetStatus.rejected;
  }

  /// Attempts to release the key with [pin] and, on success, marks the shared
  /// session gate unlocked. Wrong entries fail closed at the retry limit.
  PinEntryOutcome enterPin(String pin) {
    final KeyVaultMachine? machine = _machine;
    if (machine == null) {
      return const PinEntryOutcome(PinEntryStatus.unavailable);
    }
    final VaultState current = machine.state;
    if (current is VaultRetryLimited) {
      return const PinEntryOutcome(
        PinEntryStatus.retryLimited,
        remainingAttempts: 0,
      );
    }
    if (current is VaultRecoveryRequired) {
      return const PinEntryOutcome(PinEntryStatus.recoveryRequired);
    }
    if (current is! VaultLocked ||
        current.material.protection != VaultProtection.pinFallback) {
      return const PinEntryOutcome(PinEntryStatus.unavailable);
    }
    final VaultActionResult result = machine.dispatch(
      UnlockWithPassphrase(pin),
    );
    _refresh();
    if (result is VaultKeyReleased) {
      _gate.markUnlocked();
      return const PinEntryOutcome(PinEntryStatus.unlocked);
    }
    final VaultState now = machine.state;
    if (now is VaultRetryLimited) {
      return const PinEntryOutcome(
        PinEntryStatus.retryLimited,
        remainingAttempts: 0,
      );
    }
    if (now is VaultRecoveryRequired) {
      return const PinEntryOutcome(PinEntryStatus.recoveryRequired);
    }
    if (now is VaultLocked) {
      return PinEntryOutcome(
        PinEntryStatus.incorrect,
        remainingAttempts: (machine.maxPassphraseAttempts - now.failedAttempts)
            .clamp(0, machine.maxPassphraseAttempts),
      );
    }
    return const PinEntryOutcome(PinEntryStatus.unavailable);
  }

  /// Changes the PIN after verifying [current] through an unlock round trip.
  /// An incorrect current PIN leaves the existing PIN in effect and never
  /// re-wraps.
  PinChangeStatus changePin({required String current, required String next}) {
    final KeyVaultMachine? machine = _machine;
    if (machine == null) {
      return PinChangeStatus.unavailable;
    }
    if (!isValidPin(next)) {
      return PinChangeStatus.invalidFormat;
    }
    final VaultState start = machine.state;
    if (start is! VaultAvailable ||
        start.material.protection != VaultProtection.pinFallback) {
      return PinChangeStatus.unavailable;
    }
    // Verify the current PIN via a lock/unlock round trip. On failure the
    // existing material (and thus the existing PIN) is untouched.
    machine.dispatch(const LockVault());
    final VaultActionResult verified = machine.dispatch(
      UnlockWithPassphrase(current),
    );
    if (verified is! VaultKeyReleased) {
      _refresh();
      return switch (machine.state) {
        VaultRetryLimited() => PinChangeStatus.retryLimited,
        VaultRecoveryRequired() => PinChangeStatus.recoveryRequired,
        _ => PinChangeStatus.incorrectCurrent,
      };
    }
    final VaultActionResult changed = machine.dispatch(
      ChangePassphrase(next, parameters: Argon2idParameters.pinV1),
    );
    _refresh();
    if (changed is VaultStateChanged && changed.state is VaultAvailable) {
      _gate.markUnlocked();
      return PinChangeStatus.success;
    }
    if (machine.state is VaultRecoveryRequired) {
      return PinChangeStatus.recoveryRequired;
    }
    return PinChangeStatus.rejected;
  }
}

/// The reactive PIN lock controller.
final NotifierProvider<PinLockController, PinLockState>
pinLockControllerProvider = NotifierProvider<PinLockController, PinLockState>(
  PinLockController.new,
);
