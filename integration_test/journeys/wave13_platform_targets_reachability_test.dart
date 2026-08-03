// Wave 13 reachability journey — platform target completion (task 14.13).
//
// Task 14.13 makes the previously dead `TargetPlatform.macOS` guards live behind
// a preview/unsigned runner target with *no behavior change* to the other four
// targets. The macOS preview build is verified manually (unsigned, non-supported
// — see docs/platform-test-matrix.md and ADR-0002). This automated journey
// asserts the non-regression obligation: the production app shell still boots and
// the Today surface remains reachable, so making the guards live did not alter
// the reachable UI on Android/iOS/Windows/Linux.
//
// Requirements: NFR-REL-004, NFR-A11Y-001.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/config/app_config.dart';
import 'package:forge/forge_app.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const AppConfig config = AppConfig(
    environment: ForgeEnvironment.production,
    releaseChannel: ReleaseChannel.nightly,
    buildRevision: 'wave13-reachability',
  );

  group(
    '14.13 platform target completion (macOS preview; no behavior change)',
    () {
      testWidgets(
        'reachable: the production shell still boots to Today with the primary '
        'navigation intact',
        (WidgetTester tester) async {
          tester.view.physicalSize = const Size(1200, 1800);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          await tester.pumpWidget(const ForgeApp(config: config));
          await tester.pumpAndSettle();

          // The reachable navigation surface is unchanged by the now-live guards.
          expect(find.text('The Forge'), findsWidgets);
          expect(find.text('Tasks'), findsWidgets);
          expect(find.text('Notes'), findsWidgets);
          expect(tester.takeException(), isNull);
        },
      );
    },
  );
}
