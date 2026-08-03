/// The application-layer `Result`/`Success`/`Failure` vocabulary the
/// account/sync surface branches on (R-SYNC-005). These are pure value types;
/// the facade itself is an infrastructure-wired contract exercised elsewhere.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/application/account_sync_facade.dart';

import '../../../../helpers/evidence.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-ACCOUNT-FACADE-RESULT-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.6'),
  requirements: <RequirementId>[RequirementId('R-SYNC-005')],
);

void main() {
  group('AccountSyncFacade Result', () {
    testWithEvidence(
      _evidence('SUCCESS-HAS-NO-ERROR-CODE'),
      'a success is successful and exposes no error code',
      () {
        const Result<int> result = Success<int>(7);
        expect(result.isSuccess, isTrue);
        expect(result.errorCode, isNull);
        expect((result as Success<int>).value, 7);
      },
    );

    testWithEvidence(
      _evidence('FAILURE-EXPOSES-STABLE-CODE'),
      'a failure is not successful and exposes its stable redaction-safe code',
      () {
        const Result<void> result = Failure<void>('sync.auth.refresh_invalid');
        expect(result.isSuccess, isFalse);
        expect(result.errorCode, 'sync.auth.refresh_invalid');
        expect((result as Failure<void>).code, 'sync.auth.refresh_invalid');
      },
    );
  });
}
