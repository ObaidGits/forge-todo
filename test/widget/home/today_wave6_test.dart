import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/composition/home_feature_composition.dart';
import 'package:forge/core/ui/components/section.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/home/presentation/today_screen.dart';
import 'package:forge/features/tasks/domain/task_due.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

import '../../database/home/wave6_home_integration_support.dart';

/// Widget tests for the Wave 6 Today surfaces: habit checklist, study resume,
/// and focus, wired through the composition-root [homeFeatureOverrides].
///
/// **Validates: Requirements R-HOME-001, R-HOME-002, R-HOME-003, R-HOME-005**
///
/// Evidence: [TEST-WIDGET-HOME-WAVE6][MVP][TASK-7.5]
void main() {
  late Wave6HomeHarness h;

  setUp(() async {
    h = await Wave6HomeHarness.open();
  });

  tearDown(() async {
    await h.close();
  });

  Future<void> pumpToday(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      HomeFeatureScope(
        profileId: h.profileId,
        quickCaptureArea: h.lifeAreaId,
        clock: h.clock,
        layoutStore: h.layoutStore,
        taskQuery: h.taskQuery,
        taskCommands: h.tasks,
        learningResume: h.learningReads,
        learningActivity: h.learningReads,
        habitQuery: h.habitQuery,
        habitCommands: h.habits,
        focusContract: h.focusReads,
        focusActivity: h.focusReads,
        focusCommands: h.focus,
        fitnessActivity: h.fitnessReads,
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

  testWidgets(
    'renders habit, focus, and study sections together (R-HOME-001)',
    (WidgetTester tester) async {
      await h.createTask('Standup', due: TaskDue.onDate('2024-06-15'));
      await h.createDailyHabit('Meditate', seed: 'habit-med');
      await h.createResumableResource('Algorithms');
      await h.startFocus(seed: 'focus-1');

      await pumpToday(tester);

      expect(find.text('Meditate'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('focus-active-tile')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('resume-learning-tile')),
        findsOneWidget,
      );
      expect(find.text('Algorithms'), findsOneWidget);
    },
  );

  testWidgets(
    'inline boolean habit check-in completes it on Today (R-HOME-003)',
    (WidgetTester tester) async {
      await h.createDailyHabit('Meditate', seed: 'habit-med');
      await pumpToday(tester);

      expect(find.byType(Checkbox), findsOneWidget);
      await tester.tap(find.byType(Checkbox));
      await tester.pumpAndSettle();

      // The occurrence is durably completed in the local database (R-GEN-001).
      final int completed = await h.scalar(
        "SELECT COUNT(*) FROM habit_occurrences WHERE status = 'completed'",
      );
      expect(completed, 1);
    },
  );

  testWidgets('the focus section offers to start a session and starts it '
      '(R-HOME-003)', (WidgetTester tester) async {
    await pumpToday(tester);

    // With focus wired but no open session, the start affordance is shown.
    expect(
      find.byKey(const ValueKey<String>('focus-start-tile')),
      findsOneWidget,
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Start focus'));
    await tester.pumpAndSettle();

    final int open = await h.scalar(
      "SELECT COUNT(*) FROM focus_sessions "
      "WHERE status IN ('running','paused') AND deleted_at_utc IS NULL",
    );
    expect(open, 1);
    // The active session tile now replaces the start affordance.
    expect(
      find.byKey(const ValueKey<String>('focus-active-tile')),
      findsOneWidget,
    );
  });

  testWidgets('collapses habit/study/focus sections when nothing is present '
      '(R-HOME-002)', (WidgetTester tester) async {
    await h.createTask('Standup', due: TaskDue.onDate('2024-06-15'));
    await pumpToday(tester);

    expect(find.text('Standup'), findsOneWidget);
    // The habit checklist and study slots collapse when empty (R-HOME-002):
    // no Habits *section* and no resume-learning tile are rendered. (The focus
    // section stays visible because focus is wired and offers to start a
    // session — that is intentional, not a collapsed slot.)
    //
    // Scoped to the Section header: the Strength panel always lists a "Habits"
    // dimension — reporting it as cold is the point — so a bare text match
    // would no longer distinguish the collapsed section from that label.
    expect(
      find.descendant(of: find.byType(Section), matching: find.text('Habits')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('resume-learning-tile')),
      findsNothing,
    );
  });

  group('cooling down and the heat streak strip (C3, C5)', () {
    testWidgets('a dimension untouched for three days reads as cooling down on '
        'Today', (WidgetTester tester) async {
      // Complete a task three planning days before the pinned Today.
      h.clock.setUtc(DateTime.utc(2024, 6, 12, 9));
      final String id = await h.createTask('Old work', seed: 'cool');
      await h.completeTask(id, seed: 'cool-done');
      h.clock.setUtc(DateTime.utc(2024, 6, 15, 9));

      await pumpToday(tester);

      expect(find.text('COOLING DOWN · COLD FOR 3 DAYS'), findsWidgets);
      // The numbers stay in the semantics label alongside the reason.
      expect(
        find.bySemanticsLabel(
          RegExp(r'Work: .*\. Cooling down · cold for 3 days'),
        ),
        findsWidgets,
      );
    });

    testWidgets('a fresh profile reads as no data yet, never as cooling down', (
      WidgetTester tester,
    ) async {
      await pumpToday(tester);

      expect(find.text('NO DATA YET'), findsWidgets);
      expect(find.textContaining('COOLING DOWN'), findsNothing);
    });

    testWidgets('a dimension with a real denominator today does not also claim '
        '"no data yet" (A5)', (WidgetTester tester) async {
      await h.createTask('Standup', due: TaskDue.onDate('2024-06-15'));
      await pumpToday(tester);

      // Work has a real reading for today…
      expect(find.bySemanticsLabel(RegExp(r'Work: 0 / 1')), findsWidgets);
      // …so it no longer contradicts itself by also saying nothing was ever
      // recorded. Both statements were true; side by side they read as a bug.
      expect(
        find.bySemanticsLabel(RegExp(r'Work: 0 / 1\. No data yet')),
        findsNothing,
      );
      // A dimension with no denominator at all still says it — that is the one
      // case where the note adds information the reading does not carry.
      expect(
        find.bySemanticsLabel(
          RegExp(r'Habits: nothing scheduled\. No data yet'),
        ),
        findsWidgets,
      );
      expect(find.text('NO DATA YET'), findsWidgets);
    });

    testWidgets('Fitness no longer reads "not tracked" once a workout exists '
        '(R-HOME-001, R-FIT-001)', (WidgetTester tester) async {
      await h.logWorkout(
        startedAtUtc: DateTime.utc(2024, 6, 15, 7).microsecondsSinceEpoch,
        seed: 'w-today',
      );

      await pumpToday(tester);

      // The row is wired now: no dimension on Today claims to be untracked.
      expect(find.text('not tracked'), findsNothing);
      expect(
        find.bySemanticsLabel(RegExp('Fitness: not tracked')),
        findsNothing,
      );
      // Workouts are logged, never scheduled, so the honest today reading is a
      // real zero denominator rather than an invented target.
      expect(
        find.bySemanticsLabel(RegExp('Fitness: nothing scheduled')),
        findsWidgets,
      );
      // Trained today, so it is neither cooling nor short of data.
      expect(
        find.bySemanticsLabel(RegExp('Fitness: .*(Cooling down|No data yet)')),
        findsNothing,
      );
    });

    testWidgets('a workout three days ago cools the Fitness row, which is the '
        'real fitness signal', (WidgetTester tester) async {
      await h.logWorkout(
        startedAtUtc: DateTime.utc(2024, 6, 12, 7).microsecondsSinceEpoch,
        seed: 'w-cool',
      );

      await pumpToday(tester);

      expect(
        find.bySemanticsLabel(
          RegExp(
            r'Fitness: nothing scheduled\. Cooling down · cold for 3 days',
          ),
        ),
        findsWidgets,
      );
    });

    testWidgets('a workout contributes to the heat strip day sum', (
      WidgetTester tester,
    ) async {
      await h.logWorkout(
        startedAtUtc: DateTime.utc(2024, 6, 15, 7).microsecondsSinceEpoch,
        seed: 'w-strip',
      );

      await pumpToday(tester);

      expect(find.bySemanticsLabel(RegExp('Jun 15, 1 forged')), findsWidgets);
    });

    testWidgets('the strip renders one explainable cell per day with its real '
        'count', (WidgetTester tester) async {
      final String id = await h.createTask('Ship it', seed: 'strip');
      await h.completeTask(id, seed: 'strip-done');

      await pumpToday(tester);

      // The strip is composed next to the strength panel.
      expect(find.text('HEAT'), findsOneWidget);
      expect(find.text('Last 30 days'), findsOneWidget);
      // Today's cell states its actual count, not just a colour, and a cold day
      // is an explicit zero.
      expect(find.bySemanticsLabel(RegExp('Jun 15, 1 forged')), findsWidgets);
      expect(
        find.bySemanticsLabel(RegExp('Jun 14, nothing forged')),
        findsWidgets,
      );
      // The strip summarises its own normalization, so the heat is never an
      // opaque score.
      expect(
        find.bySemanticsLabel(
          RegExp('1 forged over the last 30 days, busiest day 1'),
        ),
        findsWidgets,
      );
    });
  });
}
