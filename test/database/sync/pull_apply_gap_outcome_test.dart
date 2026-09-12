/// Typed pull-gap, redacted evidence, and engine-stop regressions for Tasks
/// 3.7 and 3.8.
///
/// **Validates: Requirements 1.6, 1.8, 1.12, 2.6, 2.8, 2.12, 3.3, 3.12**
library;

import 'package:drift/drift.dart' show QueryRow;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/sync/acknowledgement_service.dart';
import 'package:forge/app/infrastructure/database/sync/pull_apply_coordinator.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/forge_replication_manifest.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/application/sync_serialization.dart';
import 'package:forge/features/sync/application/sync_transport.dart';
import 'package:forge/features/sync/domain/semantic_group.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_engine.dart';

import '../../helpers/fake_clock.dart';
import '../schema/schema_test_database.dart';

const String _profileId = 'profile-gap';
const String _remoteProfileId = 'remote-gap';
const String _backend = 'supabase';

SyncIdentityTranslator _identity() => SyncIdentityTranslator(
  SyncProfileLink(
    localProfileId: ProfileId(_profileId),
    backend: _backend,
    ownerUserId: OwnerUserId('owner-gap'),
    remoteProfileId: RemoteProfileId(_remoteProfileId),
    state: SyncLinkState.linked,
  ),
);

RemoteChange _change({
  required String id,
  required int serverSeq,
  String entityType = 'child',
  Map<String, Object?> payload = const <String, Object?>{},
}) => RemoteChange(
  changeId: 'change-$id',
  entityType: entityType,
  entityId: id,
  kind: SyncOperationKind.insert,
  serverSeq: ServerSeq(serverSeq),
  serverVersion: 1,
  payload: payload,
);

final class _MissingParentApplier implements RemoteApplier {
  @override
  String get entityType => 'child';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    throw DeferredParentException(
      entityType: change.entityType,
      entityId: change.entityId,
      parentDescription: 'synthetic_parent',
    );
  }
}

final class _ParentAwareApplier implements RemoteApplier {
  bool _parentPresent = false;
  final List<String> successfulOrder = <String>[];

  @override
  String get entityType => 'node';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    final bool isParent = change.payload['role'] == 'parent';
    if (!isParent && !_parentPresent) {
      throw DeferredParentException(
        entityType: change.entityType,
        entityId: change.entityId,
        parentDescription: 'node-parent',
      );
    }
    if (isParent) {
      _parentPresent = true;
    }
    successfulOrder.add(change.entityId);
  }
}

final class _GapTransport implements SyncTransport {
  int pullCalls = 0;

  @override
  Future<PullPage> pull(SyncCursor cursor) async {
    pullCalls += 1;
    final int nextSeq = cursor.serverSeq.value + 1;
    return PullPage(
      remoteProfileId: RemoteProfileId(_remoteProfileId),
      epoch: cursor.epoch,
      fromSeq: cursor.serverSeq,
      toSeq: ServerSeq(nextSeq),
      changes: <RemoteChange>[_change(id: 'orphan', serverSeq: nextSeq)],
      nextCursor: SyncCursor(
        epoch: cursor.epoch,
        serverSeq: ServerSeq(nextSeq),
        opaqueToken: 'must-not-commit',
      ),
      hasMore: true,
    );
  }

  @override
  Future<PushResponse> push(PushBatch batch) async => PushResponse(
    serverEpoch: SnapshotEpoch.genesis,
    results: const <SemanticGroupResult>[],
  );
}

Future<int> _count(ForgeSchemaDatabase db, String table) async {
  final List<QueryRow> rows = await db
      .customSelect('SELECT COUNT(*) AS n FROM $table')
      .get();
  return rows.single.read<int>('n');
}

void main() {
  test(
    'missing parent returns retryable gap with exact opaque prior cursor',
    () async {
      final ForgeSchemaDatabase db = openSchemaDatabase();
      try {
        await insertProfile(db, id: _profileId);
        final DriftUnitOfWork unitOfWork = DriftUnitOfWork(
          db,
          activeProfileResolver: () => _profileId,
        );
        final FakeClock clock = FakeClock(initialUtc: DateTime.utc(2026, 8, 7));
        final SyncCursor previous = SyncCursor(
          epoch: SnapshotEpoch(0),
          serverSeq: ServerSeq(7),
          opaqueToken: 'opaque-prior',
        );
        final PullPage page = PullPage(
          remoteProfileId: RemoteProfileId(_remoteProfileId),
          epoch: SnapshotEpoch(0),
          fromSeq: ServerSeq(7),
          toSeq: ServerSeq(8),
          changes: <RemoteChange>[_change(id: 'orphan', serverSeq: 8)],
          nextCursor: SyncCursor(
            epoch: SnapshotEpoch(0),
            serverSeq: ServerSeq(8),
            opaqueToken: 'opaque-next',
          ),
        );
        final TranslatedPullPage translated = PullTranslator(
          _identity(),
        ).translate(page: page, cursor: previous);
        final PullApplyCoordinator coordinator = PullApplyCoordinator(
          unitOfWork: unitOfWork,
          appliers: RemoteApplierRegistry(<RemoteApplier>[
            _MissingParentApplier(),
          ]),
          clock: clock,
        );

        final PullApplyResult result = await coordinator.applyPage(
          PullApplyRequest(page: translated, backend: _backend),
        );

        expect(result.outcome, PullApplyOutcome.retryableGap);
        expect(result.appliedChangeCount, 0);
        expect(result.deferredChangeCount, 1);
        expect(result.cursor, previous);
        expect(result.cursor.opaqueToken, 'opaque-prior');
        final PullFailureEvidence evidence = result.failureEvidence!;
        expect(evidence.backend, _backend);
        expect(evidence.epoch, 0);
        expect(evidence.firstFailedServerSequence, 8);
        expect(evidence.entityType, 'child');
        expect(
          evidence.changeIdFingerprint,
          PullFailureEvidence.fingerprintChangeId('change-orphan'),
        );
        expect(evidence.errorClass, 'sync.pull.missing_parent');
        expect(evidence.attemptCount, 1);
        expect(evidence.recoveryState, PullFailureRecoveryState.retry);
        expect(await _count(db, 'applied_operations'), 0);
        expect(await _count(db, 'sync_cursors'), 0);
      } finally {
        await db.close();
      }
    },
  );

  test(
    'deferred child applies only after parent succeeds in same page',
    () async {
      final ForgeSchemaDatabase db = openSchemaDatabase();
      try {
        await insertProfile(db, id: _profileId);
        final DriftUnitOfWork unitOfWork = DriftUnitOfWork(
          db,
          activeProfileResolver: () => _profileId,
        );
        final FakeClock clock = FakeClock(initialUtc: DateTime.utc(2026, 8, 7));
        final _ParentAwareApplier applier = _ParentAwareApplier();
        final PullPage page = PullPage(
          remoteProfileId: RemoteProfileId(_remoteProfileId),
          epoch: SnapshotEpoch(0),
          fromSeq: ServerSeq(0),
          toSeq: ServerSeq(2),
          changes: <RemoteChange>[
            _change(
              id: 'child',
              serverSeq: 1,
              entityType: 'node',
              payload: const <String, Object?>{'role': 'child'},
            ),
            _change(
              id: 'parent',
              serverSeq: 2,
              entityType: 'node',
              payload: const <String, Object?>{'role': 'parent'},
            ),
          ],
          nextCursor: SyncCursor(
            epoch: SnapshotEpoch(0),
            serverSeq: ServerSeq(2),
          ),
        );
        final TranslatedPullPage translated = PullTranslator(
          _identity(),
        ).translate(page: page, cursor: SyncCursor.initial());
        final PullApplyCoordinator coordinator = PullApplyCoordinator(
          unitOfWork: unitOfWork,
          appliers: RemoteApplierRegistry(<RemoteApplier>[applier]),
          clock: clock,
        );

        final PullApplyResult result = await coordinator.applyPage(
          PullApplyRequest(page: translated, backend: _backend),
        );

        expect(result.outcome, PullApplyOutcome.applied);
        expect(result.appliedChangeCount, 2);
        expect(result.failureEvidence, isNull);
        expect(applier.successfulOrder, <String>['parent', 'child']);
        expect(await _count(db, 'applied_operations'), 2);
      } finally {
        await db.close();
      }
    },
  );

  test(
    'engine stops at retryable gap and does not count rolled-back page',
    () async {
      final ForgeSchemaDatabase db = openSchemaDatabase();
      try {
        await insertProfile(db, id: _profileId);
        final DriftUnitOfWork unitOfWork = DriftUnitOfWork(
          db,
          activeProfileResolver: () => _profileId,
        );
        final FakeClock clock = FakeClock(initialUtc: DateTime.utc(2026, 8, 7));
        final SyncIdentityTranslator identity = _identity();
        final _GapTransport transport = _GapTransport();
        final SupabaseSyncEngine engine = SupabaseSyncEngine(
          unitOfWork: unitOfWork,
          transport: transport,
          pullApply: PullApplyCoordinator(
            unitOfWork: unitOfWork,
            appliers: RemoteApplierRegistry(<RemoteApplier>[
              _MissingParentApplier(),
            ]),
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
          deviceId: DeviceId('device-gap'),
          workBudget: SyncEngineWorkBudget(
            maxPullPages: 8,
            maxPushGroups: 1,
            maxSerializedPushBytes: 1024,
          ),
          backend: _backend,
        );

        final SyncRunReport report = await engine.syncNow();

        expect(transport.pullCalls, 1);
        expect(report.pulledPages, 0);
        expect(report.appliedChanges, 0);
        expect(report.deferredChanges, 1);
        expect(report.pullStopOutcome, PullApplyOutcome.retryableGap);
        expect(report.hasRetryableGap, isTrue);
        expect(report.bootstrapRequired, isFalse);
        final PullFailureEvidence evidence = report.pullFailureEvidence!;
        expect(evidence.backend, _backend);
        expect(evidence.epoch, 0);
        expect(evidence.firstFailedServerSequence, 1);
        expect(evidence.entityType, 'child');
        expect(
          evidence.changeIdFingerprint,
          PullFailureEvidence.fingerprintChangeId('change-orphan'),
        );
        expect(evidence.errorClass, 'sync.pull.missing_parent');
        expect(evidence.attemptCount, 1);
        expect(evidence.recoveryState, PullFailureRecoveryState.retry);
        expect(await _count(db, 'applied_operations'), 0);
        // The engine records the stop durably, so a device holding an unapplied
        // page cannot later prove convergence (bugfix clauses 1.7, 2.7). That
        // write is what creates the row, so the assertion is on ordered progress
        // itself rather than on the row's absence: the cursor must still sit at
        // the pre-page position with no opaque token committed.
        final List<QueryRow> cursors = await db
            .customSelect(
              'SELECT epoch, server_seq, cursor, bootstrap_state '
              'FROM sync_cursors',
            )
            .get();
        expect(cursors, hasLength(1));
        expect(cursors.single.read<int>('epoch'), 0);
        expect(cursors.single.readNullable<int>('server_seq'), 0);
        expect(cursors.single.readNullable<String>('cursor'), isNull);
        expect(
          cursors.single.readNullable<String>('bootstrap_state'),
          isNotNull,
          reason: 'the typed stop must be recorded durably',
        );
      } finally {
        await db.close();
      }
    },
  );
}
