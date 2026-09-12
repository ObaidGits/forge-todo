/// Drift inventory and durable convergence facts over the real schema.
///
/// **Validates: Requirements 1.7, 2.7, 3.1, 3.7**
/// **Validates: Requirements R-GEN-001, R-HOME-005, R-SYNC-005,
/// R-SEC-004, NFR-UX-001**
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/sync_inventory_reader.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/legacy_sync_recovery.dart';
import 'package:forge/features/sync/application/sync_inventory.dart';
import 'package:forge/features/sync/domain/conflict/conflict_artifact.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';
import 'package:forge/features/sync/domain/sync_state.dart';

import '../schema/schema_test_database.dart';

const String _profile = 'profile-1';
const String _other = 'profile-2';
const String _backend = 'supabase';

void main() {
  late ForgeSchemaDatabase db;
  late DriftSyncInventoryReader reader;

  setUp(() async {
    db = openSchemaDatabase();
    await insertProfile(db, id: _profile);
    await insertProfile(db, id: _other, isActive: false);
    reader = DriftSyncInventoryReader(db);
  });

  tearDown(() => db.close());

  Future<void> insertArea(
    String id, {
    String profileId = _profile,
    int? deletedAtUtc,
  }) => db.customStatement(
    'INSERT INTO life_areas '
    '(id, profile_id, name, normalized_name, rank, is_default, '
    'created_at_utc, updated_at_utc, deleted_at_utc) '
    'VALUES (?, ?, ?, ?, ?, 0, 0, 0, ?)',
    <Object?>[id, profileId, id, id, id, deletedAtUtc],
  );

  Future<void> insertTask(
    String id, {
    String profileId = _profile,
    String areaId = 'a1',
    int? deletedAtUtc,
  }) => db.customStatement(
    'INSERT INTO tasks '
    '(id, profile_id, life_area_id, title, status, priority, rank, revision, '
    'created_at_utc, updated_at_utc, deleted_at_utc) '
    "VALUES (?, ?, ?, ?, 'open', 'none', ?, 1, 0, 0, ?)",
    <Object?>[id, profileId, areaId, id, id, deletedAtUtc],
  );

  Future<void> enqueue({
    required String entityType,
    required String entityId,
    String state = 'pending',
    String profileId = _profile,
    String? operationId,
    String? groupId,
  }) {
    final String operation = operationId ?? 'op-$entityType-$entityId-$state';
    final String group = groupId ?? 'grp-$operation';
    return db.customStatement(
      'INSERT INTO outbox_mutations '
      '(operation_id, profile_id, group_id, group_index, group_count, '
      'entity_type, entity_id, op_kind, payload, snapshot_epoch, state, '
      'next_attempt_utc, created_at_utc, updated_at_utc) '
      "VALUES (?, ?, ?, 0, 1, ?, ?, 'insert', '{}', 0, ?, 0, 0, 0)",
      <Object?>[operation, profileId, group, entityType, entityId, state],
    );
  }

  Future<void> insertJournal({
    required String groupId,
    required String state,
    String profileId = _profile,
  }) => db.customStatement(
    'INSERT INTO pending_command_journal '
    '(profile_id, command_id, command_type, schema_version, '
    'canonical_payload, original_result_code, original_payload_version, '
    'commit_seq, sync_group_id, state, created_at_utc) '
    "VALUES (?, ?, 'synthetic', 1, '{}', 'ok', 1, 1, ?, ?, 0)",
    <Object?>[profileId, 'command-$groupId', groupId, state],
  );

  Future<void> insertRecovery({int firstUnapplied = 15}) async {
    final SyncPullRecovery recovery = SyncPullRecovery(
      profileId: _profile,
      backend: _backend,
      epoch: 1,
      lastSafeServerSeq: firstUnapplied - 1,
      firstUnappliedServerSeq: firstUnapplied,
      reason: LegacySyncRecoveryReason.cursorBeyondUnapplied,
      redactedEntityType: 'task',
      redactedChangeFingerprint: 'fnv1a64:0000000000000001',
      attemptCount: 1,
      state: SyncPullRecoveryState.recovering,
      wireVersion: kSyncProtocolVersion,
      schemaVersion: db.schemaVersion,
      proofFingerprint: 'synthetic-proof',
      updatedAtUtcMicros: 5,
    );
    await db.customStatement(
      'INSERT INTO sync_cursors '
      '(profile_id, backend, epoch, server_seq, bootstrap_generation, '
      'bootstrap_state, updated_at_utc) VALUES (?, ?, 1, ?, ?, ?, 5)',
      <Object?>[
        _profile,
        _backend,
        firstUnapplied - 1,
        recovery.proofFingerprint,
        recovery.encode(),
      ],
    );
  }

  Future<void> insertOpenConflict() => db.customStatement(
    'INSERT INTO sync_conflicts '
    '(id, profile_id, remote_artifact_id, entity_type, entity_id, fields, '
    'policy, status, created_at_utc) '
    "VALUES ('conflict-1', ?, 'remote-conflict-1', 'task', 'task-1', '[]', "
    "?, 'open', 1)",
    <Object?>[_profile, ConflictPolicyKind.sameFieldLaterServerWins.wire],
  );

  SyncInventoryEntry entryOf(SyncInventory inventory, String categoryId) =>
      inventory.entries.firstWhere(
        (SyncInventoryEntry entry) => entry.categoryId == categoryId,
      );

  group('live record counts', () {
    test(
      'a fresh profile reports local totals without a synced ratio',
      () async {
        final SyncInventory inventory = await reader.readInventory(
          ProfileId(_profile),
        );
        expect(inventory.totalCount, 0);
        expect(inventory.pendingCount, 0);
        expect(inventory.populated, isEmpty);
        expect(inventory.entries, hasLength(kSyncCategories.length));
        expect(inventory.syncedCount, isNull);
      },
    );

    test('rows are counted into their own category', () async {
      await insertArea('a1');
      await insertTask('t1');
      await insertTask('t2');

      final SyncInventory inventory = await reader.readInventory(
        ProfileId(_profile),
      );
      expect(entryOf(inventory, 'areas').totalCount, 1);
      expect(entryOf(inventory, 'tasks').totalCount, 2);
      expect(inventory.totalCount, 3);
    });

    test('a tombstoned row is not counted as live', () async {
      await insertArea('a1');
      await insertTask('t1');
      await insertTask('t2', deletedAtUtc: 500);

      expect(
        entryOf(
          await reader.readInventory(ProfileId(_profile)),
          'tasks',
        ).totalCount,
        1,
      );
    });

    test("another profile's rows are never counted", () async {
      await insertArea('a1');
      await insertArea('a2', profileId: _other);
      await insertTask('t1');
      await insertTask('t2', profileId: _other, areaId: 'a2');

      final SyncInventory inventory = await reader.readInventory(
        ProfileId(_profile),
      );
      expect(entryOf(inventory, 'areas').totalCount, 1);
      expect(entryOf(inventory, 'tasks').totalCount, 1);
    });
  });

  group('waiting-to-upload counts', () {
    test('queued and in-flight operations remain waiting', () async {
      await insertArea('a1');
      await insertTask('t1');
      await insertTask('t2');
      await enqueue(entityType: 'task', entityId: 't1');
      await enqueue(entityType: 'task', entityId: 't2', state: 'in_flight');

      final SyncInventoryEntry tasks = entryOf(
        await reader.readInventory(ProfileId(_profile)),
        'tasks',
      );
      expect(tasks.totalCount, 2);
      expect(tasks.pendingCount, 2);
      expect(tasks.acknowledgedLocalCount, 0);
      expect(tasks.hasNoWaitingUploads, isFalse);
    });

    test('several edits to one record count as one waiting record', () async {
      await insertArea('a1');
      await insertTask('t1');
      for (int index = 0; index < 5; index += 1) {
        await enqueue(
          entityType: 'task',
          entityId: 't1',
          operationId: 'op-$index',
        );
      }
      expect(
        entryOf(
          await reader.readInventory(ProfileId(_profile)),
          'tasks',
        ).pendingCount,
        1,
      );
    });

    test('acknowledged operations are not waiting', () async {
      await insertArea('a1');
      await insertTask('t1');
      await enqueue(entityType: 'task', entityId: 't1', state: 'acknowledged');

      final SyncInventoryEntry tasks = entryOf(
        await reader.readInventory(ProfileId(_profile)),
        'tasks',
      );
      expect(tasks.pendingCount, 0);
      expect(tasks.acknowledgedLocalCount, 1);
      expect(tasks.hasNoWaitingUploads, isTrue);
    });

    test("another profile's queued work is never counted", () async {
      await insertArea('a1');
      await insertTask('t1');
      await enqueue(
        entityType: 'task',
        entityId: 'other-task',
        profileId: _other,
      );
      expect(
        entryOf(
          await reader.readInventory(ProfileId(_profile)),
          'tasks',
        ).pendingCount,
        0,
      );
    });
  });

  group('durable convergence snapshot', () {
    test(
      'reads every outbound, inbound, recovery, and conflict blocker',
      () async {
        await enqueue(
          entityType: 'task',
          entityId: 'pending-task',
          groupId: 'pending-group',
        );
        await insertJournal(groupId: 'pending-group', state: 'pending');
        await enqueue(
          entityType: 'note',
          entityId: 'flight-note',
          state: 'in_flight',
          groupId: 'flight-group',
        );
        await insertJournal(groupId: 'flight-group', state: 'in_flight');
        await enqueue(
          entityType: 'goal',
          entityId: 'mismatch-goal',
          state: 'acknowledged',
          groupId: 'mismatch-group',
        );
        await insertJournal(groupId: 'mismatch-group', state: 'pending');
        await insertRecovery();
        await insertOpenConflict();

        final SyncConvergenceSnapshot snapshot = await reader
            .readConvergenceSnapshot(ProfileId(_profile), backend: _backend);

        expect(snapshot.facts.isFresh, isTrue);
        expect(snapshot.facts.pendingGroupCount, 1);
        expect(snapshot.facts.inFlightGroupCount, 1);
        expect(snapshot.facts.failedAcknowledgementCount, 1);
        expect(snapshot.facts.firstUnappliedServerSeq, 15);
        expect(snapshot.facts.recoveryState, SyncRecoveryState.recovering);
        expect(snapshot.facts.openUserResolvableConflictCount, 1);
        expect(snapshot.inventory.pendingCount, 2);
        expect(snapshot.inventory.syncedCount, isNull);
      },
    );

    test(
      'durable blockers survive reader recreation and suppress success',
      () async {
        await enqueue(
          entityType: 'task',
          entityId: 'flight-task',
          state: 'in_flight',
          groupId: 'restart-flight',
        );
        await insertJournal(groupId: 'restart-flight', state: 'in_flight');
        await insertRecovery(firstUnapplied: 22);

        final SyncDurableConvergenceFacts before =
            (await reader.readConvergenceSnapshot(
              ProfileId(_profile),
              backend: _backend,
            )).facts;
        final DriftSyncInventoryReader restarted = DriftSyncInventoryReader(db);
        final SyncDurableConvergenceFacts after =
            (await restarted.readConvergenceSnapshot(
              ProfileId(_profile),
              backend: _backend,
            )).facts;

        expect(after.inFlightGroupCount, before.inFlightGroupCount);
        expect(after.firstUnappliedServerSeq, 22);
        expect(after.recoveryState, SyncRecoveryState.recovering);

        final SyncStatus status =
            const SyncStatus(
              linkState: SyncLinkState.linked,
              pendingOperationCount: 0,
              openConflictCount: 0,
              error: SyncErrorKind.none,
            ).projectConvergence(
              durableFacts: after,
              inboundCompleteness: SyncInboundCompleteness.complete,
              connectivity: SyncConnectivity.online,
              activity: const SyncActivity.idle(),
              pendingOperationCount: 1,
              error: SyncErrorKind.none,
              currentErrorCode: null,
              successAtUtcMicros: 99,
            );
        expect(status.isUpToDate, isFalse);
        expect(status.lastSuccessAtUtcMicros, isNull);
      },
    );

    test('clear durable facts permit a valid ratio after head proof', () async {
      await insertArea('a1');
      await insertTask('t1');
      final SyncConvergenceSnapshot snapshot = await reader
          .readConvergenceSnapshot(ProfileId(_profile), backend: _backend);
      final SyncInventory complete = snapshot.inventory.withInboundCompleteness(
        SyncInboundCompleteness.complete,
      );

      expect(snapshot.facts.provesNoBlockingWork, isTrue);
      expect(complete.syncedCount, complete.totalCount);
      expect(complete.syncedFraction, 1.0);
      expect(complete.isFullySynced, isTrue);
    });
  });
}
