// Minimal on-device/emulator smoke test (mobile platform gate).
//
// Boots the REAL production app via `main()` — which opens the encrypted
// database, wires every feature service, and (on mobile) composes the three
// platform adapters behind their existing ports (home-screen widgets over
// `home_widget`, biometric app-lock over `local_auth`, and share-intent capture
// over `receive_sharing_intent`) — and asserts it reaches a live surface without
// throwing. It deliberately does NOT drive interactive widget/biometric flows;
// the gate is that the APK boots and the adapters initialize.
//
// It accepts Today *or* onboarding, for the reason documented on
// [pumpUntilLanded]: `flutter test -d <device>` reinstalls the package on every
// run, so on a real phone every run is a first run and Today is unreachable.
// Requiring Today made this file the only one in the suite that could not pass on
// a physical device, and it failed in a way that looked like a boot failure.
//
// ## If this fails on a Realme/Oppo (ColorOS) device
//
// Observed on an RMX3741 (Android 15): 2.2s after launch `com.coloros.phonemanager`
// takes the foreground to security-scan the freshly sideloaded package, Forge is
// stopped, and ~10s later `OplusHansManager` freezes the process — the VM service
// disappears and the run reports `did not complete` with no crash in logcat. That
// is an OEM background limit, not an app defect. Re-running succeeds because the
// scan does not repeat; `tool/run_android_journeys.sh` retries once for this
// reason.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/main.dart' as app;
import 'package:integration_test/integration_test.dart';

import 'support/app_boot.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('app launches with mobile adapters wired', (
    WidgetTester tester,
  ) async {
    await app.main();

    final LandingSurface landed = await pumpUntilLanded(tester);

    expect(
      landed,
      isNot(LandingSurface.neither),
      reason:
          'Expected Today or onboarding to mount after bootstrap. If this '
          'fails the app likely fell back to Recovery Mode or is still '
          'bootstrapping.',
    );

    // The app rendered a live Material surface (not a crash/blank).
    expect(find.byType(MaterialApp), findsWidgets);
  });
}
