import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/capture/quick_capture_field.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/components/section.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/home/presentation/home_providers.dart';
import 'package:forge/features/home/presentation/today_screen.dart';
import 'package:forge/features/home/presentation/widgets/forge_heat_strip.dart';
import 'package:forge/features/home/presentation/widgets/forge_hero.dart';
import 'package:forge/features/tasks/domain/task_due.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

import '../../database/home/home_test_support.dart';

/// Vertical **rhythm** tests for the Today surface (`C11`).
///
/// **Validates: UXR-TKN-006, UXR-TKN-008** — related things sit closer than
/// unrelated things. Every gap on Today used to be 16 dp or 24 dp, so the hero,
/// the instrument panels, the capture field and eight sections read as one
/// evenly-spaced list; the screen looked generated because nothing grouped.
///
/// The assertions below are measured from the **rendered geometry** of the real
/// widgets, not read back off the token constants, because a token that nothing
/// consumes proves nothing. What matters is the ratio: the gap between two zones
/// is strictly greater than the gap inside the instrument cluster, and the
/// section list is tighter still than the zone gaps above it.
void main() {
  late HomeHarness h;

  setUp(() async {
    h = await HomeHarness.open();
  });

  tearDown(() async {
    await h.close();
  });

  Future<void> pumpToday(
    WidgetTester tester, {
    Size size = const Size(700, 3200),
  }) async {
    int seq = 0;
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          activeProfileProvider.overrideWithValue(h.profileId),
          quickCaptureAreaProvider.overrideWithValue(h.tasks.lifeAreaId),
          taskQueryServiceProvider.overrideWith((Ref ref) => h.queryService),
          taskCommandServiceProvider.overrideWith((Ref ref) => h.tasks.service),
          homeLayoutStoreProvider.overrideWithValue(h.layoutStore),
          homeClockProvider.overrideWithValue(h.tasks.clock),
          commandIdFactoryProvider.overrideWithValue(
            () => CommandId('cmd-r-${seq++}'),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ForgeTheme.light(),
          home: const Scaffold(body: TodayScreen()),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// A crowded-enough day: four actionable items clears the Anvil threshold, so
  /// every beat of the rhythm is on screen at once.
  Future<void> seedBusyDay() async {
    for (int i = 0; i < 4; i++) {
      await h.createTask(
        seed: 'due$i',
        title: 'Task $i',
        due: TaskDue.onDate('2024-06-15'),
      );
    }
  }

  double gapBetween(WidgetTester tester, Finder above, Finder below) =>
      tester.getRect(below).top - tester.getRect(above).bottom;

  testWidgets('the rendered rhythm groups related things and separates zones', (
    WidgetTester tester,
  ) async {
    await seedBusyDay();
    await pumpToday(tester);

    // Every beat is present.
    expect(find.byType(ForgeHeroHeader), findsOneWidget);
    expect(find.byType(ForgeStrengthPanel), findsOneWidget);
    expect(find.byType(ForgeHeatStrip), findsOneWidget);
    expect(find.byType(ForgeAnvilCard), findsOneWidget);
    expect(find.byType(QuickCaptureField), findsOneWidget);

    final double heroToCluster = gapBetween(
      tester,
      find.byType(ForgeHeroHeader),
      find.byType(ForgeStrengthPanel),
    );
    final double insideCluster = gapBetween(
      tester,
      find.byType(ForgeStrengthPanel),
      find.byType(ForgeHeatStrip),
    );
    final double clusterToAnvil = gapBetween(
      tester,
      find.byType(ForgeHeatStrip),
      find.byType(ForgeAnvilCard),
    );
    final double anvilToCapture = gapBetween(
      tester,
      find.byType(ForgeAnvilCard),
      find.byType(QuickCaptureField),
    );

    // Sections, ordered by their rendered position.
    final Finder sections = find.byType(Section);
    expect(sections, findsAtLeast(2));
    final List<Rect> sectionRects = <Rect>[
      for (int i = 0; i < sections.evaluate().length; i++)
        tester.getRect(sections.at(i)),
    ]..sort((Rect a, Rect b) => a.top.compareTo(b.top));
    final double captureToList =
        sectionRects.first.top -
        tester.getRect(find.byType(QuickCaptureField)).bottom;
    final double betweenSections =
        sectionRects[1].top - sectionRects.first.bottom;

    // --- The rhythm, measured -------------------------------------------
    // 1. The instrument cluster is one object: the strength panel and the heat
    //    strip sit tighter than anything else on the screen.
    expect(
      insideCluster,
      lessThan(clusterToAnvil),
      reason:
          'the strength panel and the heat strip must sit closer to each other '
          '(${insideCluster}dp) than the cluster does to the next zone '
          '(${clusterToAnvil}dp), or they do not read as one instrument',
    );
    expect(insideCluster, lessThan(betweenSections));
    expect(insideCluster, lessThan(heroToCluster));

    // 2. The section list is a rhythm of its own, tighter than the zone gaps
    //    above it, so eight sections read as one list and not eight zones.
    expect(betweenSections, lessThan(captureToList));
    expect(betweenSections, lessThan(clusterToAnvil));
    expect(betweenSections, lessThan(anvilToCapture));

    // 3. The hero owns the top of the screen: it gets the most air of all.
    expect(heroToCluster, greaterThan(clusterToAnvil));
    expect(heroToCluster, greaterThan(anvilToCapture));
    expect(heroToCluster, greaterThan(captureToList));
    expect(heroToCluster, greaterThan(betweenSections));

    // 4. The zone gaps are one value, so the beats read as peers.
    expect(clusterToAnvil, closeTo(anvilToCapture, 0.5));
    expect(clusterToAnvil, closeTo(captureToList, 0.5));

    // --- And the geometry really is the tokens ---------------------------
    expect(heroToCluster, closeTo(ForgeHomeRhythmTokens.heroZoneGap, 0.5));
    expect(insideCluster, closeTo(ForgeHomeRhythmTokens.clusterGap, 0.5));
    expect(clusterToAnvil, closeTo(ForgeHomeRhythmTokens.zoneGap, 0.5));
    expect(betweenSections, closeTo(ForgeHomeRhythmTokens.sectionGap, 0.5));
  });

  testWidgets('a light day keeps the same rhythm without the Anvil beat', (
    WidgetTester tester,
  ) async {
    // Below the Anvil threshold: the cluster hands straight over to capture,
    // and it does so with a zone gap, not with the cluster's own tight gap.
    await h.createTask(
      seed: 'one',
      title: 'Standup',
      due: TaskDue.onDate('2024-06-15'),
    );
    await pumpToday(tester);

    expect(find.byType(ForgeAnvilCard), findsNothing);
    final double insideCluster = gapBetween(
      tester,
      find.byType(ForgeStrengthPanel),
      find.byType(ForgeHeatStrip),
    );
    final double clusterToCapture = gapBetween(
      tester,
      find.byType(ForgeHeatStrip),
      find.byType(QuickCaptureField),
    );
    expect(insideCluster, lessThan(clusterToCapture));
    expect(clusterToCapture, closeTo(ForgeHomeRhythmTokens.zoneGap, 0.5));
  });

  test('the rhythm tokens encode a ratio, not four arbitrary numbers', () {
    // The point of the token set is the multiples between the steps: without
    // them the screen is uniformly spaced and nothing groups.
    expect(
      ForgeHomeRhythmTokens.heroZoneGap,
      greaterThan(ForgeHomeRhythmTokens.zoneGap),
    );
    expect(ForgeHomeRhythmTokens.zoneGap, ForgeHomeRhythmTokens.sectionGap * 2);
    expect(
      ForgeHomeRhythmTokens.sectionGap,
      ForgeHomeRhythmTokens.clusterGap * 2,
    );
    expect(
      ForgeHomeRhythmTokens.heroZoneGap / ForgeHomeRhythmTokens.zoneGap,
      closeTo(1.5, 1e-9),
    );
  });
}
