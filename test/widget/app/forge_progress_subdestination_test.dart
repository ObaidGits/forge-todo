import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/navigation/forge_progress_subdestination.dart';
import 'package:forge/app/navigation/forge_scaffold.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// Widget coverage for the scaffold wiring of the session-local last-safe
/// Progress subdestination (`UXR-IA-005`, design.md IA table "Default on
/// activation: Last safe subdestination, else `/goals`").
///
/// Activating Progress when it is not selected navigates to the last safe
/// subdestination (else `/goals`); navigating within Progress updates the
/// session value; an unavailable remembered value falls back to `/goals`.
///
/// **Validates: Requirements UXR-IA-005**
void main() {
  const List<String> shellRoutes = <String>[
    '/today',
    '/tasks',
    '/goals',
    '/learn',
    '/habits',
    '/notes',
    '/settings',
  ];

  GoRouter buildRouter({
    required ForgeProgressSubdestinationStore store,
    String initialLocation = '/today',
    ProgressSubdestinationAvailability? guard,
  }) {
    return GoRouter(
      initialLocation: initialLocation,
      routes: <RouteBase>[
        ShellRoute(
          builder: (BuildContext context, GoRouterState state, Widget child) =>
              ForgeScaffold(
                showMenuBar: false,
                progressSubdestinations: store,
                progressSubdestinationGuard: guard,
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

  Future<void> pumpCompact(WidgetTester tester, GoRouter router) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp.router(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ForgeTheme.light(),
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();
  }

  String currentPath(GoRouter router) =>
      router.routerDelegate.currentConfiguration.uri.path;

  testWidgets(
    'activating Progress with nothing remembered navigates to /goals',
    (WidgetTester tester) async {
      final ForgeProgressSubdestinationStore store =
          ForgeProgressSubdestinationStore();
      final GoRouter router = buildRouter(store: store);
      addTearDown(router.dispose);
      await pumpCompact(tester, router);

      await tester.tap(find.text('Progress'));
      await tester.pumpAndSettle();

      // No switcher opens on first activation; it navigates to the default.
      expect(find.byType(BottomSheet), findsNothing);
      expect(currentPath(router), '/goals');
    },
  );

  testWidgets(
    'navigating within Progress updates the session and is restored on activation',
    (WidgetTester tester) async {
      final ForgeProgressSubdestinationStore store =
          ForgeProgressSubdestinationStore();
      final GoRouter router = buildRouter(store: store);
      addTearDown(router.dispose);
      await pumpCompact(tester, router);

      // Navigate deep within Progress (as a feature screen would).
      router.go('/habits');
      await tester.pumpAndSettle();
      expect(store.lastSafe, '/habits');

      // Leave Progress, then re-activate it from a non-Progress destination.
      await tester.tap(find.text('The Forge'));
      await tester.pumpAndSettle();
      expect(currentPath(router), '/today');

      await tester.tap(find.text('Progress'));
      await tester.pumpAndSettle();

      // Resolves to the last safe subdestination rather than /goals.
      expect(find.byType(BottomSheet), findsNothing);
      expect(currentPath(router), '/habits');
    },
  );

  testWidgets('an unavailable remembered subdestination falls back to /goals', (
    WidgetTester tester,
  ) async {
    final ForgeProgressSubdestinationStore store =
        ForgeProgressSubdestinationStore();
    // The guard reports every remembered value unavailable (deleted/locked/
    // unavailable/release-inapplicable).
    final GoRouter router = buildRouter(
      store: store,
      guard: (String _) => false,
    );
    addTearDown(router.dispose);
    await pumpCompact(tester, router);

    router.go('/learn');
    await tester.pumpAndSettle();
    expect(store.lastSafe, '/learn');

    await tester.tap(find.text('The Forge'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Progress'));
    await tester.pumpAndSettle();

    // The guard forces the table default despite a remembered value.
    expect(currentPath(router), '/goals');
  });
}
