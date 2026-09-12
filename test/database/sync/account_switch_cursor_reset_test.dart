/// Switching the signed-in account must not inherit the previous account's pull
/// position (R-SYNC-001, R-SYNC-003).
///
/// ## The defect
///
/// `sync_cursors` is keyed by `(local profile_id, backend)` — never by the
/// account or its remote profile — so a sign-out left the row in place and the
/// next account resumed from it. That is not caught by the epoch guard: every
/// remote profile is created at `snapshot_epoch` **0**
/// (`0001_forge_sync_schema.sql`), so `forge.pull` sees a matching epoch, honours
/// `server_seq > N`, and returns none of the new account's first N changes. The
/// device reports a clean sync while the account's earlier records are simply
/// absent — a silent failure, which is the worst shape for this class of bug.
///
/// Reachable only since the authorization request started sending
/// `prompt=select_account`; before that Google always returned the same account
/// and no switch was possible.
///
/// **Validates: Requirements R-SYNC-001, R-SYNC-003**
library;

import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/sync/acknowledgement_service.dart';
import 'package:forge/app/infrastructure/database/sync/pull_apply_coordinator.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/auth/auth_ports.dart';
import 'package:forge/features/sync/application/auth/supabase_auth_state_machine.dart';
import 'package:forge/features/sync/application/forge_replication_manifest.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/application/sync_serialization.dart';
import 'package:forge/features/sync/application/sync_transport.dart';
import 'package:forge/features/sync/domain/auth/oauth_flow.dart';
import 'package:forge/features/sync/domain/auth/pkce.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';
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
const String _remoteProfileId = 'remote-1';
const String _backend = 'supabase';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-CURSORRESET-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-001'),
    RequirementId('R-SYNC-003'),
  ],
);

/// Records the cursor every pull is issued with and returns an empty page.
final class _RecordingTransport implements SyncTransport {
  final List<SyncCursor> pulls = <SyncCursor>[];

  @override
  Future<PushResponse> push(PushBatch batch) async =>
      throw UnimplementedError('push is not exercised here');

  @override
  Future<PullPage> pull(SyncCursor cursor) async {
    pulls.add(cursor);
    return PullPage(
      remoteProfileId: RemoteProfileId(_remoteProfileId),
      epoch: cursor.epoch,
      fromSeq: cursor.serverSeq,
      toSeq: cursor.serverSeq,
      changes: const <RemoteChange>[],
      nextCursor: cursor,
    );
  }
}

void main() {
  late ForgeSchemaDatabase db;
  late DriftUnitOfWork unitOfWork;
  late FakeClock clock;

  setUp(() async {
    db = openSchemaDatabase();
    await insertProfile(db, id: _profileId);
    unitOfWork = DriftUnitOfWork(db, activeProfileResolver: () => _profileId);
    clock = FakeClock(initialUtc: DateTime.utc(2026, 8, 4));
  });

  tearDown(() => db.close());

  /// Writes a durable cursor as though pull had already progressed for a
  /// previous account.
  Future<void> seedCursor({required int epoch, required int serverSeq}) {
    return db.customStatement(
      'INSERT INTO sync_cursors '
      '(profile_id, backend, device_id, epoch, cursor, server_seq, '
      'updated_at_utc) VALUES (?, ?, ?, ?, ?, ?, ?)',
      <Object?>[_profileId, _backend, 'device-1', epoch, null, serverSeq, 0],
    );
  }

  Future<int> cursorRowCount() async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT COUNT(*) AS n FROM sync_cursors '
          'WHERE profile_id = ? AND backend = ?',
          variables: <Variable<Object>>[
            Variable<String>(_profileId),
            Variable<String>(_backend),
          ],
        )
        .get();
    return rows.single.data['n']! as int;
  }

  SyncIdentityTranslator identityTranslator() => SyncIdentityTranslator(
    SyncProfileLink(
      localProfileId: ProfileId(_profileId),
      backend: _backend,
      ownerUserId: OwnerUserId('owner-1'),
      remoteProfileId: RemoteProfileId(_remoteProfileId),
      state: SyncLinkState.linked,
    ),
  );

  SupabaseSyncEngine buildEngine(SyncTransport transport) {
    final SyncIdentityTranslator identity = identityTranslator();
    return SupabaseSyncEngine(
      unitOfWork: unitOfWork,
      transport: transport,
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
    );
  }

  group('given a durable pull cursor from a previous account', () {
    testWithEvidence(
      _evidence('001'),
      'then pull resumes from it while the cursor is present',
      () async {
        // The control case. Without it a passing reset test could simply mean the
        // cursor was never being read.
        await seedCursor(epoch: 0, serverSeq: 7);
        final _RecordingTransport transport = _RecordingTransport();

        await buildEngine(transport).pullToHead();

        expect(transport.pulls.single.serverSeq.value, 7);
      },
    );

    testWithEvidence(
      _evidence('002'),
      'then resetting drops the row so the next pull starts at zero',
      () async {
        await seedCursor(epoch: 0, serverSeq: 7);
        final _RecordingTransport transport = _RecordingTransport();
        final SupabaseSyncEngine engine = buildEngine(transport);

        await engine.resetPullCursor();
        await engine.pullToHead();

        expect(await cursorRowCount(), 0);
        // Both accounts' profiles sit at epoch 0, so only the sequence protects
        // the new account's history — it has to be back at the start.
        expect(transport.pulls.single.epoch.value, SnapshotEpoch.genesis.value);
        expect(transport.pulls.single.serverSeq.value, 0);
      },
    );

    testWithEvidence(
      _evidence('003'),
      'then resetting an absent cursor is a no-op rather than an error',
      () async {
        // Sign-out runs on a device that may never have pulled.
        await expectLater(
          buildEngine(_RecordingTransport()).resetPullCursor(),
          completes,
        );
        expect(await cursorRowCount(), 0);
      },
    );
  });

  group('given the sync service signs out', () {
    /// A service whose backend is never reached: sign-out on a device with no
    /// live session still has to drop the cursor.
    SupabaseSyncService buildService(SupabaseSyncEngine engine) {
      final MockClient client = MockClient(
        (http.Request request) async => http.Response('{}', 404),
      );
      final Uri baseUrl = Uri.parse('https://project.supabase.co');
      final GoTrueAuthClient auth = GoTrueAuthClient(
        baseUrl: baseUrl,
        anonKey: 'anon',
        client: client,
      );
      final InMemorySecureTokenStore tokenStore = InMemorySecureTokenStore();
      final MutableSupabaseSyncSession session = MutableSupabaseSyncSession();
      return SupabaseSyncService(
        localProfileId: ProfileId(_profileId),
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
          ),
        ),
        authorizationLauncher: _NoopLauncher(),
        callbackSource: _NoCallbacks(),
        tokenStore: tokenStore,
        session: session,
        profileGateway: SupabaseRemoteProfileGateway(
          baseUrl: baseUrl,
          anonKey: 'anon',
          session: session,
          client: client,
        ),
        engine: engine,
        clock: clock,
        backendId: _backend,
        remoteProfileId: RemoteProfileId(_remoteProfileId),
      );
    }

    testWithEvidence(
      _evidence('004'),
      'then the previous account\'s cursor is gone',
      () async {
        await seedCursor(epoch: 0, serverSeq: 7);
        final _RecordingTransport transport = _RecordingTransport();
        final SupabaseSyncService service = buildService(
          buildEngine(transport),
        );

        await service.signOut();

        // The decisive assertion: sign-out is the only moment this device can
        // change accounts, so it is the only moment the position can be dropped.
        expect(await cursorRowCount(), 0);
        service.dispose();
      },
    );
  });
}

final class _NoopLauncher implements OAuthAuthorizationLauncher {
  @override
  Future<bool> launchGoogle(AuthorizationRequest request) async => true;
}

final class _NoCallbacks implements OAuthCallbackSource {
  @override
  Future<Uri?> initialCallback() async => null;

  @override
  Stream<Uri> get callbacks => const Stream<Uri>.empty();
}
