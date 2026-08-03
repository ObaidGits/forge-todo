import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/learning/domain/learning_item.dart';
import 'package:forge/features/learning/domain/learning_item_type.dart';

/// A [LearningItem] is an immutable ordered item (R-LEARN-001): it validates
/// its title and duration, derives eligibility/completeness, and copies with
/// explicit-clear semantics.
void main() {
  LearningItem item({
    LearningItemType type = LearningItemType.lesson,
    int? durationSec = 600,
    int? completedAtUtc,
  }) => LearningItem(
    id: 'li-1',
    profileId: 'p-1',
    courseId: 'c-1',
    title: 'Intro',
    type: type,
    rank: 'n',
    createdAtUtc: 1000,
    updatedAtUtc: 1000,
    parentId: 'sec-1',
    sourceUri: 'https://example.com',
    durationSec: durationSec,
    completedAtUtc: completedAtUtc,
  );

  group('validation', () {
    test('rejects a blank title', () {
      expect(
        () => LearningItem(
          id: 'li-1',
          profileId: 'p-1',
          courseId: 'c-1',
          title: '  ',
          type: LearningItemType.lesson,
          rank: 'n',
          createdAtUtc: 1,
          updatedAtUtc: 1,
        ),
        throwsFormatException,
      );
    });

    test('rejects a negative duration', () {
      expect(() => item(durationSec: -1), throwsFormatException);
    });
  });

  test('a section is not an eligible progress leaf', () {
    expect(item(type: LearningItemType.section).isEligible, isFalse);
    expect(item(type: LearningItemType.lesson).isEligible, isTrue);
  });

  test('isComplete reflects the completion instant', () {
    expect(item().isComplete, isFalse);
    expect(item(completedAtUtc: 2000).isComplete, isTrue);
  });

  group('copyWith', () {
    test('with no arguments preserves every field', () {
      final LearningItem original = item(completedAtUtc: 2000);
      final LearningItem copy = original.copyWith();
      expect(copy.title, original.title);
      expect(copy.type, original.type);
      expect(copy.sourceUri, original.sourceUri);
      expect(copy.durationSec, original.durationSec);
      expect(copy.completedAtUtc, original.completedAtUtc);
      expect(copy.rank, original.rank);
      expect(copy.updatedAtUtc, original.updatedAtUtc);
    });

    test('overrides the provided fields', () {
      final LearningItem copy = item().copyWith(
        title: 'Renamed',
        type: LearningItemType.video,
        sourceUri: 'https://new.example',
        durationSec: 900,
        completedAtUtc: 3000,
        rank: 'p',
        updatedAtUtc: 4000,
      );
      expect(copy.title, 'Renamed');
      expect(copy.type, LearningItemType.video);
      expect(copy.sourceUri, 'https://new.example');
      expect(copy.durationSec, 900);
      expect(copy.completedAtUtc, 3000);
      expect(copy.rank, 'p');
      expect(copy.updatedAtUtc, 4000);
    });

    test('clears nullable fields when passed an explicit null', () {
      final LearningItem copy = item(
        completedAtUtc: 2000,
      ).copyWith(sourceUri: null, durationSec: null, completedAtUtc: null);
      expect(copy.sourceUri, isNull);
      expect(copy.durationSec, isNull);
      expect(copy.completedAtUtc, isNull);
      expect(copy.isComplete, isFalse);
    });
  });
}
