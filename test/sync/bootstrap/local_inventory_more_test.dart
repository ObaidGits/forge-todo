/// Additional local-inventory coverage: the construction guards for local-only
/// items, receipts and pending command records (R-SYNC-006, data-model.md §6).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/bootstrap/local_inventory.dart';

import '../../helpers/evidence.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-BOOTSTRAP-INVENTORY-MORE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.5'),
  requirements: <RequirementId>[RequirementId('R-SYNC-006')],
);

void main() {
  group('LocalOnlyItem guards', () {
    testWithEvidence(
      _evidence('REJECTS-EMPTY-ID'),
      'a local-only item requires a non-empty id',
      () {
        expect(
          () => LocalOnlyItem(
            kind: LocalOnlyKind.draft,
            id: '',
            contentHash: 'hash',
          ),
          throwsA(isA<ArgumentError>()),
        );
      },
    );
  });

  group('ReceiptRecord guards', () {
    testWithEvidence(
      _evidence('REJECTS-EMPTY-COMMAND-ID'),
      'a receipt requires a non-empty command id',
      () {
        expect(
          () => ReceiptRecord(
            commandId: '',
            requestHash: 'hash',
            resultCode: 'ok',
            payloadVersion: 1,
            commitSeq: 1,
          ),
          throwsA(isA<ArgumentError>()),
        );
      },
    );
  });

  group('PendingCommandRecord guards', () {
    testWithEvidence(
      _evidence('REJECTS-EMPTY-COMMAND-ID'),
      'a pending command requires a non-empty command id',
      () {
        expect(
          () => PendingCommandRecord(
            commandId: '',
            commitSeq: 1,
            commandType: 'task.create',
            entityType: 'task',
            entityId: 'e1',
            canonicalPayload: '{}',
            originalResultCode: 'ok',
            originalPayloadVersion: 1,
          ),
          throwsA(isA<ArgumentError>()),
        );
      },
    );

    testWithEvidence(
      _evidence('REJECTS-NEGATIVE-BASE-ROW-VERSION'),
      'a negative base row version is rejected',
      () {
        expect(
          () => PendingCommandRecord(
            commandId: 'c1',
            commitSeq: 1,
            commandType: 'task.update',
            entityType: 'task',
            entityId: 'e1',
            canonicalPayload: '{}',
            originalResultCode: 'ok',
            originalPayloadVersion: 1,
            baseRowVersion: -1,
          ),
          throwsA(isA<ArgumentError>()),
        );
      },
    );
  });
}
