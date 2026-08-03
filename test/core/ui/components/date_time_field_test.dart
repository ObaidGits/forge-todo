import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/core/ui/components/date_time_field.dart';
import 'package:forge/core/ui/components/presentation_contracts.dart';
import 'package:forge/core/ui/forge_theme.dart';

class _RecordingDateTimeIntents implements DateTimeFieldIntents {
  bool? lastMode;
  int modeChanges = 0;
  String? typed;
  int pickerCalls = 0;
  int clearCalls = 0;

  @override
  void modeChanged({required bool exactTime}) {
    modeChanges++;
    lastMode = exactTime;
  }

  @override
  void typedEntrySubmitted(String raw) => typed = raw;

  @override
  void pickerRequested() => pickerCalls++;

  @override
  void clearRequested() => clearCalls++;
}

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  bool highContrast = false,
}) {
  return tester.pumpWidget(
    MaterialApp(
      theme: ForgeTheme.light(highContrast: highContrast),
      home: Scaffold(
        body: MediaQuery(
          data: MediaQueryData(highContrast: highContrast),
          child: SingleChildScrollView(child: child),
        ),
      ),
    ),
  );
}

void main() {
  group('DateTimeField states (UXR-CMP-004)', () {
    testWidgets('empty state shows no-due text', (WidgetTester tester) async {
      await _pump(
        tester,
        DateTimeField(
          state: const DateTimeFieldViewState(
            due: NoDueIntent(),
            exactTime: false,
          ),
          intents: _RecordingDateTimeIntents(),
        ),
      );
      expect(find.text('No due date'), findsOneWidget);
    });

    testWidgets('invalid state pairs an icon with a text message', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        DateTimeField(
          state: const DateTimeFieldViewState(
            due: NoDueIntent(),
            exactTime: false,
            kind: DateTimeFieldKind.invalid,
            errorMessage: 'That date is not valid.',
          ),
          intents: _RecordingDateTimeIntents(),
        ),
      );
      expect(find.text('That date is not valid.'), findsOneWidget);
      expect(find.byIcon(Icons.error_outline), findsOneWidget);
    });

    testWidgets('DST ambiguity state pairs an icon with a text message', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        DateTimeField(
          state: DateTimeFieldViewState(
            due: ExactDueInstant(
              instantUtc: DateTime.utc(2025, 11, 2, 6),
              displayTimeZone: 'America/New_York',
            ),
            exactTime: true,
            kind: DateTimeFieldKind.dstAmbiguity,
            dstMessage: 'This time occurs twice due to a clock change.',
            displayText: 'Nov 2, 2025 1:30 AM',
          ),
          intents: _RecordingDateTimeIntents(),
        ),
      );
      expect(
        find.text('This time occurs twice due to a clock change.'),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.warning_amber_outlined), findsOneWidget);
    });

    testWidgets('exact-time mode announces the timezone', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        DateTimeField(
          state: DateTimeFieldViewState(
            due: ExactDueInstant(
              instantUtc: DateTime.utc(2025, 6, 1, 12),
              displayTimeZone: 'America/New_York',
            ),
            exactTime: true,
            kind: DateTimeFieldKind.valid,
            displayText: 'Jun 1, 2025 8:00 AM',
            timezoneLabel: 'America/New_York',
          ),
          intents: _RecordingDateTimeIntents(),
        ),
      );
      expect(find.text('America/New_York'), findsOneWidget);
    });
  });

  group('DateTimeField never stores both forms (UXR-CMP-002)', () {
    testWidgets('date-only value with exactTime asserts in debug', (
      WidgetTester tester,
    ) async {
      // Constructing a mismatched state (floating value + exact-time mode) trips
      // the invariant assertion, proving the two forms can never coexist.
      expect(
        () => DateTimeFieldViewState(
          due: FloatingDueDate(LocalDate(2025, 1, 1)),
          exactTime: true,
        ),
        throwsAssertionError,
      );
      expect(
        () => DateTimeFieldViewState(
          due: ExactDueInstant(
            instantUtc: DateTime.utc(2025, 1, 1),
            displayTimeZone: 'UTC',
          ),
          exactTime: false,
        ),
        throwsAssertionError,
      );
    });

    testWidgets('switching mode requests a mode change, never converts', (
      WidgetTester tester,
    ) async {
      final _RecordingDateTimeIntents intents = _RecordingDateTimeIntents();
      await _pump(
        tester,
        DateTimeField(
          state: DateTimeFieldViewState(
            due: FloatingDueDate(LocalDate(2025, 6, 1)),
            exactTime: false,
            kind: DateTimeFieldKind.valid,
            displayText: 'Jun 1, 2025',
          ),
          intents: intents,
        ),
      );

      // Switch to date & time; the component only emits a mode change intent —
      // it never fabricates an instant from the floating date itself.
      await tester.tap(find.text('Date & time'));
      await tester.pump();
      expect(intents.modeChanges, 1);
      expect(intents.lastMode, isTrue);
    });
  });

  group('DateTimeField intents (UXR-CMP-001)', () {
    testWidgets('picker, clear, and typed entry emit intents', (
      WidgetTester tester,
    ) async {
      final _RecordingDateTimeIntents intents = _RecordingDateTimeIntents();
      await _pump(
        tester,
        DateTimeField(
          state: DateTimeFieldViewState(
            due: FloatingDueDate(LocalDate(2025, 6, 1)),
            exactTime: false,
            kind: DateTimeFieldKind.valid,
            displayText: 'Jun 1, 2025',
          ),
          intents: intents,
        ),
      );

      await tester.tap(find.byIcon(Icons.edit_calendar_outlined));
      await tester.pump();
      expect(intents.pickerCalls, 1);

      await tester.tap(find.byIcon(Icons.clear));
      await tester.pump();
      expect(intents.clearCalls, 1);

      await tester.enterText(find.byType(TextField), '2025-07-04');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(intents.typed, '2025-07-04');
    });
  });
}
