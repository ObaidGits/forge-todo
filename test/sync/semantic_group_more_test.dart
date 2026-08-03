/// Additional semantic-group coverage: the operation-kind wire round-trip and
/// unknown rejection, the negative-index guard, and the exception rendering
/// (R-SYNC-003, R-SYNC-004).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/semantic_group.dart';

import '../helpers/evidence.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-GROUP-MORE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.1'),
  requirements: <RequirementId>[RequirementId('R-SYNC-003')],
);

void main() {
  group('SyncOperationKind wire', () {
    testWithEvidence(
      _evidence('WIRE-ROUNDTRIP'),
      'every operation kind round-trips through wire and fromWire',
      () {
        for (final SyncOperationKind kind in SyncOperationKind.values) {
          expect(SyncOperationKind.fromWire(kind.wire), kind);
        }
      },
    );

    testWithEvidence(
      _evidence('FROMWIRE-REJECTS-UNKNOWN'),
      'an unknown operation-kind wire value is rejected',
      () {
        expect(
          () => SyncOperationKind.fromWire('upsert'),
          throwsA(isA<ArgumentError>()),
        );
      },
    );
  });

  group('SyncOperation guards', () {
    testWithEvidence(
      _evidence('REJECTS-NEGATIVE-INDEX'),
      'a negative operation index is rejected',
      () {
        expect(
          () => SyncOperation(
            operationId: 'op-neg',
            index: -1,
            entityType: 'task',
            entityId: 'e1',
            kind: SyncOperationKind.insert,
            payload: const <String, Object?>{'title': 'x'},
          ),
          throwsA(isA<ArgumentError>()),
        );
      },
    );
  });

  group('SemanticGroupException', () {
    testWithEvidence(
      _evidence('TOSTRING-CARRIES-REASON'),
      'the exception renders its reason',
      () {
        const SemanticGroupException exception = SemanticGroupException(
          'bad group',
        );
        expect(exception.reason, 'bad group');
        expect(exception.toString(), 'SemanticGroupException: bad group');
      },
    );
  });
}
