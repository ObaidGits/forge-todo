import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/core/domain/local_date_time.dart';

/// [LocalTime] and [LocalDateTime] are pure timezone-free wall-clock values
/// (R-GEN-004): they validate their fields, parse and round-trip, and compare
/// and render deterministically.
void main() {
  group('LocalTime construction', () {
    test('rejects an out-of-range hour', () {
      expect(() => LocalTime(24, 0), throwsFormatException);
    });

    test('rejects an out-of-range minute', () {
      expect(() => LocalTime(1, 60), throwsFormatException);
    });

    test('rejects an out-of-range second', () {
      expect(() => LocalTime(1, 1, 60), throwsFormatException);
    });

    test('midnight is 00:00:00', () {
      expect(LocalTime.midnight.iso, '00:00:00');
    });
  });

  group('LocalTime.parse', () {
    test('parses HH:MM and HH:MM:SS', () {
      expect(LocalTime.parse('09:30').iso, '09:30:00');
      expect(LocalTime.parse('09:30:15').iso, '09:30:15');
    });

    test('rejects a malformed value', () {
      expect(() => LocalTime.parse('9:3'), throwsFormatException);
    });
  });

  group('LocalTime.fromSecondsOfDay', () {
    test('rebuilds a time from seconds since midnight', () {
      final LocalTime time = LocalTime.fromSecondsOfDay(
        9 * 3600 + 30 * 60 + 15,
      );
      expect(time.hour, 9);
      expect(time.minute, 30);
      expect(time.second, 15);
      expect(time.secondsOfDay, 9 * 3600 + 30 * 60 + 15);
    });

    test('rejects an out-of-range seconds-of-day', () {
      expect(() => LocalTime.fromSecondsOfDay(-1), throwsFormatException);
      expect(() => LocalTime.fromSecondsOfDay(86400), throwsFormatException);
    });
  });

  group('LocalTime comparison and value semantics', () {
    test('compareTo orders by seconds of day', () {
      expect(LocalTime(9, 0).compareTo(LocalTime(10, 0)), lessThan(0));
      expect(LocalTime(10, 0).compareTo(LocalTime(9, 0)), greaterThan(0));
      expect(LocalTime(9, 0).compareTo(LocalTime(9, 0)), 0);
    });

    test('equality, hashCode, and toString', () {
      expect(LocalTime(9, 30), equals(LocalTime(9, 30)));
      expect(LocalTime(9, 30), isNot(equals(LocalTime(9, 31))));
      expect(LocalTime(9, 30) == Object(), isFalse);
      expect(LocalTime(9, 30).hashCode, LocalTime(9, 30).hashCode);
      expect(LocalTime(9, 30).toString(), '09:30:00');
    });
  });

  group('LocalDateTime', () {
    test('atMidnight combines a date with 00:00:00', () {
      final LocalDateTime dt = LocalDateTime.atMidnight(LocalDate(2024, 6, 5));
      expect(dt.time, LocalTime.midnight);
      expect(dt.iso, '2024-06-05T00:00:00');
    });

    test('compareTo orders by date then time', () {
      final LocalDateTime early = LocalDateTime(
        LocalDate(2024, 6, 5),
        LocalTime(9, 0),
      );
      final LocalDateTime laterTime = LocalDateTime(
        LocalDate(2024, 6, 5),
        LocalTime(10, 0),
      );
      final LocalDateTime laterDay = LocalDateTime(
        LocalDate(2024, 6, 6),
        LocalTime(8, 0),
      );
      expect(early.compareTo(laterTime), lessThan(0));
      expect(early.compareTo(laterDay), lessThan(0));
      expect(early.compareTo(early), 0);
    });

    test('equality, hashCode, and toString', () {
      final LocalDateTime a = LocalDateTime(
        LocalDate(2024, 6, 5),
        LocalTime(9, 30),
      );
      final LocalDateTime b = LocalDateTime(
        LocalDate(2024, 6, 5),
        LocalTime(9, 30),
      );
      final LocalDateTime other = LocalDateTime(
        LocalDate(2024, 6, 5),
        LocalTime(9, 31),
      );
      expect(a, equals(b));
      expect(a, isNot(equals(other)));
      expect(a == Object(), isFalse);
      expect(a.hashCode, b.hashCode);
      expect(a.toString(), '2024-06-05T09:30:00');
    });
  });
}
