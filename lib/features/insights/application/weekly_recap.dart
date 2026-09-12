/// The plain-English weekly recap that the Insights screen renders
/// (R-INSIGHT-001, R-INSIGHT-004).
///
/// ## Why this exists
///
/// Insights used to render its own arithmetic. Users were shown
/// "Completed eligible tasks ÷ eligible tasks, summed over the range" and columns
/// headed *Metric / Value / Trend*, which describes how the number was computed
/// rather than what it means. The page was accurate and unreadable.
///
/// This type is the answer to the question people actually open the page with:
/// *am I doing okay, and what should I change?* It carries only what a sentence
/// can be built from, and it deliberately holds **no strings** — copy stays in
/// l10n so it can be translated and reviewed as language.
///
/// ## Two rules it will not break
///
/// **Absent is never zero.** A metric with nothing behind it reports [hasData]
/// false so the surface can say "nothing logged yet". Rendering 0% for an unlogged
/// week tells the user they failed at something they never started.
///
/// **Advice is earned, not generated.** [worstDay] is null unless one day is
/// genuinely and materially worse than the rest. An app that manufactures a
/// "tip" every week teaches the user to ignore tips.
library;

import 'package:forge/features/insights/domain/insight_trend.dart';
import 'package:forge/features/insights/domain/metric_policy.dart';
import 'package:forge/features/insights/domain/period_insight.dart';

/// One day in the week strip.
final class RecapDay {
  const RecapDay({
    required this.dayKey,
    required this.weekdayIndex,
    required this.completed,
    required this.planned,
  });

  /// A day the user never closed, so nothing is known about it. Rendered as an
  /// empty slot, never as a zero bar — a zero bar reads as "you did nothing",
  /// which is a different claim from "we have no record".
  const RecapDay.unlogged({required this.dayKey, required this.weekdayIndex})
    : completed = null,
      planned = null;

  final String dayKey;

  /// 1 = Monday … 7 = Sunday, so the strip can be labelled without parsing dates
  /// in the widget layer.
  final int weekdayIndex;

  final int? completed;
  final int? planned;

  bool get hasData => completed != null && planned != null;

  /// Finished ÷ planned for this day, or null when unknown or nothing planned.
  double? get ratio {
    final int? done = completed;
    final int? total = planned;
    if (done == null || total == null || total == 0) {
      return null;
    }
    return done / total;
  }
}

/// The single most useful observation about the week, when there is one.
final class RecapWorstDay {
  const RecapWorstDay({
    required this.weekdayIndex,
    required this.completed,
    required this.planned,
  });

  final int weekdayIndex;
  final int completed;
  final int planned;
}

/// How one headline number compares with the previous period.
enum RecapChange {
  better,
  worse,
  same,

  /// No previous period to compare against — a first week is not a decline.
  unknown,
}

/// A comparison row: the current value, and how it moved.
final class RecapComparison {
  const RecapComparison({required this.change, this.deltaCount});

  final RecapChange change;

  /// The signed change in whole items, when the metric is a count. Null for a
  /// ratio, where a raw percentage-point delta is more precise than it is useful.
  final int? deltaCount;
}

/// Everything the Insights screen needs, already decided.
final class WeeklyRecap {
  const WeeklyRecap({
    required this.tasksCompleted,
    required this.tasksPlanned,
    required this.habitsKept,
    required this.habitsPlanned,
    required this.focusSeconds,
    required this.movedToNextPeriod,
    required this.days,
    required this.tasksChange,
    required this.habitsChange,
    required this.focusChange,
    required this.movedChange,
    this.worstDay,
  });

  final int tasksCompleted;
  final int tasksPlanned;
  final int habitsKept;
  final int habitsPlanned;
  final int focusSeconds;
  final int movedToNextPeriod;

  /// The seven-day strip, Monday first, including unlogged days.
  final List<RecapDay> days;

  final RecapComparison tasksChange;
  final RecapComparison habitsChange;
  final RecapComparison focusChange;
  final RecapComparison movedChange;

  /// The one thing worth changing, or null when nothing stands out.
  final RecapWorstDay? worstDay;

  /// Whether anything at all was logged. False means the screen should say so
  /// rather than render a week of zeroes.
  bool get hasAnyData =>
      tasksPlanned > 0 ||
      habitsPlanned > 0 ||
      focusSeconds > 0 ||
      days.any((RecapDay d) => d.hasData);

  /// Whether the week went well enough to say so, used only to pick the tone of
  /// the opening sentence. Deliberately generous: this is a productivity app, not
  /// an exam, and a marginal week should not be described as a bad one.
  bool get wentWell {
    final double? ratio = tasksPlanned == 0
        ? null
        : tasksCompleted / tasksPlanned;
    return ratio != null && ratio >= 0.6;
  }
}

/// The minimum tasks a day needs before it can be called out as the worst.
///
/// A day with one unfinished task is noise, not a pattern; naming it would make
/// the advice feel arbitrary and wrong.
const int kRecapWorstDayMinimumTasks = 3;

/// How much worse than the rest of the week a day must be to be worth naming.
///
/// Expressed as a gap in completion ratio. Without a margin, the "worst" day in an
/// even week is chosen by rounding noise, and the app would confidently point at a
/// day that was no different from its neighbours.
const double kRecapWorstDayMargin = 0.25;

/// Builds the recap from what the services already produce.
///
/// Pure: no clock, no I/O, no strings. Every judgement it makes is testable.
WeeklyRecap buildWeeklyRecap({
  required PeriodInsightComparison comparison,
  required List<RecapDay> days,
}) {
  final PeriodInsight current = comparison.current;
  final PeriodInsight? previous = comparison.previous;

  return WeeklyRecap(
    tasksCompleted: current.taskCompletion.numerator,
    tasksPlanned: current.taskCompletion.denominator,
    habitsKept: current.habitConsistency.numerator,
    habitsPlanned: current.habitConsistency.denominator,
    focusSeconds: current.combinedFocusStudySeconds,
    movedToNextPeriod: current.carriedCount,
    days: days,
    tasksChange: _countChange(
      current.taskCompletion.numerator,
      previous?.taskCompletion.numerator,
    ),
    habitsChange: _ratioChange(comparison.habitConsistencyTrend),
    focusChange: _countChange(
      current.combinedFocusStudySeconds,
      previous?.combinedFocusStudySeconds,
    ),
    // More carried work is worse, so the direction is inverted: a rise here is
    // not an improvement even though the number went up.
    movedChange: _countChange(
      current.carriedCount,
      previous?.carriedCount,
      riseIsBetter: false,
    ),
    worstDay: _worstDay(days),
  );
}

RecapComparison _countChange(
  int current,
  int? previous, {
  bool riseIsBetter = true,
}) {
  if (previous == null) {
    return const RecapComparison(change: RecapChange.unknown);
  }
  final int delta = current - previous;
  if (delta == 0) {
    return const RecapComparison(change: RecapChange.same, deltaCount: 0);
  }
  final bool improved = riseIsBetter ? delta > 0 : delta < 0;
  return RecapComparison(
    change: improved ? RecapChange.better : RecapChange.worse,
    deltaCount: delta,
  );
}

RecapComparison _ratioChange(InsightTrend trend) {
  final double? delta = trend.delta;
  if (!trend.present || delta == null) {
    return const RecapComparison(change: RecapChange.unknown);
  }
  // A hair's-breadth move is not a change worth reporting as one.
  if (delta.abs() < 0.01) {
    return const RecapComparison(change: RecapChange.same);
  }
  return RecapComparison(
    change: delta > 0 ? RecapChange.better : RecapChange.worse,
  );
}

/// Finds the day worth naming, or null when none is.
RecapWorstDay? _worstDay(List<RecapDay> days) {
  final List<RecapDay> logged = days
      .where((RecapDay d) => d.hasData && (d.planned ?? 0) > 0)
      .toList();
  // Two days cannot establish a pattern: with one comparison point, the lower of
  // the two is always "the worst" whether or not it means anything.
  if (logged.length < 3) {
    return null;
  }

  logged.sort(
    (RecapDay a, RecapDay b) => (a.ratio ?? 1).compareTo(b.ratio ?? 1),
  );
  final RecapDay worst = logged.first;
  final double? worstRatio = worst.ratio;
  if (worstRatio == null || (worst.planned ?? 0) < kRecapWorstDayMinimumTasks) {
    return null;
  }

  // Compared against the rest of the week, not against a fixed threshold: a
  // uniformly busy week has no standout day, and saying otherwise is noise.
  final List<RecapDay> rest = logged.skip(1).toList();
  final double restAverage =
      rest
          .map((RecapDay d) => d.ratio ?? 0)
          .reduce((double a, double b) => a + b) /
      rest.length;
  if (restAverage - worstRatio < kRecapWorstDayMargin) {
    return null;
  }

  return RecapWorstDay(
    weekdayIndex: worst.weekdayIndex,
    completed: worst.completed!,
    planned: worst.planned!,
  );
}

/// A convenience for a period with no comparison basis at all.
MetricRatio recapEmptyRatio() => const MetricRatio.empty();
