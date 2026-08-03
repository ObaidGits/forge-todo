/// Additional coverage for the typed remote-applier registry: single-applier
/// lookup and the exception's diagnostic string (R-SYNC-003, design.md §8/§9).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/features/sync/application/remote_applier.dart';

import '../helpers/evidence.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-APPLIER-MORE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.1'),
  requirements: <RequirementId>[RequirementId('R-SYNC-003')],
);

final class _NoopApplier implements RemoteApplier {
  _NoopApplier(this.entityType);

  @override
  final String entityType;

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {}
}

void main() {
  group('RemoteApplierRegistry lookup', () {
    testWithEvidence(
      _evidence('APPLIER-FOR-RETURNS-OWNER-OR-NULL'),
      'applierFor returns the owning applier for a known type and null otherwise',
      () {
        final RemoteApplier goal = _NoopApplier('goal');
        final RemoteApplierRegistry registry = RemoteApplierRegistry(
          <RemoteApplier>[goal],
        );
        expect(registry.applierFor('goal'), same(goal));
        expect(registry.applierFor('missing'), isNull);
      },
    );
  });

  group('RemoteApplierException', () {
    testWithEvidence(
      _evidence('TO-STRING-CARRIES-REASON'),
      'the exception string carries its reason for diagnostics',
      () {
        const RemoteApplierException error = RemoteApplierException(
          'no applier for widget',
        );
        expect(error.reason, 'no applier for widget');
        expect(
          error.toString(),
          'RemoteApplierException: no applier for widget',
        );
      },
    );
  });
}
