import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/settings/presentation/settings_screen.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// Widget tests for the Settings hub migrated to the Forge Foundry composed
/// anatomy (`UXR-SCR-008`, `UXR-SCR-009`, `UXR-STA-006`).
///
/// These render [SettingsScreen] directly over a small local router so the
/// searchable-categories behaviour, the preserved rows, and the list → detail
/// navigation are exercised in isolation from the rest of the app shell.
void main() {
  // A row rendered by a destination route so navigation can be asserted.
  Widget marker(String location) =>
      Scaffold(body: Center(child: Text('AT: $location')));

  GoRouter buildRouter({Widget? appLockTile, Widget? accountSyncTile}) {
    return GoRouter(
      initialLocation: '/settings',
      routes: <RouteBase>[
        GoRoute(
          path: '/settings',
          builder: (_, _) => Scaffold(
            body: SafeArea(
              child: SettingsScreen(
                appLockTile: appLockTile,
                accountSyncTile: accountSyncTile,
              ),
            ),
          ),
        ),
        GoRoute(
          path: '/settings/areas',
          builder: (_, _) => marker('/settings/areas'),
        ),
        GoRoute(
          path: '/settings/notifications',
          builder: (_, _) => marker('/settings/notifications'),
        ),
        GoRoute(path: '/search', builder: (_, _) => marker('/search')),
        GoRoute(path: '/recovery', builder: (_, _) => marker('/recovery')),
        GoRoute(path: '/fitness', builder: (_, _) => marker('/fitness')),
        GoRoute(path: '/insights', builder: (_, _) => marker('/insights')),
        GoRoute(path: '/dashboard', builder: (_, _) => marker('/dashboard')),
      ],
    );
  }

  Future<void> pump(
    WidgetTester tester, {
    Widget? appLockTile,
    Widget? accountSyncTile,
  }) async {
    tester.view.physicalSize = const Size(1100, 2200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final GoRouter router = buildRouter(
      appLockTile: appLockTile,
      accountSyncTile: accountSyncTile,
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp.router(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ForgeTheme.light(),
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('given_settings_when_opened_then_shows_heading_and_search', (
    WidgetTester tester,
  ) async {
    await pump(tester);
    // Heading + the searchable-categories search field (UXR-SCR-008).
    expect(find.text('Settings'), findsWidgets);
    expect(find.text('Search settings'), findsWidgets);
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('given_settings_when_opened_then_shows_the_four_categories', (
    WidgetTester tester,
  ) async {
    await pump(tester);
    expect(find.text('Experience'), findsOneWidget);
    expect(find.text('Privacy & security'), findsOneWidget);
    expect(find.text('Your data'), findsOneWidget);
    expect(find.text('Capabilities'), findsOneWidget);
    // Preserved rows.
    expect(find.text('Life Areas'), findsWidgets);
    expect(find.textContaining('Version'), findsOneWidget);
  });

  testWidgets('given_settings_when_life_areas_tapped_then_navigates', (
    WidgetTester tester,
  ) async {
    await pump(tester);
    await tester.tap(find.text('Life Areas').first);
    await tester.pumpAndSettle();
    // List → detail: the row opens its focused route (UXR-SCR-008).
    expect(find.text('AT: /settings/areas'), findsOneWidget);
  });

  testWidgets('given_settings_search_when_query_matches_then_filters_rows', (
    WidgetTester tester,
  ) async {
    await pump(tester);
    await tester.enterText(find.byType(TextField), 'fitness');
    await tester.pumpAndSettle();
    // Only the matching category/row remains.
    expect(find.text('Capabilities'), findsOneWidget);
    expect(find.text('Fitness'), findsOneWidget);
    expect(find.text('Life Areas'), findsNothing);
    expect(find.text('Experience'), findsNothing);
  });

  testWidgets('given_settings_search_when_no_match_then_shows_state_view', (
    WidgetTester tester,
  ) async {
    await pump(tester);
    await tester.enterText(find.byType(TextField), 'zzzznomatch');
    await tester.pumpAndSettle();
    // Honest no-match state instead of a blank list (UXR-SCR-009).
    expect(find.text('No matching settings'), findsOneWidget);
    expect(find.textContaining('zzzznomatch'), findsWidgets);
    // Clearing search restores the categories.
    await tester.tap(find.text('Clear search'));
    await tester.pumpAndSettle();
    expect(find.text('Experience'), findsOneWidget);
    expect(find.text('No matching settings'), findsNothing);
  });

  testWidgets('given_injected_app_lock_tile_then_shown_in_privacy_category', (
    WidgetTester tester,
  ) async {
    await pump(tester, appLockTile: const _FakeTile(label: 'App lock (PIN)'));
    expect(find.text('App lock (PIN)'), findsOneWidget);
    // Its keywords participate in search.
    await tester.enterText(find.byType(TextField), 'pin');
    await tester.pumpAndSettle();
    expect(find.text('Privacy & security'), findsOneWidget);
    expect(find.text('App lock (PIN)'), findsOneWidget);
    expect(find.text('Capabilities'), findsNothing);
  });

  testWidgets('given_no_injected_tiles_then_privacy_still_shows_data_promise', (
    WidgetTester tester,
  ) async {
    await pump(tester);
    // With no app-lock tile injected, the local-first data promise keeps the
    // Privacy & security category meaningful (never an empty header).
    expect(find.text('Privacy & security'), findsOneWidget);
    expect(
      find.textContaining('All your data stays on this device'),
      findsOneWidget,
    );
  });
}

/// A stand-in for the composition-slot tiles the router injects (app lock /
/// account & sync), so the hub can be tested without importing another
/// feature's presentation.
final class _FakeTile extends StatelessWidget {
  const _FakeTile({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => ListTile(title: Text(label));
}
