import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/forge_surfaces.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/core/ui/forge_typography.dart';
import 'package:forge/features/home/presentation/home_providers.dart';
import 'package:forge/features/home/presentation/today_screen.dart';
import 'package:forge/features/home/presentation/widgets/forge_hero.dart';
import 'package:forge/features/tasks/domain/task_due.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:forge/l10n/generated/app_localizations_en.dart';

import '../../database/home/home_test_support.dart';

/// Tests for the bounded "Today at a glance" panel (`C10`).
///
/// **Validates: UXR-TDY-005, UXR-FND-003, UXR-FND-007, UXR-MTF-004,
/// NFR-A11Y-003** — the glance says what the hero cannot rather than repeating
/// the hero's own number, it is worked metal like every other panel on the home
/// surface, it is one tonal level, it stays bounded, and it is read-only.
void main() {
  final AppLocalizationsEn l10n = AppLocalizationsEn();
  late HomeHarness h;

  setUp(() async {
    h = await HomeHarness.open();
  });

  tearDown(() async {
    await h.close();
  });

  Future<void> pumpToday(
    WidgetTester tester, {
    Size size = const Size(1200, 2400),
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
            () => CommandId('cmd-g-${seq++}'),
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

  final Finder glance = find.byKey(todayGlanceKey);

  Finder inGlance(Finder matching) =>
      find.descendant(of: glance, matching: matching);

  /// A day that has gone cold: work was last touched five days before the
  /// planning date, two items are now overdue, and the trailing window has a
  /// real total.
  Future<void> seedCoolingDay() async {
    final String done = await h.createTask(
      seed: 'a',
      title: 'File taxes',
      due: TaskDue.onDate('2024-06-15'),
    );
    await h.createTask(
      seed: 'b',
      title: 'Standup',
      due: TaskDue.onDate('2024-06-15'),
    );
    await h.createTask(
      seed: 'c',
      title: 'Plan sprint',
      due: TaskDue.onDate('2024-06-15'),
    );
    await h.completeTask(seed: 'done', taskId: done);
    // Five days pass with nothing forged: Work drops past the three-day cooling
    // threshold and the two open items go overdue.
    h.tasks.clock.advance(const Duration(days: 5));
  }

  testWidgets('the glance no longer repeats the hero\'s number', (
    WidgetTester tester,
  ) async {
    await seedCoolingDay();
    await pumpToday(tester);

    expect(glance, findsOneWidget);

    // The hero owns the forged/planned ratio: 0 of the 2 still open.
    expect(find.byType(ForgeHeroHeader), findsOneWidget);
    expect(
      find.text(ForgeTypography.microLabelText(l10n.homeHeroMetricLabel)),
      findsOneWidget,
    );

    // The glance says nothing about it — not the old duplicate line, and not
    // the ratio in any other form.
    expect(inGlance(find.text(l10n.homeSummaryTasksDone(0, 2))), findsNothing);
    expect(
      inGlance(find.textContaining('tasks done')),
      findsNothing,
      reason:
          'the hero directly to the left already states the forged/planned '
          'ratio; saying it again is the duplication C10 removes',
    );
    expect(
      inGlance(
        find.text(ForgeTypography.microLabelText(l10n.homeHeroMetricLabel)),
      ),
      findsNothing,
    );
  });

  testWidgets(
    'it leads with what is going cold, then the load the hero hides',
    (WidgetTester tester) async {
      await seedCoolingDay();
      await pumpToday(tester);

      // 1. The cooling dimension leads — the reading the hero cannot carry.
      final String cooling = l10n.homeGlanceCooling(l10n.homeDimensionWork, 5);
      expect(inGlance(find.text(cooling)), findsOneWidget);
      // 2. The overdue load.
      expect(inGlance(find.text(l10n.homeSummaryOverdue(2))), findsOneWidget);
      // 3. The trailing window's total, which the strip carries only in its
      //    semantics label.
      expect(
        inGlance(find.text(l10n.homeGlanceHeatTrail(1, 30))),
        findsOneWidget,
      );

      // Cooling is first: it is the most valuable thing the glance can say.
      final double coolingTop = tester
          .getRect(inGlance(find.text(cooling)))
          .top;
      expect(
        coolingTop,
        lessThan(
          tester.getRect(inGlance(find.text(l10n.homeSummaryOverdue(2)))).top,
        ),
      );

      // Nothing that has no data renders: habits and focus are unwired here, so
      // neither line exists.
      expect(inGlance(find.textContaining('habits')), findsNothing);
      expect(inGlance(find.text(l10n.homeFocusRunning)), findsNothing);
      expect(inGlance(find.text(l10n.homeFocusPaused)), findsNothing);
    },
  );

  testWidgets('it stays bounded — a summary, not a second dashboard', (
    WidgetTester tester,
  ) async {
    await seedCoolingDay();
    await pumpToday(tester);

    // One decorative icon per fact line, so the icons count the facts.
    final int facts = inGlance(find.byType(Icon)).evaluate().length;
    expect(facts, 3);
    expect(
      facts,
      lessThanOrEqualTo(4),
      reason: 'past four short lines a sidebar stops being read at a glance',
    );
  });

  testWidgets('it is worked metal at exactly one tonal level (UXR-MTF-004)', (
    WidgetTester tester,
  ) async {
    await seedCoolingDay();
    await pumpToday(tester);

    // The panel itself is metal — it was the last flat `Card` on the surface.
    expect(inGlance(find.byType(ForgeMetalSurface)), findsOneWidget);
    expect(
      inGlance(find.byType(Card)),
      findsNothing,
      reason: 'the glance no longer renders as a plain card',
    );
    // Its contents stay flat: one metal level, never two.
    expect(
      inGlance(find.byType(ForgeMetalSurface)).evaluate().length,
      lessThanOrEqualTo(1),
    );
    expect(inGlance(find.byType(ForgeMetalCardBody)), findsNothing);
  });

  testWidgets('it is read-only and never opens an inspector (UXR-TDY-005, '
      'UXR-FND-003)', (WidgetTester tester) async {
    await seedCoolingDay();
    await pumpToday(tester);

    expect(
      inGlance(
        find.byWidgetPredicate(
          (Widget widget) =>
              widget is InkWell ||
              widget is GestureDetector ||
              widget is ButtonStyleButton ||
              widget is IconButton,
        ),
      ),
      findsNothing,
      reason: 'the glance carries no controls: it summarizes, it never acts',
    );
    // Tapping it changes nothing and throws nothing.
    await tester.tap(glance, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(glance, findsOneWidget);
  });

  testWidgets('the heading is a micro-label and the panel keeps its natural '
      'case semantics label', (WidgetTester tester) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    await seedCoolingDay();
    await pumpToday(tester);

    // Shouted for display, announced in natural case — the same split every
    // other instrument panel makes.
    expect(
      inGlance(find.text(ForgeTypography.microLabelText(l10n.homeTodayGlance))),
      findsOneWidget,
    );
    // The container semantics the panel has always carried are unchanged.
    final Semantics container = tester.widget<Semantics>(
      inGlance(find.byType(Semantics)).first,
    );
    expect(container.container, isTrue);
    expect(container.properties.label, l10n.homeTodayGlance);
    expect(tester.getSemantics(glance).label, contains(l10n.homeTodayGlance));
    handle.dispose();
  });

  testWidgets('with nothing measurable it says so plainly', (
    WidgetTester tester,
  ) async {
    // A fresh profile: no cooling reading (the source has never recorded
    // anything, which is a different statement), nothing overdue, no habits, no
    // focus, and a cold trailing window.
    await pumpToday(tester);

    expect(glance, findsOneWidget);
    expect(inGlance(find.text(l10n.homeSummaryNothingYet)), findsOneWidget);
    expect(inGlance(find.byType(Icon)), findsNothing);
    // And nothing is fabricated: no zero reading, no invented cold count.
    expect(inGlance(find.textContaining('cold for')), findsNothing);
    expect(inGlance(find.textContaining('overdue')), findsNothing);
  });
}
