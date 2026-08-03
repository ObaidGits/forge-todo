import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/habits/domain/habit_unit_normalizer.dart';

/// Dimension lookup, compatibility, and error surfacing for the unit
/// normalizer (R-HABIT-002, R-HABIT-003).
void main() {
  group('UnitConversionError.toString', () {
    test('omits the detail when it is absent', () {
      expect(
        const UnitConversionError('unknown_unit').toString(),
        'UnitConversionError(unknown_unit)',
      );
    });

    test('includes the detail when present', () {
      expect(
        const UnitConversionError('negative_value', detail: '-3').toString(),
        'UnitConversionError(negative_value: -3)',
      );
    });
  });

  group('dimensionOf', () {
    test('names the dimension of a known unit case-insensitively', () {
      expect(HabitUnitNormalizer.dimensionOf('KG'), 'mass');
      expect(HabitUnitNormalizer.dimensionOf('minutes'), 'time');
      expect(HabitUnitNormalizer.dimensionOf('glass'), 'count');
    });

    test('returns null for an unknown unit', () {
      expect(HabitUnitNormalizer.dimensionOf('furlong'), isNull);
    });
  });

  group('areCompatible', () {
    test('is true for two units of the same dimension', () {
      expect(HabitUnitNormalizer.areCompatible('l', 'ml'), isTrue);
    });

    test('is false for units of different dimensions', () {
      expect(HabitUnitNormalizer.areCompatible('l', 'kg'), isFalse);
    });

    test('is false when either unit is unknown', () {
      expect(HabitUnitNormalizer.areCompatible('l', 'furlong'), isFalse);
      expect(HabitUnitNormalizer.areCompatible('furlong', 'l'), isFalse);
    });
  });

  test('normalizeToTarget rejects an unknown target unit', () {
    expect(
      () => HabitUnitNormalizer.normalizeToTarget(
        targetUnit: 'furlong',
        observationUnit: 'ml',
        value: 1,
      ),
      throwsA(
        isA<UnitConversionError>().having(
          (UnitConversionError e) => e.code,
          'code',
          'unknown_unit',
        ),
      ),
    );
  });

  test('durationToSeconds rejects a negative value', () {
    expect(
      () => HabitUnitNormalizer.durationToSeconds(
        displayUnit: 'minutes',
        value: -1,
      ),
      throwsA(
        isA<UnitConversionError>().having(
          (UnitConversionError e) => e.code,
          'code',
          'negative_value',
        ),
      ),
    );
  });
}
