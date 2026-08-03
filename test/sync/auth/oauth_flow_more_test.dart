/// Additional redirect-flow coverage: the rejection exception, the allowlist
/// guards/getter, authorization-request query rendering, and the callback
/// guard's seeded/inspection surface (R-SYNC-001; design.md §13).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/auth/auth_secret.dart';
import 'package:forge/features/sync/domain/auth/oauth_flow.dart';

import '../../helpers/evidence.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-AUTH-FLOW-MORE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.4'),
  requirements: <RequirementId>[RequirementId('R-SYNC-001')],
);

void main() {
  group('AuthFlowException', () {
    testWithEvidence(
      _evidence('TOSTRING-CARRIES-REJECTION'),
      'the exception carries a stable rejection and renders its name',
      () {
        const AuthFlowException exception = AuthFlowException(
          AuthFlowRejection.stateMismatch,
        );
        expect(exception.rejection, AuthFlowRejection.stateMismatch);
        expect(exception.toString(), 'AuthFlowException(stateMismatch)');
      },
    );
  });

  group('RedirectUriAllowlist guards', () {
    testWithEvidence(
      _evidence('REJECTS-EMPTY-ALLOWLIST'),
      'an allowlist with no registered redirect is rejected',
      () {
        expect(
          () => RedirectUriAllowlist(const <String>[]),
          throwsA(isA<ArgumentError>()),
        );
      },
    );

    testWithEvidence(
      _evidence('REJECTS-INVALID-REGISTERED-URI'),
      'registering a redirect with a query is rejected at construction',
      () {
        expect(
          () => RedirectUriAllowlist(const <String>['forge://cb?x=1']),
          throwsA(isA<ArgumentError>()),
        );
      },
    );

    testWithEvidence(
      _evidence('ALLOWED-EXPOSES-CANONICAL-SET'),
      'the allowed getter exposes the canonicalized registered redirects',
      () {
        final RedirectUriAllowlist allowlist = RedirectUriAllowlist(
          const <String>['forge://auth/callback'],
        );
        expect(allowlist.allowed, contains('forge://auth/callback'));
      },
    );
  });

  group('AuthorizationRequest.toQueryParameters', () {
    testWithEvidence(
      _evidence('RENDERS-STATE-AND-NONCE'),
      'the query parameters reveal state and nonce and join scopes',
      () {
        final AuthorizationRequest request = AuthorizationRequest(
          responseType: 'code',
          redirectUri: 'forge://auth/callback',
          codeChallenge: 'challenge-value',
          codeChallengeMethod: 'S256',
          state: const OAuthState(SecretString('state-abc')),
          nonce: const OAuthNonce(SecretString('nonce-xyz')),
          scopes: const <String>['openid', 'email'],
        );
        final Map<String, String> params = request.toQueryParameters();
        expect(params['response_type'], 'code');
        expect(params['redirect_uri'], 'forge://auth/callback');
        expect(params['code_challenge'], 'challenge-value');
        expect(params['code_challenge_method'], 'S256');
        expect(params['state'], 'state-abc');
        expect(params['nonce'], 'nonce-xyz');
        expect(params['scope'], 'openid email');
      },
    );
  });

  group('OneUseCallbackGuard seeding', () {
    testWithEvidence(
      _evidence('SEEDED-CONSUMED-AND-INSPECTABLE'),
      'a guard seeded with prior receipts rejects them and exposes the set',
      () {
        final OneUseCallbackGuard guard = OneUseCallbackGuard(
          alreadyConsumed: <String>{'req-old'},
        );
        expect(guard.isConsumed('req-old'), isTrue);
        expect(guard.consume('req-old'), isFalse);
        expect(guard.consumed, contains('req-old'));
      },
    );
  });
}
