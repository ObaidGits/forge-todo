/// Production transactional staged-generation adapters.
///
/// Proves non-destructive union, stable local/profile/entity IDs, receipt and
/// journal preservation, durable rebased conflicts, restart-state recovery,
/// cursor/applied markers, and old-state rollback on activation failure.
///
/// **Validates: Requirements 2.2, 3.2, 3.3**
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/app/infrastructure/database/repositories/sync_write_repositories.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/sync/transactional_bootstrap_adapters.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/bootstrap/bootstrap_ports.dart';
import 'package:forge/features/sync/application/bootstrap/command_quiescence_gate.dart';
import 'package:forge/features/sync/application/bootstrap/journal_replay_rebaser.dart';
import 'package:forge/features/sync/application/bootstrap/sync_bootstrap_coordinator.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/domain/bootstrap/bootstrap_phase.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';

import '../schema/schema_test_database.dart';
import '../transaction/command_test_support.dart';

const String _backend = 'synthetic-supabase';

final class _NoLaterChangesGateway implements RemoteBootstrapGateway {
  const _NoLaterChangesGateway();

  @override
  Future<RemoteProfileSnapshot?> lookupRemoteProfile(OwnerUserId owner) async =>
      null;

  @override
  Future<List<RemoteChange>> pullPostWatermark({
    required RemoteProfileId remoteProfileId,
    required int epoch,
    required int watermark,
  }) async => const <RemoteChange>[];
}

final class _TagApplier implements RemoteApplier {
  const _TagApplier(this._database, this._profile, {this.failOnEntityId});

  final ForgeSchemaDatabase _database;
  final ProfileId _profile;
  final String? failOnEntityId;

  @override
  String get entityType => 'tag';

  @override
  Future<void> apply(TransactionSession _, RemoteChange change) async {
    if (change.entityId == failOnEntityId) {
      throw StateError('synthetic staged activation failure');
    }
    if (change.tombstone) {
      await _database.customStatement(
        'UPDATE tags SET deleted_at_utc = ?, updated_at_utc = ? '
        'WHERE profile_id = ? AND id = ?',
        <Object?>[99, 99, _profile.value, change.entityId],
      );
      return;
    }
    final String normalized =
        change.payload['normalized_name'] as String? ?? change.entityId;
    final String display =
        change.payload['display_name'] as String? ?? normalized;
    await _database.customStatement(
      'INSERT INTO tags '
      '(id, profile_id, normalized_name, display_name, created_at_utc, '
      'updated_at_utc, deleted_at_utc) VALUES (?, ?, ?, ?, 0, 0, NULL) '
      'ON CONFLICT(id) DO UPDATE SET '
      'normalized_name = excluded.normalized_name, '
      'display_name = excluded.display_name, updated_at_utc = 0, '
      'deleted_at_utc = NULL',
      <Object?>[change.entityId, _profile.value, normalized, display],
    );
  }
}

/// An applier for an entity whose strict parent never appears in the history —
/// the shape of a real orphan `task`/`note` whose owning `life_area` was never
/// accepted by the server. It defers exactly as the production appliers do.
final class _OrphanChildApplier implements RemoteApplier {
  const _OrphanChildApplier();

  @override
  String get entityType => 'orphan_child';

  @override
  Future<void> apply(TransactionSession _, RemoteChange change) async {
    throw DeferredParentException(
      entityType: entityType,
      entityId: change.entityId,
      parentDescription: 'life_area',
    );
  }
}

RemoteChange _tagChange({
  required String id,
  required int sequence,
  required int version,
  String? display,
  bool tombstone = false,
}) => RemoteChange(
  changeId: 'change-$id-$sequence',
  entityType: 'tag',
  entityId: id,
  kind: tombstone ? SyncOperationKind.delete : SyncOperationKind.patch,
  serverSeq: ServerSeq(sequence),
  serverVersion: version,
  tombstone: tombstone,
  payload: <String, Object?>{
    if (!tombstone) 'normalized_name': 'remote-$id',
    if (!tombstone) 'display_name': display ?? 'Remote $id',
  },
);

SyncProfileLink _linkedProfile(ProfileId profile) => SyncProfileLink(
  localProfileId: profile,
  backend: _backend,
  ownerUserId: OwnerUserId('synthetic-owner'),
  remoteProfileId: RemoteProfileId('owner-profile'),
  state: SyncLinkState.linked,
  accountFingerprint: 'synthetic-owner',
);

SyncBootstrapCoordinator _coordinator({
  required CommandHarness harness,
  required List<RemoteChange> seed,
  required CommandQuiescenceGate gate,
  String? failOnEntityId,
}) {
  final SyncCursor cursor = SyncCursor(
    epoch: SnapshotEpoch(7),
    serverSeq: ServerSeq(seed.isEmpty ? 0 : seed.last.serverSeq.value),
  );
  final RemoteApplierRegistry appliers = RemoteApplierRegistry(<RemoteApplier>[
    _TagApplier(harness.db, harness.profileId, failOnEntityId: failOnEntityId),
    const _OrphanChildApplier(),
  ]);
  return SyncBootstrapCoordinator(
    gate: gate,
    inventory: TransactionalLocalGenerationInventory(
      database: harness.db,
      unitOfWork: harness.unitOfWork,
    ),
    stagedBuilder: TransactionalStagedGenerationBuilder(
      database: harness.db,
      unitOfWork: harness.unitOfWork,
      appliers: appliers,
      clock: harness.clock,
      backend: _backend,
      seedSource: () =>
          TransactionalBootstrapSeed(changes: seed, cursor: cursor),
    ),
    rebaser: const JournalReplayRebaser(),
    gateway: const _NoLaterChangesGateway(),
    verifier: const TransactionalBootstrapManifestVerifier(),
  );
}

Future<void> _seedPendingConflict(CommandHarness harness) async {
  final result = await harness.bus.execute(
    command(
      profileId: harness.profileId,
      id: 'command-conflict',
      payload: '{"display_name":"Local losing value"}',
    ),
    (TransactionSession tx) async {
      await insertTag(
        harness.db,
        harness.profileId.value,
        id: 'shared-tag',
        normalizedName: 'local-shared',
      );
      return SemanticWrite(
        resultCode: 'tag.created',
        resultPayload: '{"id":"shared-tag"}',
        payloadVersion: 1,
        outboxGroup: OutboxGroupDraft(
          groupId: 'group-conflict',
          snapshotEpoch: 1,
          operations: <OutboxOperationDraft>[
            OutboxOperationDraft(
              operationId: 'operation-conflict',
              entityType: 'tag',
              entityId: 'shared-tag',
              opKind: 'patch',
              payload: '{"display_name":"Local losing value"}',
              changedFields: 'display_name',
              baseRowVersion: 1,
            ),
          ],
        ),
      );
    },
  );
  expect(result.failureOrNull, isNull);
  await harness.db.customStatement(
    "UPDATE outbox_mutations SET state = 'in_flight' "
    "WHERE group_id = 'group-conflict'",
  );
  await harness.db.customStatement(
    "UPDATE pending_command_journal SET state = 'in_flight' "
    "WHERE sync_group_id = 'group-conflict'",
  );
}

void main() {
  test(
    'verified activation preserves union, IDs, receipts, conflict, and intent',
    () async {
      final CommandHarness harness = await CommandHarness.open();
      addTearDown(harness.close);
      await insertTag(
        harness.db,
        harness.profileId.value,
        id: 'local-tag',
        normalizedName: 'local-only',
      );
      await insertTag(
        harness.db,
        harness.profileId.value,
        id: 'tombstone-tag',
        normalizedName: 'to-delete',
      );
      await _seedPendingConflict(harness);

      final List<RemoteChange> seed = <RemoteChange>[
        _tagChange(
          id: 'shared-tag',
          sequence: 1,
          version: 2,
          display: 'Remote winner',
        ),
        _tagChange(id: 'remote-tag', sequence: 2, version: 1),
        _tagChange(
          id: 'tombstone-tag',
          sequence: 3,
          version: 2,
          tombstone: true,
        ),
      ];
      final CommandQuiescenceGate gate = CommandQuiescenceGate();
      final SyncBootstrapCoordinator coordinator = _coordinator(
        harness: harness,
        seed: seed,
        gate: gate,
      );
      final BootstrapSession session = await coordinator.begin(
        profile: harness.profileId,
        remoteProfileId: RemoteProfileId('owner-profile'),
        serverEpoch: 7,
        watermark: 3,
        trigger: BootstrapTrigger.stagedMerge,
      );

      final TransactionalSyncProfileLinkStore linkStore =
          TransactionalSyncProfileLinkStore(
            database: harness.db,
            unitOfWork: harness.unitOfWork,
            clock: harness.clock,
            backend: _backend,
          );
      final BootstrapReport report = await linkStore
          .saveWithLocalActivation<BootstrapReport>(
            link: _linkedProfile(harness.profileId),
            activate: session.activate,
          );

      expect(report.durableConflictCount, 1);
      expect(gate.isAdmitting, isTrue);
      expect(
        await harness.scalarInt(
          'SELECT COUNT(*) AS n FROM sync_profile_links '
          'WHERE local_profile_id = ? AND backend = ? AND state = ?',
          <Object?>[
            harness.profileId.value,
            _backend,
            SyncLinkState.linked.name,
          ],
        ),
        1,
      );
      expect(
        await harness.scalarInt(
          'SELECT COUNT(*) AS n FROM profiles WHERE id = ?',
          <Object?>[harness.profileId.value],
        ),
        1,
      );
      expect(
        await harness.scalarInt(
          'SELECT COUNT(*) AS n FROM tags WHERE profile_id = ? '
          'AND id IN (?, ?, ?)',
          <Object?>[
            harness.profileId.value,
            'local-tag',
            'shared-tag',
            'remote-tag',
          ],
        ),
        3,
      );
      expect(
        (await harness.firstRow(
          'SELECT display_name FROM tags WHERE id = ?',
          <Object?>['shared-tag'],
        ))?['display_name'],
        'Remote winner',
      );
      expect(
        (await harness.firstRow(
          'SELECT deleted_at_utc FROM tags WHERE id = ?',
          <Object?>['tombstone-tag'],
        ))?['deleted_at_utc'],
        99,
      );
      final Map<String, Object?>? receipt = await harness.firstRow(
        'SELECT result_code, result_payload FROM command_receipts '
        'WHERE command_id = ?',
        <Object?>['command-conflict'],
      );
      expect(receipt?['result_code'], 'tag.created');
      expect(receipt?['result_payload'], '{"id":"shared-tag"}');

      final Map<String, Object?>? conflict = await harness.firstRow(
        'SELECT remote_artifact_id, local_snapshot, status '
        'FROM sync_conflicts WHERE entity_id = ?',
        <Object?>['shared-tag'],
      );
      expect(
        conflict?['remote_artifact_id'],
        'rebase-conflict-command-conflict',
      );
      expect(conflict?['local_snapshot'], contains('Local losing value'));
      expect(
        conflict?['status'],
        'resolved',
        reason:
            'a rebase collision is decided by the staged base, not the user',
      );
      expect(
        (await harness.firstRow(
          'SELECT state FROM pending_command_journal WHERE command_id = ?',
          <Object?>['command-conflict'],
        ))?['state'],
        SyncWriteState.terminalConflict,
      );
      expect(
        (await harness.firstRow(
          'SELECT state FROM outbox_mutations WHERE group_id = ?',
          <Object?>['group-conflict'],
        ))?['state'],
        SyncWriteState.terminalConflict,
      );
      expect(
        (await harness.firstRow(
          'SELECT epoch, server_seq FROM sync_cursors WHERE backend = ?',
          <Object?>[_backend],
        )),
        containsPair('epoch', 7),
      );
      expect(
        await harness.scalarInt(
          'SELECT COUNT(*) AS n FROM applied_operations WHERE backend = ?',
          <Object?>[_backend],
        ),
        seed.length,
      );
    },
  );

  // The measured on-device failure, reproduced against the PRODUCTION staged
  // adapter: the account's remote history contains a child whose strict parent
  // was never accepted by the server, so `applyAll` can never resolve it. This
  // used to throw a bare `StateError`, which the Account & Sync screen published
  // as `sync.bootstrap.activate.StateError` on every single attempt — adoption
  // was impossible and the code named neither the invariant nor the row.
  //
  // Reverting `_preserveUnresolved` to the old `throw StateError(...)` makes this
  // test fail, which is what proves the guard is the thing doing the work.
  test(
    'an unresolvable remote row is preserved, and adoption still converges',
    () async {
      final CommandHarness harness = await CommandHarness.open();
      addTearDown(harness.close);

      final List<RemoteChange> seed = <RemoteChange>[
        _tagChange(id: 'remote-tag', sequence: 1, version: 1),
        RemoteChange(
          changeId: 'change-orphan-2',
          entityType: 'orphan_child',
          entityId: 'orphan-1',
          kind: SyncOperationKind.insert,
          serverSeq: ServerSeq(2),
          serverVersion: 1,
          payload: <String, Object?>{'life_area_id': 'never-accepted-area'},
        ),
      ];
      final CommandQuiescenceGate gate = CommandQuiescenceGate();
      final SyncBootstrapCoordinator coordinator = _coordinator(
        harness: harness,
        seed: seed,
        gate: gate,
      );
      final BootstrapSession session = await coordinator.begin(
        profile: harness.profileId,
        remoteProfileId: RemoteProfileId('owner-profile'),
        serverEpoch: 7,
        watermark: 2,
        trigger: BootstrapTrigger.stagedMerge,
      );
      final TransactionalSyncProfileLinkStore linkStore =
          TransactionalSyncProfileLinkStore(
            database: harness.db,
            unitOfWork: harness.unitOfWork,
            clock: harness.clock,
            backend: _backend,
          );

      final BootstrapReport report = await linkStore
          .saveWithLocalActivation<BootstrapReport>(
            link: _linkedProfile(harness.profileId),
            activate: session.activate,
          );

      expect(report.newEpoch, 7);
      expect(session.state, BootstrapSessionState.activated);
      expect(gate.isAdmitting, isTrue);

      // The device is genuinely linked rather than rolled back.
      expect(
        await harness.scalarInt(
          'SELECT COUNT(*) AS n FROM sync_profile_links '
          'WHERE local_profile_id = ? AND backend = ? AND state = ?',
          <Object?>[
            harness.profileId.value,
            _backend,
            SyncLinkState.linked.name,
          ],
        ),
        1,
        reason: 'one unapplicable remote row must not block the whole account',
      );

      // Everything applicable did apply.
      expect(
        await harness.scalarInt(
          'SELECT COUNT(*) AS n FROM tags WHERE profile_id = ? AND id = ?',
          <Object?>[harness.profileId.value, 'remote-tag'],
        ),
        1,
      );

      // The unapplicable row is preserved, not discarded, and its payload is
      // recoverable.
      final Map<String, Object?>? artifact = await harness.firstRow(
        'SELECT policy, status, remote_snapshot FROM sync_conflicts '
        'WHERE entity_id = ?',
        <Object?>['orphan-1'],
      );
      expect(artifact?['policy'], 'unresolved_parent_preserved');
      expect(
        artifact?['status'],
        'resolved',
        reason:
            'no decision exists for an absent parent, so an open row would pin '
            'a permanent needs-attention banner nobody can clear',
      );
      expect(artifact?['remote_snapshot'], contains('never-accepted-area'));

      // The cursor reached head, so the row is not re-pulled and re-preserved
      // forever.
      expect(
        await harness.firstRow(
          'SELECT epoch, server_seq FROM sync_cursors WHERE backend = ?',
          <Object?>[_backend],
        ),
        containsPair('server_seq', 2),
      );
    },
  );

  test(
    'activation failure rolls back every staged write and reopens gate',
    () async {
      final CommandHarness harness = await CommandHarness.open();
      addTearDown(harness.close);
      await insertTag(
        harness.db,
        harness.profileId.value,
        id: 'existing-tag',
        normalizedName: 'existing',
      );
      final List<RemoteChange> seed = <RemoteChange>[
        _tagChange(id: 'remote-first', sequence: 1, version: 1),
        _tagChange(id: 'remote-fails', sequence: 2, version: 1),
      ];
      final CommandQuiescenceGate gate = CommandQuiescenceGate();
      final SyncBootstrapCoordinator coordinator = _coordinator(
        harness: harness,
        seed: seed,
        gate: gate,
        failOnEntityId: 'remote-fails',
      );
      final BootstrapSession session = await coordinator.begin(
        profile: harness.profileId,
        remoteProfileId: RemoteProfileId('owner-profile'),
        serverEpoch: 7,
        watermark: 2,
        trigger: BootstrapTrigger.stagedMerge,
      );

      final TransactionalSyncProfileLinkStore linkStore =
          TransactionalSyncProfileLinkStore(
            database: harness.db,
            unitOfWork: harness.unitOfWork,
            clock: harness.clock,
            backend: _backend,
          );
      await expectLater(
        linkStore.saveWithLocalActivation<BootstrapReport>(
          link: _linkedProfile(harness.profileId),
          activate: session.activate,
        ),
        throwsA(isA<BootstrapException>()),
      );

      expect(session.state, BootstrapSessionState.cancelled);
      expect(gate.isAdmitting, isTrue);
      expect(
        await harness.scalarInt(
          'SELECT COUNT(*) AS n FROM tags WHERE profile_id = ?',
          <Object?>[harness.profileId.value],
        ),
        1,
      );
      expect(
        await harness.scalarInt(
          'SELECT COUNT(*) AS n FROM applied_operations WHERE backend = ?',
          <Object?>[_backend],
        ),
        0,
      );
      expect(
        await harness.scalarInt(
          'SELECT COUNT(*) AS n FROM sync_cursors WHERE backend = ?',
          <Object?>[_backend],
        ),
        0,
      );
      expect(
        await harness.scalarInt(
          'SELECT COUNT(*) AS n FROM sync_profile_links WHERE backend = ?',
          <Object?>[_backend],
        ),
        0,
      );
    },
  );

  test(
    'final link constraint fault leaves staged activation at old state',
    () async {
      final CommandHarness harness = await CommandHarness.open();
      addTearDown(harness.close);
      await insertProfile(harness.db, id: 'other-profile', isActive: false);
      final TransactionalSyncProfileLinkStore linkStore =
          TransactionalSyncProfileLinkStore(
            database: harness.db,
            unitOfWork: harness.unitOfWork,
            clock: harness.clock,
            backend: _backend,
          );
      await linkStore.save(
        SyncProfileLink(
          localProfileId: ProfileId('other-profile'),
          backend: _backend,
          ownerUserId: OwnerUserId('synthetic-owner'),
          remoteProfileId: RemoteProfileId('owner-profile'),
          state: SyncLinkState.linked,
          accountFingerprint: 'synthetic-owner',
        ),
      );
      final CommandQuiescenceGate gate = CommandQuiescenceGate();
      final SyncBootstrapCoordinator coordinator = _coordinator(
        harness: harness,
        seed: <RemoteChange>[
          _tagChange(id: 'must-not-activate', sequence: 1, version: 1),
        ],
        gate: gate,
      );
      final BootstrapSession session = await coordinator.begin(
        profile: harness.profileId,
        remoteProfileId: RemoteProfileId('owner-profile'),
        serverEpoch: 7,
        watermark: 1,
        trigger: BootstrapTrigger.stagedMerge,
      );

      await expectLater(
        linkStore.saveWithLocalActivation<BootstrapReport>(
          link: _linkedProfile(harness.profileId),
          activate: session.activate,
        ),
        throwsA(isA<SyncProfileLinkSaveException>()),
      );

      expect(session.state, BootstrapSessionState.readyToActivate);
      expect(
        await harness.scalarInt(
          'SELECT COUNT(*) AS n FROM tags WHERE id = ?',
          <Object?>['must-not-activate'],
        ),
        0,
      );
      expect(
        await harness.scalarInt(
          'SELECT COUNT(*) AS n FROM sync_profile_links WHERE backend = ?',
          <Object?>[_backend],
        ),
        1,
      );
      await session.cancel();
      expect(gate.isAdmitting, isTrue);
    },
  );
}
