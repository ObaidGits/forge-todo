/// Tests for the plugin-free biometric capability port (R-SEC-003).
///
/// Exercises the safe-default [UnavailableBiometricAuthenticator] (which every
/// desktop / pre-wire build composes) and the port's stable enums, so the
/// app-lock flow degrades gracefully without `local_auth`.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/security/biometric_authenticator.dart';

void main() {
  group('UnavailableBiometricAuthenticator', () {
    const UnavailableBiometricAuthenticator authenticator =
        UnavailableBiometricAuthenticator();

    test('reports the capability as unavailable', () async {
      expect(
        await authenticator.availability(),
        BiometricAvailability.unavailable,
      );
    });

    test(
      'never authenticates and degrades to an unavailable outcome',
      () async {
        expect(
          await authenticator.authenticate(reason: 'Unlock Forge'),
          BiometricAuthOutcome.unavailable,
        );
      },
    );

    test('is a const-constructible BiometricAuthenticator', () {
      const BiometricAuthenticator port = UnavailableBiometricAuthenticator();
      expect(port, isA<BiometricAuthenticator>());
    });
  });

  group('port enums', () {
    test('BiometricAvailability carries exactly the two states', () {
      expect(BiometricAvailability.values, <BiometricAvailability>[
        BiometricAvailability.available,
        BiometricAvailability.unavailable,
      ]);
    });

    test('BiometricAuthOutcome carries success/failed/unavailable', () {
      expect(BiometricAuthOutcome.values, <BiometricAuthOutcome>[
        BiometricAuthOutcome.success,
        BiometricAuthOutcome.failed,
        BiometricAuthOutcome.unavailable,
      ]);
    });
  });
}
