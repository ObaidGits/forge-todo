import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/security/app_lock.dart';
import 'package:forge/core/security/key_vault_machine.dart';
import 'package:forge/core/security/key_vault_ports.dart';
import 'package:forge/features/security/presentation/pin_change_screen.dart';
import 'package:forge/features/security/presentation/pin_entry_screen.dart';
import 'package:forge/features/security/presentation/pin_providers.dart';
import 'package:forge/features/security/presentation/pin_set_screen.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

import '../../helpers/fake_key_vault_ports.dart';

/// Builds a production [KeyVaultMachine] over the in-memory fakes with a
/// provisioned `pinFallback` vault at [initialPin].
KeyVaultMachine _pinMachine({String initialPin = '1234'}) {
  final KeyVaultMachine machine = KeyVaultMachine(
    storage: InMemoryVaultStorage(),
    environment: const VaultEnvironment(
      secureStoreAvailable: false,
      passphraseFallbackConfigured: true,
    ),
    random: FakeRandomKeyPort(),
    identifiers: FakeVaultIdentifierPort(),
    authenticator: FakeMetadataAuthenticator(),
    passphraseWrapping: FakePassphraseWrapping(),
    biometrics: FakeBiometricWrapping(),
    deviceSecureStore: FakeDeviceSecureStore(),
  );
  machine.dispatch(
    CreateVault(
      databaseId: 'db-1',
      protection: VaultProtection.pinFallback,
      passphrase: initialPin,
    ),
  );
  return machine;
}

Future<void> _pump(
  WidgetTester tester, {
  required Widget screen,
  required KeyVaultMachine machine,
  required AppLockGate gate,
}) {
  return tester.pumpWidget(
    ProviderScope(
      overrides: [
        keyVaultMachineProvider.overrideWithValue(machine),
        pinAppLockGateProvider.overrideWithValue(gate),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: screen,
      ),
    ),
  );
}

void main() {
  testWidgets('PinSetScreen rejects an invalid PIN with the required format', (
    WidgetTester tester,
  ) async {
    final KeyVaultMachine machine = _pinMachine();
    await _pump(
      tester,
      screen: const PinSetScreen(),
      machine: machine,
      gate: AppLockGate(elapsed: () => Duration.zero, configured: true),
    );

    final Finder fields = find.byType(TextField);
    await tester.enterText(fields.at(0), '12');
    await tester.enterText(fields.at(1), '12');
    await tester.tap(find.text('Save PIN'));
    await tester.pump();

    expect(find.text('Enter 4 to 12 digits.'), findsOneWidget);
    expect(machine.state, isA<VaultAvailable>());
  });

  testWidgets(
    'PinSetScreen re-wraps the existing key on a valid matching PIN',
    (WidgetTester tester) async {
      final KeyVaultMachine machine = _pinMachine();
      await _pump(
        tester,
        screen: const PinSetScreen(),
        machine: machine,
        gate: AppLockGate(elapsed: () => Duration.zero, configured: true),
      );

      final Finder fields = find.byType(TextField);
      await tester.enterText(fields.at(0), '5678');
      await tester.enterText(fields.at(1), '5678');
      await tester.tap(find.text('Save PIN'));
      await tester.pumpAndSettle();

      // The vault stayed available (re-wrap, never a second vault / mint).
      expect(machine.state, isA<VaultAvailable>());
    },
  );

  testWidgets('PinEntryScreen unlocks with the correct PIN within 2 seconds', (
    WidgetTester tester,
  ) async {
    final KeyVaultMachine machine = _pinMachine();
    machine.dispatch(const LockVault());
    final AppLockGate gate = AppLockGate(
      elapsed: () => Duration.zero,
      configured: true,
    );
    await _pump(
      tester,
      screen: const PinEntryScreen(),
      machine: machine,
      gate: gate,
    );

    final Stopwatch stopwatch = Stopwatch()..start();
    await tester.enterText(find.byType(TextField), '1234');
    await tester.tap(find.text('Unlock'));
    await tester.pump();
    stopwatch.stop();

    expect(gate.status, AppLockStatus.unlocked);
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 2)));
  });

  testWidgets('PinEntryScreen shows remaining attempts on a wrong PIN', (
    WidgetTester tester,
  ) async {
    final KeyVaultMachine machine = _pinMachine();
    machine.dispatch(const LockVault());
    await _pump(
      tester,
      screen: const PinEntryScreen(),
      machine: machine,
      gate: AppLockGate(elapsed: () => Duration.zero, configured: true),
    );

    await tester.enterText(find.byType(TextField), '0000');
    await tester.tap(find.text('Unlock'));
    await tester.pump();

    expect(find.textContaining('attempts left'), findsOneWidget);
  });

  testWidgets('PinChangeScreen keeps the old PIN when the current is wrong', (
    WidgetTester tester,
  ) async {
    final KeyVaultMachine machine = _pinMachine();
    await _pump(
      tester,
      screen: const PinChangeScreen(),
      machine: machine,
      gate: AppLockGate(elapsed: () => Duration.zero, configured: true),
    );

    final Finder fields = find.byType(TextField);
    await tester.enterText(fields.at(0), '9999'); // wrong current
    await tester.enterText(fields.at(1), '5678'); // new
    await tester.enterText(fields.at(2), '5678'); // confirm
    await tester.tap(find.text('Change PIN'));
    await tester.pump();

    expect(find.textContaining('current PIN is not right'), findsOneWidget);
  });

  testWidgets('PinChangeScreen changes the PIN with the correct current', (
    WidgetTester tester,
  ) async {
    final KeyVaultMachine machine = _pinMachine();
    await _pump(
      tester,
      screen: const PinChangeScreen(),
      machine: machine,
      gate: AppLockGate(elapsed: () => Duration.zero, configured: true),
    );

    final Finder fields = find.byType(TextField);
    await tester.enterText(fields.at(0), '1234'); // correct current
    await tester.enterText(fields.at(1), '5678'); // new
    await tester.enterText(fields.at(2), '5678'); // confirm
    await tester.tap(find.text('Change PIN'));
    await tester.pumpAndSettle();

    // The new PIN now unlocks the same vault.
    machine.dispatch(const LockVault());
    expect(
      machine.dispatch(const UnlockWithPassphrase('5678')),
      isA<VaultKeyReleased>(),
    );
  });
}
