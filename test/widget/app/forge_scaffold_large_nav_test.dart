import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/navigation/forge_scaffold.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// Widget coverage for the large-navigation rail (design.md "Large
/// navigation"). At `large` the shell renders the nine direct destinations in
/// canonical order via a `NavigationRail`, and the selected rail index derives
/// from the single authoritative route→destination map so More-grouped routes
/// select the final More entry.
///
/// The router below wraps the real [ForgeScaffold] in a `ShellRoute` with inert
/// placeholder bodies, isolating shell navigation from feature-screen data so
/// the test asserts only shell selection behavior.
///
/// **Validates: Requirements UXR-IA-002**
void main() {
  const List<String> shellRoutes = <String>[
    '/today',
    '/tasks',
    '/goals',
    '/learn',
    '/habits',
    '/notes',
    '/planner',
    '/focus',
    // More-grouped routes: their selected large destination is More.
    '/fitness',
    '/insights',
    '/dashboard',
    '/recovery',
    '/account-sync',
    '/settings',
    // Search is a global utility routing under Today, not a destination.
    '/search',
  ];

  GoRouter buildRouter(String initialLocation) {
    return GoRouter(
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
  }

  Future<NavigationRail> pumpAt(
    WidgetTester tester,
    String initialLocation,
  ) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final GoRouter router = buildRouter(initialLocation);
    addTearDown(router.dispose);
    await tester.pumpWidget(
      MaterialApp.router(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ForgeTheme.light(),
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();
    return tester.widget<NavigationRail>(find.byType(NavigationRail));
  }

  testWidgets('renders the nine direct destinations in canonical order', (
    WidgetTester tester,
  ) async {
    final NavigationRail rail = await pumpAt(tester, '/today');
    final List<String?> labels = rail.destinations
        .map(
          (NavigationRailDestination destination) =>
              (destination.label as Text).data,
        )
        .toList(growable: false);
    expect(labels, <String>[
      'The Forge',
      'Tasks',
      'Goals',
      'Learn',
      'Habits',
      'Notes',
      'Planner',
      'Focus',
      'More',
    ]);
  });

  testWidgets('the extended rail is used at large width', (
    WidgetTester tester,
  ) async {
    final NavigationRail rail = await pumpAt(tester, '/today');
    expect(rail.extended, isTrue);
    expect(rail.destinations, hasLength(9));
  });

  testWidgets('each of the nine direct routes selects itself', (
    WidgetTester tester,
  ) async {
    const List<String> directRoutes = <String>[
      '/today',
      '/tasks',
      '/goals',
      '/learn',
      '/habits',
      '/notes',
      '/planner',
      '/focus',
      '/settings',
    ];
    for (int index = 0; index < directRoutes.length; index++) {
      final NavigationRail rail = await pumpAt(tester, directRoutes[index]);
      expect(
        rail.selectedIndex,
        index,
        reason: '${directRoutes[index]} must select rail index $index',
      );
    }
  });

  testWidgets(
    'More-grouped routes select the final More destination at large width',
    (WidgetTester tester) async {
      const List<String> moreRoutes = <String>[
        '/dashboard',
        '/fitness',
        '/insights',
        '/recovery',
        '/account-sync',
        '/settings',
      ];
      for (final String route in moreRoutes) {
        final NavigationRail rail = await pumpAt(tester, route);
        expect(
          rail.selectedIndex,
          8,
          reason: '$route must select the More (settings) rail entry',
        );
      }
    },
  );

  testWidgets('Search selects Today at large width but titles "Search"', (
    WidgetTester tester,
  ) async {
    final NavigationRail rail = await pumpAt(tester, '/search');
    expect(rail.selectedIndex, 0);
    expect(find.widgetWithText(AppBar, 'Search'), findsOneWidget);
  });
}
