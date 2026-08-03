/// Additional PKCE coverage: the reserved-character grammar rejection and the
/// value semantics of CodeVerifier/CodeChallenge (R-SYNC-001; design.md §13).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/auth/pkce.dart';

import '../../helpers/evidence.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-AUTH-PKCE-MORE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.4'),
  requirements: <RequirementId>[RequirementId('R-SYNC-001')],
);

void main() {
  group('CodeVerifier grammar', () {
    testWithEvidence(
      _evidence('REJECTS-RESERVED-CHARACTER'),
      'a length-valid verifier containing a reserved character is rejected',
      () {
        // 43 chars (valid length) but the trailing "+" is outside the RFC 7636
        // unreserved grammar.
        final String value = '${'A' * 42}+';
        expect(value.length, 43);
        expect(() => CodeVerifier(value), throwsA(isA<ArgumentError>()));
      },
    );
  });

  group('CodeVerifier value semantics', () {
    testWithEvidence(
      _evidence('EQUALITY-HASH-STRING'),
      'verifiers compare and hash by value and never leak it in toString',
      () {
        final CodeVerifier a = CodeVerifier('a' * 43);
        final CodeVerifier b = CodeVerifier('a' * 43);
        final CodeVerifier c = CodeVerifier('b' * 43);
        expect(a, b);
        expect(a.hashCode, b.hashCode);
        expect(a == c, isFalse);
        expect(a.toString(), 'CodeVerifier(<redacted>)');
      },
    );
  });

  group('CodeChallenge value semantics', () {
    testWithEvidence(
      _evidence('EQUALITY-HASH-STRING'),
      'challenges compare and hash by value and method and render both',
      () {
        const CodeChallenge a = CodeChallenge('abc', PkceChallengeMethod.s256);
        const CodeChallenge b = CodeChallenge('abc', PkceChallengeMethod.s256);
        const CodeChallenge differentValue = CodeChallenge(
          'xyz',
          PkceChallengeMethod.s256,
        );
        const CodeChallenge differentMethod = CodeChallenge(
          'abc',
          PkceChallengeMethod.plain,
        );
        expect(a, b);
        expect(a.hashCode, b.hashCode);
        expect(a == differentValue, isFalse);
        expect(a == differentMethod, isFalse);
        expect(a.toString(), 'CodeChallenge(abc, S256)');
      },
    );
  });
}
