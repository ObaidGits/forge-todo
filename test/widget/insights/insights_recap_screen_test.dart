/// The revamped Insights screen (R-INSIGHT-001, R-INSIGHT-004).
///
/// These assert the properties the redesign exists to guarantee:
///
/// * **No jargon reaches the user.** The old screen rendered "÷", "eligible",
///   "Metric / Value / Trend" and "Data table". A test scans the rendered text for
///   those, because a revamp that leaves one formula in place has not fixed the
///   complaint.
/// * **A sentence comes before any number.**
/// * **Absent is never zero.** An unrecorded day is labelled "not recorded"; an
///   empty period says so instead of rendering a week of zeroes.
/// * **Advice appears only when earned.**
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/insights/application/weekly_recap.dart';
import 'package:forge/features/insights/domain/insight_period.dart';
import 'package:forge/features/insights/presentation/insights_providers.dart';
import 'package:forge/features/insights/presentation/insights_recap_screen.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// A recap controller that yields a scripted value, so the screen is exercised
/// without a database.
final class _ScriptedRecap extends WeeklyRecapController {
  _ScriptedRecap(this._value);

  final WeeklyRecap? _value;

  @override
  Future<WeeklyRecap?> build() async => _value;
}

RecapDay _day(int weekday, {int? done, int? planned}) => done == null
    ? RecapDay.unlogged(dayKey: '2026-08-1$weekday', weekdayIndex: weekday)
    : RecapDay(
        dayKey: '2026-08-1$weekday',
        weekdayIndex: weekday,
        completed: done,
        planned: planned,
      );

WeeklyRecap _recap({
  int done = 18,
  int planned = 24,
  int habitsKept = 5,
  int habitsPlanned = 6,
  int focusSeconds = 22800,
  int moved = 6,
  List<RecapDay>? days,
  RecapWorstDay? worstDay,
  RecapComparison tasks = const RecapComparison(
    change: RecapChange.better,
    deltaCount: 4,
  ),
}) => WeeklyRecap(
  tasksCompleted: done,
  tasksPlanned: planned,
  habitsKept: habitsKept,
  habitsPlanned: habitsPlanned,
  focusSeconds: focusSeconds,
  movedToNextPeriod: moved,
  days:
      days ??
      <RecapDay>[for (int i = 1; i <= 7; i++) _day(i, done: 3, planned: 4)],
  tasksChange: tasks,
  habitsChange: const RecapComparison(change: RecapChange.same),
  focusChange: const RecapComparison(
    change: RecapChange.better,
    deltaCount: 3600,
  ),
  movedChange: const RecapComparison(change: RecapChange.worse, deltaCount: 2),
  worstDay: worstDay,
);

Future<void> pumpScreen(WidgetTester tester, WeeklyRecap? recap) async {
  tester.view.physicalSize = const Size(420, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        insightsConfiguredProvider.overrideWithValue(true),
        weeklyRecapProvider.overrideWith(() => _ScriptedRecap(recap)),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(body: InsightsRecapScreen()),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// Every rendered string on screen.
List<String> renderedText(WidgetTester tester) => tester
    .widgetList<Text>(find.byType(Text))
    .map((Text t) => t.data ?? '')
    .where((String s) => s.isNotEmpty)
    .toList();

void main() {
  testWidgets('no formula or internal jargon reaches the user', (
    WidgetTester tester,
  ) async {
    // The literal strings the old screen shipped. If any survives, the page still
    // explains its own arithmetic instead of the user's week.
    await pumpScreen(tester, _recap());

    final String all = renderedText(tester).join(' ').toLowerCase();
    for (final String banned in <String>[
      '÷',
      'eligible',
      'ratio',
      'numerator',
      'denominator',
      'metric',
      'data table',
      'carried forward',
      'habit consistency',
      'policy',
      'watermark',
    ]) {
      expect(
        all.contains(banned),
        isFalse,
        reason: 'the revamped screen must not show "$banned"',
      );
    }
  });

  testWidgets('a sentence leads, before any chart or table', (
    WidgetTester tester,
  ) async {
    await pumpScreen(tester, _recap());

    expect(find.byKey(const Key('recap-headline')), findsOneWidget);
    final double headline = tester
        .getTopLeft(find.byKey(const Key('recap-headline')))
        .dy;
    final double strip = tester
        .getTopLeft(find.byKey(const Key('recap-day-strip')))
        .dy;
    expect(headline, lessThan(strip));
  });

  testWidgets('the headline states finished out of planned', (
    WidgetTester tester,
  ) async {
    await pumpScreen(tester, _recap(done: 18, planned: 24));

    expect(find.textContaining('18 of 24'), findsOneWidget);
  });

  testWidgets('a thin period is stated without being congratulated', (
    WidgetTester tester,
  ) async {
    // Tone matters: a bad week should not be called solid, and should not be
    // scolded either.
    await pumpScreen(tester, _recap(done: 2, planned: 20));

    final String all = renderedText(tester).join(' ');
    expect(all.contains('2 of 20'), isTrue);
    expect(all.toLowerCase().contains('solid'), isFalse);
  });

  testWidgets('focus time reads as hours and minutes, never seconds', (
    WidgetTester tester,
  ) async {
    await pumpScreen(tester, _recap(focusSeconds: 22800));

    expect(find.textContaining('6h 20m'), findsWidgets);
  });

  group('the one thing to change', () {
    testWidgets('is absent when nothing stood out', (
      WidgetTester tester,
    ) async {
      await pumpScreen(tester, _recap());

      expect(find.byKey(const Key('recap-one-thing')), findsNothing);
    });

    testWidgets('names the day when one did', (WidgetTester tester) async {
      await pumpScreen(
        tester,
        _recap(
          worstDay: const RecapWorstDay(
            weekdayIndex: DateTime.friday,
            completed: 1,
            planned: 7,
          ),
        ),
      );

      expect(find.byKey(const Key('recap-one-thing')), findsOneWidget);
      expect(find.textContaining('Friday'), findsOneWidget);
    });
  });

  group('the day strip', () {
    testWidgets('renders a slot per day', (WidgetTester tester) async {
      await pumpScreen(tester, _recap());

      expect(find.byKey(const Key('recap-day-strip')), findsOneWidget);
      expect(find.byKey(const Key('recap-day-strip-empty')), findsNothing);
    });

    testWidgets('an unrecorded day is labelled, not shown as zero', (
      WidgetTester tester,
    ) async {
      // A zero bar claims the user finished nothing. "Not recorded" is a
      // different, true statement.
      await pumpScreen(
        tester,
        _recap(
          days: <RecapDay>[
            _day(1, done: 3, planned: 4),
            _day(2),
            _day(3, done: 2, planned: 2),
          ],
        ),
      );

      final Iterable<Semantics> labels = tester.widgetList<Semantics>(
        find.byType(Semantics),
      );
      final bool hasNotRecorded = labels.any(
        (Semantics s) =>
            (s.properties.label ?? '').toLowerCase().contains('not recorded'),
      );
      expect(hasNotRecorded, isTrue);
    });

    testWidgets('says so when no day has a record', (
      WidgetTester tester,
    ) async {
      await pumpScreen(
        tester,
        _recap(days: <RecapDay>[for (int i = 1; i <= 7; i++) _day(i)]),
      );

      expect(find.byKey(const Key('recap-day-strip-empty')), findsOneWidget);
    });
  });

  group('comparison', () {
    testWidgets('shows a direction word, not only a colour', (
      WidgetTester tester,
    ) async {
      // Colour alone fails NFR-A11Y-002 and is invisible to a colour-blind user.
      await pumpScreen(tester, _recap());

      expect(find.byKey(const Key('recap-comparison')), findsOneWidget);
      expect(find.textContaining('up 4'), findsOneWidget);
    });

    testWidgets('a first period says so instead of showing a decline', (
      WidgetTester tester,
    ) async {
      await pumpScreen(
        tester,
        _recap(tasks: const RecapComparison(change: RecapChange.unknown)),
      );

      expect(find.textContaining('first time'), findsOneWidget);
    });

    testWidgets('more work moved forward reads as worse', (
      WidgetTester tester,
    ) async {
      // The inverted metric: the number went up and that is bad.
      await pumpScreen(tester, _recap());

      expect(find.textContaining('down 2'), findsOneWidget);
    });
  });

  group('empty and unavailable', () {
    testWidgets('an empty period explains what to do', (
      WidgetTester tester,
    ) async {
      await pumpScreen(
        tester,
        _recap(
          done: 0,
          planned: 0,
          habitsKept: 0,
          habitsPlanned: 0,
          focusSeconds: 0,
          moved: 0,
          days: <RecapDay>[for (int i = 1; i <= 7; i++) _day(i)],
        ),
      );

      expect(find.text('Nothing to show yet'), findsOneWidget);
      expect(find.byKey(const Key('recap-headline')), findsNothing);
    });

    testWidgets('a null recap does not render a broken page', (
      WidgetTester tester,
    ) async {
      await pumpScreen(tester, null);

      expect(find.text('Nothing to show yet'), findsOneWidget);
    });
  });

  testWidgets('the period switch is present and is the only control', (
    WidgetTester tester,
  ) async {
    await pumpScreen(tester, _recap());

    expect(find.byType(SegmentedButton<InsightPeriodKind>), findsOneWidget);
  });
}
