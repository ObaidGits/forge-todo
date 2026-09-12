/// Account switching on one installation (R-SYNC-001, R-SYNC-003, NFR-SEC-002).
///
/// ## The defect
///
/// The account binding lived only in memory (`SyncProfileLinkHolder`), rebuilt on
/// every sign-in. `SupabaseAuthStateMachine.adoptSession` does detect an account
/// swap, but by comparing against the **stored tokens** — and `signOut()` clears
/// those. So signing out and back in as a different account walked straight past
/// the guard, and the device silently served two accounts from one local store:
///
///  * the new account's records pulled down alongside the old account's, and
///  * the old account's data could never reach the new account, because
///    `pushPending` only reads outbox rows still `pending` and nothing re-enqueues
///    an `acknowledged` group.
///
/// The split was arbitrary too: whatever had not synced yet leaked to the new
/// account, whatever had synced was stranded.
///
/// ## What these tests pin
///
/// The link is now durable (`sync_profile_links`, which the schema always had and
/// nothing ever wrote), a different account is refused with `accountChanged`, and
/// switching is only possible through an explicit unlink that also clears the
/// per-account bookkeeping (`sync_cursors`, `applied_operations`) that would
/// otherwise silently withhold the new account's history.
///
/// **Validates: Requirements R-SYNC-001, R-SYNC-003, NFR-SEC-002**
library;

import 'package:drift/drift.dart' show QueryRow;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/account_avatar_store.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/sync/acknowledgement_service.dart';
import 'package:forge/app/infrastructure/database/sync/pull_apply_coordinator.dart';
import 'package:forge/app/infrastructure/database/sync_profile_link_store.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/account_sync_facade.dart'
    show LinkedAccount, Result;
import 'package:forge/features/sync/application/auth/auth_ports.dart';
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
import 'package:forge/features/sync/infrastructure/gotrue_auth_client.dart';
import 'package:forge/features/sync/infrastructure/supabase_remote_profile_gateway.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_engine.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_service.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_transport.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../../helpers/evidence.dart';
import '../../helpers/fake_auth_ports.dart';
import '../../helpers/fake_clock.dart';
import '../../helpers/fake_id_generator.dart';
import '../schema/schema_test_database.dart';

const String _profileId = 'profile-1';
const String _backend = 'forge-hosted-supabase';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-SWITCHGUARD-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-001'),
    RequirementId('R-SYNC-003'),
    RequirementId('NFR-SEC-002'),
  ],
);

/// One provider account as the stubbed backend reports it.
final class _Account {
  const _Account(this.subject, this.remoteProfileId, this.email);
  final String subject;
  final String remoteProfileId;
  final String email;
}

const _Account _a = _Account(
  '0192f1a0-0000-7000-8000-00000000aa01',
  '0192f1a0-0000-7000-8000-00000000bb01',
  'a@example.test',
);
const _Account _b = _Account(
  '0192f1a0-0000-7000-8000-00000000aa02',
  '0192f1a0-0000-7000-8000-00000000bb02',
  'b@example.test',
);

final class _InertTransport implements SyncTransport {
  @override
  Future<PushResponse> push(PushBatch batch) async =>
      throw UnimplementedError();

  @override
  Future<PullPage> pull(SyncCursor cursor) async => throw UnimplementedError();
}

final class _NoLauncher implements OAuthAuthorizationLauncher {
  @override
  Future<bool> launchGoogle(AuthorizationRequest request) async => true;
}

final class _NoCallbacks implements OAuthCallbackSource {
  @override
  Future<Uri?> initialCallback() async => null;

  @override
  Stream<Uri> get callbacks => const Stream<Uri>.empty();
}

void main() {
  late ForgeSchemaDatabase db;
  late DriftUnitOfWork unitOfWork;
  late FakeClock clock;
  late SupabaseSyncService service;
  late SyncProfileLinkHolder holder;
  late DriftSyncProfileLinkStore linkStore;

  /// Which account the stubbed backend currently speaks for.
  late _Account current;

  setUp(() async {
    db = openSchemaDatabase();
    await db.customStatement(
      'INSERT INTO profiles '
      '(id, display_name, locale, timezone_id, week_start, hour_format, '
      'is_active, created_at_utc, updated_at_utc) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
      <Object?>[_profileId, 'You', 'en', 'UTC', 1, 'h24', 1, 0, 0],
    );
    unitOfWork = DriftUnitOfWork(db, activeProfileResolver: () => _profileId);
    clock = FakeClock(initialUtc: DateTime.utc(2026, 8, 4));
    current = _a;

    final MockClient client = MockClient((http.Request request) async {
      const Map<String, String> json = <String, String>{
        'content-type': 'application/json',
      };
      final String path = request.url.path;
      if (path.endsWith('/rpc/ensure_remote_profile')) {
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
          '{"id":"${current.subject}","user_metadata":{}}',
          200,
          headers: json,
        );
      }
      return http.Response('{}', 404);
    });

    final Uri baseUrl = Uri.parse('https://project.supabase.co');
    final GoTrueAuthClient auth = GoTrueAuthClient(
      baseUrl: baseUrl,
      anonKey: 'anon',
      client: client,
    );
    final InMemorySecureTokenStore tokenStore = InMemorySecureTokenStore();
    final MutableSupabaseSyncSession session = MutableSupabaseSyncSession();
    holder = SyncProfileLinkHolder();
    linkStore = DriftSyncProfileLinkStore(db, clock, _backend);
    final SyncIdentityTranslator identity = SyncIdentityTranslator.resolving(
      () => holder.link,
    );
    service = SupabaseSyncService(
      localProfileId: ProfileId(_profileId),
      linkHolder: holder,
      linkStore: linkStore,
      avatarStore: DriftAccountAvatarStore(db, clock),
      auth: auth,
      authStateMachine: SupabaseAuthStateMachine(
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
          redirectUri: 'forge://auth/callback',
          allowlist: RedirectUriAllowlist(const <String>[
            'forge://auth/callback',
          ]),
          callbackProof: OAuthCallbackProof.supabaseHostedPkce,
          scopes: const <String>[],
        ),
      ),
      authorizationLauncher: _NoLauncher(),
      callbackSource: _NoCallbacks(),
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
      remoteProfileId: RemoteProfileId(_profileId),
    );
  });

  tearDown(() async {
    service.dispose();
    await db.close();
  });

  Future<Result<void>> signIn(_Account account) {
    current = account;
    return service.signInWithPassword(
      email: account.email,
      password: 'password-1234',
    );
  }

  Future<int> countOf(String table) async {
    final List<QueryRow> rows = await db
        .customSelect('SELECT COUNT(*) AS n FROM $table')
        .get();
    return rows.single.data['n']! as int;
  }

  Future<void> seedCursor(int seq) => db.customStatement(
    'INSERT INTO sync_cursors '
    '(profile_id, backend, device_id, epoch, cursor, server_seq, '
    'updated_at_utc) VALUES (?, ?, ?, ?, ?, ?, ?)',
    <Object?>[_profileId, _backend, 'device-1', 0, null, seq, 0],
  );

  Future<void> seedAppliedOperation(String operationId) => db.customStatement(
    'INSERT INTO applied_operations '
    '(profile_id, backend, operation_id, change_id, checksum, '
    'applied_at_utc, epoch) VALUES (?, ?, ?, ?, ?, ?, ?)',
    <Object?>[_profileId, _backend, operationId, 'chg-1', 'sum', 0, 0],
  );

  group('the first account binds the installation', () {
    testWithEvidence(
      _evidence('001'),
      'the link is written durably, not only held in memory',
      () async {
        expect(await countOf('sync_profile_links'), 0);

        await signIn(_a);

        expect(service.status.value.linkState, SyncLinkState.linked);
        // The row is the whole point: the in-memory holder cannot survive a
        // sign-out, so without this an account switch is invisible.
        final SyncProfileLink? stored = await linkStore.read(
          ProfileId(_profileId),
        );
        expect(stored, isNotNull);
        expect(stored!.ownerUserId.value, _a.subject);
        expect(stored.remoteProfileId.value, _a.remoteProfileId);
        expect(stored.backend, _backend);
      },
    );

    testWithEvidence(
      _evidence('002'),
      'the bound account is reportable to the UI and survives sign-out',
      () async {
        await signIn(_a);
        await service.signOut();

        // "Signed out of A" must be distinguishable from "never linked".
        final LinkedAccount? bound = await service.linkedAccount();
        expect(bound, isNotNull);
        expect(bound!.accountFingerprint, _a.subject);
      },
    );

    testWithEvidence(
      _evidence('003'),
      're-signing in to the same account is idempotent',
      () async {
        await signIn(_a);
        await service.signOut();
        final Result<void> again = await signIn(_a);

        expect(again.isSuccess, isTrue);
        expect(service.status.value.linkState, SyncLinkState.linked);
        // Upsert, not insert: a second link to the same account must not add a
        // row or trip the account-change guard.
        expect(await countOf('sync_profile_links'), 1);
      },
    );
  });

  group('a different account is refused', () {
    testWithEvidence(
      _evidence('004'),
      'signing out then in as someone else reports accountChanged',
      () async {
        await signIn(_a);
        await service.signOut();

        final Result<void> switched = await signIn(_b);

        // The exact hole this closes: sign-out cleared the tokens the auth state
        // machine compares against, so this used to link silently.
        expect(service.status.value.linkState, SyncLinkState.accountChanged);
        expect(switched.isSuccess, isTrue, reason: 'auth itself succeeded');
      },
    );

    testWithEvidence(
      _evidence('005'),
      'nothing is bound, so no exchange can address either account',
      () async {
        await signIn(_a);
        await service.signOut();
        await signIn(_b);

        expect(holder.link, isNull);
        // A refused switch must not be able to push or pull at all.
        final Result<void> synced = await service.syncNow();
        expect(synced.isSuccess, isFalse);
        expect(synced.errorCode, 'sync.not_linked');
      },
    );

    testWithEvidence(
      _evidence('006'),
      'the durable link still names the original account',
      () async {
        await signIn(_a);
        await service.signOut();
        await signIn(_b);

        // The refusal must not half-apply: B must not have overwritten the row.
        final SyncProfileLink? stored = await linkStore.read(
          ProfileId(_profileId),
        );
        expect(stored!.ownerUserId.value, _a.subject);
        expect((await service.linkedAccount())!.accountFingerprint, _a.subject);
      },
    );

    testWithEvidence(
      _evidence('007'),
      'the original account can still sign back in',
      () async {
        await signIn(_a);
        await service.signOut();
        await signIn(_b);
        expect(service.status.value.linkState, SyncLinkState.accountChanged);

        final Result<void> back = await signIn(_a);

        // The guard must not strand the user: the owning account always works.
        expect(back.isSuccess, isTrue);
        expect(service.status.value.linkState, SyncLinkState.linked);
        expect(holder.link!.ownerUserId.value, _a.subject);
      },
    );
  });

  group('an explicit unlink is the only way to switch', () {
    testWithEvidence(
      _evidence('008'),
      'unlinking clears the link and every per-account bookkeeping table',
      () async {
        await signIn(_a);
        await seedCursor(42);
        await seedAppliedOperation('op-from-account-a');
        expect(await countOf('sync_cursors'), 1);
        expect(await countOf('applied_operations'), 1);

        final Result<void> unlinked = await service.unlinkAccount();

        expect(unlinked.isSuccess, isTrue);
        expect(await countOf('sync_profile_links'), 0);
        expect(await service.linkedAccount(), isNull);
        // Both are per-account in meaning but not in key. A carried-over cursor
        // withholds the new account's history; a carried-over marker makes a
        // colliding operation id look already applied.
        expect(await countOf('sync_cursors'), 0);
        expect(await countOf('applied_operations'), 0);
        expect(service.status.value.linkState, SyncLinkState.signedOut);
      },
    );

    testWithEvidence(
      _evidence('009'),
      'after unlinking, the other account links as a first sign-in',
      () async {
        await signIn(_a);
        await service.unlinkAccount();

        final Result<void> switched = await signIn(_b);

        expect(switched.isSuccess, isTrue);
        expect(service.status.value.linkState, SyncLinkState.linked);
        expect(holder.link!.ownerUserId.value, _b.subject);
        expect(holder.link!.remoteProfileId.value, _b.remoteProfileId);
        // The new binding replaced the old one rather than accumulating.
        expect(await countOf('sync_profile_links'), 1);
        expect((await service.linkedAccount())!.accountFingerprint, _b.subject);
      },
    );

    testWithEvidence(
      _evidence('010'),
      'unlinking never deletes local data',
      () async {
        await signIn(_a);
        await db.customStatement(
          'INSERT INTO tags '
          '(id, profile_id, normalized_name, display_name, created_at_utc, '
          'updated_at_utc) VALUES (?, ?, ?, ?, ?, ?)',
          <Object?>['tag-1', _profileId, 'work', 'Work', 0, 0],
        );

        await service.unlinkAccount();

        // R-SYNC-001: unlinking is an account action, never a data action.
        expect(await countOf('tags'), 1);
        expect(await countOf('profiles'), 1);
      },
    );

    testWithEvidence(
      _evidence('011'),
      'unlinking a device that never linked is a no-op, not an error',
      () async {
        final Result<void> unlinked = await service.unlinkAccount();

        expect(unlinked.isSuccess, isTrue);
        expect(await service.linkedAccount(), isNull);
      },
    );
  });
}
