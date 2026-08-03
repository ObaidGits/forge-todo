/// Additional entity-conflict-policy coverage: the EntityEdit value-presence
/// guard and the delete-versus-update artifact-id requirement (R-SYNC-004,
/// data-model.md §6 rules 4/8).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/conflict/entity_conflict_policy.dart';

import '../../helpers/evidence.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-CONFLICT-POLICY-MORE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.3'),
  requirements: <RequirementId>[RequirementId('R-SYNC-004')],
);

const EntityConflictPolicy _policy = EntityConflictPolicy();

void main() {
  group('EntityEdit guard', () {
    testWithEvidence(
      _evidence('CHANGED-FIELD-REQUIRES-VALUE'),
      'a changed field without a value in the value map is rejected',
      () {
        expect(
          () => EntityEdit(
            changedFields: const <String>['title'],
            values: const <String, Object?>{'notes': 'x'},
          ),
          throwsA(isA<ArgumentError>()),
        );
      },
    );
  });

  group('resolveDeleteVersusUpdate guard', () {
    testWithEvidence(
      _evidence('PRESERVED-UPDATE-REQUIRES-ARTIFACT-ID'),
      'a surviving update with no artifact id is rejected',
      () {
        expect(
          () => _policy.resolveDeleteVersusUpdate(
            entityType: 'task',
            entityId: 'e1',
            survivingUpdate: EntityEdit(
              changedFields: const <String>['title'],
              values: const <String, Object?>{'title': 'edited'},
            ),
            baseValues: const <String, Object?>{'title': 'base'},
            createdAtUtc: 1,
          ),
          throwsA(isA<ArgumentError>()),
        );
      },
    );
  });
}
