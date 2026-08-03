import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/appearance/appearance_providers.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/forge_intensity.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/settings/application/appearance_preferences_store.dart';
import 'package:forge/features/settings/domain/appearance_preferences.dart';
import 'package:forge/features/settings/presentation/settings_screen.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// Widget tests for the two appearance controls in the Settings hub: **Theme**
/// (Light / Dark / System, `G1`) and **Visual intensity** (Calm / Forge, `G2`).
///
/// They render the real [SettingsScreen] so the rows are exercised where the
/// user meets them — inside the **Experience** category, participating in the
/// hub's search — and assert the full loop: the control reflects the stored
/// preference, tapping it moves the provider that every `MaterialApp` binds
/// `themeMode` to, and the change is written back to the durable store.
void main() {
  final ProfileId profile = ProfileId('profile-appearance');

  GoRouter buildRouter() => GoRouter(
    initialLocation: '/settings',
    routes: <RouteBase>[
      GoRoute(
        path: '/settings',
        builder: (_, _) =>
            const Scaffold(body: SafeArea(child: SettingsScreen())),
      ),
      GoRoute(
        path: '/search',
        builder: (_, _) => const Scaffold(body: Text('AT: /search')),
      ),
    ],
  );

  /// Pumps the Settings hub with a real in-memory preference store bound, and
  /// returns the container so the test can read the resolved providers.
  Future<({ProviderContainer container, AppearancePreferencesStore store})>
  pump(WidgetTester tester, {AppearancePreferences? seeded}) async {
    tester.view.physicalSize = const Size(1100, 2200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final AppearancePreferencesStore store =
        InMemoryAppearancePreferencesStore();
    if (seeded != null) {
      await store.save(profile, seeded);
    }
    final GoRouter router = buildRouter();
    addTearDown(router.dispose);

    final ProviderContainer container = ProviderContainer.test(
      overrides: [
        appearanceProfileProvider.overrideWithValue(profile),
        appearancePreferencesStoreProvider.overrideWithValue(store),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ForgeTheme.light(),
          darkTheme: ForgeTheme.dark(),
          themeMode: ThemeMode.light,
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (container: container, store: store);
  }

  testWidgets('both appearance rows sit in the Experience category', (
    WidgetTester tester,
  ) async {
    await pump(tester);
    expect(find.text('Experience'), findsOneWidget);
    expect(find.text('Theme'), findsOneWidget);
    expect(find.text('Visual intensity'), findsOneWidget);
    // Every segment is offered.
    expect(find.text('System'), findsOneWidget);
    expect(find.text('Light'), findsOneWidget);
    expect(find.text('Dark'), findsOneWidget);
    expect(find.text('Calm'), findsOneWidget);
  });

  testWidgets('the intensity row states that reduced motion is still honored', (
    WidgetTester tester,
  ) async {
    await pump(tester);
    // Calm is an extra choice on top of the OS setting, never a replacement.
    expect(
      find.textContaining(
        "device's reduced-motion setting is always respected",
      ),
      findsOneWidget,
    );
  });

  testWidgets('defaults resolve to dark theme at Forge intensity', (
    WidgetTester tester,
  ) async {
    final ({ProviderContainer container, AppearancePreferencesStore store}) t =
        await pump(tester);
    expect(t.container.read(forgeThemeModeProvider), ThemeMode.dark);
    expect(t.container.read(forgeIntensityProvider), ForgeIntensity.forge);
  });

  testWidgets('a stored preference hydrates the controls and the theme mode', (
    WidgetTester tester,
  ) async {
    final ({ProviderContainer container, AppearancePreferencesStore store}) t =
        await pump(
          tester,
          seeded: const AppearancePreferences(
            themeChoice: ForgeThemeChoice.system,
            intensity: ForgeIntensity.calm,
          ),
        );
    expect(t.container.read(forgeThemeModeProvider), ThemeMode.system);
    expect(t.container.read(forgeIntensityProvider), ForgeIntensity.calm);
  });

  testWidgets('choosing Light moves the theme mode and persists it', (
    WidgetTester tester,
  ) async {
    final ({ProviderContainer container, AppearancePreferencesStore store}) t =
        await pump(tester);

    await tester.tap(find.text('Light'));
    await tester.pumpAndSettle();

    expect(t.container.read(forgeThemeModeProvider), ThemeMode.light);
    expect(
      (await t.store.load(profile)).themeChoice,
      ForgeThemeChoice.light,
      reason: 'the choice must survive a restart (device-local, not synced)',
    );
  });

  testWidgets('choosing System hands the decision to the platform', (
    WidgetTester tester,
  ) async {
    final ({ProviderContainer container, AppearancePreferencesStore store}) t =
        await pump(tester);

    await tester.tap(find.text('System'));
    await tester.pumpAndSettle();

    expect(t.container.read(forgeThemeModeProvider), ThemeMode.system);
    expect((await t.store.load(profile)).themeChoice, ForgeThemeChoice.system);
  });

  testWidgets('choosing Calm switches intensity and persists it', (
    WidgetTester tester,
  ) async {
    final ({ProviderContainer container, AppearancePreferencesStore store}) t =
        await pump(tester);

    await tester.tap(find.text('Calm'));
    await tester.pumpAndSettle();

    expect(t.container.read(forgeIntensityProvider), ForgeIntensity.calm);
    expect((await t.store.load(profile)).intensity, ForgeIntensity.calm);
    // Theme is untouched: the two preferences are independent.
    expect(t.container.read(forgeThemeModeProvider), ThemeMode.dark);
  });

  testWidgets('the two preferences are stored independently', (
    WidgetTester tester,
  ) async {
    final ({ProviderContainer container, AppearancePreferencesStore store}) t =
        await pump(tester);

    await tester.tap(find.text('Light'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Calm'));
    await tester.pumpAndSettle();

    final AppearancePreferences saved = await t.store.load(profile);
    expect(saved.themeChoice, ForgeThemeChoice.light);
    expect(saved.intensity, ForgeIntensity.calm);
  });

  group('search terms', () {
    Future<void> search(WidgetTester tester, String query) async {
      await tester.enterText(find.byType(TextField), query);
      await tester.pumpAndSettle();
    }

    testWidgets('"dark" finds the Theme row', (WidgetTester tester) async {
      await pump(tester);
      await search(tester, 'dark');
      expect(find.text('Experience'), findsOneWidget);
      expect(find.text('Theme'), findsOneWidget);
      expect(find.text('Visual intensity'), findsNothing);
    });

    testWidgets('"appearance" finds both rows', (WidgetTester tester) async {
      await pump(tester);
      await search(tester, 'appearance');
      expect(find.text('Theme'), findsOneWidget);
      expect(find.text('Visual intensity'), findsOneWidget);
    });

    testWidgets('"glow" finds the Visual intensity row', (
      WidgetTester tester,
    ) async {
      await pump(tester);
      await search(tester, 'glow');
      expect(find.text('Visual intensity'), findsOneWidget);
      expect(find.text('Theme'), findsNothing);
    });

    testWidgets('"light" and "theme" both reach the Theme row', (
      WidgetTester tester,
    ) async {
      await pump(tester);
      await search(tester, 'theme');
      expect(find.text('Theme'), findsOneWidget);
      await search(tester, 'light');
      expect(find.text('Theme'), findsOneWidget);
    });
  });
}
