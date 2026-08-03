/// Additional resolution-group coverage: the action and group construction
/// guards (empty ids, empty resolution, empty action list, duplicate artifact
/// references) — R-SYNC-004, data-model.md §6.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/conflict/conflict_resolution_group.dart';

import '../../helpers/evidence.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-RESOLUTION-GROUP-MORE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.3'),
  requirements: <RequirementId>[RequirementId('R-SYNC-004')],
);

void main() {
  group('ConflictResolutionAction guards', () {
    testWithEvidence(
      _evidence('REJECTS-EMPTY-ARTIFACT-ID'),
      'an action with an empty artifact id is rejected',
      () {
        expect(
          () => ConflictResolutionAction(
            remoteArtifactId: '',
            resolution: 'keep_remote',
          ),
          throwsA(isA<ArgumentError>()),
        );
      },
    );

    testWithEvidence(
      _evidence('REJECTS-EMPTY-RESOLUTION'),
      'an action with an empty resolution token is rejected',
      () {
        expect(
          () =>
              ConflictResolutionAction(remoteArtifactId: 'a1', resolution: ''),
          throwsA(isA<ArgumentError>()),
        );
      },
    );
  });

  group('ConflictResolutionGroup guards', () {
    testWithEvidence(
      _evidence('REJECTS-EMPTY-GROUP-ID'),
      'a group with an empty id is rejected',
      () {
        expect(
          () => ConflictResolutionGroup(
            groupId: '',
            actions: <ConflictResolutionAction>[
              ConflictResolutionAction(
                remoteArtifactId: 'a1',
                resolution: 'keep_remote',
              ),
            ],
          ),
          throwsA(isA<ArgumentError>()),
        );
      },
    );

    testWithEvidence(
      _evidence('REJECTS-EMPTY-ACTIONS'),
      'a group with no actions is rejected',
      () {
        expect(
          () => ConflictResolutionGroup(
            groupId: 'g1',
            actions: const <ConflictResolutionAction>[],
          ),
          throwsA(isA<ArgumentError>()),
        );
      },
    );

    testWithEvidence(
      _evidence('REJECTS-DUPLICATE-ARTIFACT'),
      'a group referencing the same artifact twice is rejected',
      () {
        expect(
          () => ConflictResolutionGroup(
            groupId: 'g1',
            actions: <ConflictResolutionAction>[
              ConflictResolutionAction(
                remoteArtifactId: 'a1',
                resolution: 'keep_remote',
              ),
              ConflictResolutionAction(
                remoteArtifactId: 'a1',
                resolution: 'keep_local',
              ),
            ],
          ),
          throwsA(isA<ArgumentError>()),
        );
      },
    );
  });
}
