import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/application/daily_activity.dart';

/// Unit tests for the shared per-day activity projection shape (R-HOME-001).
///
/// **Validates: Requirements R-HOME-001, R-GEN-004** — a window is built from
/// the caller's planning-day grid (never a wall clock), instants and dates map
/// deterministically onto it, and "never recorded" stays distinct from "zero
/// today".
void main() {
  const int day = ActivityWindow.microsPerDay;
  final int anchorStart = DateTime.utc(2024, 6, 15).microsecondsSinceEpoch;

  ActivityWindow window({int days = 30}) => ActivityWindow.endingAt(
    lastDateIso: '2024-06-15',
    lastDayStartUtcMicros: anchorStart,
    dayCount: days,
  );

  group('ActivityWindow is built from the caller planning-day grid', () {
    test('ends on the requested date and runs oldest first', () {
      final ActivityWindow w = window();
      expect(w.length, 30);
      expect(w.toDateIso, '2024-06-15');
      expect(w.fromDateIso, '2024-05-17'); // 29 days earlier
      expect(w.days.first.startUtcMicros, anchorStart - 29 * day);
      expect(w.days.last.startUtcMicros, anchorStart);
      expect(w.endUtcMicros, anchorStart + day);
      // Contiguous and ascending: each day opens where the previous closed.
      for (int i = 1; i < w.length; i += 1) {
        expect(w.days[i].startUtcMicros, w.days[i - 1].endUtcMicros);
        expect(w.days[i].dateIso.compareTo(w.days[i - 1].dateIso), 1);
      }
    });

    test('rejects a non-positive day count', () {
      expect(
        () => ActivityWindow.endingAt(
          lastDateIso: '2024-06-15',
          lastDayStartUtcMicros: anchorStart,
          dayCount: 0,
        ),
        throwsArgumentError,
      );
    });

    test('maps an in-window instant onto its day and rejects outsiders', () {
      final ActivityWindow w = window();
      expect(w.indexOfInstant(anchorStart), 29);
      expect(w.indexOfInstant(anchorStart + day - 1), 29);
      expect(w.indexOfInstant(anchorStart + day), -1); // exclusive end
      expect(w.indexOfInstant(w.startUtcMicros), 0);
      expect(w.indexOfInstant(w.startUtcMicros - 1), -1);
    });

    test('maps an in-window date onto its index', () {
      final ActivityWindow w = window();
      expect(w.indexOfDate('2024-06-15'), 29);
      expect(w.indexOfDate('2024-05-17'), 0);
      expect(w.indexOfDate('2024-05-16'), -1);
    });

    test('dateIsoAt extends the same grid outside the window, so an older '
        'instant still gets an honest local date', () {
      final ActivityWindow w = window();
      expect(w.dateIsoAt(anchorStart), '2024-06-15');
      expect(w.dateIsoAt(anchorStart - day), '2024-06-14');
      // 40 days before the anchor is outside a 30-day window but still named.
      expect(w.dateIsoAt(anchorStart - 40 * day), '2024-05-06');
      expect(w.dateIsoAt(w.startUtcMicros - 1), '2024-05-16');
    });
  });

  group('DailyActivity aligns counts to the window', () {
    test('an empty projection is all zeros with no last-activity date', () {
      final DailyActivity a = DailyActivity.empty(window(days: 3));
      expect(a.counts, <int>[0, 0, 0]);
      expect(a.total, 0);
      expect(a.maximum, 0);
      expect(a.hasActivityInWindow, isFalse);
      // Null means "never recorded" — never a stand-in for zero today.
      expect(a.lastActiveDateIso, isNull);
    });

    test('reports total, maximum, and per-date lookup', () {
      final DailyActivity a = DailyActivity(
        window: window(days: 3),
        counts: <int>[1, 4, 0],
        lastActiveDateIso: '2024-06-14',
      );
      expect(a.total, 5);
      expect(a.maximum, 4);
      expect(a.countFor('2024-06-14'), 4);
      expect(a.countFor('2024-06-15'), 0);
      expect(a.countFor('2020-01-01'), 0); // outside the window
    });

    test('rejects counts that do not align with the window', () {
      expect(
        () => DailyActivity(window: window(days: 3), counts: <int>[1, 2]),
        throwsA(isA<AssertionError>()),
      );
    });

    test('merging sums index by index and keeps the later last-activity', () {
      final ActivityWindow w = window(days: 3);
      final DailyActivity a = DailyActivity(
        window: w,
        counts: <int>[1, 0, 2],
        lastActiveDateIso: '2024-06-15',
      );
      final DailyActivity b = DailyActivity(
        window: w,
        counts: <int>[0, 5, 1],
        lastActiveDateIso: '2024-06-14',
      );
      final DailyActivity merged = a.mergedWith(b);
      expect(merged.counts, <int>[1, 5, 3]);
      expect(merged.total, 9);
      expect(merged.maximum, 5);
      expect(merged.lastActiveDateIso, '2024-06-15');
    });

    test('merging a never-active source keeps the other last-activity', () {
      final ActivityWindow w = window(days: 3);
      final DailyActivity none = DailyActivity.empty(w);
      final DailyActivity some = DailyActivity(
        window: w,
        counts: <int>[0, 0, 1],
        lastActiveDateIso: '2024-06-15',
      );
      expect(none.mergedWith(some).lastActiveDateIso, '2024-06-15');
      expect(some.mergedWith(none).lastActiveDateIso, '2024-06-15');
      expect(none.mergedWith(none).lastActiveDateIso, isNull);
    });

    test('merging across different windows is rejected', () {
      final DailyActivity a = DailyActivity.empty(window(days: 3));
      final DailyActivity b = DailyActivity.empty(window(days: 4));
      expect(() => a.mergedWith(b), throwsArgumentError);
    });
  });
}
