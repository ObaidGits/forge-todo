import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/components/recurrence_editor.dart';
import 'package:forge/core/ui/forge_theme.dart';

class _RecordingRecurrenceIntents implements RecurrenceEditorIntents {
  RecurrenceFrequency? frequency;
  int? interval;
  final List<int> weekdays = <int>[];
  int? monthDay;
  RecurrenceEndMode? endMode;
  String? endDateIso;
  int? endCount;
  RecurrenceEditScope? scope;
  int commits = 0;

  @override
  void frequencyChanged(RecurrenceFrequency f) => frequency = f;

  @override
  void intervalChanged(int i) => interval = i;

  @override
  void weekdayToggled(int weekday) => weekdays.add(weekday);

  @override
  void monthDayChanged(int day) => monthDay = day;

  @override
  void endModeChanged(RecurrenceEndMode mode) => endMode = mode;

  @override
  void endDateChanged(String isoDate) => endDateIso = isoDate;

  @override
  void endCountChanged(int count) => endCount = count;

  @override
  void editScopeChosen(RecurrenceEditScope s) => scope = s;

  @override
  void commitRequested() => commits++;
}

Future<void> _pump(WidgetTester tester, Widget child) {
  return tester.pumpWidget(
    MaterialApp(
      theme: ForgeTheme.light(),
      home: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );
}

RecurrenceEditorViewState _base({
  RecurrenceEditorKind kind = RecurrenceEditorKind.valid,
  RecurrenceFrequency frequency = RecurrenceFrequency.weekly,
}) {
  return RecurrenceEditorViewState(
    frequency: frequency,
    interval: 1,
    summary: 'Every week on Monday',
    kind: kind,
    weekdays: const <int>{1},
    previewOccurrences: const <String>['2025-06-02', '2025-06-09'],
  );
}

void main() {
  group('RecurrenceEditor states (UXR-CMP-004)', () {
    testWidgets('valid shows the plain-language summary and preview', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        RecurrenceEditor(
          state: _base(),
          intents: _RecordingRecurrenceIntents(),
        ),
      );
      expect(find.text('Every week on Monday'), findsOneWidget);
      expect(find.text('2025-06-02'), findsOneWidget);
      expect(find.text('Next occurrences'), findsOneWidget);
    });

    testWidgets('invalid pairs an icon with a text message', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        RecurrenceEditor(
          state: RecurrenceEditorViewState(
            frequency: RecurrenceFrequency.weekly,
            interval: 1,
            summary: '',
            kind: RecurrenceEditorKind.invalid,
            errorMessage: 'Select at least one weekday.',
          ),
          intents: _RecordingRecurrenceIntents(),
        ),
      );
      expect(find.text('Select at least one weekday.'), findsOneWidget);
      expect(find.byIcon(Icons.error_outline), findsOneWidget);
    });

    testWidgets('impact-choice shows the occurrence impact and scope choice', (
      WidgetTester tester,
    ) async {
      final _RecordingRecurrenceIntents intents = _RecordingRecurrenceIntents();
      await _pump(
        tester,
        RecurrenceEditor(
          state: RecurrenceEditorViewState(
            frequency: RecurrenceFrequency.weekly,
            interval: 1,
            summary: 'Every week on Monday',
            kind: RecurrenceEditorKind.impactChoice,
            weekdays: const <int>{1},
            impactMessage: 'This affects 12 future occurrences.',
          ),
          intents: intents,
        ),
      );
      expect(find.text('This affects 12 future occurrences.'), findsOneWidget);
      await tester.tap(find.text('This and following'));
      await tester.pump();
      expect(intents.scope, RecurrenceEditScope.thisAndFuture);
    });
  });

  group('RecurrenceEditor intents (UXR-CMP-001)', () {
    testWidgets('interval, weekday, end-mode and commit emit intents', (
      WidgetTester tester,
    ) async {
      final _RecordingRecurrenceIntents intents = _RecordingRecurrenceIntents();
      await _pump(tester, RecurrenceEditor(state: _base(), intents: intents));

      await tester.tap(find.byIcon(Icons.add));
      await tester.pump();
      expect(intents.interval, 2);

      await tester.tap(find.text('Wed'));
      await tester.pump();
      expect(intents.weekdays, contains(3));

      await tester.tap(find.text('On date'));
      await tester.pump();
      expect(intents.endMode, RecurrenceEndMode.onDate);

      await tester.tap(find.text('Save recurrence'));
      await tester.pump();
      expect(intents.commits, 1);
    });

    testWidgets('commit is disabled while draft', (WidgetTester tester) async {
      await _pump(
        tester,
        RecurrenceEditor(
          state: _base(kind: RecurrenceEditorKind.draft),
          intents: _RecordingRecurrenceIntents(),
        ),
      );
      final FilledButton button = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Save recurrence'),
      );
      expect(button.onPressed, isNull);
    });
  });
}
