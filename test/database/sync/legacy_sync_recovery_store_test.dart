/// Transactional persistence coverage for legacy stranded-row recovery.
///
/// **Validates: Requirements 1.13, 2.13, 3.3, 3.12**
/// **Validates: Requirements R-GEN-003, R-GEN-005, R-SYNC-003,
/// R-SYNC-004, R-SYNC-006, R-SYNC-008, NFR-MAIN-004, NFR-REL-002,
/// NFR-REL-003, NFR-REL-004**
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/app/infrastructure/database/repositories/sync_write_repositories.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/sync/application/legacy_sync_recovery.dart';
import 'package:forge/features/sync/domain/conflict/conflict_artifact.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';
import 'package:forge/features/sync/infrastructure/legacy_sync_recovery_store.dart';

import '../schema/schema_test_database.dart';
import '../transaction/command_test_support.dart';

const String _backend = 'supabase';

LegacyRemoteCheckpointProof _proof() => LegacyRemoteCheckpointProof(
  epoch: 1,
  headServerSeq: 3,
  protocolVersion: kSyncProtocolVersion,
  minimumSchemaVersion: 1,
  completeFromGenesis: true,
  inventoryFingerprint: 'inventory-owner-1-epoch-1-head-3',
  changes: const <LegacyRemoteChangeProof>[
    LegacyRemoteChangeProof(
      operationId: 'remote-op-1',
      serverSeq: 1,
      entityType: 'tag',
    ),
    LegacyRemoteChangeProof(
      operationId: 'remote-op-2',
      serverSeq: 2,
      entityType: 'tag',
    ),
    LegacyRemoteChangeProof(
      operationId: 'remote-op-3',
      serverSeq: 3,
      entityType: 'tag',
    ),
  ],
);

Future<void> _seedLegacyState(CommandHarness harness) async {
  final Result<CommittedCommandResult> result = await harness.bus.execute(
    command(
      profileId: harness.profileId,
      id: 'stable-command',
      requestHash: 'stable-request',
      payload: '{"title":"Local intent"}',
    ),
    (TransactionSession session) async {
      await insertTag(
        harness.db,
        harness.profileId.value,
        id: 'local-stable-id',
        normalizedName: 'local-stable',
      );
      return semanticWrite(
        resultCode: 'tag.created',
        resultPayload: '{"id":"local-stable-id"}',
        entityId: 'local-stable-id',
        groupId: 'pending-group',
        operationId: 'pending-operation',
      );
    },
  );
  expect(result.valueOrNull?.resultCode, 'tag.created');

  await insertTag(
    harness.db,
    harness.profileId.value,
    id: 'tombstone-stable-id',
    normalizedName: 'deleted-local',
  );
  await harness.db.customStatement(
    'UPDATE tags SET deleted_at_utc = 77, updated_at_utc = 77 '
    'WHERE id = ?',
    <Object?>['tombstone-stable-id'],
  );

  await harness.unitOfWork.transaction<void>((
    TransactionSession session,
  ) async {
    await session.repositories.resolve<SyncConflictRepository>().upsertArtifact(
      profileId: harness.profileId.value,
      id: 'conflict-local-id',
      artifact: ConflictArtifact(
        remoteArtifactId: 'conflict-remote-id',
        entityType: 'tag',
        entityId: 'local-stable-id',
        policy: ConflictPolicyKind.sameFieldLaterServerWins,
        fields: <String>['display_name'],
        createdAtUtc: 12,
        localSnapshot: <String, Object?>{'display_name': 'Local losing value'},
        remoteSnapshot: <String, Object?>{'display_name': 'Remote winner'},
      ),
    );
    await session.repositories.resolve<SyncCursorRepository>().save(
      profileId: harness.profileId.value,
      backend: _backend,
      cursor: SyncCursor(epoch: SnapshotEpoch(1), serverSeq: ServerSeq(3)),
      updatedAtUtc: 12,
    );
    final AppliedOperationRepository markers = session.repositories
        .resolve<AppliedOperationRepository>();
    await markers.record(
      profileId: harness.profileId.value,
      backend: _backend,
      operationId: 'remote-op-1',
      changeId: 'change-1',
      checksum: 'checksum-1',
      appliedAtUtc: 1,
      epoch: 1,
    );
    await markers.record(
      profileId: harness.profileId.value,
      backend: _backend,
      operationId: 'remote-op-3',
      changeId: 'change-3',
      checksum: 'checksum-3',
      appliedAtUtc: 3,
      epoch: 1,
    );
  });

  await harness.db.customStatement(
    'UPDATE outbox_mutations SET state = ? WHERE group_id = ?',
    <Object?>[SyncWriteState.inFlight, 'pending-group'],
  );
  await harness.db.customStatement(
    'UPDATE pending_command_journal SET state = ? WHERE sync_group_id = ?',
    <Object?>[SyncWriteState.inFlight, 'pending-group'],
  );
}

Future<Map<String, Object?>> _preservedSnapshot(CommandHarness harness) async {
  return <String, Object?>{
    'localRow': await harness.firstRow(
      'SELECT id, normalized_name, deleted_at_utc FROM tags WHERE id = ?',
      <Object?>['local-stable-id'],
    ),
    'tombstone': await harness.firstRow(
      'SELECT id, normalized_name, deleted_at_utc FROM tags WHERE id = ?',
      <Object?>['tombstone-stable-id'],
    ),
    'receipt': await harness.firstRow(
      'SELECT command_id, request_hash, result_code, result_payload, '
      'payload_version, commit_seq FROM command_receipts WHERE command_id = ?',
      <Object?>['stable-command'],
    ),
    'journal': await harness.firstRow(
      'SELECT command_id, command_type, canonical_payload, '
      'original_result_code, original_payload_version, sync_group_id '
      'FROM pending_command_journal WHERE command_id = ?',
      <Object?>['stable-command'],
    ),
    'outbox': await harness.firstRow(
      'SELECT operation_id, group_id, entity_type, entity_id, op_kind, '
      'payload, snapshot_epoch FROM outbox_mutations WHERE group_id = ?',
      <Object?>['pending-group'],
    ),
    'conflict': await harness.firstRow(
      'SELECT id, remote_artifact_id, entity_id, local_snapshot, '
      'remote_snapshot, status FROM sync_conflicts WHERE id = ?',
      <Object?>['conflict-local-id'],
    ),
  };
}

Future<void> _converge(CommandHarness harness) {
  return harness.unitOfWork.transaction<void>((
    TransactionSession session,
  ) async {
    final AppliedOperationRepository markers = session.repositories
        .resolve<AppliedOperationRepository>();
    for (final int sequence in <int>[2, 3]) {
      await markers.record(
        profileId: harness.profileId.value,
        backend: _backend,
        operationId: 'remote-op-$sequence',
        changeId: 'change-$sequence',
        checksum: 'checksum-$sequence',
        appliedAtUtc: sequence,
        epoch: 1,
      );
    }
    await session.repositories.resolve<SyncCursorRepository>().save(
      profileId: harness.profileId.value,
      backend: _backend,
      cursor: SyncCursor(epoch: SnapshotEpoch(1), serverSeq: ServerSeq(3)),
      updatedAtUtc: 30,
    );
  }, origin: WriteOrigin.remoteApply);
}

LegacySyncRecoveryCoordinator _coordinator({
  required CommandHarness harness,
  required TransactionalLegacySyncRecoveryStore store,
}) => LegacySyncRecoveryCoordinator(
  store: store,
  loadProof: () async => _proof(),
  bootstrap: () async => fail('complete proof must choose safe rewind'),
  clock: harness.clock,
  profileId: harness.profileId.value,
  backend: _backend,
);

void main() {
  test(
    'safe rewind survives crash and preserves durable local state on restart',
    () async {
      final CommandHarness harness = await CommandHarness.open(
        initialUtc: DateTime.utc(2026, 8, 6),
      );
      addTearDown(harness.close);
      await _seedLegacyState(harness);
      final Map<String, Object?> preservedBefore = await _preservedSnapshot(
        harness,
      );

      final TransactionalLegacySyncRecoveryStore firstStore =
          TransactionalLegacySyncRecoveryStore(
            unitOfWork: harness.unitOfWork,
            clock: harness.clock,
            profileId: harness.profileId.value,
            backend: _backend,
          );
      await expectLater(
        _coordinator(harness: harness, store: firstStore).recoverBeforeExchange(
          pull: () async => throw StateError('simulated process crash'),
        ),
        throwsStateError,
      );

      final LegacyLocalRecoveryFacts afterCrash = await firstStore.readFacts();
      expect(afterCrash.cursor.serverSeq.value, 1);
      expect(afterCrash.recovery, isNotNull);
      expect(
        afterCrash.recovery?.reason,
        LegacySyncRecoveryReason.cursorBeyondUnapplied,
      );
      expect(afterCrash.outboxInFlightCount, 0);
      expect(afterCrash.journalInFlightCount, 0);
      expect(
        (await harness.firstRow(
          'SELECT state FROM outbox_mutations WHERE group_id = ?',
          <Object?>['pending-group'],
        ))?['state'],
        SyncWriteState.pending,
      );
      expect(
        (await harness.firstRow(
          'SELECT state FROM pending_command_journal WHERE command_id = ?',
          <Object?>['stable-command'],
        ))?['state'],
        SyncWriteState.pending,
      );

      final TransactionalLegacySyncRecoveryStore restartedStore =
          TransactionalLegacySyncRecoveryStore(
            unitOfWork: harness.unitOfWork,
            clock: harness.clock,
            profileId: harness.profileId.value,
            backend: _backend,
          );
      final LegacySyncRecoveryCoordinator restarted = _coordinator(
        harness: harness,
        store: restartedStore,
      );
      final LegacySyncRecoveryReport resumed = await restarted
          .recoverBeforeExchange(pull: () => _converge(harness));
      final LegacySyncRecoveryReport idempotent = await restarted
          .recoverBeforeExchange(
            pull: () async => fail('converged restart must not pull again'),
          );

      expect(resumed.rewindCount, 0);
      expect(resumed.cleared, isTrue);
      expect(idempotent.recovered, isFalse);
      expect(idempotent.cleared, isFalse);
      final LegacyLocalRecoveryFacts converged = await restartedStore
          .readFacts();
      expect(converged.cursor.serverSeq.value, 3);
      expect(converged.recovery, isNull);
      expect(
        converged.appliedOperations.map(
          (LegacyAppliedOperationFact marker) => marker.operationId,
        ),
        <String>['remote-op-1', 'remote-op-2', 'remote-op-3'],
      );
      expect(await _preservedSnapshot(harness), preservedBefore);

      final Result<CommittedCommandResult> replay = await harness.bus.execute(
        command(
          profileId: harness.profileId,
          id: 'stable-command',
          requestHash: 'stable-request',
          payload: '{"title":"Local intent"}',
        ),
        (TransactionSession session) async =>
            fail('stable receipt must bypass command body'),
      );
      expect(replay.valueOrNull?.replayed, isTrue);
      expect(replay.valueOrNull?.resultCode, 'tag.created');
      expect(replay.valueOrNull?.resultPayload, '{"id":"local-stable-id"}');
      expect(
        await harness.scalarInt(
          'SELECT COUNT(*) AS n FROM outbox_mutations WHERE group_id = ?',
          <Object?>['pending-group'],
        ),
        1,
      );
    },
  );
}
