import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/routing/app_router.dart';
import 'package:forge/config/app_config.dart';
import 'package:forge/forge_app.dart';
import 'package:go_router/go_router.dart';

/// Integration test for the onboarding route wiring (`UXR-SCR-010`): a genuine
/// first launch opens `/onboarding` under the real Forge router, and continuing
/// offline reaches the usable, zero-configuration Today (`UXR-FND-003`) through
/// production route wiring with no feature providers configured.
void main() {
  const AppConfig config = AppConfig(
    environment: ForgeEnvironment.production,
    releaseChannel: ReleaseChannel.nightly,
    buildRevision: 'test-revision',
  );

  testWidgets(
    'continue offline routes from onboarding to a usable no-config Today',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final GoRouter router = createForgeRouter(initialLocation: '/onboarding');
      addTearDown(router.dispose);
      await tester.pumpWidget(ForgeApp(config: config, router: router));
      await tester.pumpAndSettle();

      // The first-run flow is presented (not the shell nav).
      expect(find.text('Welcome to Forge'), findsOneWidget);
      expect(find.byType(NavigationBar), findsNothing);

      await tester.tap(
        find.byKey(const ValueKey<String>('onboarding-continue-offline')),
      );
      await tester.pumpAndSettle();

      // Now on Today, inside the redesigned shell, usable with zero config.
      expect(router.routerDelegate.currentConfiguration.uri.path, '/today');
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.text('Nothing on the anvil yet'), findsOneWidget);
    },
  );
}
