/// Additional coverage for the Supabase redirect-auth state machine: config
/// validation, link binding, callback replay, malformed callbacks, code-
/// exchange gateway failures across every error kind, refresh with no session,
/// refresh transport errors, a lost compare-and-swap on rotation, and a
/// best-effort revoke that throws during sign-out (R-SYNC-001, R-SYNC-008,
/// R-SEC-002; design.md §13).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/sync/application/auth/auth_ports.dart';
import 'package:forge/features/sync/application/auth/supabase_auth_state_machine.dart';
import 'package:forge/features/sync/domain/auth/auth_secret.dart';
import 'package:forge/features/sync/domain/auth/auth_status.dart';
import 'package:forge/features/sync/domain/auth/auth_tokens.dart';
import 'package:forge/features/sync/domain/auth/oauth_flow.dart';
import 'package:forge/features/sync/domain/auth/pkce.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';

import '../../helpers/evidence.dart';
import '../../helpers/fake_auth_ports.dart';
import '../../helpers/fake_clock.dart';
import '../../helpers/fake_id_generator.dart';

EvidenceMetadata _evidence(
  String suffix, {
  List<String> requirements = const <String>['R-SYNC-001'],
}) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-AUTH-MACHINE-MORE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.4'),
  requirements: requirements.map(RequirementId.new).toList(),
);

const String _redirect = 'forge://auth/callback';
const String _uuid = '018f0000-0000-7000-8000-000000000001';

/// A token store that can be made to lose exactly one compare-and-swap, to
/// exercise the "adopt the newer set" branch of refresh rotation.
final class _CasLosingTokenStore implements SecureTokenStore {
  _CasLosingTokenStore(this._inner);

  final SecureTokenStore _inner;
  bool failNextSwap = false;

  @override
  Future<AuthTokens?> readTokens() => _inner.readTokens();

  @override
  Future<bool> compareAndSwapTokens({
    required int expectedGeneration,
    required AuthTokens? next,
  }) async {
    if (failNextSwap) {
      failNextSwap = false;
      return false;
    }
    return _inner.compareAndSwapTokens(
      expectedGeneration: expectedGeneration,
      next: next,
    );
  }

  @override
  Future<PendingAuthorization?> readPendingAuthorization() =>
      _inner.readPendingAuthorization();

  @override
  Future<void> writePendingAuthorization(PendingAuthorization? pending) =>
      _inner.writePendingAuthorization(pending);

  @override
  Future<Set<String>> readConsumedReceipts() => _inner.readConsumedReceipts();

  @override
  Future<void> recordConsumedReceipt(String receiptId) =>
      _inner.recordConsumedReceipt(receiptId);
}

/// A gateway whose revoke always throws, to exercise the best-effort revoke
/// swallow on sign-out.
final class _ThrowingRevokeGateway implements OAuthGateway {
  _ThrowingRevokeGateway(this._inner);

  final OAuthGateway _inner;

  @override
  Future<OAuthTokenResponse> exchangeAuthorizationCode({
    required SecretString code,
    required CodeVerifier codeVerifier,
    required String redirectUri,
    required DeviceId deviceId,
  }) => _inner.exchangeAuthorizationCode(
    code: code,
    codeVerifier: codeVerifier,
    redirectUri: redirectUri,
    deviceId: deviceId,
  );

  @override
  Future<OAuthTokenResponse> refresh({
    required SecretString refreshToken,
    required DeviceId deviceId,
  }) => _inner.refresh(refreshToken: refreshToken, deviceId: deviceId);

  @override
  Future<void> revoke({
    required SecretString refreshToken,
    required DeviceId deviceId,
  }) async => throw const OAuthGatewayException(OAuthGatewayErrorKind.network);
}

final class _Fixture {
  _Fixture({
    IdGenerator? ids,
    SecureTokenStore? store,
    OAuthGateway? gateway,
    bool initiallyLinked = false,
  }) : clock = FakeClock(initialUtc: DateTime.utc(2024, 1, 1)),
       store = store ?? InMemorySecureTokenStore(),
       gateway =
           gateway ??
           FakeOAuthGateway(accountFingerprint: AccountFingerprint('acct-1')) {
    machine = SupabaseAuthStateMachine(
      clock: clock,
      ids: ids ?? FakeIdGenerator.sequential(),
      pkce: PkceFactory(
        random: FakeSecureRandomSource(),
        hasher: const RealSha256Hasher(),
      ),
      antiForgery: AntiForgeryFactory(FakeSecureRandomSource(seed: 99)),
      gateway: this.gateway,
      store: this.store,
      deviceId: DeviceId('device-1'),
      config: AuthFlowConfig(
        redirectUri: _redirect,
        allowlist: RedirectUriAllowlist(const <String>[_redirect]),
      ),
      initiallyLinked: initiallyLinked,
    );
  }

  final FakeClock clock;
  final SecureTokenStore store;
  final OAuthGateway gateway;
  late final SupabaseAuthStateMachine machine;

  Future<Result<AuthStatus>> authenticate({String code = 'auth-code'}) async {
    final AuthorizationRequest request =
        (await machine.beginAuthorization()).valueOrNull!;
    final FakeOAuthGateway? fake = gateway is FakeOAuthGateway
        ? gateway as FakeOAuthGateway
        : null;
    fake?.nextNonce = request.nonce.value.reveal();
    return machine.handleCallback(
      '$_redirect?code=$code&state=${request.state.value.reveal()}',
    );
  }
}

void main() {
  group('AuthFlowConfig validation', () {
    testWithEvidence(
      _evidence('REJECTS-REDIRECT-NOT-IN-ALLOWLIST'),
      'a redirect URI outside the exact allowlist is rejected at construction',
      () {
        expect(
          () => AuthFlowConfig(
            redirectUri: 'forge://other/callback',
            allowlist: RedirectUriAllowlist(const <String>[_redirect]),
          ),
          throwsA(isA<ArgumentError>()),
        );
      },
    );
  });

  group('Link binding', () {
    testWithEvidence(
      _evidence('BIND-LINKED-PROJECTS-LINKED'),
      'binding a durable link projects an authenticated session to linked',
      () async {
        final _Fixture fx = _Fixture();
        await fx.authenticate();
        expect(fx.machine.syncLinkState, SyncLinkState.linkPreview);
        fx.machine.bindLinked(true);
        expect(fx.machine.status.hasLink, isTrue);
        expect(fx.machine.syncLinkState, SyncLinkState.linked);
      },
    );
  });

  group('Callback rejections', () {
    testWithEvidence(
      _evidence('REPLAYED-RECEIPT-REJECTED'),
      'a callback whose receipt was already consumed is rejected as a replay',
      () async {
        // A duplicate-valued id generator makes both authorizations share one
        // request id, so the second callback hits the consumed-receipt guard.
        final _Fixture fx = _Fixture(
          ids: FakeIdGenerator(const <String>[_uuid, _uuid]),
        );
        final Result<AuthStatus> first = await fx.authenticate();
        expect(first, isA<Success<AuthStatus>>());

        final AuthorizationRequest request =
            (await fx.machine.beginAuthorization()).valueOrNull!;
        (fx.gateway as FakeOAuthGateway).nextNonce = request.nonce.value
            .reveal();
        final Result<AuthStatus> second = await fx.machine.handleCallback(
          '$_redirect?code=c2&state=${request.state.value.reveal()}',
        );
        expect(second.failureOrNull!.code, 'sync.auth.callbackReplayed');
      },
    );

    testWithEvidence(
      _evidence('MALFORMED-CALLBACK-REJECTED'),
      'a callback missing its state parameter is rejected as malformed',
      () async {
        final _Fixture fx = _Fixture();
        await fx.machine.beginAuthorization();
        final Result<AuthStatus> result = await fx.machine.handleCallback(
          '$_redirect?code=only-code',
        );
        expect(result.failureOrNull!.code, 'sync.auth.malformedCallback');
        expect(result.failureOrNull!.retryable, isFalse);
      },
    );
  });

  group('Code-exchange gateway failures', () {
    testWithEvidence(
      _evidence('EXCHANGE-FAILURE-MAPS-EVERY-KIND'),
      'a failing code exchange resets the phase and maps every gateway error '
      'kind to a stable failure',
      () async {
        const Map<OAuthGatewayErrorKind, bool> expectedRetryable =
            <OAuthGatewayErrorKind, bool>{
              OAuthGatewayErrorKind.network: true,
              OAuthGatewayErrorKind.server: true,
              OAuthGatewayErrorKind.invalidGrant: false,
              OAuthGatewayErrorKind.revokedDevice: false,
              OAuthGatewayErrorKind.invalidRequest: false,
            };
        for (final MapEntry<OAuthGatewayErrorKind, bool> entry
            in expectedRetryable.entries) {
          final FakeOAuthGateway gateway =
              FakeOAuthGateway(accountFingerprint: AccountFingerprint('acct-1'))
                ..exchangeError = OAuthGatewayException(
                  entry.key,
                  cause: 'ClientException',
                );
          final _Fixture fx = _Fixture(gateway: gateway);
          final Result<AuthStatus> result = await fx.authenticate();
          expect(
            result,
            isA<Failed<AuthStatus>>(),
            reason: 'kind=${entry.key.name}',
          );
          expect(
            result.failureOrNull!.code,
            'sync.auth.gateway_${entry.key.name}',
          );
          expect(
            result.failureOrNull!.retryable,
            entry.value,
            reason: 'kind=${entry.key.name}',
          );
          expect(result.failureOrNull!.redactedCause, 'ClientException');
          // The phase is reset to signed_out on an exchange failure.
          expect(fx.machine.status.phase, AuthPhase.signedOut);
          expect(await fx.store.readTokens(), isNull);
        }
      },
    );
  });

  group('Refresh edge cases', () {
    testWithEvidence(
      _evidence('REFRESH-WITHOUT-SESSION-FAILS'),
      'refreshing with no stored session signs out and fails non-retryably',
      () async {
        final _Fixture fx = _Fixture();
        final Result<AuthStatus> result = await fx.machine.refreshSession();
        expect(result, isA<Failed<AuthStatus>>());
        expect(result.failureOrNull!.code, 'sync.auth.no_session');
        expect(result.failureOrNull!.retryable, isFalse);
        expect(fx.machine.status.phase, AuthPhase.signedOut);
      },
    );

    testWithEvidence(
      _evidence('REFRESH-TRANSPORT-ERRORS-ARE-RETRYABLE'),
      'server and invalid-request refresh errors surface without clearing the '
      'session',
      () async {
        for (final OAuthGatewayErrorKind kind in <OAuthGatewayErrorKind>[
          OAuthGatewayErrorKind.server,
          OAuthGatewayErrorKind.invalidRequest,
        ]) {
          final _Fixture fx = _Fixture();
          await fx.authenticate();
          (fx.gateway as FakeOAuthGateway).refreshError = OAuthGatewayException(
            kind,
          );
          final Result<AuthStatus> result = await fx.machine.refreshSession();
          expect(
            result,
            isA<Failed<AuthStatus>>(),
            reason: 'kind=${kind.name}',
          );
          expect(result.failureOrNull!.code, 'sync.auth.gateway_${kind.name}');
          // A transport failure never clears the stored session.
          expect(await fx.store.readTokens(), isNotNull);
        }
      },
    );

    testWithEvidence(
      _evidence(
        'REFRESH-ADOPTS-NEWER-ON-LOST-SWAP',
        requirements: <String>['R-SYNC-001', 'R-SEC-002'],
      ),
      'a lost compare-and-swap on rotation adopts the stored set and stays '
      'authenticated',
      () async {
        final _CasLosingTokenStore store = _CasLosingTokenStore(
          InMemorySecureTokenStore(),
        );
        final _Fixture fx = _Fixture(store: store);
        await fx.authenticate();
        // Force the rotation swap to lose to a concurrent rotation.
        store.failNextSwap = true;
        final Result<AuthStatus> result = await fx.machine.refreshSession();
        expect(result, isA<Success<AuthStatus>>());
        expect(fx.machine.status.phase, AuthPhase.authenticated);
      },
    );
  });

  group('Sign-out', () {
    testWithEvidence(
      _evidence(
        'SIGN-OUT-SWALLOWS-REVOKE-FAILURE',
        requirements: <String>['R-SYNC-008'],
      ),
      'a revoke that throws is swallowed and local tokens are still cleared',
      () async {
        final _ThrowingRevokeGateway gateway = _ThrowingRevokeGateway(
          FakeOAuthGateway(accountFingerprint: AccountFingerprint('acct-1')),
        );
        final _Fixture fx = _Fixture(gateway: gateway);
        await fx.authenticate();
        final Result<bool> result = await fx.machine.signOut(
          retainLocalData: false,
        );
        expect(result.valueOrNull, isFalse);
        expect(await fx.store.readTokens(), isNull);
        expect(fx.machine.syncLinkState, SyncLinkState.signedOut);
      },
    );
  });
}
