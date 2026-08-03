import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/tasks/domain/recurrence/recurrence_weekday.dart';

/// Recurrence weekday decoding tests (R-TASK-005).
///
/// **Validates: Requirements R-TASK-005**
void main() {
  group('wire and iso mappings', () {
    test('every value pairs its RFC-5545 token with its ISO weekday', () {
      expect(RecurrenceWeekday.monday.isoWeekday, 1);
      expect(RecurrenceWeekday.monday.wire, 'MO');
      expect(RecurrenceWeekday.tuesday.wire, 'TU');
      expect(RecurrenceWeekday.wednesday.wire, 'WE');
      expect(RecurrenceWeekday.thursday.wire, 'TH');
      expect(RecurrenceWeekday.friday.wire, 'FR');
      expect(RecurrenceWeekday.saturday.wire, 'SA');
      expect(RecurrenceWeekday.sunday.isoWeekday, 7);
      expect(RecurrenceWeekday.sunday.wire, 'SU');
    });
  });

  group('fromWire', () {
    test('decodes every known RFC-5545 token', () {
      for (final RecurrenceWeekday day in RecurrenceWeekday.values) {
        expect(RecurrenceWeekday.fromWire(day.wire), day);
      }
    });

    test('throws FormatException on an unknown token', () {
      expect(() => RecurrenceWeekday.fromWire('XX'), throwsFormatException);
      expect(() => RecurrenceWeekday.fromWire('mo'), throwsFormatException);
    });
  });

  group('fromIso', () {
    test('resolves every ISO weekday number 1..7', () {
      for (final RecurrenceWeekday day in RecurrenceWeekday.values) {
        expect(RecurrenceWeekday.fromIso(day.isoWeekday), day);
      }
    });

    test('throws FormatException when the ISO weekday is out of range', () {
      expect(() => RecurrenceWeekday.fromIso(0), throwsFormatException);
      expect(() => RecurrenceWeekday.fromIso(8), throwsFormatException);
    });
  });
}
