import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/security/app_lock.dart';
import 'package:forge/core/security/key_vault_machine.dart';
import 'package:forge/core/security/key_vault_ports.dart';
import 'package:forge/features/home/presentation/inbound_capture_providers.dart'
    show appLockGateProvider;
import 'package:forge/features/security/presentation/pin_providers.dart';

import '../helpers/fake_key_vault_ports.dart';

/// A test rig that owns a production [KeyVaultMachine] wired to the deterministic
/// in-memory port fakes and provisions a `pinFallback` vault, exposed through a
/// [ProviderContainer] so the [PinLockController] can be exercised end to end.
final class _Rig {
  _Rig({String initialPin = '1234'}) {
    machine = KeyVaultMachine(
      storage: storage,
      environment: const VaultEnvironment(
        secureStoreAvailable: false,
        passphraseFallbackConfigured: true,
      ),
      random: random,
      identifiers: FakeVaultIdentifierPort(),
      authenticator: FakeMetadataAuthenticator(),
      passphraseWrapping: passphrase,
      biometrics: FakeBiometricWrapping(),
      deviceSecureStore: FakeDeviceSecureStore(),
    );
    final VaultActionResult created = machine.dispatch(
      CreateVault(
        databaseId: 'db-1',
        protection: VaultProtection.pinFallback,
        passphrase: initialPin,
      ),
    );
    originalKey = Uint8List.fromList(
      (created as VaultKeyReleased).key.copyBytes(),
    );
    container = ProviderContainer(
      overrides: [
        keyVaultMachineProvider.overrideWithValue(machine),
        // Mirror the composition root (main.dart ~416 & ~420): the home
        // inbound-capture gate seam and the security PIN gate seam are the one
        // shared session gate instance. The PinLockController marks
        // `pinAppLockGateProvider`, so overriding both with the same gate lets
        // the test assert on the gate the controller actually releases.
        appLockGateProvider.overrideWithValue(gate),
        pinAppLockGateProvider.overrideWithValue(gate),
      ],
    );
  }

  final InMemoryVaultStorage storage = InMemoryVaultStorage();
  final FakeRandomKeyPort random = FakeRandomKeyPort();
  final FakePassphraseWrapping passphrase = FakePassphraseWrapping();
  final AppLockGate gate = AppLockGate(
    elapsed: () => Duration.zero,
    configured: true,
  );
  late final KeyVaultMachine machine;
  late final Uint8List originalKey;
  late final ProviderContainer container;

  PinLockController get controller =>
      container.read(pinLockControllerProvider.notifier);

  void lock() => machine.dispatch(const LockVault());

  void dispose() => container.dispose();
}

void main() {
  group('isValidPin', () {
    test('accepts 4 to 12 numeric digits', () {
      expect(isValidPin('1234'), isTrue);
      expect(isValidPin('000000000000'), isTrue); // 12 digits
    });

    test('rejects wrong length or non-digits', () {
      expect(isValidPin('123'), isFalse); // too short
      expect(isValidPin('1234567890123'), isFalse); // 13 digits
      expect(isValidPin('12a4'), isFalse); // non-digit
      expect(isValidPin('12 4'), isFalse); // whitespace
      expect(isValidPin(''), isFalse);
    });
  });

  group('setOrReplacePin', () {
    test('re-wraps the existing key without minting a new one', () {
      final _Rig rig = _rig(_Rig());
      final int mintsBefore = rig.random.generateCalls;

      final PinSetStatus status = rig.controller.setOrReplacePin('5678');

      expect(status, PinSetStatus.success);
      // No key generation happened during the re-wrap (R-SEC-001).
      expect(rig.random.generateCalls, mintsBefore);
      expect(rig.machine.state, isA<VaultAvailable>());
    });

    test('replaces the PIN and still unlocks the same key material', () {
      final _Rig rig = _rig(_Rig());

      expect(rig.controller.setOrReplacePin('5678'), PinSetStatus.success);

      rig.lock();
      // The old PIN no longer unlocks.
      expect(rig.controller.enterPin('1234').status, PinEntryStatus.incorrect);
      // The new PIN unlocks the pre-existing store with the same key bytes.
      final PinEntryOutcome outcome = rig.controller.enterPin('5678');
      expect(outcome.status, PinEntryStatus.unlocked);
      final VaultAvailable available = rig.machine.state as VaultAvailable;
      expect(available.key.copyBytes(), equals(rig.originalKey));
    });

    test('rejects an invalid PIN format', () {
      final _Rig rig = _rig(_Rig());
      expect(rig.controller.setOrReplacePin('12'), PinSetStatus.invalidFormat);
    });

    test('is unavailable when no machine is wired', () {
      final ProviderContainer container = ProviderContainer();
      addTearDown(container.dispose);
      final PinLockController controller = container.read(
        pinLockControllerProvider.notifier,
      );
      expect(controller.setOrReplacePin('1234'), PinSetStatus.unavailable);
      expect(
        container.read(pinLockControllerProvider).phase,
        PinLockPhase.unavailable,
      );
    });
  });

  group('enterPin attempt accounting', () {
    test('reports decreasing remaining attempts and fails closed', () {
      final _Rig rig = _rig(_Rig());
      rig.lock();

      // Four wrong entries (max is 5): remaining counts down and never releases.
      for (int attempt = 1; attempt <= 4; attempt++) {
        final PinEntryOutcome outcome = rig.controller.enterPin('0000');
        expect(outcome.status, PinEntryStatus.incorrect);
        expect(
          outcome.remainingAttempts,
          rig.machine.maxPassphraseAttempts - attempt,
        );
      }

      // The fifth wrong entry hits the limit: fail closed, no release.
      final PinEntryOutcome limited = rig.controller.enterPin('0000');
      expect(limited.status, PinEntryStatus.retryLimited);
      expect(rig.machine.state, isA<VaultRetryLimited>());

      // Even the correct PIN cannot release once retry-limited.
      final PinEntryOutcome afterLimit = rig.controller.enterPin('1234');
      expect(afterLimit.status, PinEntryStatus.retryLimited);
      expect(rig.gate.isContentVisible, isFalse);
    });

    test('correct PIN releases the key and marks the session unlocked', () {
      final _Rig rig = _rig(_Rig());
      rig.lock();
      expect(rig.gate.isContentVisible, isFalse);

      final PinEntryOutcome outcome = rig.controller.enterPin('1234');

      expect(outcome.status, PinEntryStatus.unlocked);
      expect(rig.gate.status, AppLockStatus.unlocked);
      expect(rig.gate.isContentVisible, isTrue);
    });
  });

  group('changePin', () {
    test(
      'requires the current PIN; incorrect leaves the old PIN in effect',
      () {
        final _Rig rig = _rig(_Rig());

        final PinChangeStatus status = rig.controller.changePin(
          current: '9999',
          next: '5678',
        );

        expect(status, PinChangeStatus.incorrectCurrent);
        // The old PIN still unlocks; the new one does not. (The failed change
        // round trip left the vault locked with one wrong attempt recorded.)
        expect(
          rig.controller.enterPin('5678').status,
          PinEntryStatus.incorrect,
        );
        expect(rig.controller.enterPin('1234').status, PinEntryStatus.unlocked);
      },
    );

    test('correct current PIN re-wraps the same key under the new PIN', () {
      final _Rig rig = _rig(_Rig());
      final int mintsBefore = rig.random.generateCalls;

      final PinChangeStatus status = rig.controller.changePin(
        current: '1234',
        next: '5678',
      );

      expect(status, PinChangeStatus.success);
      expect(rig.random.generateCalls, mintsBefore); // no mint
      rig.lock();
      final PinEntryOutcome outcome = rig.controller.enterPin('5678');
      expect(outcome.status, PinEntryStatus.unlocked);
      final VaultAvailable available = rig.machine.state as VaultAvailable;
      expect(available.key.copyBytes(), equals(rig.originalKey));
    });

    test('rejects an invalid new PIN format', () {
      final _Rig rig = _rig(_Rig());
      expect(
        rig.controller.changePin(current: '1234', next: 'abcd'),
        PinChangeStatus.invalidFormat,
      );
    });
  });

  group('recovery on an unreleasable key', () {
    test('enters recovery and never mints a replacement key', () {
      final _Rig rig = _rig(_Rig());
      final int mintsBefore = rig.random.generateCalls;
      rig.lock();
      // The wrapping port reports the credential permanently invalidated, so
      // the key can never be released for the existing ciphertext.
      rig.passphrase.invalidated = true;

      final PinEntryOutcome outcome = rig.controller.enterPin('1234');

      expect(outcome.status, PinEntryStatus.recoveryRequired);
      expect(rig.machine.state, isA<VaultRecoveryRequired>());
      expect(rig.random.generateCalls, mintsBefore); // no replacement key
      expect(
        rig.container.read(pinLockControllerProvider).phase,
        PinLockPhase.recovery,
      );
    });
  });
}

/// Registers the rig for teardown and returns it, keeping each test terse.
_Rig _rig(_Rig rig) {
  addTearDown(rig.dispose);
  return rig;
}
