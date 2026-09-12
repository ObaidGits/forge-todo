/// The per-request redirect override and the redirect-match guard that the
/// desktop loopback transport depends on (R-SYNC-001, NFR-SEC-002; RFC 8252
/// §7.3).
///
/// The loopback listener may bind any one of several pre-registered ports, so the
/// redirect cannot be a single compile-time constant on desktop. That flexibility
/// is only safe because of two invariants asserted here:
///
///  * an override is still subject to the **exact allowlist**, so it can only
///    select among redirects registered up front — never point the flow somewhere
///    new;
///  * a callback must arrive on the **same** redirect the request went out on, not
///    merely on some allowlisted one.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/sync/application/auth/supabase_auth_state_machine.dart';
import 'package:forge/features/sync/domain/auth/auth_status.dart';
import 'package:forge/features/sync/domain/auth/auth_tokens.dart';
import 'package:forge/features/sync/domain/auth/oauth_flow.dart';
import 'package:forge/features/sync/domain/auth/pkce.dart';

import '../../helpers/evidence.dart';
import '../../helpers/fake_auth_ports.dart';
import '../../helpers/fake_clock.dart';
import '../../helpers/fake_id_generator.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-AUTH-REDIRECT-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-001'),
    RequirementId('NFR-SEC-002'),
  ],
);

const String _scheme = 'forge://auth/callback';
const String _loopbackA = 'http://127.0.0.1:21937/auth/callback';
const String _loopbackB = 'http://127.0.0.1:21938/auth/callback';

final class _Harness {
  _Harness()
    : store = InMemorySecureTokenStore(),
      gateway = FakeOAuthGateway(
        accountFingerprint: AccountFingerprint('acct-1'),
      ) {
    machine = SupabaseAuthStateMachine(
      clock: FakeClock(initialUtc: DateTime.utc(2026, 8, 4)),
      ids: FakeIdGenerator.sequential(),
      pkce: PkceFactory(
        random: FakeSecureRandomSource(),
        hasher: const RealSha256Hasher(),
      ),
      antiForgery: AntiForgeryFactory(FakeSecureRandomSource(seed: 99)),
      gateway: gateway,
      store: store,
      deviceId: DeviceId('device-1'),
      config: AuthFlowConfig(
        // Mirrors production: the custom scheme is the default, and every
        // loopback port is registered alongside it.
        redirectUri: _scheme,
        allowlist: RedirectUriAllowlist(const <String>[
          _scheme,
          _loopbackA,
          _loopbackB,
        ]),
        callbackProof: OAuthCallbackProof.supabaseHostedPkce,
      ),
    );
  }

  final InMemorySecureTokenStore store;
  final FakeOAuthGateway gateway;
  late final SupabaseAuthStateMachine machine;
}

void main() {
  group('the override selects a registered redirect', () {
    testWithEvidence(
      _evidence('001'),
      'an allowlisted loopback redirect is used for the request',
      () async {
        final _Harness h = _Harness();
        final Result<AuthorizationRequest> result = await h.machine
            .beginAuthorization(redirectUri: _loopbackA);

        final AuthorizationRequest request = result.valueOrNull!;
        expect(request.redirectUri, _loopbackA);
        // Persisted too: the code exchange later sends `pending.redirectUri`, and
        // the provider requires it to equal the one the authorize call used.
        final PendingAuthorization pending = (await h.store
            .readPendingAuthorization())!;
        expect(pending.redirectUri, _loopbackA);
      },
    );

    testWithEvidence(
      _evidence('002'),
      'omitting the override falls back to the configured redirect',
      () async {
        final _Harness h = _Harness();
        final AuthorizationRequest request =
            (await h.machine.beginAuthorization()).valueOrNull!;
        // The mobile path is unchanged by the desktop work.
        expect(request.redirectUri, _scheme);
      },
    );

    testWithEvidence(
      _evidence('003'),
      'an unregistered redirect is refused and writes no pending request',
      () async {
        final _Harness h = _Harness();
        final Result<AuthorizationRequest> result = await h.machine
            .beginAuthorization(
              redirectUri: 'http://127.0.0.1:31337/auth/callback',
            );

        // The allowlist is still the security boundary: the override cannot point
        // the flow at a port that was never registered.
        expect(result.valueOrNull, isNull);
        expect(result.failureOrNull?.code, 'sync.auth.redirectNotAllowed');
        expect(await h.store.readPendingAuthorization(), isNull);
      },
    );

    testWithEvidence(
      _evidence('004'),
      'an off-host redirect is refused even on the callback path',
      () async {
        final _Harness h = _Harness();
        // The shape is right but the host is not loopback. Accepting this would
        // send an authorization code to another machine.
        final Result<AuthorizationRequest> result = await h.machine
            .beginAuthorization(
              redirectUri: 'http://10.0.0.5:21937/auth/callback',
            );
        expect(result.valueOrNull, isNull);
        expect(result.failureOrNull?.code, 'sync.auth.redirectNotAllowed');
      },
    );
  });

  group('the callback must match the request', () {
    testWithEvidence(
      _evidence('005'),
      'a callback on the requested loopback redirect completes',
      () async {
        final _Harness h = _Harness();
        final AuthorizationRequest request =
            (await h.machine.beginAuthorization(
              redirectUri: _loopbackA,
            )).valueOrNull!;

        final Result<AuthStatus> result = await h.machine.handleCallback(
          '$_loopbackA?code=abc&state=${request.state.value.reveal()}',
        );

        expect(result.valueOrNull?.phase, AuthPhase.authenticated);
        // The exchange must quote the same redirect the authorize call used.
        expect(h.gateway.lastRedirectUri, _loopbackA);
      },
    );

    testWithEvidence(
      _evidence('006'),
      'a callback on a DIFFERENT allowlisted redirect is refused',
      () async {
        final _Harness h = _Harness();
        final AuthorizationRequest request =
            (await h.machine.beginAuthorization(
              redirectUri: _loopbackA,
            )).valueOrNull!;

        // Port B is allowlisted, so the allowlist check alone would pass it. The
        // request went out on port A, so this must still be refused — otherwise
        // "allowlisted" would be weaker than "the one we asked for".
        final Result<AuthStatus> result = await h.machine.handleCallback(
          '$_loopbackB?code=abc&state=${request.state.value.reveal()}',
        );

        expect(result.valueOrNull, isNull);
        expect(result.failureOrNull?.code, 'sync.auth.redirectNotAllowed');
      },
    );

    testWithEvidence(
      _evidence('007'),
      'a custom-scheme callback is refused for a loopback request',
      () async {
        final _Harness h = _Harness();
        final AuthorizationRequest request =
            (await h.machine.beginAuthorization(
              redirectUri: _loopbackA,
            )).valueOrNull!;

        final Result<AuthStatus> result = await h.machine.handleCallback(
          '$_scheme?code=abc&state=${request.state.value.reveal()}',
        );

        expect(result.valueOrNull, isNull);
        expect(result.failureOrNull?.code, 'sync.auth.redirectNotAllowed');
      },
    );

    testWithEvidence(
      _evidence('008'),
      'the mismatch is refused before the one-use receipt is consumed',
      () async {
        final _Harness h = _Harness();
        final AuthorizationRequest request =
            (await h.machine.beginAuthorization(
              redirectUri: _loopbackA,
            )).valueOrNull!;
        final String state = request.state.value.reveal();

        await h.machine.handleCallback('$_loopbackB?code=abc&state=$state');

        // A wrong-port callback must not burn the pending request: the real
        // callback still has to work, or one stray request would strand the user.
        expect(await h.store.readConsumedReceipts(), isEmpty);
        expect(await h.store.readPendingAuthorization(), isNotNull);

        final Result<AuthStatus> retry = await h.machine.handleCallback(
          '$_loopbackA?code=abc&state=$state',
        );
        expect(retry.valueOrNull?.phase, AuthPhase.authenticated);
      },
    );
  });
}
