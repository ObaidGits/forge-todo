import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/fitness/domain/measured_quantity.dart';
import 'package:forge/features/fitness/domain/water_event.dart';

/// A [WaterEvent] is a neutral optional factual record (R-FIT-003, R-FIT-004):
/// [WaterEvent.copyWith] copies every field and honours the clear flags.
void main() {
  WaterEvent event() => WaterEvent(
    id: WaterEventId('we-1'),
    lifeAreaId: LifeAreaId('area-1'),
    amount: MeasuredQuantity.of(500, 'ml'),
    occurredAtUtc: 1000,
    revision: 1,
    createdAtUtc: 1000,
    updatedAtUtc: 1000,
    note: 'after run',
    deletedAtUtc: 2000,
  );

  test('isDeleted reflects the tombstone', () {
    expect(event().isDeleted, isTrue);
    expect(event().copyWith(clearDeletedAt: true).isDeleted, isFalse);
  });

  test('copyWith with no arguments preserves every field', () {
    final WaterEvent original = event();
    final WaterEvent copy = original.copyWith();
    expect(copy.id, original.id);
    expect(copy.lifeAreaId, original.lifeAreaId);
    expect(copy.amount, original.amount);
    expect(copy.occurredAtUtc, original.occurredAtUtc);
    expect(copy.note, original.note);
    expect(copy.revision, original.revision);
    expect(copy.createdAtUtc, original.createdAtUtc);
    expect(copy.updatedAtUtc, original.updatedAtUtc);
    expect(copy.deletedAtUtc, original.deletedAtUtc);
  });

  test('copyWith overrides the provided fields', () {
    final WaterEvent copy = event().copyWith(
      amount: MeasuredQuantity.of(16, 'floz'),
      occurredAtUtc: 3000,
      note: 'lunch',
      revision: 2,
      updatedAtUtc: 4000,
      deletedAtUtc: 5000,
    );
    expect(copy.amount, MeasuredQuantity.of(16, 'floz'));
    expect(copy.occurredAtUtc, 3000);
    expect(copy.note, 'lunch');
    expect(copy.revision, 2);
    expect(copy.updatedAtUtc, 4000);
    expect(copy.deletedAtUtc, 5000);
  });

  test('copyWith clearNote nulls the note', () {
    expect(event().copyWith(clearNote: true).note, isNull);
  });
}
