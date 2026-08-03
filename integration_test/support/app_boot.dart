// Shared boot helper for the on-device integration suite.
//
// Bootstrap (encrypted database open, key vault release, feature wiring) resolves
// asynchronously behind an indefinite spinner, so `pumpAndSettle` can never be
// used here — it would never settle. Every on-device test therefore pumps in a
// bounded loop until a real surface mounts.
//
// The surface it settles on depends on whether this host has run the app before,
// and that distinction is load-bearing rather than incidental:
//
// * A **fresh install** is a genuine first run and lands on onboarding.
// * A host with existing data goes straight to Today.
//
// `flutter test -d <device>` installs a fresh package for every run and uninstalls
// it afterwards, so on a real phone *every* run is a first run and Today is
// unreachable. A test that waits only for Today reports "the app did not start"
// on a device where bootstrap in fact completed — which is the expensive way to be
// wrong, because it looks like a product defect.

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/home/presentation/today_screen.dart';
import 'package:forge/features/onboarding/presentation/onboarding_screen.dart';

/// Which post-bootstrap surface the app settled on.
enum LandingSurface {
  /// Existing data: the app booted straight into the Today shell.
  today,

  /// First run on this host: the app booted into onboarding.
  onboarding,

  /// Neither mounted within the budget — bootstrap is stuck or fell back to
  /// Recovery Mode.
  neither,
}

/// Pumps until the app settles on Today or on the first-run onboarding surface.
///
/// [budget] is deliberately generous: the loop exits the instant a surface
/// mounts, so a high ceiling costs nothing on a fast host, while a tight one
/// turns "this device is slow" into "the app is broken". A first run on a
/// mid-range phone provisions the encrypted database and seeds default Life Areas
/// before the shell mounts.
Future<LandingSurface> pumpUntilLanded(
  WidgetTester tester, {
  Duration budget = const Duration(seconds: 90),
  Duration step = const Duration(milliseconds: 100),
}) async {
  final Finder today = find.byType(TodayScreen);
  final Finder onboarding = find.byType(OnboardingScreen);
  final int slices = budget.inMicroseconds ~/ step.inMicroseconds;
  for (int i = 0; i < slices; i += 1) {
    await tester.pump(step);
    if (today.evaluate().isNotEmpty) {
      return LandingSurface.today;
    }
    if (onboarding.evaluate().isNotEmpty) {
      return LandingSurface.onboarding;
    }
  }
  return LandingSurface.neither;
}
