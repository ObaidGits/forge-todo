import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/navigation/forge_scaffold.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// Widget coverage for the **leading ember edge marker** on the selected
/// navigation rail destination (`E5`).
///
/// **Validates: Requirements UXR-MTF-003, UXR-TKN-009, NFR-A11Y-003** — the
/// active section carries a struck ember edge in addition to its indicator pill,
/// the marker is a small non-dominant accent rather than an ember fill, it
/// collapses to the deterministic high-contrast outline tone instead of a custom
/// hue, and selection never rests on the marker alone.
void main() {
  const List<String> shellRoutes = <String>[
    '/today',
    '/tasks',
    '/goals',
    '/notes',
    '/settings',
  ];

  GoRouter buildRouter(String initialLocation) => GoRouter(
    initialLocation: initialLocation,
    routes: <RouteBase>[
      ShellRoute(
        builder: (BuildContext context, GoRouterState state, Widget child) =>
            ForgeScaffold(showMenuBar: false, child: child),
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

  Future<void> pumpShell(
    WidgetTester tester, {
    Brightness brightness = Brightness.dark,
    bool highContrast = false,
    String initialLocation = '/tasks',
    Size size = const Size(1000, 900),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final GoRouter router = buildRouter(initialLocation);
    addTearDown(router.dispose);
    await tester.pumpWidget(
      MaterialApp.router(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: brightness == Brightness.dark
            ? ForgeTheme.dark(highContrast: highContrast)
            : ForgeTheme.light(highContrast: highContrast),
        routerConfig: router,
        builder: (BuildContext context, Widget? child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(highContrast: highContrast),
          child: child!,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Every box painted in [color] at the marker's exact geometry.
  Finder markerFinder(Color color) => find.byWidgetPredicate((Widget widget) {
    if (widget is! DecoratedBox) {
      return false;
    }
    final Decoration decoration = widget.decoration;
    return decoration is BoxDecoration && decoration.color == color;
  }, description: 'the selected rail edge marker');

  testWidgets('the selected rail destination carries exactly one ember edge '
      'marker', (WidgetTester tester) async {
    await pumpShell(tester);

    expect(find.byType(NavigationRail), findsOneWidget);
    final ThemeData theme = ForgeTheme.dark();
    final ForgeNavigationColors colors = ForgeNavigationTokens.resolve(
      theme.colorScheme,
      theme.extension<ForgeSemanticColors>(),
      highContrast: false,
    );
    final Color ember = theme.extension<ForgeSemanticColors>()!.ember;
    expect(colors.edgeMarker, ember, reason: 'the marker is the ember accent');

    final Finder marker = find.descendant(
      of: find.byType(NavigationRail),
      matching: markerFinder(colors.edgeMarker!),
    );
    // Exactly one: the marker rides in the `selectedIcon` slot, which only the
    // selected destination renders.
    expect(marker, findsOneWidget);

    // It is a 2 dp capsule — an accent, not an ember fill, so the
    // one-dominant-ember-per-viewport budget is untouched (`UXR-MTF-003`).
    final Size size = tester.getSize(marker);
    expect(size.width, ForgeNavigationTokens.selectedEdgeWidth);
    expect(size.height, ForgeNavigationTokens.selectedEdgeHeight);

    // ...and it sits on the *leading* side of the glyph it marks.
    final Rect markerRect = tester.getRect(marker);
    final Rect railRect = tester.getRect(find.byType(NavigationRail));
    expect(markerRect.left, greaterThanOrEqualTo(railRect.left));
    expect(markerRect.right, lessThan(railRect.center.dx));
  });

  testWidgets('the marker follows the selection to another destination', (
    WidgetTester tester,
  ) async {
    final ThemeData theme = ForgeTheme.dark();
    final Color ember = theme.extension<ForgeSemanticColors>()!.ember;

    await pumpShell(tester, initialLocation: '/tasks');
    final double onTasks = tester.getCenter(markerFinder(ember)).dy;

    await pumpShell(tester, initialLocation: '/settings');
    final double onSettings = tester.getCenter(markerFinder(ember)).dy;

    expect(onSettings, greaterThan(onTasks));
  });

  testWidgets(
    'high contrast renders no ember: the marker becomes the mandatory '
    'outline tone',
    (WidgetTester tester) async {
      await pumpShell(tester, highContrast: true);

      final ThemeData theme = ForgeTheme.dark(highContrast: true);
      final ForgeNavigationColors colors = ForgeNavigationTokens.resolve(
        theme.colorScheme,
        theme.extension<ForgeSemanticColors>(),
        highContrast: true,
      );
      expect(colors.edgeMarker, theme.colorScheme.outline);
      expect(colors.glow, isFalse);
      // The deterministic Material selection pair is still what the rail uses.
      expect(colors.indicator, theme.colorScheme.secondaryContainer);
      expect(colors.selectedForeground, theme.colorScheme.onSecondaryContainer);
      // And the mandatory 2 dp indicator outline is still present.
      expect(colors.outline?.width, ForgeBorders.focus);

      expect(
        find.descendant(
          of: find.byType(NavigationRail),
          matching: markerFinder(colors.edgeMarker!),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets('selection is never carried by the marker alone', (
    WidgetTester tester,
  ) async {
    await pumpShell(tester);
    final NavigationRail rail = tester.widget<NavigationRail>(
      find.byType(NavigationRail),
    );
    // The platform selected state, the indicator container, and the distinct
    // selected foreground all still say "selected" (`NFR-A11Y-003`).
    expect(rail.selectedIndex, isNotNull);
    expect(rail.indicatorColor, isNotNull);
    expect(rail.selectedIconTheme?.color, isNotNull);
    expect(
      rail.selectedIconTheme?.color,
      isNot(rail.unselectedIconTheme?.color),
    );
  });

  testWidgets('the marker is static, so reduced motion has nothing to suppress '
      '(UXR-TKN-007)', (WidgetTester tester) async {
    await pumpShell(tester);
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });
}
