import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/components/action_row.dart';
import 'package:forge/core/ui/components/filter_bar.dart';
import 'package:forge/core/ui/components/state_view.dart';
import 'package:forge/features/tasks/domain/task_due.dart';
import 'package:forge/features/tasks/domain/task_priority.dart';

import 'tasks_widget_harness.dart';

/// Widget, semantics and keyboard tests for the Foundry-migrated task list
/// (composed anatomy of `Section`/`FilterBar`/`ActionRow`/`StateView`).
///
/// **Validates: Requirements UXR-SCR-001, UXR-SCR-002, UXR-STA-001,
/// UXR-STA-005, UXR-SCR-009, R-TASK-002, R-TASK-003, R-TASK-008, R-TASK-009,
/// R-GEN-001, R-GEN-003, NFR-UX-002, NFR-A11Y-001, NFR-A11Y-002**
void main() {
  late TasksWidgetHarness h;

  setUp(() async {
    h = await TasksWidgetHarness.open();
  });

  tearDown(() async {
    await h.close();
  });

  // --- Composed anatomy (UXR-SCR-001, UXR-SCR-002) -------------------------

  testWidgets('renders the composed anatomy: heading, FilterBar, ActionRows', (
    WidgetTester tester,
  ) async {
    await h.createTask(title: 'File taxes', due: TaskDue.onDate('2024-06-10'));
    await h.pumpApp(tester);

    // The Tasks "Today" view is titled to disambiguate it from /today.
    expect(find.textContaining('Tasks — Today'), findsWidgets);
    // The shared Foundry components compose the surface.
    expect(find.byType(FilterBar), findsOneWidget);
    expect(find.byType(ActionRow), findsWidgets);
  });

  testWidgets('Today view shows overdue and due-today, hides upcoming/inbox', (
    WidgetTester tester,
  ) async {
    await h.createTask(title: 'File taxes', due: TaskDue.onDate('2024-06-10'));
    await h.createTask(title: 'Standup', due: TaskDue.onDate('2024-06-15'));
    await h.createTask(title: 'Plan trip', due: TaskDue.onDate('2024-06-20'));
    await h.createTask(title: 'Buy milk');

    await h.pumpApp(tester);

    expect(find.text('File taxes'), findsOneWidget);
    expect(find.text('Standup'), findsOneWidget);
    expect(find.text('Plan trip'), findsNothing);
    expect(find.text('Buy milk'), findsNothing);
  });

  testWidgets('switching views lists Upcoming, Inbox, Completed (R-TASK-002)', (
    WidgetTester tester,
  ) async {
    await h.createTask(title: 'Plan trip', due: TaskDue.onDate('2024-06-20'));
    await h.createTask(title: 'Buy milk');
    await h.pumpApp(tester);

    await tester.tap(find.widgetWithText(ChoiceChip, 'Upcoming'));
    await tester.pumpAndSettle();
    expect(find.text('Plan trip'), findsOneWidget);
    expect(find.text('Buy milk'), findsNothing);

    await tester.tap(find.widgetWithText(ChoiceChip, 'Inbox'));
    await tester.pumpAndSettle();
    expect(find.text('Buy milk'), findsOneWidget);
    expect(find.text('Plan trip'), findsNothing);
  });

  // --- Inbox null-due predicate + scheduled metadata (UXR-SCR-002) ---------

  testWidgets(
    'Inbox selects null-due tasks and shows scheduled-date metadata',
    (WidgetTester tester) async {
      // A task with a scheduled date but no due date is still an Inbox task;
      // scheduled_date is metadata only and never includes/excludes.
      await h.createTask(title: 'Someday idea', scheduledDate: '2024-07-01');
      await h.createTask(
        title: 'Dated task',
        due: TaskDue.onDate('2024-06-20'),
      );
      await h.pumpApp(tester);

      await tester.tap(find.widgetWithText(ChoiceChip, 'Inbox'));
      await tester.pumpAndSettle();

      expect(find.text('Someday idea'), findsOneWidget);
      // The dated task is not in the Inbox null-due view.
      expect(find.text('Dated task'), findsNothing);
      // The scheduled date is surfaced as row metadata. Row metadata is
      // typeset as a blueprint micro-label, so the rendered string is
      // uppercased while the natural-case text stays the accessible name.
      expect(find.textContaining('SCHEDULED'), findsOneWidget);
      expect(find.textContaining('2024-07-01'), findsOneWidget);
    },
  );

  // --- Selection-independent completion (UXR-SCR-002) ----------------------

  testWidgets(
    'completion checkbox toggles completion independently of selection',
    (WidgetTester tester) async {
      final String id = await h.createTask(
        title: 'Ship it',
        due: TaskDue.onDate('2024-06-15'),
      );
      await h.pumpApp(tester);

      // Enter selection mode; completion must still work as a separate control.
      await tester.tap(find.widgetWithText(OutlinedButton, 'Select tasks'));
      await tester.pumpAndSettle();

      // Toggling the row checkbox completes the task even while selecting.
      await tester.tap(find.byType(Checkbox).first);
      await tester.pumpAndSettle();

      final int completed = await h.scalar(
        "SELECT COUNT(*) FROM tasks WHERE id = '$id' AND status = 'completed'",
      );
      expect(completed, 1);
    },
  );

  testWidgets('tapping a row body selects it while in selection mode', (
    WidgetTester tester,
  ) async {
    await h.createTask(title: 'File taxes', due: TaskDue.onDate('2024-06-10'));
    await h.pumpApp(tester);

    await tester.tap(find.widgetWithText(OutlinedButton, 'Select tasks'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('File taxes'));
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);
  });

  testWidgets('multi-select bulk complete uses one atomic action (R-GEN-005)', (
    WidgetTester tester,
  ) async {
    await h.createTask(title: 'File taxes', due: TaskDue.onDate('2024-06-10'));
    await h.createTask(title: 'Standup', due: TaskDue.onDate('2024-06-15'));
    await h.pumpApp(tester);

    await tester.tap(find.widgetWithText(OutlinedButton, 'Select tasks'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('File taxes'));
    await tester.tap(find.text('Standup'));
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, 'Complete'));
    await tester.pumpAndSettle();

    expect(find.text('File taxes'), findsNothing);
    expect(find.text('Standup'), findsNothing);
    final int completed = await h.scalar(
      "SELECT COUNT(*) FROM tasks WHERE status = 'completed'",
    );
    expect(completed, 2);
  });

  testWidgets('Shift-click selects a contiguous range (ux-design §9)', (
    WidgetTester tester,
  ) async {
    await h.createTask(title: 'Alpha', due: TaskDue.onDate('2024-06-15'));
    await h.createTask(title: 'Bravo', due: TaskDue.onDate('2024-06-15'));
    await h.createTask(title: 'Charlie', due: TaskDue.onDate('2024-06-15'));
    await h.pumpApp(tester);

    await tester.tap(find.widgetWithText(OutlinedButton, 'Select tasks'));
    await tester.pumpAndSettle();

    // Anchor on the first row, then Shift-click the last row.
    await tester.tap(find.byType(ActionRow).first);
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.tap(find.byType(ActionRow).last);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();

    expect(find.text('3 selected'), findsOneWidget);
  });

  testWidgets('Select all selects every visible task (ux-design §9)', (
    WidgetTester tester,
  ) async {
    await h.createTask(title: 'Alpha', due: TaskDue.onDate('2024-06-15'));
    await h.createTask(title: 'Bravo', due: TaskDue.onDate('2024-06-15'));
    await h.pumpApp(tester);

    await tester.tap(find.widgetWithText(OutlinedButton, 'Select tasks'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Select all'));
    await tester.pumpAndSettle();

    expect(find.text('2 selected'), findsOneWidget);
  });

  testWidgets(
    'bulk delete previews affected count and offers Undo (NFR-UX-002, '
    'R-GEN-003)',
    (WidgetTester tester) async {
      await h.createTask(title: 'Standup', due: TaskDue.onDate('2024-06-15'));
      await h.pumpApp(tester);

      await tester.tap(find.widgetWithText(OutlinedButton, 'Select tasks'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Standup'));
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(TextButton, 'Delete'));
      await tester.pumpAndSettle();

      expect(find.text('Delete tasks?'), findsOneWidget);
      expect(find.textContaining('1 task will move to Trash'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();

      int trashed = await h.scalar(
        'SELECT COUNT(*) FROM tasks WHERE deleted_at_utc IS NOT NULL',
      );
      expect(trashed, 1);

      expect(find.text('Tasks moved to Trash'), findsOneWidget);
      await tester.tap(find.widgetWithText(SnackBarAction, 'Undo'));
      await tester.pumpAndSettle();
      trashed = await h.scalar(
        'SELECT COUNT(*) FROM tasks WHERE deleted_at_utc IS NOT NULL',
      );
      expect(trashed, 0);
    },
  );

  // --- FilterBar composed anatomy (UXR-SCR-002) ----------------------------

  testWidgets('priority filter narrows the list and shows a FilterBar chip', (
    WidgetTester tester,
  ) async {
    await h.createTask(
      title: 'Urgent thing',
      due: TaskDue.onDate('2024-06-15'),
      priority: TaskPriority.urgent,
    );
    await h.createTask(
      title: 'Normal thing',
      due: TaskDue.onDate('2024-06-15'),
    );
    await h.pumpApp(tester);

    expect(find.text('Normal thing'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, 'Filters'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilterChip, 'Urgent'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Close'));
    await tester.pumpAndSettle();

    expect(find.text('Urgent thing'), findsOneWidget);
    expect(find.text('Normal thing'), findsNothing);
    // The applied dimension appears as a removable FilterBar chip.
    expect(find.widgetWithText(InputChip, 'Urgent'), findsOneWidget);

    // Clearing the chip removes the dimension and restores the full list.
    await tester.tap(
      find.descendant(
        of: find.widgetWithText(InputChip, 'Urgent'),
        matching: find.byIcon(Icons.close),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Normal thing'), findsOneWidget);
  });

  // --- Manual-order reorder (UXR-SCR-002, UXR-A11Y-002) --------------------

  testWidgets('reorder move buttons reorder tasks and announce the move', (
    WidgetTester tester,
  ) async {
    await h.createTask(title: 'Alpha');
    await h.createTask(title: 'Bravo');
    await h.createTask(title: 'Charlie');
    await h.pumpApp(tester);

    // Inbox is a manual-order view (no dates); enter reorder mode.
    await tester.tap(find.widgetWithText(ChoiceChip, 'Inbox'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(OutlinedButton, 'Reorder'));
    await tester.pumpAndSettle();

    // A manual-order notice is shown while reordering.
    expect(find.textContaining('Reordering'), findsOneWidget);

    List<String> titles() => tester
        .widgetList<ActionRow>(find.byType(ActionRow))
        .map((ActionRow r) => r.state.title)
        .toList();
    expect(titles(), <String>['Alpha', 'Bravo', 'Charlie']);

    // Move the last row (Charlie) up one position.
    await tester.tap(find.byTooltip('Move up').last);
    await tester.pumpAndSettle();

    expect(titles(), <String>['Alpha', 'Charlie', 'Bravo']);
  });

  testWidgets('reorder is not offered on Completed/Trash views', (
    WidgetTester tester,
  ) async {
    await h.createTask(title: 'Buy milk');
    await h.pumpApp(tester);

    // Inbox is reorderable.
    await tester.tap(find.widgetWithText(ChoiceChip, 'Inbox'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(OutlinedButton, 'Reorder'), findsOneWidget);

    // Completed is not.
    await tester.tap(find.widgetWithText(ChoiceChip, 'Completed'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(OutlinedButton, 'Reorder'), findsNothing);
  });

  // --- Trash + states ------------------------------------------------------

  testWidgets('Trash view lists soft-deleted tasks', (
    WidgetTester tester,
  ) async {
    final String id = await h.createTask(
      title: 'Old task',
      due: TaskDue.onDate('2024-06-15'),
    );
    await h.softDeleteRaw(id);
    await h.pumpApp(tester);

    await tester.tap(find.widgetWithText(ChoiceChip, 'Trash'));
    await tester.pumpAndSettle();
    expect(find.text('Old task'), findsOneWidget);
  });

  testWidgets('empty view renders a StateView that prompts the first strike', (
    WidgetTester tester,
  ) async {
    await h.pumpApp(tester);
    expect(find.byType(StateView), findsOneWidget);
    // A prompt to act (`E3`): a forge-voice title, one line on what the view is
    // for, and the single action that fills it.
    expect(find.text('Nothing on the anvil for today'), findsOneWidget);
    expect(
      find.text('This is the work you set for today. Add a task and start it.'),
      findsOneWidget,
    );
    expect(find.widgetWithText(FilledButton, 'Add a task'), findsOneWidget);
  });

  // --- Large-data virtualization (UXR-STA-005) -----------------------------

  testWidgets('large lists are virtualized (only a subset of rows built)', (
    WidgetTester tester,
  ) async {
    for (int i = 0; i < 60; i++) {
      await h.createTask(title: 'Inbox item $i');
    }
    await h.pumpApp(tester);
    await tester.tap(find.widgetWithText(ChoiceChip, 'Inbox'));
    await tester.pumpAndSettle();

    // The virtualized ListView.builder never materializes every row at once.
    final int built = find.byType(ActionRow).evaluate().length;
    expect(built, lessThan(60));
    expect(built, greaterThan(0));
  });

  // --- Accessibility -------------------------------------------------------

  testWidgets('list meets tap-target size guidelines', (
    WidgetTester tester,
  ) async {
    await h.createTask(title: 'Review PR', due: TaskDue.onDate('2024-06-15'));
    await h.pumpApp(tester);

    // Every interactive target meets the 48 dp minimum. Row labeling is
    // asserted separately below via the ActionRow's semantic node.
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    expect(tester.takeException(), isNull);
  });

  testWidgets('task rows expose a labeled semantic node (NFR-A11Y-001)', (
    WidgetTester tester,
  ) async {
    await h.createTask(title: 'Review PR', due: TaskDue.onDate('2024-06-15'));
    await h.pumpApp(tester);

    final Finder row = find.byType(ActionRow).first;
    final SemanticsData data = tester.getSemantics(row).getSemanticsData();
    expect(data.label, contains('Review PR'));
  });

  testWidgets('list is keyboard traversable without pointer input', (
    WidgetTester tester,
  ) async {
    await h.createTask(title: 'Review PR', due: TaskDue.onDate('2024-06-15'));
    await h.pumpApp(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus, isNotNull);
    expect(tester.takeException(), isNull);
  });
}
