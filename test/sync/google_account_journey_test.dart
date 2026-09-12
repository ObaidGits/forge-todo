/// The whole desktop Google journey, end to end: sign in, sign out, then use
/// explicit unlink recovery before signing in as a **different** account on the
/// same installation (R-SYNC-001, R-SYNC-003, NFR-SEC-002).
///
/// ## Why this exists as one test
///
/// Every stage of this flow already had unit coverage, and the account-switch
/// defect still shipped — because it lived in the *seams*: the browser came back
/// as the previous account, and the pull cursor was never re-based. Coverage of
/// each part in isolation cannot see either.
///
/// So this drives the real components in sequence and stubs only the network
/// boundary:
///
///  * a real [LoopbackOAuthCallbackServer] on a real loopback socket, driven by a
///    real [HttpClient] request that stands in for the browser's redirect;
///  * the real [SupabaseAuthStateMachine] with real PKCE, one-use receipts, and
///    account-swap detection;
///  * a real Drift database, a real [DriftAccountAvatarStore] write path, and a
///    real [DriftProfileIdentityReader] read path — so the assertions are about
///    what the app chrome would actually render, not about an intermediate value;
///  * a real [SupabaseSyncEngine] over a real unit of work, so the cursor reset is
///    a real transaction against a real table.
///
/// Only GoTrue and PostgREST are stubbed, and they are stubbed to return two
/// genuinely different accounts.
///
/// **Validates: Requirements R-SYNC-001, R-SYNC-003, NFR-SEC-002**
library;

import 'dart:io';

import 'package:drift/drift.dart' show Migrator, QueryRow, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/account_avatar_store.dart';
import 'package:forge/app/infrastructure/database/profile_identity_reader.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/sync/acknowledgement_service.dart';
import 'package:forge/app/infrastructure/database/sync/pull_apply_coordinator.dart';
import 'package:forge/app/infrastructure/database/sync_profile_link_store.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/application/profile_identity.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/account_sync_facade.dart';
import 'package:forge/features/sync/application/auth/supabase_auth_state_machine.dart';
import 'package:forge/features/sync/application/forge_replication_manifest.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/application/sync_profile_link_holder.dart';
import 'package:forge/features/sync/application/sync_serialization.dart';
import 'package:forge/features/sync/application/sync_transport.dart';
import 'package:forge/features/sync/domain/auth/oauth_flow.dart';
import 'package:forge/features/sync/domain/auth/pkce.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_state.dart';
import 'package:forge/features/sync/infrastructure/gotrue_auth_client.dart';
import 'package:forge/features/sync/infrastructure/loopback_oauth_callback_server.dart';
import 'package:forge/features/sync/infrastructure/supabase_oauth.dart';
import 'package:forge/features/sync/infrastructure/supabase_remote_profile_gateway.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_engine.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_service.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_transport.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../database/schema/schema_test_database.dart';
import '../helpers/evidence.dart';
import '../helpers/fake_auth_ports.dart';
import '../helpers/fake_clock.dart';
import '../helpers/fake_id_generator.dart';

/// Ports well clear of the production set, so a running Forge cannot collide
/// with the test and the test cannot answer a real sign-in.
const List<int> _testPorts = <int>[31937, 31938];

const String _profileId = 'profile-1';
const String _backend = 'forge-hosted-supabase';

// Failure switches exercise the two network boundaries reached after Android
// returns from the browser. Reset by each test's tear-down before another test
// can observe them (R-SYNC-001/005; task 9.9).
bool _tokenNetworkFails = false;
bool _profileNetworkFails = false;

/// Makes `ensure_remote_profile` answer the way a Supabase project answers when
/// the Forge migrations were never applied: PostgREST's own `PGRST202`.
bool _profileSchemaMissing = false;

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-GOOGLEJOURNEY-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-001'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-SYNC-005'),
    RequirementId('NFR-REL-001'),
    RequirementId('NFR-REL-002'),
    RequirementId('NFR-SEC-002'),
  ],
);

/// One provider account, as GoTrue would report it.
final class _Account {
  const _Account({
    required this.subject,
    required this.remoteProfileId,
    required this.name,
    required this.picture,
  });

  final String subject;
  final String remoteProfileId;
  final String name;
  final String picture;
}

const _Account _arman = _Account(
  subject: '0192f1a0-0000-7000-8000-00000000aa01',
  remoteProfileId: '0192f1a0-0000-7000-8000-00000000bb01',
  name: 'Arman Mallick',
  picture: 'https://lh3.googleusercontent.test/a/arman=s96-c',
);

const _Account _zeeshan = _Account(
  subject: '0192f1a0-0000-7000-8000-00000000aa02',
  remoteProfileId: '0192f1a0-0000-7000-8000-00000000bb02',
  name: 'Zeeshan',
  picture: 'https://lh3.googleusercontent.test/a/zeeshan=s96-c',
);

final class _InertTransport implements SyncTransport {
  @override
  Future<PushResponse> push(PushBatch batch) async =>
      throw UnimplementedError('push is not exercised here');

  @override
  Future<PullPage> pull(SyncCursor cursor) async => PullPage(
    remoteProfileId: RemoteProfileId(_arman.remoteProfileId),
    epoch: cursor.epoch,
    fromSeq: cursor.serverSeq,
    toSeq: cursor.serverSeq,
    changes: const [],
    nextCursor: cursor,
  );
}

void main() {
  late ForgeSchemaDatabase db;
  late DriftUnitOfWork unitOfWork;
  late FakeClock clock;
  late LoopbackOAuthCallbackServer loopback;
  late SupabaseSyncService service;
  late SyncProfileLinkHolder holder;
  late DriftProfileIdentityReader identityReader;

  /// Which account the stubbed backend is currently speaking for. Swapped
  /// between sign-ins, exactly as choosing a different account in Google's
  /// chooser would.
  late _Account current;

  /// Every authorization URI the launcher was asked to open.
  late List<Uri> launched;

  setUp(() async {
    db = openSchemaDatabase();
    await db.customStatement(
      'INSERT INTO profiles '
      '(id, display_name, locale, timezone_id, week_start, hour_format, '
      'is_active, created_at_utc, updated_at_utc) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
      // 'You' is the placeholder bootstrap seeds. The whole point of recording a
      // display identity is that this stops being what the chrome shows.
      <Object?>[_profileId, 'You', 'en', 'UTC', 1, 'h24', 1, 0, 0],
    );
    unitOfWork = DriftUnitOfWork(db, activeProfileResolver: () => _profileId);
    clock = FakeClock(initialUtc: DateTime.utc(2026, 8, 4));
    identityReader = DriftProfileIdentityReader(db);
    current = _arman;
    launched = <Uri>[];

    final MockClient client = MockClient((http.Request request) async {
      const Map<String, String> json = <String, String>{
        'content-type': 'application/json',
      };
      final String path = request.url.path;
      if (path.endsWith('/rpc/ensure_remote_profile')) {
        if (_profileNetworkFails) {
          throw http.ClientException('synthetic network failure', request.url);
        }
        if (_profileSchemaMissing) {
          return http.Response(
            '{"code":"PGRST202",'
            '"message":"Could not find the function '
            'forge.ensure_remote_profile(p_remote_profile_id) in the schema '
            'cache"}',
            404,
            headers: json,
          );
        }
        return http.Response(
          '{"remote_profile_id":"${current.remoteProfileId}",'
          '"owner_user_id":"${current.subject}",'
          '"snapshot_epoch":0,"created":true}',
          200,
          headers: json,
        );
      }
      if (path.endsWith('/rpc/remote_profile_summary')) {
        return http.Response(
          '{"exists":true,"remote_profile_id":"${current.remoteProfileId}",'
          '"snapshot_epoch":0,"record_count":0}',
          200,
          headers: json,
        );
      }
      if (path == '/auth/v1/token') {
        if (_tokenNetworkFails) {
          throw http.ClientException('synthetic network failure', request.url);
        }
        // The PKCE code exchange. `user.id` is what becomes the account
        // fingerprint, so returning a different subject is a different account.
        return http.Response(
          '{"access_token":"at-${current.subject}",'
          '"refresh_token":"rt-${current.subject}",'
          '"token_type":"bearer","expires_in":3600,'
          '"user":{"id":"${current.subject}"}}',
          200,
          headers: json,
        );
      }
      if (path == '/auth/v1/user') {
        return http.Response(
          '{"id":"${current.subject}","user_metadata":'
          '{"name":"${current.name}","picture":"${current.picture}"}}',
          200,
          headers: json,
        );
      }
      if (path == '/auth/v1/logout') {
        return http.Response('', 204);
      }
      return http.Response('{}', 404);
    });

    final Uri baseUrl = Uri.parse('https://project.supabase.co');
    final GoTrueAuthClient auth = GoTrueAuthClient(
      baseUrl: baseUrl,
      anonKey: 'anon',
      client: client,
    );
    loopback = LoopbackOAuthCallbackServer(ports: _testPorts);
    final InMemorySecureTokenStore tokenStore = InMemorySecureTokenStore();
    final SupabaseAuthStateMachine machine = SupabaseAuthStateMachine(
      clock: clock,
      ids: FakeIdGenerator.sequential(),
      pkce: PkceFactory(
        random: FakeSecureRandomSource(),
        hasher: const RealSha256Hasher(),
      ),
      antiForgery: AntiForgeryFactory(FakeSecureRandomSource(seed: 7)),
      gateway: auth,
      store: tokenStore,
      deviceId: DeviceId('device-1'),
      config: AuthFlowConfig(
        redirectUri: forgeOAuthRedirectUri,
        allowlist: RedirectUriAllowlist(<String>[
          forgeOAuthRedirectUri,
          for (final int port in _testPorts) forgeLoopbackRedirectUri(port),
        ]),
        // Supabase owns the Google-facing state/nonce; the app callback is bound
        // by its one-use code and the persisted PKCE verifier.
        callbackProof: OAuthCallbackProof.supabaseHostedPkce,
        scopes: const <String>[],
      ),
    );

    final MutableSupabaseSyncSession session = MutableSupabaseSyncSession();
    holder = SyncProfileLinkHolder();
    final SyncIdentityTranslator identity = SyncIdentityTranslator.resolving(
      () => holder.link,
    );
    service = SupabaseSyncService(
      localProfileId: ProfileId(_profileId),
      linkHolder: holder,
      linkStore: DriftSyncProfileLinkStore(db, clock, _backend),
      avatarStore: DriftAccountAvatarStore(db, clock),
      auth: auth,
      authStateMachine: machine,
      authorizationLauncher: SupabaseGoogleAuthorizationLauncher(
        baseUrl: baseUrl,
        // Stands in for the browser: records the URL instead of opening it, so
        // the assertions can inspect exactly what Google would receive.
        launch: (Uri uri) async {
          launched.add(uri);
          return true;
        },
      ),
      callbackSource: loopback,
      tokenStore: tokenStore,
      session: session,
      profileGateway: SupabaseRemoteProfileGateway(
        baseUrl: baseUrl,
        anonKey: 'anon',
        session: session,
        client: client,
      ),
      engine: SupabaseSyncEngine(
        unitOfWork: unitOfWork,
        transport: _InertTransport(),
        pullApply: PullApplyCoordinator(
          unitOfWork: unitOfWork,
          appliers: RemoteApplierRegistry(const <RemoteApplier>[]),
          clock: clock,
        ),
        acknowledgements: SyncAcknowledgementService(
          unitOfWork: unitOfWork,
          clock: clock,
        ),
        envelopeBuilder: PushEnvelopeBuilder(
          translator: identity,
          manifest: buildForgeReplicationManifestV1(),
        ),
        pullTranslator: PullTranslator(identity),
        clock: clock,
        profileId: ProfileId(_profileId),
        deviceId: DeviceId('device-1'),
        backend: _backend,
      ),
      clock: clock,
      backendId: _backend,
      // The PREFERRED remote id: this installation's local profile id.
      remoteProfileId: RemoteProfileId(_profileId),
      prepareRedirect: loopback.start,
    );

    // Subscribes the service to the loopback callback stream.
    await service.restore();
  });

  tearDown(() async {
    service.dispose();
    await loopback.dispose();
    await db.close();
  });

  /// Polls until [condition] holds, so the test never depends on how many
  /// microtasks the callback handling happens to take.
  Future<void> waitUntil(
    bool Function() condition, {
    String because = 'condition',
  }) async {
    final DateTime deadline = DateTime.now().add(const Duration(seconds: 10));
    while (!condition()) {
      if (DateTime.now().isAfter(deadline)) {
        fail('Timed out waiting for $because.');
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  /// Runs the browser half of the flow: starts authorization, then issues the
  /// redirect GET the provider would issue, and reads the served page.
  Future<String> completeBrowserRedirect() async {
    await service.signInWithGoogle();
    await waitUntil(
      () => launched.isNotEmpty,
      because: 'the authorization URL to be launched',
    );
    final Uri authorize = launched.last;
    final String redirectTo = authorize.queryParameters['redirect_to']!;

    final HttpClient browser = HttpClient();
    try {
      final HttpClientRequest request = await browser.getUrl(
        Uri.parse('$redirectTo?code=auth-code-${current.subject}&state=xyz'),
      );
      final HttpClientResponse response = await request.close();
      expect(response.statusCode, HttpStatus.ok);
      return response.transform(const SystemEncoding().decoder).join();
    } finally {
      browser.close(force: true);
    }
  }

  Future<({String displayName, String? avatarUrl})> profileRow() async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT display_name, avatar_url FROM profiles WHERE id = ?',
          variables: <Variable<Object>>[Variable<String>(_profileId)],
        )
        .get();
    return (
      displayName: rows.single.read<String>('display_name'),
      avatarUrl: rows.single.readNullable<String>('avatar_url'),
    );
  }

  Future<int> cursorRows() async {
    final List<QueryRow> rows = await db
        .customSelect('SELECT COUNT(*) AS n FROM sync_cursors')
        .get();
    return rows.single.data['n']! as int;
  }

  Future<void> seedCursorAtSeq(int seq) => db.customStatement(
    'INSERT INTO sync_cursors '
    '(profile_id, backend, device_id, epoch, cursor, server_seq, '
    'updated_at_utc) VALUES (?, ?, ?, ?, ?, ?, ?)',
    <Object?>[_profileId, _backend, 'device-1', 0, null, seq, 0],
  );

  group('the desktop Google journey', () {
    testWithEvidence(
      _evidence('001'),
      'sign-in: the browser gets a real page and the account lands on the '
      'profile',
      () async {
        expect((await profileRow()).displayName, 'You');

        final String page = await completeBrowserRedirect();

        // The orphaned-tab complaint: the browser must receive something it can
        // render, not a custom-scheme navigation it has to hand to the OS.
        expect(page, contains('Signed in'));

        await waitUntil(
          () => service.status.value.linkState == SyncLinkState.linked,
          because: 'the callback to complete the link',
        );

        // The account chooser is what makes a switch possible at all; without it
        // Google silently reuses the browser's existing session.
        expect(launched.single.queryParameters['prompt'], 'select_account');
        // The redirect went to the port actually bound, not a compile-time guess.
        expect(
          launched.single.queryParameters['redirect_to'],
          forgeLoopbackRedirectUri(_testPorts.first),
        );

        expect(holder.link!.remoteProfileId.value, _arman.remoteProfileId);
        expect(holder.link!.ownerUserId.value, _arman.subject);

        final ({String displayName, String? avatarUrl}) row =
            await profileRow();
        expect(row.displayName, 'Arman Mallick');
        expect(row.avatarUrl, _arman.picture);

        // What the chrome actually reads.
        final ProfileIdentity? shown = await identityReader.watchActive().first;
        expect(shown!.displayName, 'Arman Mallick');
        expect(shown.avatarUrl, _arman.picture);
      },
    );

    testWithEvidence(
      _evidence('002'),
      'sign-out: the face goes, the name stays, and the cursor is dropped',
      () async {
        await completeBrowserRedirect();
        await waitUntil(
          () => service.status.value.linkState == SyncLinkState.linked,
          because: 'the first sign-in to link',
        );
        // Stand in for a device that has already pulled under this account.
        await seedCursorAtSeq(42);
        expect(await cursorRows(), 1);

        await service.signOut();

        expect(service.status.value.linkState, SyncLinkState.signedOut);
        expect(holder.link, isNull);
        // The avatar identifies an account that is no longer signed in.
        expect((await profileRow()).avatarUrl, isNull);
        // The name is deliberately kept: blanking it back to a placeholder would
        // read as data loss in a local-first app.
        expect((await profileRow()).displayName, 'Arman Mallick');
        // Both accounts' remote profiles sit at epoch 0, so the sequence is the
        // only thing protecting the next account's history.
        expect(await cursorRows(), 0);
      },
    );

    testWithEvidence(
      _evidence('003'),
      'switch: explicit unlink lets a different account replace identity',
      () async {
        await completeBrowserRedirect();
        await waitUntil(
          () => service.status.value.linkState == SyncLinkState.linked,
          because: 'the first sign-in to link',
        );
        await service.unlinkAccount();

        // Account switching is recovery, not ordinary sign-out: the durable
        // guard must be removed and account-scoped bookkeeping reset first.
        current = _zeeshan;
        final String page = await completeBrowserRedirect();
        expect(page, contains('Signed in'));
        await waitUntil(
          () => service.status.value.linkState == SyncLinkState.linked,
          because: 'the second sign-in to link',
        );

        expect(launched, hasLength(2));
        // Both authorizations asked for the chooser, not just the first.
        expect(
          launched.map((Uri u) => u.queryParameters['prompt']),
          everyElement('select_account'),
        );

        // The wire identity is the second account's, allocated by the server —
        // not the id this device asked for, which the first account owns.
        expect(holder.link!.remoteProfileId.value, _zeeshan.remoteProfileId);
        expect(holder.link!.ownerUserId.value, _zeeshan.subject);
        expect(
          holder.link!.remoteProfileId.value,
          isNot(_arman.remoteProfileId),
        );

        // The decisive assertion, and the exact thing that was reported broken:
        // the chrome now shows the account that is actually signed in.
        final ProfileIdentity? shown = await identityReader.watchActive().first;
        expect(shown!.displayName, 'Zeeshan');
        expect(shown.avatarUrl, _zeeshan.picture);
      },
    );

    testWithEvidence(
      _evidence('004'),
      'the loopback port answers nothing but the callback',
      () async {
        await service.signInWithGoogle();
        await waitUntil(
          () => launched.isNotEmpty,
          because: 'the listener to bind',
        );

        final HttpClient probe = HttpClient();
        try {
          // A bare port scan, and the callback path without a code: neither may
          // reach the auth machine.
          for (final String path in const <String>[
            '/',
            '/auth/callback',
            '/auth/callback?nonsense=1',
          ]) {
            final HttpClientResponse response = await (await probe.getUrl(
              Uri.parse('http://127.0.0.1:${_testPorts.first}$path'),
            )).close();
            await response.drain<void>();
            expect(response.statusCode, HttpStatus.notFound, reason: path);
          }
        } finally {
          probe.close(force: true);
        }

        expect(service.status.value.linkState, isNot(SyncLinkState.linked));
      },
    );

    testWithEvidence(
      _evidence('005'),
      'a token-exchange network failure exits authenticating with safe detail',
      () async {
        _tokenNetworkFails = true;
        addTearDown(() => _tokenNetworkFails = false);

        final String page = await completeBrowserRedirect();
        expect(page, contains('Signed in'));
        await waitUntil(
          () =>
              service.status.value.currentErrorCode?.startsWith(
                'sync.auth.gateway_network',
              ) ??
              false,
          because: 'the token-exchange error to be published',
        );

        expect(service.status.value.linkState, SyncLinkState.signedOut);
        expect(
          service.status.value.currentErrorCode,
          'sync.auth.gateway_network: ClientException',
        );
      },
    );

    testWithEvidence(
      _evidence('006'),
      'a profile-resolution network failure cannot leave sign-in spinning',
      () async {
        _profileNetworkFails = true;
        addTearDown(() => _profileNetworkFails = false);

        final String page = await completeBrowserRedirect();
        expect(page, contains('Signed in'));
        await waitUntil(
          () =>
              service.status.value.currentErrorCode == 'sync.transport.network',
          because: 'the profile-resolution error to be published',
        );

        expect(service.status.value.linkState, SyncLinkState.signedOut);
      },
    );

    // The gateway's PGRST106/PGRST202 classification was already unit-tested, and
    // sync still reported a missing server schema as "could not reach the sync
    // service" — because `_resolveIdentity` caught every exception and returned
    // null, so the sign-in path threw a fresh `network` error and discarded the
    // diagnosis one layer above the code that produced it. Unit coverage of the
    // gateway cannot see that; this asserts the classification SURVIVES to the
    // surface, which is the only place it is worth anything.
    test('a backend with no Forge schema reaches the surface as configuration, '
        'not as a network failure', () async {
      _profileSchemaMissing = true;
      addTearDown(() => _profileSchemaMissing = false);

      await completeBrowserRedirect();
      await waitUntil(
        () => service.status.value.error != SyncErrorKind.none,
        because: 'the provisioning failure to be published',
      );

      expect(
        service.status.value.error,
        SyncErrorKind.configuration,
        reason:
            'reported ${service.status.value.error} with code '
            '${service.status.value.currentErrorCode}',
      );
      expect(
        service.status.value.currentErrorCode,
        'sync.transport.backendNotProvisioned',
      );
    });

    testWithEvidence(
      _evidence('007'),
      'a local schema failure stays linked and a successful retry clears it',
      () async {
        await completeBrowserRedirect();
        await waitUntil(
          () => service.status.value.linkState == SyncLinkState.linked,
          because: 'the account to link before sync',
        );

        // Reproduce the reported on-device shape without exposing SQLite's raw
        // exception name to the status surface.
        await db.customStatement('DROP TABLE outbox_mutations');
        final Result<SyncRunReport> failed = await service.syncNow();
        expect(failed.isSuccess, isFalse);
        expect(service.status.value.linkState, SyncLinkState.linked);
        expect(
          service.status.value.currentErrorCode,
          'sync.local_store.schema_drift',
        );

        await Migrator(db).createTable(db.outboxMutations);
        final Result<SyncRunReport> retried = await service.syncNow();
        expect(
          retried.isSuccess,
          isTrue,
          reason:
              'retry failed with ${retried.errorCode}; status '
              '${service.status.value.currentErrorCode}',
        );
        expect(service.status.value.linkState, SyncLinkState.linked);
        expect(service.status.value.currentErrorCode, isNull);
      },
    );
  });
}
