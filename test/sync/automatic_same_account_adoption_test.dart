/// Automatic owner-derived same-account adoption and durable identity
/// settlement.
///
/// Covers bind-then-pull for empty local state, verified staged activation for
/// populated state, concurrent retry serialization, restart, rollback, one
/// stable owner profile across one to five devices, and fail-closed account-link
/// guard/save faults before exchange.
///
/// **Validates: Requirements 1.1, 1.2, 2.1, 2.2, 2.14, 3.2, 3.3, 3.5, 3.6**
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/sync/acknowledgement_service.dart';
import 'package:forge/app/infrastructure/database/sync/pull_apply_coordinator.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/account_sync_facade.dart'
    show Result;
import 'package:forge/features/sync/application/auth/auth_ports.dart';
import 'package:forge/features/sync/application/auth/supabase_auth_state_machine.dart';
import 'package:forge/features/sync/application/bootstrap/bootstrap_ports.dart';
import 'package:forge/features/sync/application/bootstrap/command_quiescence_gate.dart';
import 'package:forge/features/sync/application/bootstrap/journal_replay_rebaser.dart';
import 'package:forge/features/sync/application/bootstrap/link_adoption_service.dart';
import 'package:forge/features/sync/application/bootstrap/supabase_auth_session_controller.dart';
import 'package:forge/features/sync/application/bootstrap/sync_bootstrap_coordinator.dart';
import 'package:forge/features/sync/application/forge_replication_manifest.dart';
import 'package:forge/features/sync/application/local_record_counter.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/application/sync_inventory.dart';
import 'package:forge/features/sync/application/sync_profile_link_holder.dart';
import 'package:forge/features/sync/application/sync_serialization.dart';
import 'package:forge/features/sync/application/sync_transport.dart';
import 'package:forge/features/sync/domain/auth/oauth_flow.dart';
import 'package:forge/features/sync/domain/auth/pkce.dart';
import 'package:forge/features/sync/domain/bootstrap/link_preview.dart';
import 'package:forge/features/sync/domain/bootstrap/local_inventory.dart';
import 'package:forge/features/sync/domain/semantic_group.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';
import 'package:forge/features/sync/domain/sync_state.dart';
import 'package:forge/features/sync/infrastructure/gotrue_auth_client.dart';
import 'package:forge/features/sync/infrastructure/provisioned_bootstrap_gateway.dart';
import 'package:forge/features/sync/infrastructure/supabase_remote_profile_gateway.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_engine.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_service.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_transport.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../helpers/fake_auth_ports.dart';
import '../helpers/helpers.dart';

const String _owner = 'owner-1';
const String _backend = 'forge-hosted-supabase';
const String _remoteProfile = 'owner-profile';

final class _OwnerProfileServer {
  _OwnerProfileServer({
    required this.recordCount,
    this.provisionedOwner = _owner,
    this.authenticatedOwner = _owner,
    this.summaryEpoch = 7,
  });

  int recordCount;
  final String provisionedOwner;
  final String authenticatedOwner;

  /// The epoch `remote_profile_summary` reports. Differing from the epoch
  /// `ensure_remote_profile` returned is exactly the shape that means the account
  /// moved under a first-device bootstrap.
  final int summaryEpoch;
  int ensureCalls = 0;
  int summaryCalls = 0;
  final Set<String> returnedProfiles = <String>{};

  Future<http.Response> handle(http.Request request) async {
    final String path = request.url.path;
    if (path == '/auth/v1/token') {
      return _json(<String, Object?>{
        'access_token': 'access-token',
        'refresh_token': 'refresh-token',
        'token_type': 'bearer',
        'expires_in': 3600,
        'user': <String, Object?>{'id': authenticatedOwner},
      });
    }
    if (path.endsWith('/rpc/ensure_remote_profile')) {
      ensureCalls += 1;
      returnedProfiles.add(_remoteProfile);
      return _json(<String, Object?>{
        'remote_profile_id': _remoteProfile,
        'owner_user_id': provisionedOwner,
        'snapshot_epoch': 7,
        'created': false,
      });
    }
    if (path.endsWith('/rpc/remote_profile_summary')) {
      summaryCalls += 1;
      return _json(<String, Object?>{
        'exists': true,
        'remote_profile_id': _remoteProfile,
        'snapshot_epoch': summaryEpoch,
        'record_count': recordCount,
      });
    }
    if (path == '/auth/v1/user') {
      return _json(<String, Object?>{
        'id': authenticatedOwner,
        'user_metadata': <String, Object?>{'name': 'Synthetic Owner'},
      });
    }
    return http.Response('{}', 404);
  }

  http.Response _json(Map<String, Object?> value) => http.Response(
    jsonEncode(value),
    200,
    headers: const <String, String>{'content-type': 'application/json'},
  );
}

final class _RecordingTransport implements SyncTransport {
  int pushes = 0;
  int pulls = 0;

  @override
  Future<PushResponse> push(PushBatch batch) async {
    pushes += 1;
    return PushResponse(
      serverEpoch: SnapshotEpoch(7),
      results: const <SemanticGroupResult>[],
    );
  }

  @override
  Future<PullPage> pull(SyncCursor cursor) async {
    pulls += 1;
    final SnapshotEpoch epoch = SnapshotEpoch(7);
    return PullPage(
      remoteProfileId: RemoteProfileId(_remoteProfile),
      epoch: epoch,
      fromSeq: cursor.serverSeq,
      toSeq: cursor.serverSeq,
      changes: const <RemoteChange>[],
      nextCursor: SyncCursor(epoch: epoch, serverSeq: cursor.serverSeq),
    );
  }
}

final class _FixedCounter implements LocalRecordCounter {
  const _FixedCounter(this.count);

  final int count;

  @override
  Future<int> countLiveRecords(ProfileId profileId) async => count;
}

final class _MemoryLinkStore implements AtomicSyncProfileLinkStore {
  _MemoryLinkStore({
    this.failReadAt,
    this.failSaveAt,
    this.pauseFirstSave = false,
  });

  final int? failReadAt;
  final int? failSaveAt;
  final bool pauseFirstSave;
  final Map<String, SyncProfileLink> _links = <String, SyncProfileLink>{};
  final Completer<void> saveEntered = Completer<void>();
  final Completer<void> releaseSave = Completer<void>();
  int readCalls = 0;
  int saveCalls = 0;

  void seed(SyncProfileLink link) {
    _links[link.localProfileId.value] = link;
  }

  @override
  Future<SyncProfileLink?> read(ProfileId localProfile) async {
    readCalls += 1;
    if (readCalls == failReadAt) {
      throw StateError('synthetic durable guard read failure');
    }
    return _links[localProfile.value];
  }

  @override
  Future<void> save(SyncProfileLink link) async {
    saveCalls += 1;
    if (pauseFirstSave && saveCalls == 1) {
      if (!saveEntered.isCompleted) {
        saveEntered.complete();
      }
      await releaseSave.future;
    }
    if (saveCalls == failSaveAt) {
      throw StateError('synthetic durable link save failure');
    }
    _links[link.localProfileId.value] = link;
  }

  @override
  Future<T> saveWithLocalActivation<T>({
    required SyncProfileLink link,
    required Future<T> Function() activate,
  }) async {
    final String key = link.localProfileId.value;
    final SyncProfileLink? before = _links[key];
    try {
      await save(link);
    } on Object {
      throw const SyncProfileLinkSaveException();
    }
    try {
      return await activate();
    } on Object {
      if (before == null) {
        _links.remove(key);
      } else {
        _links[key] = before;
      }
      rethrow;
    }
  }

  @override
  Future<void> delete(ProfileId localProfile) async {
    _links.remove(localProfile.value);
  }
}

final class _EmptyInventory implements LocalGenerationInventory {
  @override
  Future<LocalInventory> inventory(ProfileId profile) async =>
      LocalInventory(commitSeq: 0);
}

final class _DigestSource implements LocalManifestDigestSource {
  const _DigestSource();

  @override
  Future<ManifestDigest> localDigest(ProfileId profile) async =>
      ManifestDigest(protocolVersion: 2, entityCount: 0, rootHash: 'empty');
}

final class _PassingVerifier implements BootstrapManifestVerifier {
  const _PassingVerifier({this.failWith});

  /// The stable check code to fail with, or null to pass. Mirrors the real
  /// transactional verifier, which reports a code rather than prose.
  final String? failWith;

  @override
  Future<ManifestVerification> verify({
    required StagedGeneration staged,
    required LocalInventory inventory,
  }) async {
    final String? failure = failWith;
    return failure == null
        ? ManifestVerification.passed()
        : ManifestVerification.failed('synthetic $failure', code: failure);
  }
}

/// The remote row that cannot be applied locally. `habit_checkin` is replication
/// vocabulary, so it is safe to publish in a diagnostics code.
final RemoteChange _badChange = RemoteChange(
  changeId: 'change-1',
  entityType: 'habit_checkin',
  entityId: 'entity-1',
  kind: SyncOperationKind.insert,
  serverSeq: ServerSeq(1),
  serverVersion: 1,
  payload: const <String, Object?>{},
);

/// Stands in for the local constraint that rejects the row.
final class _SyntheticConstraintException implements Exception {
  const _SyntheticConstraintException();

  @override
  String toString() => '_SyntheticConstraintException: FOREIGN KEY constraint';
}

/// A recognisable stand-in for a local-storage fault raised while staging.
/// Its `toString()` leads with the type name, which is the only part the
/// diagnostics code is allowed to keep.
final class _SyntheticStorageException implements Exception {
  const _SyntheticStorageException();

  @override
  String toString() =>
      '_SyntheticStorageException: staging table unavailable (synthetic)';
}

final class _StageTracker implements StagedGenerationBuilder {
  _StageTracker({
    this.failActivation = false,
    this.buildFailure,
    this.failVerifyWith,
    this.failActivationWith,
  });

  /// Thrown from `activate()` so the coordinator wraps it into a
  /// `BootstrapException(activate, …)` — the shape a real unapplicable remote row
  /// takes at the end of a staged merge.
  final Exception? failActivationWith;

  /// Stable verify-check code the harness's verifier should fail with.
  final String? failVerifyWith;

  final bool failActivation;

  /// Thrown from [build] so the coordinator wraps it into a
  /// `BootstrapException(buildStaging, …)`, which is the shape a real
  /// local-storage fault takes during a first-device bootstrap.
  final Exception? buildFailure;
  int builds = 0;
  int activations = 0;
  int discards = 0;

  @override
  Future<StagedGeneration> build({
    required ProfileId profile,
    required int baseEpoch,
    required int watermark,
  }) async {
    builds += 1;
    final Exception? failure = buildFailure;
    if (failure != null) {
      throw failure;
    }
    return _RecordingStage(this, baseEpoch);
  }
}

final class _RecordingStage implements StagedGeneration {
  _RecordingStage(this._tracker, this.epoch);

  final _StageTracker _tracker;

  @override
  final int epoch;

  final Map<String, int> _versions = <String, int>{};
  bool _resolved = false;

  @override
  Future<int?> stagedVersionOf(String entityType, String entityId) async =>
      _versions['$entityType:$entityId'];

  @override
  Future<void> copyLocalOnly(LocalOnlyItem item) async {}

  @override
  Future<void> importReceipt(ReceiptRecord receipt) async {}

  @override
  Future<void> recordNewEpochGroup(StagedGroupDraft group) async {
    _versions['${group.entityType}:${group.entityId}'] = group.newRowVersion;
  }

  @override
  Future<void> recordDurableConflict(StagedConflictDraft conflict) async {}

  @override
  Future<void> applyPulledChange(RemoteChange change) async {
    _versions['${change.entityType}:${change.entityId}'] = change.serverVersion;
  }

  @override
  Future<void> activate() async {
    final Exception? typed = _tracker.failActivationWith;
    if (typed != null) {
      throw typed;
    }
    if (_tracker.failActivation) {
      throw StateError('synthetic activation failure');
    }
    _resolved = true;
    _tracker.activations += 1;
  }

  @override
  Future<void> discard() async {
    if (!_resolved) {
      _resolved = true;
      _tracker.discards += 1;
    }
  }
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

final class _ControllableCallbacks implements OAuthCallbackSource {
  final StreamController<Uri> _controller = StreamController<Uri>.broadcast();

  @override
  Future<Uri?> initialCallback() async => null;

  @override
  Stream<Uri> get callbacks => _controller.stream;

  void emit(Uri callback) => _controller.add(callback);

  Future<void> close() => _controller.close();
}

final class _MutableInventoryReader implements SyncInventoryReader {
  _MutableInventoryReader(this.snapshot);

  SyncConvergenceSnapshot snapshot;
  int convergenceReads = 0;

  @override
  Future<SyncInventory> readInventory(ProfileId profileId) async =>
      snapshot.inventory;

  @override
  Future<SyncConvergenceSnapshot> readConvergenceSnapshot(
    ProfileId profileId, {
    required String backend,
  }) async {
    convergenceReads += 1;
    return snapshot;
  }
}

final class _DeviceHarness {
  _DeviceHarness({
    required this.service,
    required this.profile,
    required this.linkStore,
    required this.tokenStore,
    required this.stage,
    required this.transport,
    required this.holder,
    required this.session,
    required this.ordinaryPulls,
  });

  final SupabaseSyncService service;
  final ProfileId profile;
  final _MemoryLinkStore linkStore;
  final InMemorySecureTokenStore tokenStore;
  final _StageTracker stage;
  final _RecordingTransport transport;
  final SyncProfileLinkHolder holder;
  final MutableSupabaseSyncSession session;
  final List<int> ordinaryPulls;
}

_DeviceHarness _buildDevice({
  required _OwnerProfileServer server,
  required String localProfile,
  required int localCount,
  _MemoryLinkStore? linkStore,
  InMemorySecureTokenStore? tokenStore,
  _StageTracker? stage,
  OAuthCallbackSource? callbackSource,
  SyncInventoryReader? inventoryReader,
  Future<SyncRunReport> Function()? scheduledManualSync,
}) {
  final ProfileId profile = ProfileId(localProfile);
  final _MemoryLinkStore links = linkStore ?? _MemoryLinkStore();
  final InMemorySecureTokenStore tokens =
      tokenStore ?? InMemorySecureTokenStore();
  final _StageTracker stages = stage ?? _StageTracker();
  final MockClient client = MockClient(server.handle);
  final Uri baseUrl = Uri.parse('https://synthetic.example.test');
  final GoTrueAuthClient auth = GoTrueAuthClient(
    baseUrl: baseUrl,
    anonKey: 'synthetic-anon-key',
    client: client,
  );
  final FakeClock clock = FakeClock(initialUtc: DateTime.utc(2026, 8, 6));
  final SupabaseAuthStateMachine authState = SupabaseAuthStateMachine(
    clock: clock,
    ids: FakeIdGenerator.sequential(),
    pkce: PkceFactory(
      random: FakeSecureRandomSource(),
      hasher: const RealSha256Hasher(),
    ),
    antiForgery: AntiForgeryFactory(FakeSecureRandomSource(seed: 11)),
    gateway: auth,
    store: tokens,
    deviceId: DeviceId('auth-$localProfile'),
    config: AuthFlowConfig(
      redirectUri: 'forge://auth/callback',
      allowlist: RedirectUriAllowlist(const <String>['forge://auth/callback']),
      callbackProof: OAuthCallbackProof.supabaseHostedPkce,
    ),
  );
  final MutableSupabaseSyncSession session = MutableSupabaseSyncSession();
  final SupabaseRemoteProfileGateway profileGateway =
      SupabaseRemoteProfileGateway(
        baseUrl: baseUrl,
        anonKey: 'synthetic-anon-key',
        session: session,
        client: client,
      );
  final SyncProfileLinkHolder holder = SyncProfileLinkHolder();
  final SyncIdentityTranslator identity = SyncIdentityTranslator.resolving(
    () => holder.link,
  );
  final _RecordingTransport transport = _RecordingTransport();
  final PullTranslator translator = PullTranslator(identity);
  final ProvisionedSupabaseBootstrapGateway bootstrapGateway =
      ProvisionedSupabaseBootstrapGateway(
        profileGateway: profileGateway,
        transport: transport,
        translator: translator,
      );
  final SyncBootstrapCoordinator coordinator = SyncBootstrapCoordinator(
    gate: CommandQuiescenceGate(),
    inventory: _EmptyInventory(),
    stagedBuilder: stages,
    rebaser: const JournalReplayRebaser(),
    gateway: bootstrapGateway,
    verifier: _PassingVerifier(failWith: stages.failVerifyWith),
  );
  final LinkAdoptionService adoption = LinkAdoptionService(
    coordinator: coordinator,
    gateway: bootstrapGateway,
    linkStore: links,
    localDigest: const _DigestSource(),
    auth: SupabaseAuthSessionController(authState),
  );
  final UnitOfWork unitOfWork = FakeUnitOfWork(
    repositories: const <Type, Object>{},
  );
  final SupabaseSyncEngine engine = SupabaseSyncEngine(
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
    pullTranslator: translator,
    clock: clock,
    profileId: profile,
    deviceId: DeviceId('sync-$localProfile'),
  );
  final List<int> ordinaryPulls = <int>[];
  final SupabaseSyncService service = SupabaseSyncService(
    auth: auth,
    authStateMachine: authState,
    authorizationLauncher: _NoopLauncher(),
    callbackSource: callbackSource ?? _NoCallbacks(),
    tokenStore: tokens,
    session: session,
    profileGateway: profileGateway,
    engine: engine,
    clock: clock,
    backendId: _backend,
    remoteProfileId: RemoteProfileId(profile.value),
    localProfileId: profile,
    localRecords: _FixedCounter(localCount),
    inventoryReader: inventoryReader,
    linkHolder: holder,
    linkStore: links,
    linkAdoption: adoption,
    bootstrapGateway: bootstrapGateway,
    scheduledManualSync: scheduledManualSync,
    bootstrapPull: () async {
      ordinaryPulls.add(1);
      return const PullSummary(
        pages: 1,
        appliedChanges: 0,
        bootstrapRequired: false,
      );
    },
  );
  return _DeviceHarness(
    service: service,
    profile: profile,
    linkStore: links,
    tokenStore: tokens,
    stage: stages,
    transport: transport,
    holder: holder,
    session: session,
    ordinaryPulls: ordinaryPulls,
  );
}

Future<void> _signIn(_DeviceHarness device) async {
  final Result<void> result = await device.service.signInWithPassword(
    email: 'synthetic@example.test',
    password: 'synthetic-password',
  );
  expect(result.isSuccess, isTrue);
}

void main() {
  // `_unexpectedCode` only ever classified SqliteException, so every other
  // exception reached the sync surface as a bare Dart type name. No error label
  // matches a type name, so `LinkAdoptionException` rendered as "sync hit a
  // problem it repairs itself and will try again" — false, because this failure
  // recurs on every attempt until the epochs agree. Pin the named code.
  // The measured on-device defect: the Account & Sync screen reported exactly
  // `BootstrapException` and nothing else. First-device bootstrap runs ten
  // phases, so the one fact that identifies the failure — which phase died, and
  // what it wrapped — never left the device, and the surface additionally
  // claimed the fault would repair itself. Pin phase AND wrapped cause.
  // Line 515 of the transactional verifier aborts the whole staged merge when the
  // server sends a change whose entity type this build has no typed applier for.
  // That fails on EVERY attempt — it is the shape of a permanently broken sync —
  // and it reported only `BootstrapException`, so the one fact that explains it
  // never left the device. Pin the phase AND the check.
  // The measured on-device failure. `sync.bootstrap.activate.
  // RemoteChangeApplyException` told us the phase but discarded the two facts
  // that identify the bug: WHICH entity type could not be applied, and WHICH
  // constraint rejected it. `RemoteChangeApplyException.toString()` emits only its
  // class name by design, so the cause has to be carried deliberately.
  test(
    'a failed activation names the entity type and the constraint',
    () async {
      final _OwnerProfileServer server = _OwnerProfileServer(recordCount: 8);
      final _StageTracker stage = _StageTracker(
        failActivationWith: RemoteChangeApplyException(
          change: _badChange,
          cause: _SyntheticConstraintException(),
        ),
      );
      final _DeviceHarness device = _buildDevice(
        server: server,
        localProfile: 'activate-fail',
        localCount: 5,
        stage: stage,
      );
      addTearDown(device.service.dispose);

      final Result<void> signIn = await device.service.signInWithPassword(
        email: 'synthetic@example.test',
        password: 'synthetic-password',
      );
      expect(signIn.isSuccess, isFalse);

      final String? code = device.service.status.value.currentErrorCode;
      expect(
        code,
        'sync.bootstrap.activate.RemoteChangeApplyException.habit_checkin.'
        '_SyntheticConstraintException',
        reason: 'reported $code — the phase alone cannot identify the bad row',
      );
    },
  );

  test('a failed verify names the check that tripped', () async {
    final _OwnerProfileServer server = _OwnerProfileServer(recordCount: 8);
    final _StageTracker stage = _StageTracker(
      failVerifyWith: 'missing_applier',
    );
    final _DeviceHarness device = _buildDevice(
      server: server,
      localProfile: 'verify-fail',
      localCount: 5,
      stage: stage,
    );
    addTearDown(device.service.dispose);

    final Result<void> signIn = await device.service.signInWithPassword(
      email: 'synthetic@example.test',
      password: 'synthetic-password',
    );
    expect(signIn.isSuccess, isFalse);

    final String? code = device.service.status.value.currentErrorCode;
    expect(
      code,
      'sync.bootstrap.verify.missing_applier',
      reason:
          'reported $code — the phase alone cannot explain a permanent stop',
    );
  });

  test('a bootstrap failure reports its phase and wrapped cause', () async {
    final _OwnerProfileServer server = _OwnerProfileServer(recordCount: 8);
    final _StageTracker stage = _StageTracker(
      buildFailure: const _SyntheticStorageException(),
    );
    final _DeviceHarness device = _buildDevice(
      server: server,
      localProfile: 'bootstrap-phase',
      localCount: 5,
      stage: stage,
    );
    addTearDown(device.service.dispose);

    final Result<void> signIn = await device.service.signInWithPassword(
      email: 'synthetic@example.test',
      password: 'synthetic-password',
    );
    expect(signIn.isSuccess, isFalse);

    final String? code = device.service.status.value.currentErrorCode;
    expect(
      code,
      'sync.bootstrap.buildStaging._SyntheticStorageException',
      reason: 'reported $code — a bare `BootstrapException` is the defect',
    );
  });

  test('an adoption failure is named, not leaked as a Dart type name', () async {
    final _OwnerProfileServer server = _OwnerProfileServer(
      recordCount: 8,
      // The summary disagrees with the epoch `ensure_remote_profile` returned.
      summaryEpoch: 9,
    );
    final _DeviceHarness device = _buildDevice(
      server: server,
      localProfile: 'epoch-moved',
      localCount: 5,
    );
    addTearDown(device.service.dispose);

    final Result<void> signIn = await device.service.signInWithPassword(
      email: 'synthetic@example.test',
      password: 'synthetic-password',
    );
    expect(
      signIn.isSuccess,
      isFalse,
      reason: 'an adoption that could not settle must not report success',
    );

    expect(
      device.service.status.value.currentErrorCode,
      'sync.adoption.remote_changed',
      reason:
          'reported ${device.service.status.value.currentErrorCode} — a bare '
          'Dart type name here is the defect',
    );
    final SyncProfileLink? link = await device.linkStore.read(device.profile);
    expect(
      link?.state,
      isNot(SyncLinkState.linked),
      reason: 'an incomplete adoption must not present as linked',
    );
  });

  test(
    'empty/populated combinations select pull, bind, or staged merge',
    () async {
      const List<(int, int, int, int)> cases = <(int, int, int, int)>[
        (0, 0, 1, 0),
        (0, 8, 1, 0),
        (5, 0, 0, 0),
        (5, 8, 0, 1),
      ];

      for (int index = 0; index < cases.length; index += 1) {
        final (int local, int remote, int expectedPulls, int expectedStages) =
            cases[index];
        final _OwnerProfileServer server = _OwnerProfileServer(
          recordCount: remote,
        );
        final _DeviceHarness device = _buildDevice(
          server: server,
          localProfile: 'matrix-$index',
          localCount: local,
        );
        addTearDown(device.service.dispose);

        await _signIn(device);

        final SyncProfileLink? link = await device.linkStore.read(
          device.profile,
        );
        expect(link?.localProfileId, device.profile);
        expect(link?.remoteProfileId.value, _remoteProfile);
        expect(link?.state, SyncLinkState.linked);
        expect(
          device.linkStore.saveCalls,
          2,
          reason: 'case $index performed a late or duplicate link save',
        );
        expect(device.ordinaryPulls.length, expectedPulls);
        expect(device.stage.builds, expectedStages);
        expect(device.stage.activations, expectedStages);
        expect(
          device.transport.pushes,
          0,
          reason: 'case $index uploaded first',
        );
      }
    },
  );

  test(
    'property: retries on one to five devices keep one owner profile',
    () async {
      for (int deviceCount = 1; deviceCount <= 5; deviceCount += 1) {
        final _OwnerProfileServer server = _OwnerProfileServer(recordCount: 12);
        final List<_DeviceHarness> devices = <_DeviceHarness>[];
        for (int index = 0; index < deviceCount; index += 1) {
          final _DeviceHarness device = _buildDevice(
            server: server,
            localProfile: 'device-$deviceCount-$index',
            localCount: index + 1,
          );
          devices.add(device);
          await _signIn(device);

          final int callsBeforeRetry = server.ensureCalls;
          await Future.wait<void>(<Future<void>>[
            device.service.restore(),
            device.service.restore(),
          ]);
          expect(server.ensureCalls, callsBeforeRetry + 1);
          expect(device.stage.activations, 1);
          expect(device.transport.pushes, 0);
        }

        expect(server.returnedProfiles, <String>{_remoteProfile});
        expect(server.ensureCalls, deviceCount * 2);
        expect(
          devices.fold<int>(
            0,
            (int sum, _DeviceHarness d) => sum + d.stage.builds,
          ),
          deviceCount,
        );
        for (final _DeviceHarness device in devices) {
          device.service.dispose();
        }
      }
    },
  );

  test(
    'restart reprovisions but does not activate local state twice',
    () async {
      final _OwnerProfileServer server = _OwnerProfileServer(recordCount: 4);
      final _MemoryLinkStore links = _MemoryLinkStore();
      final InMemorySecureTokenStore tokens = InMemorySecureTokenStore();
      final _StageTracker stages = _StageTracker();
      final _DeviceHarness first = _buildDevice(
        server: server,
        localProfile: 'restart-device',
        localCount: 3,
        linkStore: links,
        tokenStore: tokens,
        stage: stages,
      );
      await _signIn(first);
      first.service.dispose();

      final _DeviceHarness restarted = _buildDevice(
        server: server,
        localProfile: 'restart-device',
        localCount: 3,
        linkStore: links,
        tokenStore: tokens,
        stage: stages,
      );
      addTearDown(restarted.service.dispose);
      await restarted.service.restore();

      expect(server.ensureCalls, 2);
      expect(server.returnedProfiles, <String>{_remoteProfile});
      expect(stages.builds, 1);
      expect(stages.activations, 1);
      expect(
        (await links.read(restarted.profile))?.state,
        SyncLinkState.linked,
      );
    },
  );

  test(
    'failed atomic activation discards stage and clears every wire binding',
    () async {
      final _OwnerProfileServer server = _OwnerProfileServer(recordCount: 6);
      final _StageTracker stages = _StageTracker(failActivation: true);
      final _DeviceHarness device = _buildDevice(
        server: server,
        localProfile: 'rollback-device',
        localCount: 2,
        stage: stages,
      );
      addTearDown(device.service.dispose);

      final Result<void> result = await device.service.signInWithPassword(
        email: 'synthetic@example.test',
        password: 'synthetic-password',
      );

      expect(result.isSuccess, isFalse);
      expect(stages.activations, 0);
      expect(stages.discards, 1);
      expect(
        (await device.linkStore.read(device.profile))?.state,
        SyncLinkState.linkPreview,
      );
      expect(device.ordinaryPulls, isEmpty);
      expect(device.transport.pushes, 0);
      expect(device.holder.link, isNull);
      expect(device.session.accessToken, isNull);
      expect(device.session.remoteProfileId, isNull);
    },
  );

  test(
    'durable settlement save faults stop every branch before exchange',
    () async {
      const List<(int, int)> cases = <(int, int)>[
        (0, 0),
        (0, 8),
        (5, 0),
        (5, 8),
      ];

      for (int index = 0; index < cases.length; index += 1) {
        final (int localCount, int remoteCount) = cases[index];
        final _OwnerProfileServer server = _OwnerProfileServer(
          recordCount: remoteCount,
        );
        final _MemoryLinkStore links = _MemoryLinkStore(failSaveAt: 1);
        final _DeviceHarness device = _buildDevice(
          server: server,
          localProfile: 'save-fault-$index',
          localCount: localCount,
          linkStore: links,
        );

        final Result<void> result = await device.service.signInWithPassword(
          email: 'synthetic@example.test',
          password: 'synthetic-password',
        );

        expect(result.isSuccess, isTrue, reason: 'auth case $index');
        expect(
          device.service.status.value.linkState,
          SyncLinkState.accountChanged,
          reason: 'case $index did not enter recovery',
        );
        expect(
          device.service.status.value.currentErrorCode,
          'sync.auth.account_link_save_failed',
        );
        expect(server.ensureCalls, 1);
        expect(server.summaryCalls, 0);
        expect(links.saveCalls, 1);
        expect(device.ordinaryPulls, isEmpty);
        expect(device.stage.builds, 0);
        expect(device.stage.activations, 0);
        expect(device.transport.pushes, 0);
        expect(device.transport.pulls, 0);
        expect(device.holder.link, isNull);
        expect(device.session.accessToken, isNull);
        expect(device.session.remoteProfileId, isNull);
        expect(await device.tokenStore.readTokens(), isNull);
        device.service.dispose();
      }
    },
  );

  test(
    'final durable save faults precede pull and atomically block activation',
    () async {
      const List<(int, int)> cases = <(int, int)>[
        (0, 0),
        (0, 8),
        (5, 0),
        (5, 8),
      ];

      for (int index = 0; index < cases.length; index += 1) {
        final (int localCount, int remoteCount) = cases[index];
        final bool staged = localCount > 0 && remoteCount > 0;
        final _OwnerProfileServer server = _OwnerProfileServer(
          recordCount: remoteCount,
        );
        final _MemoryLinkStore links = _MemoryLinkStore(failSaveAt: 2);
        final _DeviceHarness device = _buildDevice(
          server: server,
          localProfile: 'final-save-fault-$index',
          localCount: localCount,
          linkStore: links,
        );

        final Result<void> result = await device.service.signInWithPassword(
          email: 'synthetic@example.test',
          password: 'synthetic-password',
        );

        expect(result.isSuccess, isTrue, reason: 'auth case $index');
        expect(
          device.service.status.value.linkState,
          SyncLinkState.accountChanged,
        );
        expect(
          device.service.status.value.currentErrorCode,
          'sync.auth.account_link_save_failed',
        );
        expect(server.ensureCalls, 1);
        expect(server.summaryCalls, staged ? 2 : 1);
        expect(links.saveCalls, 2);
        expect(
          (await links.read(device.profile))?.state,
          SyncLinkState.linkPreview,
        );
        expect(device.ordinaryPulls, isEmpty);
        expect(device.stage.builds, staged ? 1 : 0);
        expect(device.stage.activations, 0);
        expect(device.transport.pushes, 0);
        expect(device.transport.pulls, staged ? 2 : 0);
        expect(device.holder.link, isNull);
        expect(device.session.accessToken, isNull);
        expect(device.session.remoteProfileId, isNull);
        expect(await device.tokenStore.readTokens(), isNull);
        device.service.dispose();
      }
    },
  );

  test(
    'guard faults before and after provisioning perform zero exchange',
    () async {
      for (final (int failReadAt, int expectedEnsureCalls) in <(int, int)>[
        (1, 0),
        (2, 1),
      ]) {
        final _OwnerProfileServer server = _OwnerProfileServer(recordCount: 9);
        final _MemoryLinkStore links = _MemoryLinkStore(failReadAt: failReadAt);
        final _DeviceHarness device = _buildDevice(
          server: server,
          localProfile: 'read-fault-$failReadAt',
          localCount: 4,
          linkStore: links,
        );

        await device.service.signInWithPassword(
          email: 'synthetic@example.test',
          password: 'synthetic-password',
        );

        expect(
          device.service.status.value.currentErrorCode,
          'sync.auth.account_guard_unreadable',
        );
        expect(server.ensureCalls, expectedEnsureCalls);
        expect(server.summaryCalls, 0);
        expect(links.saveCalls, 0);
        expect(device.stage.builds, 0);
        expect(device.transport.pushes, 0);
        expect(device.transport.pulls, 0);
        expect(device.ordinaryPulls, isEmpty);
        expect(device.holder.link, isNull);
        device.service.dispose();
      }
    },
  );

  test(
    'wrong-account, forged-owner, and ambiguous mappings fail closed',
    () async {
      final _MemoryLinkStore wrongAccount = _MemoryLinkStore()
        ..seed(
          SyncProfileLink(
            localProfileId: ProfileId('wrong-account'),
            backend: _backend,
            ownerUserId: OwnerUserId('other-owner'),
            remoteProfileId: RemoteProfileId('other-profile'),
            state: SyncLinkState.linked,
            accountFingerprint: 'other-owner',
          ),
        );
      final _OwnerProfileServer wrongServer = _OwnerProfileServer(
        recordCount: 7,
      );
      final _DeviceHarness wrong = _buildDevice(
        server: wrongServer,
        localProfile: 'wrong-account',
        localCount: 3,
        linkStore: wrongAccount,
      );
      await wrong.service.signInWithPassword(
        email: 'synthetic@example.test',
        password: 'synthetic-password',
      );
      expect(wrongServer.ensureCalls, 0);
      expect(
        wrong.service.status.value.linkState,
        SyncLinkState.accountChanged,
      );
      expect(wrong.holder.link, isNull);
      expect(wrong.stage.builds, 0);
      expect(wrong.transport.pulls, 0);
      wrong.service.dispose();

      final _OwnerProfileServer forgedServer = _OwnerProfileServer(
        recordCount: 7,
        provisionedOwner: 'forged-owner',
      );
      final _DeviceHarness forged = _buildDevice(
        server: forgedServer,
        localProfile: 'forged-owner',
        localCount: 3,
      );
      await forged.service.signInWithPassword(
        email: 'synthetic@example.test',
        password: 'synthetic-password',
      );
      expect(forgedServer.ensureCalls, 1);
      expect(forgedServer.summaryCalls, 0);
      expect(forged.linkStore.saveCalls, 0);
      expect(
        forged.service.status.value.currentErrorCode,
        'sync.auth.provision_owner_mismatch',
      );
      expect(forged.holder.link, isNull);
      expect(forged.stage.builds, 0);
      expect(forged.transport.pulls, 0);
      forged.service.dispose();

      final _MemoryLinkStore ambiguousStore = _MemoryLinkStore()
        ..seed(
          SyncProfileLink(
            localProfileId: ProfileId('ambiguous-mapping'),
            backend: _backend,
            ownerUserId: OwnerUserId(_owner),
            remoteProfileId: RemoteProfileId('forged-profile'),
            state: SyncLinkState.linkPreview,
            accountFingerprint: _owner,
          ),
        );
      final _OwnerProfileServer ambiguousServer = _OwnerProfileServer(
        recordCount: 7,
      );
      final _DeviceHarness ambiguous = _buildDevice(
        server: ambiguousServer,
        localProfile: 'ambiguous-mapping',
        localCount: 3,
        linkStore: ambiguousStore,
      );
      await ambiguous.service.signInWithPassword(
        email: 'synthetic@example.test',
        password: 'synthetic-password',
      );
      expect(ambiguousServer.ensureCalls, 1);
      expect(ambiguousServer.summaryCalls, 0);
      expect(ambiguousStore.saveCalls, 0);
      expect(
        ambiguous.service.status.value.currentErrorCode,
        'sync.auth.account_link_ambiguous',
      );
      expect(ambiguous.holder.link, isNull);
      expect(ambiguous.stage.builds, 0);
      expect(ambiguous.transport.pulls, 0);
      ambiguous.service.dispose();
    },
  );

  test(
    'concurrent OAuth callback and restore share one failed settlement',
    () async {
      final _OwnerProfileServer server = _OwnerProfileServer(recordCount: 11);
      final _MemoryLinkStore links = _MemoryLinkStore(
        failSaveAt: 1,
        pauseFirstSave: true,
      );
      final _ControllableCallbacks callbacks = _ControllableCallbacks();
      final _DeviceHarness device = _buildDevice(
        server: server,
        localProfile: 'concurrent-settlement',
        localCount: 2,
        linkStore: links,
        callbackSource: callbacks,
      );
      addTearDown(device.service.dispose);
      addTearDown(callbacks.close);

      await device.service.restore();
      final Result<void> started = await device.service.signInWithGoogle();
      expect(started.isSuccess, isTrue);
      callbacks.emit(
        Uri.parse(
          'forge://auth/callback?code=synthetic-code&state=synthetic-state',
        ),
      );
      await links.saveEntered.future;
      final Future<void> restore = device.service.restore();
      links.releaseSave.complete();
      await restore;

      expect(server.ensureCalls, 1);
      expect(server.summaryCalls, 0);
      expect(links.saveCalls, 1);
      expect(device.stage.builds, 0);
      expect(device.transport.pushes, 0);
      expect(device.transport.pulls, 0);
      expect(device.ordinaryPulls, isEmpty);
      expect(device.holder.link, isNull);
      expect(device.session.accessToken, isNull);
      expect(device.session.remoteProfileId, isNull);
      expect(
        device.service.status.value.linkState,
        SyncLinkState.accountChanged,
      );
    },
  );

  test(
    'restart after a save fault requires reauthentication then settles once',
    () async {
      final _OwnerProfileServer server = _OwnerProfileServer(recordCount: 6);
      final _MemoryLinkStore links = _MemoryLinkStore(failSaveAt: 1);
      final InMemorySecureTokenStore tokens = InMemorySecureTokenStore();
      final _StageTracker stages = _StageTracker();
      final _DeviceHarness first = _buildDevice(
        server: server,
        localProfile: 'save-fault-restart',
        localCount: 3,
        linkStore: links,
        tokenStore: tokens,
        stage: stages,
      );
      await first.service.signInWithPassword(
        email: 'synthetic@example.test',
        password: 'synthetic-password',
      );
      expect(first.holder.link, isNull);
      expect(await tokens.readTokens(), isNull);
      expect(stages.builds, 0);
      first.service.dispose();

      final _DeviceHarness restarted = _buildDevice(
        server: server,
        localProfile: 'save-fault-restart',
        localCount: 3,
        linkStore: links,
        tokenStore: tokens,
        stage: stages,
      );
      addTearDown(restarted.service.dispose);
      await _signIn(restarted);

      expect(server.ensureCalls, 2);
      expect(server.summaryCalls, 2);
      expect(stages.builds, 1);
      expect(stages.activations, 1);
      expect(restarted.transport.pushes, 0);
      expect(
        (await links.read(restarted.profile))?.state,
        SyncLinkState.linked,
      );
    },
  );

  test('failed bookkeeping reset keeps account guard across restart', () async {
    final _OwnerProfileServer firstServer = _OwnerProfileServer(recordCount: 0);
    final _MemoryLinkStore links = _MemoryLinkStore();
    final _DeviceHarness first = _buildDevice(
      server: firstServer,
      localProfile: 'unlink-reset-fault',
      localCount: 2,
      linkStore: links,
    );
    await _signIn(first);

    final Result<void> unlinked = await first.service.unlinkAccount();

    expect(unlinked.isSuccess, isFalse);
    expect((await links.read(first.profile))?.ownerUserId.value, _owner);
    expect(first.holder.link, isNull);
    first.service.dispose();

    const String otherOwner = 'owner-2';
    final _OwnerProfileServer otherServer = _OwnerProfileServer(
      recordCount: 4,
      authenticatedOwner: otherOwner,
      provisionedOwner: otherOwner,
    );
    final _DeviceHarness restarted = _buildDevice(
      server: otherServer,
      localProfile: 'unlink-reset-fault',
      localCount: 2,
      linkStore: links,
    );
    addTearDown(restarted.service.dispose);

    await restarted.service.signInWithPassword(
      email: 'other@example.test',
      password: 'synthetic-password',
    );

    expect(otherServer.ensureCalls, 0);
    expect(restarted.stage.builds, 0);
    expect(restarted.transport.pushes, 0);
    expect(restarted.transport.pulls, 0);
    expect(restarted.holder.link, isNull);
    expect(
      restarted.service.status.value.currentErrorCode,
      'sync.auth.account_changed',
    );
    expect((await links.read(restarted.profile))?.ownerUserId.value, _owner);
  });

  test('last success requires a fresh clear durable snapshot', () async {
    final _OwnerProfileServer server = _OwnerProfileServer(recordCount: 0);
    final _MutableInventoryReader inventory = _MutableInventoryReader(
      const SyncConvergenceSnapshot(
        inventory: SyncInventory(
          entries: <SyncInventoryEntry>[
            SyncInventoryEntry(
              categoryId: 'tasks',
              label: 'Tasks',
              totalCount: 28,
              pendingCount: 0,
            ),
          ],
        ),
        facts: SyncDurableConvergenceFacts(isFresh: true),
      ),
    );
    SyncRunReport nextReport = SyncRunReport(
      pushedGroups: 0,
      acceptedGroups: 0,
      conflictGroups: 0,
      rejectedGroups: 0,
      pulledPages: 0,
      appliedChanges: 0,
      staleEpoch: false,
      deferredChanges: 14,
      reachedHead: false,
      bootstrapRequired: false,
      pullStopOutcome: PullApplyOutcome.retryableGap,
      pullFailureEvidence: PullFailureEvidence(
        backend: 'supabase',
        epoch: 7,
        firstFailedServerSequence: 15,
        entityType: 'task',
        changeId: 'synthetic-change-15',
        errorClass: 'sync.pull.missing_parent',
        attemptCount: 1,
        recoveryState: PullFailureRecoveryState.retry,
      ),
    );
    final _DeviceHarness device = _buildDevice(
      server: server,
      localProfile: 'status-device',
      localCount: 0,
      inventoryReader: inventory,
      scheduledManualSync: () async => nextReport,
    );
    addTearDown(device.service.dispose);
    await _signIn(device);

    final Result<SyncRunReport> incomplete = await device.service.syncNow();
    expect(incomplete.isSuccess, isTrue);
    expect(inventory.convergenceReads, 1);
    expect(device.service.status.value.isUpToDate, isFalse);
    expect(device.service.status.value.lastSuccessAtUtcMicros, isNull);
    expect(
      device.service.status.value.durableFacts.firstUnappliedServerSeq,
      15,
    );
    expect((await device.service.readInventory()).syncedCount, isNull);

    nextReport = SyncRunReport(
      pushedGroups: 0,
      acceptedGroups: 0,
      conflictGroups: 0,
      rejectedGroups: 0,
      pulledPages: 1,
      appliedChanges: 14,
      staleEpoch: false,
      reachedHead: true,
      bootstrapRequired: false,
    );
    final Result<SyncRunReport> complete = await device.service.syncNow();

    expect(complete.isSuccess, isTrue);
    expect(inventory.convergenceReads, 3);
    expect(device.service.status.value.isUpToDate, isTrue);
    expect(device.service.status.value.lastSuccessAtUtcMicros, isNotNull);
    expect((await device.service.readInventory()).syncedCount, 28);
  });
}
