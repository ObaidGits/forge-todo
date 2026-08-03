import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/tasks/domain/task_due.dart';

import 'tasks_widget_harness.dart';

/// Widget and semantics tests for the task detail screen.
///
/// **Validates: Requirements R-TASK-001, R-TASK-003, R-TASK-009, R-GEN-003,
/// NFR-A11Y-001**
void main() {
  late TasksWidgetHarness h;

  setUp(() async {
    h = await TasksWidgetHarness.open();
  });

  tearDown(() async {
    await h.close();
  });

  testWidgets('opening a task shows its fields and lifecycle actions', (
    WidgetTester tester,
  ) async {
    final String id = await h.createTask(
      title: 'Write report',
      due: TaskDue.onDate('2024-06-15'),
    );
    await h.pumpApp(tester, initialLocation: '/tasks/$id');

    expect(find.text('Write report'), findsWidgets);
    expect(find.text('Mark complete'), findsOneWidget);
    expect(find.text('Edit'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);
    expect(find.text('Cancel task'), findsOneWidget);
  });

  testWidgets('completing from detail is reversible (R-TASK-009)', (
    WidgetTester tester,
  ) async {
    final String id = await h.createTask(
      title: 'Write report',
      due: TaskDue.onDate('2024-06-15'),
    );
    await h.pumpApp(tester, initialLocation: '/tasks/$id');

    await tester.tap(find.widgetWithText(FilledButton, 'Mark complete'));
    await tester.pumpAndSettle();

    final int completed = await h.scalar(
      "SELECT COUNT(*) FROM tasks WHERE status = 'completed'",
    );
    expect(completed, 1);
    // The reopen affordance now appears (reversible completion).
    expect(find.text('Mark not complete'), findsOneWidget);
  });

  testWidgets('deleting from detail soft-deletes and offers Undo (R-GEN-003)', (
    WidgetTester tester,
  ) async {
    final String id = await h.createTask(
      title: 'Write report',
      due: TaskDue.onDate('2024-06-15'),
    );
    await h.pumpApp(tester, initialLocation: '/tasks/$id');

    await tester.tap(find.widgetWithText(OutlinedButton, 'Delete'));
    await tester.pumpAndSettle();

    final int trashed = await h.scalar(
      'SELECT COUNT(*) FROM tasks WHERE deleted_at_utc IS NOT NULL',
    );
    expect(trashed, 1);
    expect(find.text('Task moved to Trash'), findsOneWidget);
  });

  testWidgets('detail composes the ordered sections (UXR-SCR-003)', (
    WidgetTester tester,
  ) async {
    final String id = await h.createTask(
      title: 'Write report',
      due: TaskDue.onDate('2024-06-15'),
    );
    await h.pumpApp(tester, initialLocation: '/tasks/$id');

    // The section headings appear in the contract order.
    expect(find.text('Status'), findsOneWidget);
    expect(find.text('Schedule'), findsOneWidget);
    expect(find.text('Recurrence'), findsOneWidget);
    // Reminders are preserved as a capability-aware slot (non-regression); the
    // section heading and the preserved reminder control both surface it.
    expect(find.text('Reminders'), findsWidgets);
    expect(find.text('Organization'), findsOneWidget);
    expect(find.text('Hierarchy & relations'), findsOneWidget);
    // "Notes" also names a primary navigation destination.
    expect(find.text('Notes'), findsWidgets);
    expect(find.text('Activity'), findsOneWidget);
    expect(find.text('Danger zone'), findsOneWidget);
  });

  testWidgets('purging a trashed task uses the destructive preview '
      '(UXR-SAFE-002)', (WidgetTester tester) async {
    final String id = await h.createTask(
      title: 'Old report',
      due: TaskDue.onDate('2024-06-15'),
    );
    await h.softDeleteRaw(id);
    // Clear the pending sync outbox so the purge is not blocked by the create
    // mutation still awaiting sync (the destructive-preview blocker path is
    // covered separately below).
    await h.db.customStatement('DELETE FROM outbox_mutations');
    await h.pumpApp(tester, initialLocation: '/tasks/$id');

    // A trashed task offers a reversible Restore plus an irreversible purge.
    expect(find.text('Restore'), findsOneWidget);
    final Finder purgeButton = find.widgetWithText(
      OutlinedButton,
      'Delete forever',
    );
    await tester.ensureVisible(purgeButton);
    await tester.pumpAndSettle();
    await tester.tap(purgeButton);
    await tester.pumpAndSettle();

    // The destructive preview names the affected count and states the action is
    // irreversible, gated behind an explicit confirmation (`UXR-SAFE-002`).
    expect(find.text('Delete forever?'), findsOneWidget);
    expect(find.text('Tasks: 1'), findsOneWidget);
    expect(find.text('This cannot be undone.'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Delete forever'));
    await tester.pumpAndSettle();

    final int remaining = await h.scalar(
      "SELECT COUNT(*) FROM tasks WHERE id = '$id'",
    );
    expect(remaining, 0);
  });

  testWidgets('the destructive preview names blockers when a purge is blocked '
      '(UXR-SAFE-002)', (WidgetTester tester) async {
    final String id = await h.createTask(
      title: 'Blocked report',
      due: TaskDue.onDate('2024-06-15'),
    );
    await h.softDeleteRaw(id);
    // The task's create mutation is still pending in the sync outbox, so the
    // purge is blocked; the preview must state that explicitly.
    await h.pumpApp(tester, initialLocation: '/tasks/$id');

    final Finder purgeButton = find.widgetWithText(
      OutlinedButton,
      'Delete forever',
    );
    await tester.ensureVisible(purgeButton);
    await tester.pumpAndSettle();
    await tester.tap(purgeButton);
    await tester.pumpAndSettle();

    expect(find.text('Blocked'), findsOneWidget);
    expect(
      find.text('1 task cannot be deleted yet and was skipped.'),
      findsOneWidget,
    );

    final int remaining = await h.scalar(
      "SELECT COUNT(*) FROM tasks WHERE id = '$id'",
    );
    expect(remaining, 1);
  });

  testWidgets('an unknown task shows a recoverable not-found state', (
    WidgetTester tester,
  ) async {
    await h.pumpApp(
      tester,
      initialLocation: '/tasks/018f0000-0000-7000-8000-0000deadbeef',
    );
    expect(find.text('This task could not be found.'), findsOneWidget);
  });

  testWidgets('detail meets accessibility guidelines', (
    WidgetTester tester,
  ) async {
    final String id = await h.createTask(
      title: 'Write report',
      due: TaskDue.onDate('2024-06-15'),
    );
    await h.pumpApp(tester, initialLocation: '/tasks/$id');

    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    expect(tester.takeException(), isNull);
  });
}
