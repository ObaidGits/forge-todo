import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/navigation/forge_scaffold.dart';
import 'package:forge/app/navigation/forge_shell_state.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// Widget coverage for the `ForgeScaffold` per-class navigation surfaces,
/// compact bottom-label integrity, and locked/maintenance shell states
/// (design.md "Adaptive shell algorithm" navigation-surface table, "Pane
/// constants", the `ForgeScaffold` row in "Shared component contracts", and the
/// "Bottom-chrome budget" table).
///
/// The router wraps the real [ForgeScaffold] in a `ShellRoute` with inert
/// placeholder bodies so the tests exercise only the shell's navigation
/// surfaces, label geometry, and gating — not feature-screen data.
///
/// **Validates: Requirements UXR-SHL-003, UXR-SHL-004, UXR-CMP-003,
/// UXR-STA-006**
void main() {
  const List<String> shellRoutes = <String>[
    '/today',
    '/tasks',
    '/goals',
    '/notes',
    '/settings',
  ];

  GoRouter buildRouter(String initialLocation, ForgeShellState shellState) {
    return GoRouter(
      initialLocation: initialLocation,
      routes: <RouteBase>[
        ShellRoute(
          builder: (BuildContext context, GoRouterState state, Widget child) =>
              ForgeScaffold(
                showMenuBar: false,
                shellState: shellState,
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
    ForgeShellState shellState = ForgeShellState.normal,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final GoRouter router = buildRouter(initialLocation, shellState);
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

  group('navigation surface per class (UXR-SHL-003)', () {
    testWidgets('compact renders the bottom navigation bar, no rail', (
      WidgetTester tester,
    ) async {
      await pumpShell(tester, size: const Size(400, 800));
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.byType(NavigationRail), findsNothing);
    });

    testWidgets('medium binds the 80 dp rail width token (not extended)', (
      WidgetTester tester,
    ) async {
      await pumpShell(tester, size: const Size(700, 900));
      expect(find.byType(NavigationBar), findsNothing);
      final NavigationRail rail = tester.widget<NavigationRail>(
        find.byType(NavigationRail),
      );
      expect(rail.extended, isFalse);
      // The rail width is bound to the 80 dp navigation token rather than the
      // Material default (72 dp). With labelType.all the rail floor is the
      // token width; it only grows to keep primary labels legible.
      expect(rail.minWidth, ForgeNavigationTokens.railWidth);
      expect(rail.minExtendedWidth, ForgeNavigationTokens.extendedRailWidth);
      final double railWidth = tester
          .getSize(find.byType(NavigationRail))
          .width;
      expect(railWidth, greaterThanOrEqualTo(ForgeNavigationTokens.railWidth));
    });

    testWidgets('expanded binds the 80 dp rail width token (not extended)', (
      WidgetTester tester,
    ) async {
      await pumpShell(tester, size: const Size(1000, 900));
      final NavigationRail rail = tester.widget<NavigationRail>(
        find.byType(NavigationRail),
      );
      expect(rail.extended, isFalse);
      expect(rail.minWidth, ForgeNavigationTokens.railWidth);
      final double railWidth = tester
          .getSize(find.byType(NavigationRail))
          .width;
      expect(railWidth, greaterThanOrEqualTo(ForgeNavigationTokens.railWidth));
    });

    testWidgets('large renders the 216 dp extended rail', (
      WidgetTester tester,
    ) async {
      await pumpShell(tester, size: const Size(1300, 900));
      final NavigationRail rail = tester.widget<NavigationRail>(
        find.byType(NavigationRail),
      );
      expect(rail.extended, isTrue);
      expect(rail.minExtendedWidth, ForgeNavigationTokens.extendedRailWidth);
      // The extended rail width is pinned to the 216 dp token.
      final double railWidth = tester
          .getSize(find.byType(NavigationRail))
          .width;
      expect(railWidth, ForgeNavigationTokens.extendedRailWidth);
    });
  });

  group('compact bottom-label integrity (UXR-SHL-004)', () {
    testWidgets('keeps all five destinations with labels always shown', (
      WidgetTester tester,
    ) async {
      await pumpShell(tester, size: const Size(400, 800));
      final NavigationBar bar = tester.widget<NavigationBar>(
        find.byType(NavigationBar),
      );
      expect(bar.destinations, hasLength(5));
      expect(bar.labelBehavior, NavigationDestinationLabelBehavior.alwaysShow);
    });

    testWidgets('bar sits at the 80 dp token floor when labels fit one line', (
      WidgetTester tester,
    ) async {
      // The widest compact width, where every primary label still fits one
      // line. "The Forge" (C1) is now the longest primary label, so the
      // one-line width sits near the top of the compact class; below it the
      // bar grows rather than truncating, which the next two tests cover.
      await pumpShell(tester, size: const Size(599, 800));
      final NavigationBar bar = tester.widget<NavigationBar>(
        find.byType(NavigationBar),
      );
      expect(bar.height, ForgeNavigationTokens.compactBarMinHeight);
    });

    testWidgets('bar grows (never truncates) when a label needs two lines', (
      WidgetTester tester,
    ) async {
      // At a narrow width the longest primary label ("The Forge") no longer
      // fits one line; the bar grows above the 80 dp floor rather than
      // truncating it.
      await pumpShell(tester, size: const Size(400, 800));
      final NavigationBar bar = tester.widget<NavigationBar>(
        find.byType(NavigationBar),
      );
      expect(
        bar.height,
        greaterThan(ForgeNavigationTokens.compactBarMinHeight),
      );
    });

    testWidgets('bar grows (never shrinks) rather than truncate at 200% text', (
      WidgetTester tester,
    ) async {
      await pumpShell(tester, size: const Size(400, 800), textScale: 2.0);
      final NavigationBar bar = tester.widget<NavigationBar>(
        find.byType(NavigationBar),
      );
      expect(
        bar.height,
        greaterThan(ForgeNavigationTokens.compactBarMinHeight),
      );
      // Labels are not hidden: every primary label is still present inside the
      // bar (scoped so the AppBar route title does not double-count).
      Finder barLabel(String text) => find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text(text),
      );
      expect(barLabel('The Forge'), findsOneWidget);
      expect(barLabel('Tasks'), findsOneWidget);
      expect(barLabel('Progress'), findsOneWidget);
      expect(barLabel('Notes'), findsOneWidget);
      expect(barLabel('More'), findsOneWidget);
    });

    testWidgets('all five destinations render at equal width', (
      WidgetTester tester,
    ) async {
      await pumpShell(tester, size: const Size(400, 800));
      final Iterable<Element> destinations = find
          .byType(NavigationDestination)
          .evaluate();
      expect(destinations, hasLength(5));
      final List<double> widths = find
          .byType(NavigationDestination)
          .evaluate()
          .map((Element e) => tester.getSize(find.byWidget(e.widget)).width)
          .toList(growable: false);
      for (final double width in widths) {
        expect(width, closeTo(widths.first, 0.5));
      }
    });
  });

  group('locked / maintenance shell states (UXR-CMP-003, UXR-STA-006)', () {
    testWidgets('normal state shows no gate', (WidgetTester tester) async {
      await pumpShell(tester, size: const Size(400, 800));
      expect(find.text('Forge is locked'), findsNothing);
      expect(find.text('Forge is completing maintenance'), findsNothing);
      expect(find.byType(NavigationBar), findsOneWidget);
    });

    testWidgets('locked state gates the shell with reason and next step', (
      WidgetTester tester,
    ) async {
      await pumpShell(
        tester,
        size: const Size(400, 800),
        shellState: ForgeShellState.locked,
      );
      expect(find.text('Forge is locked'), findsOneWidget);
      expect(find.textContaining('Unlock Forge to continue'), findsOneWidget);
      // The underlying shell stays mounted (drafts survive) but is made inert.
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.byType(IgnorePointer), findsWidgets);
    });

    testWidgets('maintenance state gates the shell with reason and next step', (
      WidgetTester tester,
    ) async {
      await pumpShell(
        tester,
        size: const Size(400, 800),
        shellState: ForgeShellState.maintenance,
      );
      expect(find.text('Forge is completing maintenance'), findsOneWidget);
      expect(find.textContaining('Try again in a moment'), findsOneWidget);
    });
  });
}
