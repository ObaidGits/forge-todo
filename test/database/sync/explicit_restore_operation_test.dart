/// A restore is an explicit operation, not a field patch that happens to clear
/// the local deletion marker (task 3.15; bugfix clauses 1.9, 2.9, 2.12, 3.11;
/// R-SYNC-002, R-SYNC-003, R-SYNC-004, R-GEN-003, NFR-REL-002, NFR-REL-003).
///
/// ## The generated counterexample
///
/// The replication matrix (task 3.14) reported `operation_valid_restore` as a gap
/// for `workout_template`, `workout_session`, `body_measurement`, and
/// `water_event`: all four are in the `TrashRegistry`, so restore is a real user
/// operation, but all four declare `deleted_at_utc` as manifest **local-only**
/// (R-FIT-002/R-FIT-003, task 12.1 — a replicated delete is a tombstone
/// operation, not a mirrored column). The deletion kernel enqueues a restore as
/// `op_kind = patch`, `changed_fields = deleted_at_utc`, payload
/// `{"deleted_at_utc": null}`, so the manifest projection emptied both the
/// payload and the changed-field list and no valid wire patch could form at all.
///
/// The first test below is that counterexample, still true: a patch-shaped
/// restore for such an entity cannot be serialized.
///
/// ## The correction
///
/// The stored intent is promoted at the push boundary to the explicit
/// [SyncOperationKind.restore] operation, which carries no field values. The
/// server clears a tombstone for that kind and for nothing else, so the same
/// operation both replicates a restore for a local-only marker and satisfies
/// clause 2.12 ("only an explicit valid restore may revive an accepted
/// tombstone"). The server half is asserted database-free in
/// test/sync/server_tombstone_authority_test.dart; hosted verification is
/// BLOCKED on this host (tasks 3.17/3.18).
///
/// **Validates: Requirements 1.9, 2.9, 2.12, 3.11**
/// **Validates: Requirements R-GEN-003, R-SYNC-002, R-SYNC-003, R-SYNC-004**
library;

import 'package:drift/drift.dart' show QueryRow, Variable;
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
import 'package:forge/features/sync/domain/replication_manifest.dart'
    as manifest_domain;
import 'package:forge/features/sync/domain/semantic_group.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';
import 'package:forge/features/sync/domain/sync_restore_intent.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_engine.dart';

import '../../helpers/evidence.dart';
import '../../helpers/fake_clock.dart';
import '../schema/schema_test_database.dart';

const String _profileId = 'profile-1';
const String _remoteProfileId = 'remote-1';
const String _backend = 'supabase';

/// A trashable entity whose `deleted_at_utc` is manifest local-only: the cell
/// the matrix reported as a gap.
const String _localMarkerEntity = 'workout_template';

/// A trashable entity whose marker replicates: the cell that used to "work" only
/// because the receiving applier cleared the marker on any upsert.
const String _replicatedMarkerEntity = 'life_area';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-EXPLICITRESTORE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('3.15'),
  requirements: <RequirementId>[
    RequirementId('R-GEN-003'),
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-SYNC-004'),
    RequirementId('NFR-REL-003'),
  ],
);

final class _RecordingTransport implements SyncTransport {
  final List<PushBatch> batches = <PushBatch>[];

  @override
  Future<PushResponse> push(PushBatch batch) async {
    batches.add(batch);
    return PushResponse(
      serverEpoch: SnapshotEpoch.genesis,
      results: <SemanticGroupResult>[
        for (final SemanticGroup group in batch.groups)
          SemanticGroupResult(
            groupId: group.groupId,
            outcome: SemanticGroupOutcome.accepted,
          ),
      ],
    );
  }

  @override
  Future<PullPage> pull(SyncCursor cursor) async => PullPage(
    remoteProfileId: RemoteProfileId(_remoteProfileId),
    epoch: cursor.epoch,
    fromSeq: cursor.serverSeq,
    toSeq: cursor.serverSeq,
    changes: const <RemoteChange>[],
    nextCursor: cursor,
  );

  SyncOperation get onlyOperation =>
      batches.single.groups.single.operations.single;
}

void main() {
  late ForgeSchemaDatabase db;
  late DriftUnitOfWork unitOfWork;
  late FakeClock clock;
  late _RecordingTransport transport;
  late SupabaseSyncEngine engine;
  late PushEnvelopeBuilder envelopeBuilder;

  setUp(() async {
    db = openSchemaDatabase();
    await insertProfile(db, id: _profileId);
    unitOfWork = DriftUnitOfWork(db, activeProfileResolver: () => _profileId);
    clock = FakeClock(initialUtc: DateTime.utc(2026, 8, 5));
    transport = _RecordingTransport();
    final SyncIdentityTranslator identity = SyncIdentityTranslator(
      SyncProfileLink(
        localProfileId: ProfileId(_profileId),
        backend: _backend,
        ownerUserId: OwnerUserId('owner-1'),
        remoteProfileId: RemoteProfileId(_remoteProfileId),
        state: SyncLinkState.linked,
      ),
    );
    envelopeBuilder = PushEnvelopeBuilder(
      translator: identity,
      manifest: buildForgeReplicationManifestV1(),
    );
    engine = SupabaseSyncEngine(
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
      envelopeBuilder: envelopeBuilder,
      pullTranslator: PullTranslator(identity),
      clock: clock,
      profileId: ProfileId(_profileId),
      deviceId: DeviceId('device-1'),
      backend: _backend,
    );
  });

  tearDown(() => db.close());

  /// Enqueues one pending outbox row exactly as the deletion kernel writes it.
  Future<void> enqueue({
    required String groupId,
    required String entityType,
    String opKind = 'patch',
    String? changedFields = kSyncDeletionField,
    String payload = '{"deleted_at_utc":null}',
  }) => db.customStatement(
    'INSERT INTO outbox_mutations '
    '(operation_id, profile_id, group_id, group_index, group_count, '
    'entity_type, entity_id, op_kind, changed_fields, base_row_version, '
    'base_field_versions, snapshot_epoch, payload, next_attempt_utc, state, '
    'created_at_utc, updated_at_utc) '
    "VALUES (?, ?, ?, 0, 1, ?, ?, ?, ?, 3, NULL, 0, ?, 0, 'pending', 0, 0)",
    <Object?>[
      'op-$groupId',
      _profileId,
      groupId,
      entityType,
      '$entityType-1',
      opKind,
      changedFields,
      payload,
    ],
  );

  Future<String> stateOf(String groupId) async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT state FROM outbox_mutations WHERE group_id = ?',
          variables: <Variable<Object>>[Variable<String>(groupId)],
        )
        .get();
    return rows.single.read<String>('state');
  }

  group(
    'the generated counterexample: a restore expressed as a field patch',
    () {
      testWithEvidence(
        _evidence('COUNTEREXAMPLE-EMPTY-PROJECTION'),
        'cannot form a wire operation for an entity whose deletion marker is '
        'manifest local-only',
        () {
          final manifest_domain.ReplicationManifest manifest =
              buildForgeReplicationManifestV1();
          // The generated fact behind the matrix gap.
          expect(
            manifest.classOf(_localMarkerEntity, kSyncDeletionField),
            manifest_domain.ReplicationClass.localOnly,
          );
          expect(
            manifest.project(_localMarkerEntity, const <String, Object?>{
              kSyncDeletionField: null,
            }),
            isEmpty,
            reason:
                'the restore payload projects to nothing, so a patch carries no '
                'intent at all',
          );
          // Serializing it as a patch therefore fails outright: a patch must
          // change at least one field, and the projection left none.
          expect(
            () => envelopeBuilder.build(
              localProfileId: ProfileId(_profileId),
              deviceId: 'device-1',
              epoch: SnapshotEpoch.genesis,
              groups: <SemanticGroup>[
                SemanticGroup(
                  groupId: 'g-counterexample',
                  snapshotEpoch: 0,
                  operations: <SyncOperation>[
                    SyncOperation(
                      operationId: 'op-counterexample',
                      index: 0,
                      entityType: _localMarkerEntity,
                      entityId: 'workout_template-1',
                      kind: SyncOperationKind.patch,
                      changedFields: const <String>[kSyncDeletionField],
                      payload: const <String, Object?>{
                        kSyncDeletionField: null,
                      },
                    ),
                  ],
                ),
              ],
            ),
            throwsA(isA<ArgumentError>()),
          );
        },
      );
    },
  );

  group('the stored restore intent is promoted to the explicit operation', () {
    testWithEvidence(
      _evidence('PROMOTED-LOCAL-MARKER'),
      'so a restore replicates even when the deletion marker never leaves the '
      'device',
      () async {
        await enqueue(groupId: 'g1', entityType: _localMarkerEntity);

        final PushSummary summary = await engine.pushPending();

        expect(summary.accepted, 1);
        expect(summary.undeliverable, isEmpty);
        expect(await stateOf('g1'), 'acknowledged');
        final SyncOperation pushed = transport.onlyOperation;
        expect(pushed.kind, SyncOperationKind.restore);
        expect(pushed.kind.wire, 'restore');
        // No field values: the operation changes the tombstone, nothing else.
        expect(pushed.payload, isEmpty);
        expect(pushed.changedFields, isEmpty);
      },
    );

    testWithEvidence(
      _evidence('PROMOTED-REPLICATED-MARKER'),
      'and an entity whose marker does replicate takes the same explicit path',
      () async {
        await enqueue(groupId: 'g1', entityType: _replicatedMarkerEntity);

        await engine.pushPending();

        // One shape for every trashable entity: the receiving side never has to
        // infer a revival from a field value.
        expect(transport.onlyOperation.kind, SyncOperationKind.restore);
        expect(transport.onlyOperation.payload, isEmpty);
      },
    );

    testWithEvidence(
      _evidence('ORDINARY-PATCH-NOT-PROMOTED'),
      'while an ordinary edit that merely mentions the marker stays a patch',
      () async {
        // A patch that clears the marker alongside real field values is an edit,
        // not an explicit restore, and must not be able to revive anything.
        await enqueue(
          groupId: 'g1',
          entityType: _replicatedMarkerEntity,
          changedFields: 'deleted_at_utc,name',
          payload: '{"deleted_at_utc":null,"name":"Renamed"}',
        );

        await engine.pushPending();

        expect(transport.onlyOperation.kind, SyncOperationKind.patch);
        expect(
          transport.onlyOperation.changedFields,
          containsAll(<String>['deleted_at_utc', 'name']),
        );
      },
    );

    testWithEvidence(
      _evidence('DELETE-STAYS-DELETE'),
      'and the kernel tombstone operation is untouched',
      () async {
        await enqueue(
          groupId: 'g1',
          entityType: _replicatedMarkerEntity,
          opKind: 'delete',
          changedFields: null,
          payload: '{"deleted_at_utc":1730000000000000}',
        );

        await engine.pushPending();

        expect(transport.onlyOperation.kind, SyncOperationKind.delete);
      },
    );
  });

  group('the shared predicate', () {
    testWithEvidence(
      _evidence('PREDICATE-STRICT'),
      'matches the kernel intent and rejects every near miss',
      () {
        bool matches({
          String opKind = 'patch',
          List<String> changedFields = const <String>[kSyncDeletionField],
          Map<String, Object?> payload = const <String, Object?>{
            kSyncDeletionField: null,
          },
        }) => SyncRestoreIntent.isExplicitRestore(
          opKind: opKind,
          changedFields: changedFields,
          payload: payload,
        );

        expect(matches(), isTrue);
        // An identity echo is allowed; a real field value is not.
        expect(
          matches(
            payload: const <String, Object?>{
              'id': 'life_area-1',
              kSyncDeletionField: null,
            },
          ),
          isTrue,
        );
        expect(
          matches(
            changedFields: const <String>[kSyncDeletionField, 'name'],
            payload: const <String, Object?>{
              kSyncDeletionField: null,
              'name': 'Renamed',
            },
          ),
          isFalse,
        );
        // Setting the marker is a delete-shaped intent, not a revival.
        expect(
          matches(
            payload: const <String, Object?>{kSyncDeletionField: 1730000000},
          ),
          isFalse,
        );
        expect(matches(opKind: 'insert'), isFalse);
        expect(matches(opKind: 'delete'), isFalse);
        expect(matches(changedFields: const <String>[]), isFalse);
      },
    );

    testWithEvidence(
      _evidence('WIRE-ROUND-TRIP'),
      'and the explicit kind round-trips on the wire',
      () {
        expect(
          SyncOperationKind.fromWire('restore'),
          SyncOperationKind.restore,
        );
        expect(SyncOperationKind.restore.wire, 'restore');
      },
    );
  });
}
