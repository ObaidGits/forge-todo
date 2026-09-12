/// A preserved collision may only be settled once its durable, pullable
/// conflict artifact exists (task 3.13; R-SYNC-004, R-SYNC-003, R-GEN-005,
/// NFR-REL-002, NFR-REL-004).
///
/// ## The defect
///
/// `pushPending` acknowledged every `conflict` outcome unconditionally, moving
/// the group to `terminal_conflict` in the outbox and the journal. A response
/// that reported a collision *without* naming the artifact therefore discarded
/// the user's losing value: the group was settled, so it was never retried, and
/// no artifact existed anywhere to recover the value from. The reference SQL
/// backend always names the artifact — but the client trusted an unproven claim
/// from a compatible/forged backend, and a lost value is unrecoverable.
///
/// ## What is asserted
///
/// A named artifact still settles the group exactly as before (preservation). An
/// unproven collision settles nothing: the group returns to `pending`, the run
/// reports it under a stable redacted classification, a retry re-sends the same
/// idempotent group, and once the artifact is named the group settles.
///
/// **Validates: Requirements 1.11, 1.12, 2.11, 2.12, 3.3, 3.12**
/// **Validates: Requirements R-GEN-005, R-SYNC-003, R-SYNC-004, NFR-REL-002**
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
  evidenceId: EvidenceId('TEST-SYNC-ACKARTIFACT-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.8'),
  requirements: <RequirementId>[
    RequirementId('R-GEN-005'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-SYNC-004'),
    RequirementId('NFR-REL-002'),
  ],
);

/// Answers every pushed group with a configurable conflict outcome.
final class _ConflictTransport implements SyncTransport {
  /// The artifact id the server claims for the preserved collision. Null models
  /// a backend that reports a collision it cannot prove is recoverable.
  String? artifactId;
  int pushCount = 0;

  @override
  Future<PushResponse> push(PushBatch batch) async {
    pushCount += 1;
    return PushResponse(
      serverEpoch: SnapshotEpoch.genesis,
      results: <SemanticGroupResult>[
        for (final SemanticGroup group in batch.groups)
          SemanticGroupResult(
            groupId: group.groupId,
            outcome: SemanticGroupOutcome.conflict,
            conflictArtifactId: artifactId,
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
}

void main() {
  late ForgeSchemaDatabase db;
  late DriftUnitOfWork unitOfWork;
  late _ConflictTransport transport;
  late SupabaseSyncEngine engine;

  setUp(() async {
    db = openSchemaDatabase();
    await insertProfile(db, id: _profileId);
    unitOfWork = DriftUnitOfWork(db, activeProfileResolver: () => _profileId);
    final FakeClock clock = FakeClock(initialUtc: DateTime.utc(2026, 8, 5));
    transport = _ConflictTransport();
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

  Future<void> enqueue(String groupId) async {
    await db.customStatement(
      'INSERT INTO outbox_mutations '
      '(operation_id, profile_id, group_id, group_index, group_count, '
      'entity_type, entity_id, op_kind, changed_fields, base_row_version, '
      'base_field_versions, snapshot_epoch, payload, next_attempt_utc, state, '
      "created_at_utc, updated_at_utc) "
      "VALUES (?, ?, ?, 0, 1, 'tag', ?, 'patch', 'display_name', NULL, NULL, 0, "
      "?, 0, 'pending', 0, 0)",
      <Object?>[
        'op-$groupId',
        _profileId,
        groupId,
        'entity-$groupId',
        '{"display_name":"Local edit"}',
      ],
    );
    await db.customStatement(
      'INSERT INTO pending_command_journal '
      '(profile_id, command_id, command_type, schema_version, '
      'canonical_payload, original_result_code, original_payload_version, '
      'base_versions, commit_seq, sync_group_id, state, acknowledged_at_utc, '
      'retained_until_utc, created_at_utc) '
      "VALUES (?, ?, 'tag.update', 1, '{}', 'ok', 1, NULL, 1, ?, 'pending', "
      'NULL, NULL, 0)',
      <Object?>[_profileId, 'cmd-$groupId', groupId],
    );
  }

  Future<String> outboxState(String groupId) async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT state FROM outbox_mutations WHERE group_id = ?',
          variables: <Variable<Object>>[Variable<String>(groupId)],
        )
        .get();
    return rows.single.read<String>('state');
  }

  Future<String> journalState(String groupId) async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT state FROM pending_command_journal WHERE sync_group_id = ?',
          variables: <Variable<Object>>[Variable<String>(groupId)],
        )
        .get();
    return rows.single.read<String>('state');
  }

  group('given a preserved collision that names its durable artifact', () {
    testWithEvidence(
      _evidence('PROVEN-SETTLES'),
      'then the group settles as a terminal conflict exactly as before',
      () async {
        transport.artifactId = 'artifact-1';
        await enqueue('g-proven');

        final PushSummary summary = await engine.pushPending();

        expect(summary.conflict, 1);
        expect(summary.undeliverable, isEmpty);
        expect(await outboxState('g-proven'), 'terminal_conflict');
        expect(await journalState('g-proven'), 'terminal_conflict');
      },
    );
  });

  group('given a preserved collision with no durable artifact', () {
    testWithEvidence(
      _evidence('UNPROVEN-BLOCKS-ACK'),
      'then nothing is settled and the group returns to pending so its losing '
      'value stays recoverable',
      () async {
        transport.artifactId = null;
        await enqueue('g-unproven');

        final PushSummary summary = await engine.pushPending();

        expect(summary.conflict, 0);
        expect(await outboxState('g-unproven'), 'pending');
        expect(await journalState('g-unproven'), 'pending');
      },
    );

    testWithEvidence(
      _evidence('UNPROVEN-REPORTED'),
      'then the run reports it under a stable redacted classification',
      () async {
        transport.artifactId = null;
        await enqueue('g-unproven');

        final PushSummary summary = await engine.pushPending();

        expect(summary.undeliverable, hasLength(1));
        final UndeliverableGroup reported = summary.undeliverable.single;
        expect(reported.groupId, 'g-unproven');
        expect(
          reported.classification,
          UndeliverableGroupClassification.conflictArtifactMissing,
        );
        expect(reported.reason, 'conflict_without_durable_artifact');
        expect(reported.entityTypes, <String>{'tag'});
      },
    );

    testWithEvidence(
      _evidence('RETRY-CONVERGES'),
      'then the same idempotent group is re-sent and settles once the artifact '
      'is named',
      () async {
        transport.artifactId = null;
        await enqueue('g-retry');
        await engine.pushPending();
        expect(await outboxState('g-retry'), 'pending');

        transport.artifactId = 'artifact-2';
        final PushSummary retry = await engine.pushPending();

        expect(transport.pushCount, 2);
        expect(retry.conflict, 1);
        expect(retry.undeliverable, isEmpty);
        expect(await outboxState('g-retry'), 'terminal_conflict');
        expect(await journalState('g-retry'), 'terminal_conflict');
      },
    );

    testWithEvidence(
      _evidence('BLANK-ID-IS-NOT-PROOF'),
      'then a blank artifact id is treated as no proof at all',
      () async {
        transport.artifactId = '   ';
        await enqueue('g-blank');

        final PushSummary summary = await engine.pushPending();

        expect(summary.conflict, 0);
        expect(summary.undeliverable, hasLength(1));
        expect(await outboxState('g-blank'), 'pending');
      },
    );
  });
}
