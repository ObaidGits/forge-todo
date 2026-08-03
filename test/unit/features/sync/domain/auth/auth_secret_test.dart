/// Redacting secret wrapper (R-SEC-004, design.md §13).
///
/// SecretString compares by content (so state/nonce verification works) but
/// never renders its value through toString. These lock isEmpty, length,
/// reveal, equality, hashCode and the redacted rendering.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/auth/auth_secret.dart';

import '../../../../../helpers/evidence.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-SECRET-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.4'),
  requirements: <RequirementId>[RequirementId('R-SEC-004')],
);

void main() {
  group('SecretString', () {
    testWithEvidence(
      _evidence('LENGTH-AND-EMPTY'),
      'length and isEmpty reflect the underlying value',
      () {
        const SecretString secret = SecretString('abcde');
        expect(secret.length, 5);
        expect(secret.isEmpty, isFalse);
        expect(const SecretString('').isEmpty, isTrue);
        expect(const SecretString('').length, 0);
      },
    );

    testWithEvidence(
      _evidence('REVEAL-RETURNS-RAW'),
      'reveal returns the raw secret at the boundary',
      () {
        expect(const SecretString('token-123').reveal(), 'token-123');
      },
    );

    testWithEvidence(
      _evidence('EQUALITY-BY-CONTENT'),
      'secrets compare and hash by content for verification',
      () {
        expect(const SecretString('x'), const SecretString('x'));
        expect(
          const SecretString('x').hashCode,
          const SecretString('x').hashCode,
        );
        expect(const SecretString('x') == const SecretString('y'), isFalse);
      },
    );

    testWithEvidence(
      _evidence('TOSTRING-REDACTED'),
      'toString never leaks the secret value',
      () {
        expect(const SecretString('super-secret').toString(), '[redacted]');
      },
    );
  });
}
