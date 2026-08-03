import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/fitness/domain/fitness_unit_normalizer.dart';

/// Additional coverage for [FitnessUnitNormalizer] error paths, the
/// `fromCanonical` inverse, and the [UnitConversionError] rendering that the
/// primary suite does not already exercise.
void main() {
  group('areCompatible with unknown units', () {
    test('an unknown unit is never compatible with anything', () {
      expect(FitnessUnitNormalizer.areCompatible('furlong', 'kg'), isFalse);
      expect(FitnessUnitNormalizer.areCompatible('kg', 'furlong'), isFalse);
    });
  });

  group('convert error branches', () {
    test('rejects an unknown fromUnit', () {
      expect(
        () => FitnessUnitNormalizer.convert(
          value: 1,
          fromUnit: 'furlong',
          toUnit: 'kg',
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

    test('rejects an unknown toUnit', () {
      expect(
        () => FitnessUnitNormalizer.convert(
          value: 1,
          fromUnit: 'kg',
          toUnit: 'furlong',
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

    test('rejects a negative value before touching units', () {
      expect(
        () => FitnessUnitNormalizer.convert(
          value: -1,
          fromUnit: 'kg',
          toUnit: 'g',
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
  });

  group('fromCanonical', () {
    test('inverts toCanonical for a compatible unit', () {
      final int canonical = FitnessUnitNormalizer.toCanonical(
        unit: 'kg',
        value: 2,
      );
      expect(
        FitnessUnitNormalizer.fromCanonical(canonical: canonical, unit: 'kg'),
        closeTo(2, 1e-9),
      );
      // 2 kg is 2000 g when rendered from the canonical milligrams.
      expect(
        FitnessUnitNormalizer.fromCanonical(canonical: canonical, unit: 'g'),
        closeTo(2000, 1e-9),
      );
    });

    test('rejects rendering into an unknown unit', () {
      expect(
        () =>
            FitnessUnitNormalizer.fromCanonical(canonical: 1, unit: 'furlong'),
        throwsA(isA<UnitConversionError>()),
      );
    });
  });

  group('UnitConversionError', () {
    test('toString includes the code and detail', () {
      expect(
        const UnitConversionError('unknown_unit', detail: 'furlong').toString(),
        'UnitConversionError(unknown_unit: furlong)',
      );
    });

    test('toString omits detail when absent', () {
      expect(
        const UnitConversionError('boom').toString(),
        'UnitConversionError(boom)',
      );
    });
  });
}
