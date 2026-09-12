/// A whole-row patch must be pushable, and no serialization failure may wedge
/// the push (R-SYNC-002, R-SYNC-003, NFR-REL-002).
///
/// ## The defect
///
/// `SyncOperation` rejects a patch whose changed-field list is empty
/// (`semantic_group.dart:47`, "A patch must change at least one field"). Four
/// producers — the most-used edit paths in the app — emit exactly that:
///
///  * `task_command_service_drift.dart:370` (updateTask)
///  * `note_command_service_drift.dart:352` (updateNote)
///  * `goal_command_service_drift.dart:441` (updateGoal)
///  * `roadmap_command_service_drift.dart:565` (updateRoadmap)
///
/// They enqueue `opKind: 'patch'` with the full row payload and no
/// `changed_fields` at all, because a whole-row update has no shortlist. Every one
/// of those edits therefore raised `ArgumentError` at serialization time.
///
/// ## The second, worse defect
///
/// The push loop already had containment for undeliverable rows, but it listed the
/// two exception types then known. `ArgumentError` was not one of them, so it
/// escaped and stopped the entire push — the exact failure the containment was
/// added to prevent. Enumerating exception types at a boundary that wraps code it
/// does not own was the wrong shape; it now catches broadly.
///
/// **Validates: Requirements R-SYNC-002, R-SYNC-003, NFR-REL-002**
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
import 'package:forge/features/sync/domain/semantic_group.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_engine.dart';

import '../../helpers/evidence.dart';
import '../../helpers/fake_clock.dart';
import '../schema/schema_test_database.dart';

const String _profileId = 'profile-1';
const String _remoteProfileId = 'remote-1';
const String _backend = 'supabase';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-WHOLEROWPATCH-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-003'),
    RequirementId('NFR-REL-002'),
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

  Set<String> get pushedGroupIds => batches
      .expand((PushBatch b) => b.groups)
      .map((SemanticGroup g) => g.groupId)
      .toSet();

  SyncOperation get onlyOperation =>
      batches.single.groups.single.operations.single;
}

void main() {
  late ForgeSchemaDatabase db;
  late DriftUnitOfWork unitOfWork;
  late FakeClock clock;
  late _RecordingTransport transport;
  late SupabaseSyncEngine engine;

  setUp(() async {
    db = openSchemaDatabase();
    await insertProfile(db, id: _profileId);
    unitOfWork = DriftUnitOfWork(db, activeProfileResolver: () => _profileId);
    clock = FakeClock(initialUtc: DateTime.utc(2026, 8, 4));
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
  });

  tearDown(() => db.close());

  /// Enqueues one pending outbox row, shaped exactly as a producer writes it.
  Future<void> enqueue({
    required String groupId,
    required String opKind,
    String entityType = 'task',
    String? changedFields,
    String payload =
        '{"id":"task-1","title":"Renamed","status":"open",'
        '"priority":"high","rank":"a0"}',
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
      'task-1',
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

  group('a whole-row patch with no declared changed fields', () {
    testWithEvidence(
      _evidence('001'),
      'then it pushes instead of raising ArgumentError',
      () async {
        // Exactly what updateTask enqueues.
        await enqueue(groupId: 'g1', opKind: 'patch');

        final PushSummary summary = await engine.pushPending();

        // Before the fix this threw ArgumentError out of pushPending and the
        // surface showed the word "ArgumentError".
        expect(summary.accepted, 1);
        expect(summary.undeliverable, isEmpty);
        expect(await stateOf('g1'), 'acknowledged');
      },
    );

    testWithEvidence(
      _evidence('002'),
      'then the changed fields are derived from the payload keys',
      () async {
        await enqueue(groupId: 'g1', opKind: 'patch');

        await engine.pushPending();

        // A whole-row patch changed every field it carries. Deriving is not a
        // guess — the payload IS the new row.
        expect(
          transport.onlyOperation.changedFields,
          unorderedEquals(<String>['title', 'status', 'priority', 'rank']),
        );
      },
    );

    testWithEvidence(
      _evidence('003'),
      'then the identity field is not reported as a changed field',
      () async {
        await enqueue(groupId: 'g1', opKind: 'patch');

        await engine.pushPending();

        // `id` is what the operation addresses, not something it changed. Sending
        // it would tell the server the primary key was edited.
        expect(transport.onlyOperation.changedFields, isNot(contains('id')));
      },
    );

    testWithEvidence(
      _evidence('004'),
      'then the derived list is sorted so two devices agree byte for byte',
      () async {
        await enqueue(groupId: 'g1', opKind: 'patch');

        await engine.pushPending();

        final List<String> fields = transport.onlyOperation.changedFields;
        expect(fields, orderedEquals(List<String>.of(fields)..sort()));
      },
    );

    testWithEvidence(
      _evidence('005'),
      'then a declared changed-field list is still honoured, not overwritten',
      () async {
        // The other producers DO declare fields; deriving must not replace them.
        await enqueue(
          groupId: 'g1',
          opKind: 'patch',
          changedFields: 'status,completed_at_utc',
          payload:
              '{"id":"task-1","title":"T","status":"completed",'
              '"completed_at_utc":5,"rank":"a0"}',
        );

        await engine.pushPending();

        expect(
          transport.onlyOperation.changedFields,
          unorderedEquals(<String>['status', 'completed_at_utc']),
        );
      },
    );

    testWithEvidence(
      _evidence('006'),
      'then an insert is unaffected and still carries no changed fields',
      () async {
        await enqueue(groupId: 'g1', opKind: 'insert');

        await engine.pushPending();

        // Only a patch needs a field list; an insert carries the whole row by
        // definition.
        expect(transport.onlyOperation.changedFields, isEmpty);
      },
    );

    testWithEvidence(
      _evidence('007'),
      'then a patch whose payload is only an id is contained, not fatal',
      () async {
        // Nothing to derive: the payload changed no field. This genuinely cannot
        // be serialized, so it must be reported and skipped — never allowed to
        // stop the run.
        await enqueue(
          groupId: 'g-empty',
          opKind: 'patch',
          payload: '{"id":"task-1"}',
        );
        await enqueue(groupId: 'g-good', opKind: 'insert');

        final PushSummary summary = await engine.pushPending();

        expect(transport.pushedGroupIds, <String>{'g-good'});
        expect(summary.undeliverable.single.groupId, 'g-empty');
        // Kept queued: it is the user's data and it has not been delivered.
        expect(await stateOf('g-empty'), 'pending');
      },
    );
  });

  group('containment is not limited to a list of known exception types', () {
    testWithEvidence(
      _evidence('008'),
      'then an ArgumentError from serialization does not stop other groups',
      () async {
        // A patch whose payload carries only the identity leaves nothing to
        // derive, so `SyncOperation` raises ArgumentError — a DIFFERENT source
        // from the manifest and decode failures the boundary used to enumerate.
        //
        // Groups on both sides prove the failure is contained rather than merely
        // survived: the run continues past it, and it did not consume the ones
        // queued before it either.
        await enqueue(groupId: 'g-good-1', opKind: 'insert');
        await enqueue(
          groupId: 'g-bad',
          opKind: 'patch',
          payload: '{"id":"task-1"}',
        );
        await enqueue(groupId: 'g-good-2', opKind: 'insert');

        final PushSummary summary = await engine.pushPending();

        expect(transport.pushedGroupIds, <String>{'g-good-1', 'g-good-2'});
        expect(summary.accepted, 2);
        expect(summary.undeliverable.single.groupId, 'g-bad');
        // The diagnostic has to name the entity type, or the report is unactionable.
        expect(summary.undeliverable.single.entityTypes, <String>{'task'});
      },
    );

    testWithEvidence(
      _evidence('009'),
      'then syncNow still reaches the pull half',
      () async {
        await enqueue(
          groupId: 'g-bad',
          opKind: 'patch',
          payload: '{"id":"task-1"}',
        );

        final SyncRunReport report = await engine.syncNow();

        // An unserializable local row used to abort the run before pull, so it
        // also blocked every inbound change.
        expect(report.hasUndeliverable, isTrue);
        expect(report.pulledPages, greaterThan(0));
      },
    );
  });
}
