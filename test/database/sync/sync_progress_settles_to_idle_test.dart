/// A finished sync must report itself finished, so the progress indicator stops
/// (R-SYNC-005: sync status exposes real state, never a run that already ended).
///
/// ## The defect
///
/// The engine reported `preparing` → `pushing` → `pulling` → `finishing` and then
/// nothing. `SyncActivity.isRunning` is `phase != idle`, so after the very first
/// run the Account & Sync screen's last known state was `finishing` — and it kept
/// drawing an indeterminate "Syncing" bar forever, with the final pull message
/// ("Downloaded 1 changes…") frozen underneath it.
///
/// The visible symptom was a progress bar that looked permanently busy and
/// therefore fake: pressing "Sync now" completed quickly and left the surface in
/// the identical stuck state, because the run had never reported an end.
///
/// **Validates: Requirements R-SYNC-005**
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/sync/acknowledgement_service.dart';
import 'package:forge/app/infrastructure/database/sync/pull_apply_coordinator.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/forge_replication_manifest.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/application/sync_serialization.dart';
import 'package:forge/features/sync/application/sync_transport.dart';
import 'package:forge/features/sync/domain/semantic_group.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';
import 'package:forge/features/sync/domain/sync_state.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_engine.dart';

import '../../helpers/fake_clock.dart';
import '../schema/schema_test_database.dart';

const String _profileId = 'profile-1';
const String _remoteProfileId = 'remote-1';
const String _backend = 'supabase';

final class _QuietTransport implements SyncTransport {
  _QuietTransport({this.failPull = false});

  final bool failPull;

  @override
  Future<PushResponse> push(PushBatch batch) async => PushResponse(
    serverEpoch: SnapshotEpoch.genesis,
    results: <SemanticGroupResult>[
      for (final SemanticGroup group in batch.groups)
        SemanticGroupResult(
          groupId: group.groupId,
          outcome: SemanticGroupOutcome.accepted,
        ),
    ],
  );

  @override
  Future<PullPage> pull(SyncCursor cursor) async {
    if (failPull) {
      throw const _SyntheticNetworkFailure();
    }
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

final class _SyntheticNetworkFailure implements Exception {
  const _SyntheticNetworkFailure();
}

void main() {
  late ForgeSchemaDatabase db;
  late List<SyncActivity> reported;

  SupabaseSyncEngine buildEngine({bool failPull = false}) {
    final DriftUnitOfWork unitOfWork = DriftUnitOfWork(
      db,
      activeProfileResolver: () => _profileId,
    );
    final FakeClock clock = FakeClock(initialUtc: DateTime.utc(2026, 8, 10));
    final SyncIdentityTranslator identity = SyncIdentityTranslator(
      SyncProfileLink(
        localProfileId: ProfileId(_profileId),
        backend: _backend,
        ownerUserId: OwnerUserId('owner-1'),
        remoteProfileId: RemoteProfileId(_remoteProfileId),
        state: SyncLinkState.linked,
      ),
    );
    return SupabaseSyncEngine(
      unitOfWork: unitOfWork,
      transport: _QuietTransport(failPull: failPull),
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
      onProgress: reported.add,
    );
  }

  setUp(() async {
    db = openSchemaDatabase();
    await insertProfile(db, id: _profileId);
    reported = <SyncActivity>[];
  });

  tearDown(() => db.close());

  test('a completed syncNow leaves the surface idle', () async {
    await buildEngine().syncNow();

    expect(reported, isNotEmpty, reason: 'the run reported no progress at all');
    expect(
      reported.last.phase,
      SyncPhase.idle,
      reason:
          'ending on ${reported.last.phase} keeps SyncActivity.isRunning true, '
          'so the UI shows an indeterminate "Syncing" bar forever',
    );
    expect(reported.last.isRunning, isFalse);
  });

  test('a failed syncNow still leaves the surface idle', () async {
    await expectLater(
      buildEngine(failPull: true).syncNow(),
      throwsA(isA<Exception>()),
    );

    expect(
      reported.last.phase,
      SyncPhase.idle,
      reason: 'a spinner that never stops is worst on the failure path',
    );
  });

  test('push-only and pull-only entry points also settle to idle', () async {
    await buildEngine().pushPending();
    expect(reported.last.phase, SyncPhase.idle);

    reported.clear();
    await buildEngine().pullToHead();
    expect(reported.last.phase, SyncPhase.idle);
  });
}
