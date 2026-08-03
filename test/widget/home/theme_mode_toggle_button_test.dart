import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/appearance/appearance_providers.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/features/home/presentation/home_providers.dart';
import 'package:forge/features/home/presentation/today_screen.dart';
import 'package:forge/features/home/presentation/widgets/theme_mode_toggle_button.dart';
import 'package:forge/features/settings/application/appearance_preferences_store.dart';
import 'package:forge/features/settings/domain/appearance_preferences.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

import '../../database/home/home_test_support.dart';

/// Widget tests for the home header's one-tap light/dark switch (`G1`).
///
/// The toggle is rendered where the user meets it — inside the real Today
/// header — so placement, the action-naming tooltip/semantics label, and the
/// minimum touch target are all exercised against the shipped surface. Every
/// assertion about the outcome reads the appearance provider the whole app
/// binds its `themeMode` to, never the icon alone.
///
/// **Validates: `G1`, `NFR-A11Y-001`, `UXR-TKN-006`**
void main() {
  late HomeHarness h;

  setUp(() async {
    h = await HomeHarness.open();
  });

  tearDown(() async {
    await h.close();
  });

  /// Pumps the real Today screen with a live in-memory appearance store bound,
  /// optionally seeded with a stored theme choice and a platform brightness.
  Future<ProviderContainer> pumpToday(
    WidgetTester tester, {
    ForgeThemeChoice? stored,
    Brightness platformBrightness = Brightness.light,
    Size size = const Size(1000, 1600),
  }) async {
    int seq = 0;
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    tester.platformDispatcher.platformBrightnessTestValue = platformBrightness;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);

    final AppearancePreferencesStore appearance =
        InMemoryAppearancePreferencesStore();
    if (stored != null) {
      await appearance.save(
        h.profileId,
        AppearancePreferences.defaults.withThemeChoice(stored),
      );
    }

    final ProviderContainer container = ProviderContainer.test(
      overrides: [
        activeProfileProvider.overrideWithValue(h.profileId),
        quickCaptureAreaProvider.overrideWithValue(h.tasks.lifeAreaId),
        taskQueryServiceProvider.overrideWith((Ref ref) => h.queryService),
        taskCommandServiceProvider.overrideWith((Ref ref) => h.tasks.service),
        homeLayoutStoreProvider.overrideWithValue(h.layoutStore),
        homeClockProvider.overrideWithValue(h.tasks.clock),
        commandIdFactoryProvider.overrideWithValue(
          () => CommandId('cmd-t-${seq++}'),
        ),
        appearanceProfileProvider.overrideWithValue(h.profileId),
        appearancePreferencesStoreProvider.overrideWithValue(appearance),
      ],
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ForgeTheme.light(),
          darkTheme: ForgeTheme.dark(),
          home: const Scaffold(body: TodayScreen()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  ForgeThemeChoice choiceOf(ProviderContainer container) =>
      container.read(appearancePreferencesProvider).themeChoice;

  Finder toggle() => find.byType(ThemeModeToggleButton);

  /// The accessible name assistive technology announces for the toggle. An
  /// `IconButton`'s `tooltip` is what carries it (the icon itself is excluded
  /// from semantics), so either carrier counts as the accessible name.
  String accessibleName(WidgetTester tester) {
    final SemanticsData data = tester.getSemantics(toggle()).getSemanticsData();
    expect(data.flagsCollection.isButton, isTrue);
    return data.label.isNotEmpty ? data.label : data.tooltip;
  }

  testWidgets('the theme switch is the first trailing control in the header', (
    WidgetTester tester,
  ) async {
    await pumpToday(tester);

    expect(toggle(), findsOneWidget);
    // Header order is Theme → Dashboard → Reorder sections.
    final double theme = tester.getTopLeft(toggle()).dx;
    final double reorder = tester.getTopLeft(find.byIcon(Icons.reorder)).dx;
    expect(theme, lessThan(reorder));
  });

  testWidgets('tapping while dark selects an explicit light theme', (
    WidgetTester tester,
  ) async {
    final ProviderContainer container = await pumpToday(
      tester,
      stored: ForgeThemeChoice.dark,
    );
    expect(choiceOf(container), ForgeThemeChoice.dark);

    await tester.tap(toggle());
    await tester.pumpAndSettle();

    expect(choiceOf(container), ForgeThemeChoice.light);
    expect(container.read(forgeThemeModeProvider), ThemeMode.light);
  });

  testWidgets('tapping while light selects an explicit dark theme', (
    WidgetTester tester,
  ) async {
    final ProviderContainer container = await pumpToday(
      tester,
      stored: ForgeThemeChoice.light,
    );
    expect(choiceOf(container), ForgeThemeChoice.light);

    await tester.tap(toggle());
    await tester.pumpAndSettle();

    expect(choiceOf(container), ForgeThemeChoice.dark);
    expect(container.read(forgeThemeModeProvider), ThemeMode.dark);
  });

  testWidgets(
    'tapping while following a dark platform moves to an explicit light theme',
    (WidgetTester tester) async {
      final ProviderContainer container = await pumpToday(
        tester,
        stored: ForgeThemeChoice.system,
        platformBrightness: Brightness.dark,
      );
      expect(choiceOf(container), ForgeThemeChoice.system);

      await tester.tap(toggle());
      await tester.pumpAndSettle();

      // The tap flips what is on screen, so following the OS is never a no-op.
      expect(choiceOf(container), ForgeThemeChoice.light);
    },
  );

  testWidgets(
    'tapping while following a light platform moves to an explicit dark theme',
    (WidgetTester tester) async {
      final ProviderContainer container = await pumpToday(
        tester,
        stored: ForgeThemeChoice.system,
      );
      expect(choiceOf(container), ForgeThemeChoice.system);

      await tester.tap(toggle());
      await tester.pumpAndSettle();

      expect(choiceOf(container), ForgeThemeChoice.dark);
    },
  );

  testWidgets('the explicit choice is written to the durable store', (
    WidgetTester tester,
  ) async {
    final ProviderContainer container = await pumpToday(
      tester,
      stored: ForgeThemeChoice.dark,
    );

    await tester.tap(toggle());
    await tester.pumpAndSettle();

    final AppearancePreferences saved = await container
        .read(appearancePreferencesStoreProvider)
        .load(h.profileId);
    expect(saved.themeChoice, ForgeThemeChoice.light);
  });

  testWidgets('the tooltip and accessible label name the action and flip with '
      'state', (WidgetTester tester) async {
    final SemanticsHandle semantics = tester.ensureSemantics();

    await pumpToday(tester, stored: ForgeThemeChoice.dark);

    // Currently dark: the control offers light, and says so.
    expect(
      tester.widget<IconButton>(find.byType(IconButton).first).tooltip,
      'Switch to light theme',
    );
    expect(find.byIcon(Icons.light_mode_outlined), findsOneWidget);
    expect(accessibleName(tester), 'Switch to light theme');

    await tester.tap(toggle());
    await tester.pumpAndSettle();

    // Now light: the label describes the next action, not the current state.
    expect(
      tester.widget<IconButton>(find.byType(IconButton).first).tooltip,
      'Switch to dark theme',
    );
    expect(find.byIcon(Icons.dark_mode_outlined), findsOneWidget);
    expect(accessibleName(tester), 'Switch to dark theme');

    semantics.dispose();
  });

  testWidgets('the theme switch meets the minimum touch target', (
    WidgetTester tester,
  ) async {
    await pumpToday(tester, stored: ForgeThemeChoice.dark);

    final Size size = tester.getSize(toggle());
    expect(
      size.width,
      greaterThanOrEqualTo(ForgeSizes.minimumInteractiveDimension),
    );
    expect(
      size.height,
      greaterThanOrEqualTo(ForgeSizes.minimumInteractiveDimension),
    );
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    expect(tester.takeException(), isNull);
  });
}
