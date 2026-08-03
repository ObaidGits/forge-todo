/// An inclusive `[start, end]` date range used by the global-search date filter
/// (R-SEARCH-006).
///
/// The filter matches a search hit whose *relevant date* — its due date, else
/// its creation date — falls within the range, inclusive of both endpoints. The
/// range is date-only: the time-of-day of [start]/[end] is ignored and the
/// bounds are widened to cover the whole local calendar day in UTC micros so a
/// hit dated anywhere on the end day still matches.
///
/// A range whose [start] day is after its [end] day is [isValid] `false`; the
/// filter engine rejects it and retains the previous results rather than
/// running a degenerate query (R-SEARCH-006 "start-after-end range rejected").
final class SearchDateRange {
  const SearchDateRange({required this.start, required this.end});

  /// The inclusive start day. Only the year/month/day are significant.
  final DateTime start;

  /// The inclusive end day. Only the year/month/day are significant.
  final DateTime end;

  /// Whether the range is well-formed: the start day is not after the end day.
  bool get isValid => !_dayStart(start).isAfter(_dayStart(end));

  /// The inclusive lower bound in UTC microseconds (start day, 00:00:00.000000).
  int get startMicrosInclusive => _dayStart(start).microsecondsSinceEpoch;

  /// The inclusive upper bound in UTC microseconds (end day, 23:59:59.999999).
  int get endMicrosInclusive => DateTime.utc(
    end.year,
    end.month,
    end.day,
    23,
    59,
    59,
    999,
    999,
  ).microsecondsSinceEpoch;

  static DateTime _dayStart(DateTime d) => DateTime.utc(d.year, d.month, d.day);

  @override
  bool operator ==(Object other) =>
      other is SearchDateRange &&
      _dayStart(other.start) == _dayStart(start) &&
      _dayStart(other.end) == _dayStart(end);

  @override
  int get hashCode => Object.hash(_dayStart(start), _dayStart(end));
}
