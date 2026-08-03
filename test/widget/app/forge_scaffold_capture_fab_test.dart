import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/navigation/forge_bottom_chrome_budget.dart';
import 'package:forge/app/navigation/forge_scaffold.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/redesign/presentation/quick_capture_fab.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// Widget coverage for the compact 56 dp Ember Quick Capture FAB and its
/// bottom-chrome-budget-driven placement/suppression (`UXR-CAP-001`,
/// `UXR-MTF-003`, `UXR-SHL-009`; design.md "Quick Capture definitive
/// interaction" and the "Bottom-chrome budget" table).
///
/// The router wraps the real [ForgeScaffold] in a `ShellRoute` with inert
/// placeholder bodies so the tests exercise only the shell's FAB rendering,
/// placement, and suppression — not feature-screen data. A test-supplied
/// `onQuickCapture` intercepts the tap so "opens capture" is asserted without a
/// live provider scope.
///
/// **Validates: Requirements UXR-CAP-001, UXR-MTF-003, UXR-SHL-009**
void main() {
  const List<String> shellRoutes = <String>[
    '/today',
    '/tasks',
    '/goals',
    '/notes',
    '/settings',
  ];

  GoRouter buildRouter(String initialLocation, VoidCallback? onQuickCapture) {
    return GoRouter(
      initialLocation: initialLocation,
      routes: <RouteBase>[
        ShellRoute(
          builder: (BuildContext context, GoRouterState state, Widget child) =>
              ForgeScaffold(
                showMenuBar: false,
                onQuickCapture: onQuickCapture,
                child: child,
              ),
          routes: <RouteBase>[
            for (final String path in shellRoutes)
              GoRoute(
                path: path,
                builder: (BuildContext context, GoRouterState state) =>
                    const SizedBox.shrink(),
              ),
          ],
        ),
      ],
    );
  }

  Future<void> pumpShell(
    WidgetTester tester, {
    required Size size,
    String initialLocation = '/tasks',
    double textScale = 1.0,
    VoidCallback? onQuickCapture,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final GoRouter router = buildRouter(initialLocation, onQuickCapture);
    addTearDown(router.dispose);
    await tester.pumpWidget(
      MaterialApp.router(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ForgeTheme.light(),
        routerConfig: router,
        builder: (BuildContext context, Widget? child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('FAB presence and suppression (UXR-CAP-001, UXR-SHL-009)', () {
    testWidgets('shows on a non-Today compact route', (
      WidgetTester tester,
    ) async {
      await pumpShell(
        tester,
        size: const Size(400, 800),
        initialLocation: '/tasks',
      );
      expect(find.byType(QuickCaptureFab), findsOneWidget);
    });

    testWidgets('is suppressed on Today compact (inline capture is primary)', (
      WidgetTester tester,
    ) async {
      await pumpShell(
        tester,
        size: const Size(400, 800),
        initialLocation: '/today',
      );
      expect(find.byType(QuickCaptureFab), findsNothing);
    });

    testWidgets('is suppressed on a too-short compact viewport', (
      WidgetTester tester,
    ) async {
      // A landscape/split-view height where the FAB clearance would drop the
      // usable content below the minimum: the FAB is the first element
      // suppressed, never the navigation bar.
      await pumpShell(
        tester,
        size: const Size(560, 320),
        initialLocation: '/tasks',
      );
      expect(find.byType(QuickCaptureFab), findsNothing);
      // The navigation bar is never suppressed in the FAB's place.
      expect(find.byType(NavigationBar), findsOneWidget);
    });

    testWidgets('is not shown on medium (rail, not FAB)', (
      WidgetTester tester,
    ) async {
      await pumpShell(
        tester,
        size: const Size(700, 900),
        initialLocation: '/tasks',
      );
      expect(find.byType(QuickCaptureFab), findsNothing);
      expect(find.byType(NavigationRail), findsOneWidget);
    });

    testWidgets('is not shown on large (extended rail, not FAB)', (
      WidgetTester tester,
    ) async {
      await pumpShell(
        tester,
        size: const Size(1300, 900),
        initialLocation: '/tasks',
      );
      expect(find.byType(QuickCaptureFab), findsNothing);
    });
  });

  group('FAB opens capture (UXR-CAP-001)', () {
    testWidgets('tapping the FAB invokes Quick Capture', (
      WidgetTester tester,
    ) async {
      int captureInvocations = 0;
      await pumpShell(
        tester,
        size: const Size(400, 800),
        initialLocation: '/tasks',
        onQuickCapture: () => captureInvocations++,
      );
      await tester.tap(find.byType(QuickCaptureFab));
      await tester.pumpAndSettle();
      expect(captureInvocations, 1);
    });
  });

  group('FAB geometry and safe-area placement (UXR-CAP-001, UXR-MTF-003)', () {
    testWidgets('renders at the 56 dp capture token size', (
      WidgetTester tester,
    ) async {
      await pumpShell(
        tester,
        size: const Size(400, 800),
        initialLocation: '/tasks',
      );
      final Size fabSize = tester.getSize(find.byType(QuickCaptureFab));
      expect(fabSize.width, ForgeCaptureTokens.size);
      expect(fabSize.height, ForgeCaptureTokens.size);
    });

    testWidgets('floats above the navigation bar at the trailing edge', (
      WidgetTester tester,
    ) async {
      const Size size = Size(400, 800);
      await pumpShell(tester, size: size, initialLocation: '/tasks');

      final Rect fabRect = tester.getRect(find.byType(QuickCaptureFab));
      final Rect barRect = tester.getRect(find.byType(NavigationBar));

      // The FAB sits above the navigation bar (never overlapping it) with the
      // 16 dp inset, and never covers a navigation destination.
      expect(fabRect.bottom, lessThanOrEqualTo(barRect.top));
      expect(
        barRect.top - fabRect.bottom,
        closeTo(ForgeBottomChromeBudget.fabInset, 0.5),
      );
      // 16 dp from the trailing edge.
      expect(
        size.width - fabRect.right,
        closeTo(ForgeBottomChromeBudget.fabInset, 0.5),
      );
    });
  });
}
