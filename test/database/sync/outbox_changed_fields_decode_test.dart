/// The engine must be able to rebuild a wire group from a row the command bus
/// actually stored (R-SYNC-002, R-SYNC-003).
///
/// ## The defect
///
/// `outbox_mutations.changed_fields` is written as a **comma-separated string**
/// by every producer:
///
/// ```dart
/// changedFields: 'status,completed_at_utc'                 // task_command_service_drift.dart:534
/// changedFields: 'rank,parent_task_id,life_area_id'        // :467
/// changedFields: 'title,target_date'                       // goal_command_service_drift.dart:726
/// changedFields: 'deleted_at_utc'                          // deletion_service.dart:260
/// ```
///
/// and the engine read it back with a bare `jsonDecode`. `jsonDecode('rank')`
/// throws [FormatException], so **every push carrying a patch failed** — the
/// exception escaped `pushPending`, `syncNow`'s `on Object` catch turned it into
/// the error code `FormatException`, and the surface showed
/// "Linked · needs attention" with no way to act on it. Inserts were unaffected
/// (`changed_fields` is null for them), which is why sync looked partly alive.
///
/// ## Why every existing test missed it
///
/// They all build a `SyncOperation` directly from a `List<String>`, so they never
/// exercise the stored-string → wire-group decode at all. Nothing pushed a row
/// that a real command had written. These tests therefore start from a row shaped
/// exactly like the command bus writes.
///
/// **Validates: Requirements R-SYNC-002, R-SYNC-003**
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
import 'package:forge/features/sync/infrastructure/supabase_sync_engine.dart';

import '../../helpers/evidence.dart';
import '../../helpers/fake_clock.dart';
import '../schema/schema_test_database.dart';

const String _profileId = 'profile-1';
const String _remoteProfileId = 'remote-1';
const String _backend = 'supabase';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-OUTBOXDECODE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-003'),
  ],
);

/// Accepts every group and records what it was asked to send.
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
  Future<PullPage> pull(SyncCursor cursor) async =>
      throw UnimplementedError('pull is not exercised here');

  /// The single operation of the single pushed group.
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

  /// Inserts one pending outbox row shaped exactly as the command bus writes it.
  Future<void> enqueuePatch({
    required String? changedFields,
    String payload = '{"status":"done","completed_at_utc":123}',
    String opKind = 'patch',
  }) => db.customStatement(
    'INSERT INTO outbox_mutations '
    '(operation_id, profile_id, group_id, group_index, group_count, '
    'entity_type, entity_id, op_kind, changed_fields, base_row_version, '
    'base_field_versions, snapshot_epoch, payload, next_attempt_utc, state, '
    'created_at_utc, updated_at_utc) '
    'VALUES (?, ?, ?, 0, 1, ?, ?, ?, ?, ?, NULL, 0, ?, 0, ?, 0, 0)',
    <Object?>[
      'op-1',
      _profileId,
      'group-1',
      'task',
      'task-1',
      opKind,
      changedFields,
      1,
      payload,
      'pending',
    ],
  );

  group('given a patch row written by a real command service', () {
    testWithEvidence(
      _evidence('001'),
      'then a multi-field comma list is pushed as separate field names',
      () async {
        // Verbatim from task_command_service_drift.dart:534.
        await enqueuePatch(changedFields: 'status,completed_at_utc');

        final PushSummary summary = await engine.pushPending();

        // Before the fix this threw FormatException and the surface reported
        // exactly that, with nothing the user could do about it.
        expect(summary.accepted, 1);
        expect(
          transport.onlyOperation.changedFields,
          unorderedEquals(<String>['status', 'completed_at_utc']),
        );
      },
    );

    testWithEvidence(
      _evidence('002'),
      'then a single field name is pushed as one field, not dropped',
      () async {
        // Verbatim from roadmap_command_service_drift.dart:713.
        await enqueuePatch(changedFields: 'rank', payload: '{"rank":"aa"}');

        await engine.pushPending();

        // `jsonDecode('rank')` was the crash; a lenient decoder that swallowed it
        // would instead push an empty changedFields, which the server treats as
        // "no fields changed" — a silent no-op patch. So this asserts the value,
        // not merely the absence of a throw.
        expect(transport.onlyOperation.changedFields, <String>['rank']);
      },
    );

    testWithEvidence(
      _evidence('003'),
      'then the deletion service restore intent pushes as the explicit restore '
      'operation, carrying no fields at all',
      () async {
        // Verbatim from deletion_service.dart:260-262. Since task 3.15 this
        // stored shape is promoted at the push boundary to the explicit
        // `restore` kind: a revival is an operation, not a field value, and only
        // that kind may clear an accepted tombstone (bugfix clause 2.12).
        await enqueuePatch(
          changedFields: 'deleted_at_utc',
          payload: '{"deleted_at_utc":null}',
        );

        await engine.pushPending();

        expect(transport.onlyOperation.kind, SyncOperationKind.restore);
        expect(transport.onlyOperation.changedFields, isEmpty);
        expect(transport.onlyOperation.payload, isEmpty);
      },
    );

    testWithEvidence(
      _evidence('004'),
      'then an insert with no changed fields still pushes',
      () async {
        // The only shape that worked before, kept so the fix cannot regress it.
        await enqueuePatch(
          changedFields: null,
          opKind: 'insert',
          payload: '{"normalized_name":"a","display_name":"A"}',
        );

        final PushSummary summary = await engine.pushPending();

        expect(summary.accepted, 1);
        expect(transport.onlyOperation.changedFields, isEmpty);
      },
    );

    testWithEvidence(
      _evidence('005'),
      'then a JSON array is still accepted, so either shape works',
      () async {
        // No producer writes this today, but the decoder used to require it.
        // Accepting both means neither format can be reintroduced as a crash.
        await enqueuePatch(changedFields: '["status","completed_at_utc"]');

        await engine.pushPending();

        expect(
          transport.onlyOperation.changedFields,
          unorderedEquals(<String>['status', 'completed_at_utc']),
        );
      },
    );

    testWithEvidence(
      _evidence('006'),
      'then padding and empty segments are ignored rather than pushed as fields',
      () async {
        await enqueuePatch(changedFields: ' status , ,completed_at_utc,');

        await engine.pushPending();

        // An empty or whitespace field name is not a field; sending one would be
        // a protocol violation the server has to reject.
        expect(
          transport.onlyOperation.changedFields,
          unorderedEquals(<String>['status', 'completed_at_utc']),
        );
      },
    );
  });

  group('given a genuinely unreadable row', () {
    testWithEvidence(
      _evidence('007'),
      'then the report names the operation and column, not a bare '
      'FormatException',
      () async {
        await enqueuePatch(
          changedFields: 'status',
          payload: 'this is not json',
        );

        // A corrupt payload really is unpushable, but the diagnostic has to say
        // WHICH row and WHICH column. `FormatException` alone is what made this
        // class of bug take hours to locate.
        //
        // The failure is CONTAINED rather than thrown (see
        // push_failure_containment_test.dart): one unreadable row must not stop
        // every other group from syncing, so the diagnostic arrives in the report.
        final PushSummary summary = await engine.pushPending();

        expect(summary.undeliverable, hasLength(1));
        final UndeliverableGroup bad = summary.undeliverable.single;
        expect(bad.reason, contains('op-1'));
        expect(bad.reason, contains('payload'));
        expect(summary.accepted, 0);
      },
    );

    testWithEvidence(
      _evidence('008'),
      'then the decode exception itself carries the operation and column',
      () async {
        // Asserted on the type directly so the contained path above cannot start
        // reporting a vaguer message without this failing too.
        const OutboxDecodeException error = OutboxDecodeException(
          operationId: 'op-1',
          field: 'payload',
          reason: 'Unexpected character',
        );

        expect(error.operationId, 'op-1');
        expect(error.field, 'payload');
        expect(error.toString(), contains('op-1'));
        expect(error.toString(), contains('payload'));
      },
    );
  });
}
