import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/fitness/domain/body_measurement.dart';
import 'package:forge/features/fitness/domain/measured_quantity.dart';

/// A [BodyMeasurement] is a neutral factual record (R-FIT-002, R-FIT-004): its
/// kind enum parses from wire and [BodyMeasurement.copyWith] copies every field.
void main() {
  BodyMeasurement measurement() => BodyMeasurement(
    id: BodyMeasurementId('bm-1'),
    lifeAreaId: LifeAreaId('area-1'),
    kind: BodyMeasurementKind.weight,
    value: MeasuredQuantity.of(80.5, 'kg'),
    measuredAtUtc: 1000,
    revision: 1,
    createdAtUtc: 1000,
    updatedAtUtc: 1000,
    note: 'morning',
    deletedAtUtc: 2000,
  );

  group('BodyMeasurementKind.fromWire', () {
    test('maps the known wire value', () {
      expect(
        BodyMeasurementKind.fromWire('weight'),
        BodyMeasurementKind.weight,
      );
    });

    test('rejects an unknown wire value', () {
      expect(
        () => BodyMeasurementKind.fromWire('height'),
        throwsFormatException,
      );
    });
  });

  test('isDeleted reflects the tombstone', () {
    expect(measurement().isDeleted, isTrue);
    expect(measurement().copyWith(clearDeletedAt: true).isDeleted, isFalse);
  });

  test('copyWith with no arguments preserves every field', () {
    final BodyMeasurement original = measurement();
    final BodyMeasurement copy = original.copyWith();
    expect(copy.id, original.id);
    expect(copy.lifeAreaId, original.lifeAreaId);
    expect(copy.kind, original.kind);
    expect(copy.value, original.value);
    expect(copy.measuredAtUtc, original.measuredAtUtc);
    expect(copy.note, original.note);
    expect(copy.revision, original.revision);
    expect(copy.createdAtUtc, original.createdAtUtc);
    expect(copy.updatedAtUtc, original.updatedAtUtc);
    expect(copy.deletedAtUtc, original.deletedAtUtc);
  });

  test('copyWith overrides the provided fields', () {
    final BodyMeasurement copy = measurement().copyWith(
      value: MeasuredQuantity.of(81, 'kg'),
      measuredAtUtc: 3000,
      note: 'evening',
      revision: 2,
      updatedAtUtc: 4000,
      deletedAtUtc: 5000,
    );
    expect(copy.value, MeasuredQuantity.of(81, 'kg'));
    expect(copy.measuredAtUtc, 3000);
    expect(copy.note, 'evening');
    expect(copy.revision, 2);
    expect(copy.updatedAtUtc, 4000);
    expect(copy.deletedAtUtc, 5000);
  });

  test('copyWith clearNote nulls the note', () {
    expect(measurement().copyWith(clearNote: true).note, isNull);
  });
}
