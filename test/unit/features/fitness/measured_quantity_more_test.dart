import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/fitness/domain/fitness_unit_normalizer.dart';
import 'package:forge/features/fitness/domain/measured_quantity.dart';

/// Additional coverage for [MeasuredQuantity] value semantics: the `fromStored`
/// unknown-unit rejection, equality, hashCode, and the display `toString`.
void main() {
  test('fromStored rejects an unknown unit', () {
    expect(
      () => MeasuredQuantity.fromStored(
        enteredValue: 1,
        enteredUnit: 'furlong',
        canonicalValue: 1,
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

  test(
    'equality is by entered value, unit, dimension, and canonical amount',
    () {
      final MeasuredQuantity a = MeasuredQuantity.of(80.5, 'kg');
      final MeasuredQuantity b = MeasuredQuantity.of(80.5, 'kg');
      final MeasuredQuantity different = MeasuredQuantity.of(81, 'kg');
      expect(a, equals(b));
      expect(a, isNot(equals(different)));
      expect(a == Object(), isFalse);
    },
  );

  test('equal quantities share a hashCode', () {
    expect(
      MeasuredQuantity.of(135, 'lb').hashCode,
      MeasuredQuantity.of(135, 'lb').hashCode,
    );
  });

  test('toString renders the entered value and unit', () {
    expect(MeasuredQuantity.of(80.5, 'kg').toString(), '80.5 kg');
  });
}
