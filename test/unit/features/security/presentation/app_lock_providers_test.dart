/// Tests for the app-lock biometric composition seam (R-SEC-003).
///
/// Covers [AppLockController.unlock] across every branch — not configured,
/// already visible, biometric unavailable, authenticate success, authenticate
/// failure — and the provider wiring read through a [ProviderContainer].
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/security/app_lock.dart';
import 'package:forge/core/security/biometric_authenticator.dart';
import 'package:forge/features/security/presentation/app_lock_providers.dart';
import 'package:forge/features/security/presentation/pin_providers.dart';

/// A deterministic [BiometricAuthenticator] whose availability and outcome are
/// fixed per test, recording how many times each method was invoked.
final class _FakeBiometricAuthenticator implements BiometricAuthenticator {
  _FakeBiometricAuthenticator({
    required this.availabilityResult,
    required this.outcomeResult,
  });

  final BiometricAvailability availabilityResult;
  final BiometricAuthOutcome outcomeResult;

  int availabilityCalls = 0;
  int authenticateCalls = 0;
  String? lastReason;

  @override
  Future<BiometricAvailability> availability() async {
    availabilityCalls += 1;
    return availabilityResult;
  }

  @override
  Future<BiometricAuthOutcome> authenticate({required String reason}) async {
    authenticateCalls += 1;
    lastReason = reason;
    return outcomeResult;
  }
}

AppLockGate _gate({bool configured = false}) =>
    AppLockGate(elapsed: () => Duration.zero, configured: configured);

void main() {
  group('AppLockController.unlock', () {
    test(
      'returns the current status without prompting when not configured',
      () async {
        final AppLockGate gate = _gate();
        final _FakeBiometricAuthenticator authenticator =
            _FakeBiometricAuthenticator(
              availabilityResult: BiometricAvailability.available,
              outcomeResult: BiometricAuthOutcome.success,
            );
        final AppLockController controller = AppLockController(
          gate: gate,
          authenticator: authenticator,
        );

        final AppLockStatus status = await controller.unlock();

        expect(status, AppLockStatus.notConfigured);
        expect(authenticator.availabilityCalls, 0);
        expect(authenticator.authenticateCalls, 0);
      },
    );

    test(
      'returns the current status without prompting when already visible',
      () async {
        final AppLockGate gate = _gate(configured: true)..markUnlocked();
        final _FakeBiometricAuthenticator authenticator =
            _FakeBiometricAuthenticator(
              availabilityResult: BiometricAvailability.available,
              outcomeResult: BiometricAuthOutcome.success,
            );
        final AppLockController controller = AppLockController(
          gate: gate,
          authenticator: authenticator,
        );

        final AppLockStatus status = await controller.unlock();

        expect(status, AppLockStatus.unlocked);
        expect(authenticator.availabilityCalls, 0);
        expect(authenticator.authenticateCalls, 0);
      },
    );

    test(
      'leaves a locked gate as-is when biometrics are unavailable',
      () async {
        final AppLockGate gate = _gate(configured: true);
        expect(gate.status, AppLockStatus.locked);
        final _FakeBiometricAuthenticator authenticator =
            _FakeBiometricAuthenticator(
              availabilityResult: BiometricAvailability.unavailable,
              outcomeResult: BiometricAuthOutcome.success,
            );
        final AppLockController controller = AppLockController(
          gate: gate,
          authenticator: authenticator,
        );

        final AppLockStatus status = await controller.unlock();

        expect(status, AppLockStatus.locked);
        expect(authenticator.availabilityCalls, 1);
        // No authenticate prompt is shown when there is no usable factor.
        expect(authenticator.authenticateCalls, 0);
      },
    );

    test('marks the session unlocked on a successful authentication', () async {
      final AppLockGate gate = _gate(configured: true);
      final _FakeBiometricAuthenticator authenticator =
          _FakeBiometricAuthenticator(
            availabilityResult: BiometricAvailability.available,
            outcomeResult: BiometricAuthOutcome.success,
          );
      final AppLockController controller = AppLockController(
        gate: gate,
        authenticator: authenticator,
      );

      final AppLockStatus status = await controller.unlock(reason: 'Please');

      expect(status, AppLockStatus.unlocked);
      expect(gate.isContentVisible, isTrue);
      expect(authenticator.availabilityCalls, 1);
      expect(authenticator.authenticateCalls, 1);
      expect(authenticator.lastReason, 'Please');
    });

    test('leaves the gate locked when authentication fails', () async {
      final AppLockGate gate = _gate(configured: true);
      final _FakeBiometricAuthenticator authenticator =
          _FakeBiometricAuthenticator(
            availabilityResult: BiometricAvailability.available,
            outcomeResult: BiometricAuthOutcome.failed,
          );
      final AppLockController controller = AppLockController(
        gate: gate,
        authenticator: authenticator,
      );

      final AppLockStatus status = await controller.unlock();

      expect(status, AppLockStatus.locked);
      expect(gate.isContentVisible, isFalse);
      expect(authenticator.authenticateCalls, 1);
    });

    test('uses the default reason when none is supplied', () async {
      final AppLockGate gate = _gate(configured: true);
      final _FakeBiometricAuthenticator authenticator =
          _FakeBiometricAuthenticator(
            availabilityResult: BiometricAvailability.available,
            outcomeResult: BiometricAuthOutcome.success,
          );
      final AppLockController controller = AppLockController(
        gate: gate,
        authenticator: authenticator,
      );

      await controller.unlock();

      expect(authenticator.lastReason, 'Unlock Forge');
    });
  });

  group('providers', () {
    test(
      'biometricAuthenticatorProvider defaults to the unavailable adapter',
      () {
        final ProviderContainer container = ProviderContainer();
        addTearDown(container.dispose);

        final BiometricAuthenticator authenticator = container.read(
          biometricAuthenticatorProvider,
        );
        expect(authenticator, isA<UnavailableBiometricAuthenticator>());
      },
    );

    test(
      'appLockControllerProvider composes the wired gate and authenticator',
      () async {
        final AppLockGate gate = _gate(configured: true);
        final _FakeBiometricAuthenticator authenticator =
            _FakeBiometricAuthenticator(
              availabilityResult: BiometricAvailability.available,
              outcomeResult: BiometricAuthOutcome.success,
            );
        final ProviderContainer container = ProviderContainer(
          overrides: [
            pinAppLockGateProvider.overrideWithValue(gate),
            biometricAuthenticatorProvider.overrideWithValue(authenticator),
          ],
        );
        addTearDown(container.dispose);

        final AppLockController controller = container.read(
          appLockControllerProvider,
        );
        expect(controller.gate, same(gate));
        expect(controller.authenticator, same(authenticator));

        final AppLockStatus status = await controller.unlock();
        expect(status, AppLockStatus.unlocked);
        expect(gate.isContentVisible, isTrue);
      },
    );
  });
}
