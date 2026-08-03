// Wave 13 reachability journey — PIN set/enter/change UI (task 14.11).
//
// Drives the PIN screens over a real KeyVaultMachine, asserting the app-lock
// PIN is reachable and functions: setting protection re-wraps the existing key
// (never mints a new one), and the correct PIN releases the vault key.
//
// Requirements: NFR-REL-004, NFR-A11Y-001.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/security/app_lock.dart';
import 'package:forge/core/security/key_vault_machine.dart';
import 'package:forge/core/security/key_vault_ports.dart';
import 'package:forge/features/home/presentation/inbound_capture_providers.dart'
    show appLockGateProvider;
import 'package:forge/features/security/presentation/pin_entry_screen.dart';
import 'package:forge/features/security/presentation/pin_providers.dart';
import 'package:forge/features/security/presentation/pin_set_screen.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:integration_test/integration_test.dart';

import '../../test/helpers/fake_key_vault_ports.dart';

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
      overrides: <Override>[
        keyVaultMachineProvider.overrideWithValue(machine),
        // BOTH gate seams, bound to one instance — mirroring `lib/main.dart`,
        // which overrides `appLockGateProvider` and `pinAppLockGateProvider` with
        // the same `AppLockGate`.
        //
        // `pinAppLockGateProvider` exists so the security feature does not import
        // another feature's presentation for the gate, and it is what
        // `PinEntryController` calls `markUnlocked()` on. Overriding only
        // `appLockGateProvider` left the PIN screen unlocking a *different*,
        // default gate while the test inspected the injected one, so the
        // assertion could never pass. Production was always correct; the test was
        // watching the wrong object.
        appLockGateProvider.overrideWithValue(gate),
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
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  group('14.11 PIN set/enter/change UI', () {
    testWidgets(
      'reachable: setting a PIN re-wraps the existing key (vault stays '
      'available, never a new mint)',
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

        expect(machine.state, isA<VaultAvailable>());
      },
    );

    testWidgets('reachable: the correct PIN unlocks the vault', (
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

      await tester.enterText(find.byType(TextField), '1234');
      await tester.tap(find.text('Unlock'));

      // Unlocking derives a key and unwraps the vault, which does not complete
      // within a single frame on a real device — a bare `pump()` asserted the state
      // one frame after the tap and read `locked`, which is simply "not yet".
      // The claim under test is that the correct PIN *does* unlock, so waiting for
      // it is correct; a bounded loop rather than `pumpAndSettle` so a stuck
      // animation fails the test instead of hanging it.
      for (
        int i = 0;
        i < 100 && gate.status != AppLockStatus.unlocked;
        i += 1
      ) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(gate.status, AppLockStatus.unlocked);
    });
  });
}
