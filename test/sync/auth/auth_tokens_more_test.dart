/// Additional auth-token coverage: AccountFingerprint validation/value
/// semantics, the AccountMismatchException rendering, and the AuthTokens
/// construction guards (R-SYNC-001, R-SEC-002; design.md §13).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/auth/auth_secret.dart';
import 'package:forge/features/sync/domain/auth/auth_tokens.dart';

import '../../helpers/evidence.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-AUTH-TOKENS-MORE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.4'),
  requirements: <RequirementId>[RequirementId('R-SYNC-001')],
);

void main() {
  group('AccountFingerprint', () {
    testWithEvidence(
      _evidence('REJECTS-EMPTY'),
      'an empty fingerprint is rejected',
      () {
        expect(() => AccountFingerprint(''), throwsA(isA<ArgumentError>()));
      },
    );

    testWithEvidence(
      _evidence('EQUALITY-HASH-STRING'),
      'fingerprints compare, hash and render by value',
      () {
        expect(AccountFingerprint('acct-1'), AccountFingerprint('acct-1'));
        expect(
          AccountFingerprint('acct-1').hashCode,
          AccountFingerprint('acct-1').hashCode,
        );
        expect(
          AccountFingerprint('acct-1') == AccountFingerprint('acct-2'),
          isFalse,
        );
        expect(
          AccountFingerprint('acct-1').toString(),
          'AccountFingerprint(acct-1)',
        );
      },
    );
  });

  group('AccountMismatchException', () {
    testWithEvidence(
      _evidence('TOSTRING'),
      'the mismatch exception renders a stable label',
      () {
        expect(
          const AccountMismatchException().toString(),
          'AccountMismatchException',
        );
      },
    );
  });

  group('AuthTokens construction guards', () {
    testWithEvidence(
      _evidence('REJECTS-EMPTY-TOKENS'),
      'empty access or refresh tokens are rejected',
      () {
        expect(
          () => AuthTokens(
            accessToken: const SecretString(''),
            refreshToken: const SecretString('refresh'),
            tokenType: 'bearer',
            accessTokenExpiresAtUtcMicros: 1000,
            accountFingerprint: AccountFingerprint('acct-1'),
          ),
          throwsA(isA<ArgumentError>()),
        );
      },
    );

    testWithEvidence(
      _evidence('REJECTS-NEGATIVE-GENERATION'),
      'a negative rotation generation is rejected',
      () {
        expect(
          () => AuthTokens(
            accessToken: const SecretString('access'),
            refreshToken: const SecretString('refresh'),
            tokenType: 'bearer',
            accessTokenExpiresAtUtcMicros: 1000,
            accountFingerprint: AccountFingerprint('acct-1'),
            rotationGeneration: -1,
          ),
          throwsA(isA<ArgumentError>()),
        );
      },
    );
  });
}
