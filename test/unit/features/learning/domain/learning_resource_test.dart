import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/learning/domain/learning_progress_mode.dart';
import 'package:forge/features/learning/domain/learning_resource.dart';
import 'package:forge/features/learning/domain/learning_resource_status.dart';
import 'package:forge/features/learning/domain/learning_resource_type.dart';

/// A [LearningResource] is an immutable top-level owner (R-LEARN-001): it
/// validates its title and manual progress, and [LearningResource.copyWith]
/// distinguishes "leave unchanged" from an explicit null clear.
void main() {
  LearningResource resource({
    LearningProgressMode progressMode = LearningProgressMode.derived,
    int? manualProgressPermille,
  }) => LearningResource(
    id: LearningResourceId('lr-1'),
    profileId: ProfileId('p-1'),
    lifeAreaId: LifeAreaId('area-1'),
    title: 'Flutter in Depth',
    type: LearningResourceType.course,
    status: LearningResourceStatus.active,
    progressMode: progressMode,
    rank: 'n',
    createdAtUtc: 1000,
    updatedAtUtc: 1000,
    sourceUri: 'https://example.com',
    creator: 'Someone',
    noteId: 'note-1',
    manualProgressPermille: manualProgressPermille,
  );

  group('validation', () {
    test('rejects a blank title', () {
      expect(
        () => LearningResource(
          id: LearningResourceId('lr-1'),
          profileId: ProfileId('p-1'),
          lifeAreaId: LifeAreaId('area-1'),
          title: '   ',
          type: LearningResourceType.course,
          status: LearningResourceStatus.active,
          progressMode: LearningProgressMode.derived,
          rank: 'n',
          createdAtUtc: 1,
          updatedAtUtc: 1,
        ),
        throwsFormatException,
      );
    });

    test('rejects an out-of-range manual progress value', () {
      expect(
        () => resource(
          progressMode: LearningProgressMode.manual,
          manualProgressPermille: 1001,
        ),
        throwsFormatException,
      );
    });

    test('rejects manual mode without a manual value', () {
      expect(
        () => resource(progressMode: LearningProgressMode.manual),
        throwsFormatException,
      );
    });

    test('accepts a valid manual progress value', () {
      final LearningResource r = resource(
        progressMode: LearningProgressMode.manual,
        manualProgressPermille: 500,
      );
      expect(r.manualProgressPermille, 500);
    });
  });

  test('isDeleted reflects the tombstone', () {
    expect(resource().isDeleted, isFalse);
  });

  group('copyWith', () {
    test('with no arguments preserves every field', () {
      final LearningResource original = resource();
      final LearningResource copy = original.copyWith();
      expect(copy.title, original.title);
      expect(copy.type, original.type);
      expect(copy.status, original.status);
      expect(copy.progressMode, original.progressMode);
      expect(copy.sourceUri, original.sourceUri);
      expect(copy.creator, original.creator);
      expect(copy.noteId, original.noteId);
      expect(copy.manualProgressPermille, original.manualProgressPermille);
      expect(copy.revision, original.revision);
      expect(copy.updatedAtUtc, original.updatedAtUtc);
      expect(copy.deletedAtUtc, original.deletedAtUtc);
    });

    test('overrides the provided fields', () {
      final LearningResource copy = resource().copyWith(
        title: 'Renamed',
        type: LearningResourceType.book,
        status: LearningResourceStatus.completed,
        sourceUri: 'https://new.example',
        creator: 'Author',
        noteId: 'note-2',
        revision: 2,
        updatedAtUtc: 3000,
        deletedAtUtc: 4000,
      );
      expect(copy.title, 'Renamed');
      expect(copy.type, LearningResourceType.book);
      expect(copy.status, LearningResourceStatus.completed);
      expect(copy.sourceUri, 'https://new.example');
      expect(copy.creator, 'Author');
      expect(copy.noteId, 'note-2');
      expect(copy.revision, 2);
      expect(copy.updatedAtUtc, 3000);
      expect(copy.deletedAtUtc, 4000);
    });

    test('clears nullable fields when passed an explicit null', () {
      final LearningResource copy = resource().copyWith(
        sourceUri: null,
        creator: null,
        noteId: null,
        deletedAtUtc: null,
      );
      expect(copy.sourceUri, isNull);
      expect(copy.creator, isNull);
      expect(copy.noteId, isNull);
      expect(copy.deletedAtUtc, isNull);
    });

    test('switches to manual mode with a manual value', () {
      final LearningResource copy = resource().copyWith(
        progressMode: LearningProgressMode.manual,
        manualProgressPermille: 250,
      );
      expect(copy.progressMode, LearningProgressMode.manual);
      expect(copy.manualProgressPermille, 250);
    });
  });
}
