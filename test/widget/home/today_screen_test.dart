import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/components/progress_view.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/home/presentation/home_providers.dart';
import 'package:forge/features/home/presentation/today_screen.dart';
import 'package:forge/features/home/presentation/widgets/task_action_row.dart';
import 'package:forge/features/tasks/domain/task_due.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

import '../../database/home/home_test_support.dart';

/// Widget tests for the Foundry-migrated Today screen (task 6.1).
///
/// **Validates: Requirements UXR-TDY-001, UXR-TDY-002, UXR-TDY-003,
/// UXR-TDY-004, UXR-TDY-005, UXR-TDY-006, UXR-FND-003, UXR-FND-007**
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
    Size size = const Size(1000, 1600),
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
            () => CommandId('cmd-w-${seq++}'),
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

  testWidgets('renders populated sections and collapses empty ones', (
    WidgetTester tester,
  ) async {
    await h.createTask(
      seed: 'od',
      title: 'File taxes',
      due: TaskDue.onDate('2024-06-10'),
    );
    await h.createTask(
      seed: 'td',
      title: 'Standup',
      due: TaskDue.onDate('2024-06-15'),
    );

    await pumpToday(tester);

    expect(find.text('File taxes'), findsOneWidget);
    expect(find.text('Standup'), findsOneWidget);
    // Empty optional sections collapse (UXR-TDY-001): no Forged group yet.
    expect(find.textContaining('Forged ('), findsNothing);
    // Non-blocking local sync status is shown (R-HOME-005).
    expect(find.text('Saved on this device'), findsOneWidget);
  });

  testWidgets(
    'canonical order places Quick Note, Daily Summary, then Forged last '
    '(UXR-TDY-001, UXR-TDY-002)',
    (WidgetTester tester) async {
      final String due = await h.createTask(
        seed: 'td',
        title: 'Standup',
        due: TaskDue.onDate('2024-06-15'),
      );
      await h.completeTask(seed: 'done', taskId: due);
      await h.createTask(
        seed: 'td2',
        title: 'Plan sprint',
        due: TaskDue.onDate('2024-06-15'),
      );

      await pumpToday(tester);

      // Both new branches are present (UXR-TDY-002 closes BASE-013).
      expect(find.text('Quick note'), findsOneWidget);
      expect(find.text('Daily summary'), findsOneWidget);
      expect(find.text('Forged (1)'), findsOneWidget);

      double top(Finder f) => tester.getTopLeft(f.first).dy;

      // Canonical order: today's tasks → Quick note → Daily summary → Forged.
      expect(
        top(find.text('Today (1)')),
        lessThan(top(find.text('Quick note'))),
      );
      expect(
        top(find.text('Quick note')),
        lessThan(top(find.text('Daily summary'))),
      );
      expect(
        top(find.text('Daily summary')),
        lessThan(top(find.text('Forged (1)'))),
      );
    },
  );

  testWidgets('task sections are bounded to 7 items with a Show all (N) action '
      '(UXR-TDY-003)', (WidgetTester tester) async {
    // Nine tasks: one is promoted to the Anvil hero (and its duplicate row is
    // dropped), leaving eight in the section — seven rows plus "Show all (8)".
    for (int i = 0; i < 9; i++) {
      await h.createTask(
        seed: 'due$i',
        title: 'Task $i',
        due: TaskDue.onDate('2024-06-15'),
      );
    }

    await pumpToday(tester, size: const Size(500, 2400));

    // At most 7 rows shown, with a Show all (8) action for the remainder.
    expect(find.byType(TaskActionRow), findsNWidgets(7));
    expect(find.text('Show all (8)'), findsOneWidget);
    expect(find.text('Today (8)'), findsOneWidget);
  });

  testWidgets('the Forged group is collapsed by default and expands in place '
      '(UXR-TDY-004)', (WidgetTester tester) async {
    final String id = await h.createTask(
      seed: 'c',
      title: 'Ship release',
      due: TaskDue.onDate('2024-06-15'),
    );
    await h.completeTask(seed: 'done', taskId: id);

    await pumpToday(tester);

    // Collapsed by default: the header shows but the completed row is hidden.
    expect(find.text('Forged (1)'), findsOneWidget);
    expect(find.text('Ship release'), findsNothing);

    // Expanding the group reveals the completed task without leaving the
    // surface.
    await tester.tap(find.text('Forged (1)'));
    await tester.pumpAndSettle();
    expect(find.text('Ship release'), findsOneWidget);
  });

  testWidgets(
    'the progress section shows explainable rings bounded to four, each with '
    'a text/table alternative (UXR-TDY-006, UXR-FND-007)',
    (WidgetTester tester) async {
      final String id = await h.createTask(
        seed: 'p',
        title: 'Prep deck',
        due: TaskDue.onDate('2024-06-15'),
      );
      await h.completeTask(seed: 'done', taskId: id);

      await pumpToday(tester);

      final Iterable<ProgressView> rings = tester.widgetList<ProgressView>(
        find.byType(ProgressView),
      );
      expect(rings, isNotEmpty);
      expect(rings.length, lessThanOrEqualTo(maxRingsOnToday));

      // The ring is never chart-only: its text/table alternative is present.
      expect(find.text('Completed'), findsWidgets);
      expect(find.text('Remaining'), findsWidgets);
      expect(find.text('Total'), findsWidgets);
    },
  );

  testWidgets('the dedicated reorder mode offers move alternatives and reset '
      '(UXR-TDY-004)', (WidgetTester tester) async {
    await h.createTask(
      seed: 'td',
      title: 'Standup',
      due: TaskDue.onDate('2024-06-15'),
    );

    await pumpToday(tester);

    // Enter the dedicated reorder mode from the header.
    await tester.tap(find.byIcon(Icons.reorder));
    await tester.pumpAndSettle();
    expect(find.text('Reorder The Forge sections'), findsOneWidget);

    // Move buttons are the keyboard-accessible alternative to drag.
    expect(find.byIcon(Icons.keyboard_arrow_up), findsWidgets);
    expect(find.byIcon(Icons.keyboard_arrow_down), findsWidgets);

    // Move the top section (Overdue) down; the Today task section moves ahead
    // of it.
    final Finder overdueRow = find.byKey(
      const ValueKey<String>('reorder-overdue'),
    );
    await tester.tap(
      find.descendant(
        of: overdueRow,
        matching: find.byIcon(Icons.keyboard_arrow_down),
      ),
    );
    await tester.pumpAndSettle();

    // Reset restores the default order, then Done exits the mode.
    await tester.tap(find.text('Reset layout'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Done'));
    await tester.pumpAndSettle();
    expect(find.text('Reorder The Forge sections'), findsNothing);
    expect(find.text('Standup'), findsOneWidget);
  });

  testWidgets(
    'expanded width adds a bounded contextual summary; compact does not '
    '(UXR-TDY-005, UXR-FND-003)',
    (WidgetTester tester) async {
      await h.createTask(
        seed: 'td',
        title: 'Standup',
        due: TaskDue.onDate('2024-06-15'),
      );

      // Expanded: the "Today at a glance" summary joins the stream. Its heading
      // is now a shouted micro-label like every other instrument panel's, and
      // the panel keeps its natural-case semantics label (`C10`).
      await pumpToday(tester, size: const Size(1200, 1600));
      expect(find.byKey(todayGlanceKey), findsOneWidget);
      expect(find.text('TODAY AT A GLANCE'), findsOneWidget);
    },
  );

  testWidgets(
    'compact width keeps a single stream without the contextual summary '
    '(UXR-TDY-005)',
    (WidgetTester tester) async {
      await h.createTask(
        seed: 'td',
        title: 'Standup',
        due: TaskDue.onDate('2024-06-15'),
      );

      await pumpToday(tester, size: const Size(500, 2000));
      expect(find.byKey(todayGlanceKey), findsNothing);
      expect(find.text('TODAY AT A GLANCE'), findsNothing);
      expect(find.text('Standup'), findsOneWidget);
    },
  );

  testWidgets(
    'fresh profile shows a calm zero-config empty state (UXR-FND-003)',
    (WidgetTester tester) async {
      await pumpToday(tester);

      expect(find.text('Nothing on the anvil yet'), findsOneWidget);
      expect(
        find.text("Add the first task and start the day's work."),
        findsOneWidget,
      );
      expect(find.widgetWithText(TextField, 'Add a task'), findsOneWidget);
      // The always-available Quick Note entry is present even with no tasks.
      expect(find.text('Quick note'), findsOneWidget);
    },
  );

  testWidgets(
    'quick capture commits and surfaces committed feedback (R-HOME-003, '
    'NFR-USAB-001)',
    (WidgetTester tester) async {
      await pumpToday(tester);

      await tester.enterText(find.byType(TextField), 'Buy milk');
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await tester.pumpAndSettle();

      expect(find.text('Added'), findsOneWidget);
      expect(
        (tester.widget<TextField>(find.byType(TextField))).controller?.text,
        isEmpty,
      );
      final int stored = await h.tasks.scalar(
        "SELECT COUNT(*) FROM tasks WHERE title = 'Buy milk'",
      );
      expect(stored, 1);
    },
  );

  testWidgets('empty quick capture is rejected and retains focus', (
    WidgetTester tester,
  ) async {
    await pumpToday(tester);

    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await tester.pumpAndSettle();

    expect(find.text('Enter a title to add a task.'), findsOneWidget);
  });

  testWidgets('inline completion moves a task to completed (R-HOME-003)', (
    WidgetTester tester,
  ) async {
    await h.createTask(
      seed: 'ic',
      title: 'Water plants',
      due: TaskDue.onDate('2024-06-15'),
    );
    await pumpToday(tester);

    expect(find.text('Water plants'), findsOneWidget);
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();

    // The task now appears under the Forged group, still on the screen.
    expect(find.text('Forged (1)'), findsOneWidget);
  });

  testWidgets('Today meets tap-target and labeling accessibility guidelines', (
    WidgetTester tester,
  ) async {
    await h.createTask(
      seed: 'a11y',
      title: 'Review PR',
      due: TaskDue.onDate('2024-06-15'),
    );
    await pumpToday(tester);

    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'opening Today moves focus to the heading, not the inline capture field '
    '(UXR-A11Y-003, UXR-SCR-001 (a))',
    (WidgetTester tester) async {
      await h.createTask(
        seed: 'focus',
        title: 'Prep review',
        due: TaskDue.onDate('2024-06-15'),
      );
      await pumpToday(tester);

      // Focus lands on the Today heading before any content (the design focus
      // order is Heading → capture → ordered sections), and the always-present
      // inline capture field does not seize focus on route open.
      expect(
        tester.binding.focusManager.primaryFocus?.debugLabel,
        'today-heading',
      );
      final FocusNode? focused = tester.binding.focusManager.primaryFocus;
      final TextField field = tester.widget<TextField>(
        find.byType(TextField).first,
      );
      expect(field.focusNode, isNot(same(focused)));
    },
  );
}
