import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';

/// [ForgeId] subtypes are opaque, validated, strongly typed identifiers: they
/// render their raw value through [ForgeId.toString].
void main() {
  test('toString returns the raw identifier value', () {
    expect(ProfileId('profile-1').toString(), 'profile-1');
    expect(TaskId('task-1').toString(), 'task-1');
  });

  test('an id embeds its value in string interpolation', () {
    final LifeAreaId id = LifeAreaId('area-9');
    expect('$id', 'area-9');
  });
}
