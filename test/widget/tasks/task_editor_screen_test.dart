import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'tasks_widget_harness.dart';

/// Widget tests for the progressive-disclosure task editor.
///
/// **Validates: Requirements R-TASK-001, R-TASK-003, R-TASK-004, R-GEN-001,
/// NFR-A11Y-001**
void main() {
  late TasksWidgetHarness h;

  setUp(() async {
    h = await TasksWidgetHarness.open();
  });

  tearDown(() async {
    await h.close();
  });

  Future<void> openEditor(WidgetTester tester) async {
    await h.pumpApp(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'New task'));
    await tester.pumpAndSettle();
  }

  testWidgets('editor opens with title first and options hidden (fast path)', (
    WidgetTester tester,
  ) async {
    await openEditor(tester);

    expect(find.widgetWithText(TextFormField, 'Title'), findsOneWidget);
    // Advanced fields are progressively disclosed, not shown by default.
    expect(find.text('Priority'), findsNothing);
    expect(find.text('More options'), findsOneWidget);
  });

  testWidgets('empty title is rejected with a specific message', (
    WidgetTester tester,
  ) async {
    await openEditor(tester);

    await tester.tap(find.widgetWithText(TextButton, 'Save'));
    await tester.pumpAndSettle();

    expect(find.text('Enter a title.'), findsOneWidget);
  });

  testWidgets('title-only save commits durably and returns (R-TASK-001)', (
    WidgetTester tester,
  ) async {
    await openEditor(tester);

    await tester.enterText(
      find.widgetWithText(TextFormField, 'Title'),
      'Draft proposal',
    );
    await tester.tap(find.widgetWithText(TextButton, 'Save'));
    await tester.pumpAndSettle();

    final int stored = await h.scalar(
      "SELECT COUNT(*) FROM tasks WHERE title = 'Draft proposal'",
    );
    expect(stored, 1);
  });

  testWidgets('progressive disclosure reveals advanced fields', (
    WidgetTester tester,
  ) async {
    await openEditor(tester);

    await tester.tap(find.text('More options'));
    await tester.pumpAndSettle();

    expect(find.text('Priority'), findsWidgets);
    expect(find.text('Life Area'), findsWidgets);
    expect(find.text('Repeat'), findsWidgets);
  });

  testWidgets('editing a dated due persists the date (R-TASK-004)', (
    WidgetTester tester,
  ) async {
    await openEditor(tester);

    await tester.enterText(
      find.widgetWithText(TextFormField, 'Title'),
      'Submit form',
    );
    await tester.tap(find.text('More options'));
    await tester.pumpAndSettle();
    // The migrated schedule section uses the shared DateTimeField in date-only
    // mode by default; enter the date through its typed-entry field.
    await tester.enterText(
      find.widgetWithText(TextField, 'Type a date'),
      '2024-07-01',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Save'));
    await tester.pumpAndSettle();

    final int stored = await h.scalar(
      "SELECT COUNT(*) FROM tasks "
      "WHERE title = 'Submit form' AND due_date = '2024-07-01'",
    );
    expect(stored, 1);
  });

  testWidgets(
    'due modes are mutually exclusive and explain the stored interpretation '
    '(UXR-SCR-003)',
    (WidgetTester tester) async {
      await openEditor(tester);
      await tester.tap(find.text('More options'));
      await tester.pumpAndSettle();

      // Date-only is the default and explains the floating-date interpretation.
      expect(
        find.text(
          'Stored as a floating calendar date with no time or '
          'time zone.',
        ),
        findsOneWidget,
      );

      // Switching to the exact-time mode swaps the explanation to the instant
      // interpretation (and never fabricates an instant from a floating date).
      await tester.tap(find.text('Date & time'));
      await tester.pumpAndSettle();
      expect(
        find.text('Stored as an exact time in the shown time zone.'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'recurrence shows a plain-language preview before commit (UXR-SCR-003)',
    (WidgetTester tester) async {
      await openEditor(tester);
      await tester.tap(find.text('More options'));
      await tester.pumpAndSettle();

      // Enable recurrence; the shared RecurrenceEditor renders a plain-language
      // summary and an occurrence-impact preview.
      await tester.tap(find.byType(SwitchListTile));
      await tester.pumpAndSettle();

      expect(find.text('Repeats every day'), findsOneWidget);
      expect(find.text('Next occurrences'), findsOneWidget);
    },
  );

  testWidgets('recurrence attaches to a freshly created task (R-TASK-005)', (
    WidgetTester tester,
  ) async {
    await openEditor(tester);
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Title'),
      'Daily standup',
    );
    await tester.tap(find.text('More options'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Save'));
    await tester.pumpAndSettle();

    final int recurring = await h.scalar(
      'SELECT COUNT(*) FROM recurrence_rules r '
      'JOIN tasks t ON r.task_id = t.id '
      "WHERE t.title = 'Daily standup'",
    );
    expect(recurring, 1);
  });

  testWidgets('editor meets accessibility guidelines', (
    WidgetTester tester,
  ) async {
    await openEditor(tester);
    await tester.tap(find.text('More options'));
    await tester.pumpAndSettle();

    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    expect(tester.takeException(), isNull);
  });
}
