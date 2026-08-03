import 'package:forge/core/domain/local_date.dart';

/// One local planning day inside an [ActivityWindow], with the UTC instant
/// bounds that delimit it (R-GEN-004).
///
/// A day is the half-open instant range `[startUtcMicros, endUtcMicros)`. The
/// caller owns the planning-day boundary policy and supplies it here, so a
/// projection never guesses a timezone and never consults a wall clock.
final class ActivityDay implements Comparable<ActivityDay> {
  const ActivityDay({
    required this.dateIso,
    required this.startUtcMicros,
    required this.endUtcMicros,
  });

  /// The local planning date (`YYYY-MM-DD`) this day represents.
  final String dateIso;

  /// Inclusive start of the day as UTC microseconds.
  final int startUtcMicros;

  /// Exclusive end of the day as UTC microseconds.
  final int endUtcMicros;

  /// Whether [utcMicros] falls inside this day.
  bool contains(int utcMicros) =>
      utcMicros >= startUtcMicros && utcMicros < endUtcMicros;

  @override
  int compareTo(ActivityDay other) =>
      startUtcMicros.compareTo(other.startUtcMicros);

  @override
  String toString() => dateIso;
}

/// A contiguous, ascending run of local planning days used as the shared shape
/// for every per-day activity projection (R-HOME-001).
///
/// Features answer "how much was forged on each of these days?" against one
/// window, so Home can align tasks, habits, study, and focus counts index by
/// index without any feature agreeing on a timezone. The window carries the
/// planning-day grid the caller chose; [dateIsoAt] extends that same grid
/// outside the window so a projection can still name the local date of an older
/// instant (used for "last activity" lookbacks) without inventing one.
final class ActivityWindow {
  ActivityWindow(List<ActivityDay> days)
    : assert(days.isNotEmpty, 'An activity window needs at least one day.'),
      days = List<ActivityDay>.unmodifiable(days);

  /// Builds a [dayCount]-day window whose **last** day is [lastDateIso],
  /// opening at [lastDayStartUtcMicros]. Days are fixed-length
  /// [dayLengthMicros] (a UTC calendar day by default), matching the
  /// planning-day policy Home applies today (R-GEN-004).
  factory ActivityWindow.endingAt({
    required String lastDateIso,
    required int lastDayStartUtcMicros,
    required int dayCount,
    int dayLengthMicros = microsPerDay,
  }) {
    if (dayCount < 1) {
      throw ArgumentError.value(dayCount, 'dayCount', 'must be at least 1');
    }
    final LocalDate last = LocalDate.parse(lastDateIso);
    final List<ActivityDay> days = <ActivityDay>[];
    for (int i = dayCount - 1; i >= 0; i -= 1) {
      final int start = lastDayStartUtcMicros - i * dayLengthMicros;
      days.add(
        ActivityDay(
          dateIso: last.addDays(-i).iso,
          startUtcMicros: start,
          endUtcMicros: start + dayLengthMicros,
        ),
      );
    }
    return ActivityWindow(days);
  }

  /// Microseconds in a fixed-length 24-hour planning day.
  static const int microsPerDay = Duration.microsecondsPerDay;

  /// The window's days, oldest first. Never empty.
  final List<ActivityDay> days;

  int get length => days.length;

  String get fromDateIso => days.first.dateIso;
  String get toDateIso => days.last.dateIso;

  /// Inclusive start of the window as UTC microseconds.
  int get startUtcMicros => days.first.startUtcMicros;

  /// Exclusive end of the window as UTC microseconds.
  int get endUtcMicros => days.last.endUtcMicros;

  /// The index of the day containing [utcMicros], or `-1` when the instant
  /// falls outside the window.
  int indexOfInstant(int utcMicros) {
    if (utcMicros < startUtcMicros || utcMicros >= endUtcMicros) {
      return -1;
    }
    for (int i = 0; i < days.length; i += 1) {
      if (days[i].contains(utcMicros)) {
        return i;
      }
    }
    return -1;
  }

  /// The index of [dateIso] within the window, or `-1` when it is outside.
  int indexOfDate(String dateIso) {
    for (int i = 0; i < days.length; i += 1) {
      if (days[i].dateIso == dateIso) {
        return i;
      }
    }
    return -1;
  }

  /// The local planning date containing [utcMicros] on this window's day grid,
  /// extended indefinitely in both directions.
  ///
  /// This is how an unbounded "last activity" lookback names the local date of
  /// an instant older than the window: it reuses the caller's own planning-day
  /// grid instead of guessing a timezone.
  String dateIsoAt(int utcMicros) {
    final int dayLength = days.first.endUtcMicros - days.first.startUtcMicros;
    final int offset = utcMicros - startUtcMicros;
    final int index = _floorDiv(offset, dayLength);
    return LocalDate.parse(fromDateIso).addDays(index).iso;
  }

  static int _floorDiv(int a, int b) => (a - ((a % b) + b) % b) ~/ b;
}

/// Per-day "forged" counts aligned 1:1 with an [ActivityWindow], plus the most
/// recent activity date at or before the window's end (R-HOME-001).
///
/// This is the shared shape every feature's daily-activity read returns, so a
/// composition root can merge several features by index. It states its own
/// missing-data behaviour: a day with no activity is a real `0`, while
/// [lastActiveDateIso] is `null` **only** when the feature has never recorded
/// any activity — "never" and "cold for a while" are different statements and
/// are never conflated.
final class DailyActivity {
  DailyActivity({
    required this.window,
    required List<int> counts,
    this.lastActiveDateIso,
  }) : assert(
         counts.length == window.length,
         'counts must align 1:1 with the window days',
       ),
       counts = List<int>.unmodifiable(counts);

  /// An all-zero projection with no recorded activity ever.
  DailyActivity.empty(ActivityWindow window)
    : this(
        window: window,
        counts: List<int>.filled(window.length, 0),
        lastActiveDateIso: null,
      );

  final ActivityWindow window;

  /// One count per window day, oldest first.
  final List<int> counts;

  /// The most recent local date with activity at or before the window's end,
  /// which MAY fall before the window's first day. Null means nothing has ever
  /// been recorded ("no data yet"), never "zero today".
  final String? lastActiveDateIso;

  int get total => counts.fold(0, (int a, int b) => a + b);

  /// The window's own maximum day count, used to normalize the strip against
  /// itself rather than an invented target. Zero when the window is empty.
  int get maximum => counts.fold(0, (int a, int b) => a > b ? a : b);

  bool get hasActivityInWindow => maximum > 0;

  /// The count for [dateIso], or 0 when the date is outside the window.
  int countFor(String dateIso) {
    final int index = window.indexOfDate(dateIso);
    return index < 0 ? 0 : counts[index];
  }

  /// Merges [other] into this projection index by index. Both must share the
  /// same window shape; the later of the two last-activity dates wins.
  DailyActivity mergedWith(DailyActivity other) {
    if (other.window.length != window.length ||
        other.window.fromDateIso != window.fromDateIso) {
      throw ArgumentError.value(
        other,
        'other',
        'cannot merge activity from a different window',
      );
    }
    return DailyActivity(
      window: window,
      counts: <int>[
        for (int i = 0; i < counts.length; i += 1) counts[i] + other.counts[i],
      ],
      lastActiveDateIso: _laterOf(lastActiveDateIso, other.lastActiveDateIso),
    );
  }

  static String? _laterOf(String? a, String? b) {
    if (a == null) {
      return b;
    }
    if (b == null) {
      return a;
    }
    return a.compareTo(b) >= 0 ? a : b;
  }
}
