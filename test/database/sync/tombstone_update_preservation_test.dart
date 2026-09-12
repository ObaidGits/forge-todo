/// A pulled delete dominates a concurrent local update, and that update is
/// preserved before anything is settled (task 3.13; R-SYNC-004, R-SYNC-003,
/// R-GEN-003, NFR-REL-002, NFR-REL-003).
///
/// ## The defect
///
/// [EntityConflictPolicy.resolveDeleteVersusUpdate] — data-model §6 rule 8 —
/// had no production caller. A pull that applied a remote tombstone left the
/// device's own unsettled update for that entity queued as-is, so:
///
///  * the queued patch was pushed afterwards and the server cleared the
///    tombstone (`tombstone = false` on any patch), so an accepted delete was
///    resurrected by an ordinary field edit rather than by an explicit restore;
///    and
///  * no durable artifact ever recorded the losing side, so whichever side lost
///    was unrecoverable.
///
/// ## What is asserted
///
/// The tombstone wins the visible state, every operation of the collided group
/// is captured in a durable pullable artifact, the group settles as a preserved
/// collision in the outbox *and* the journal, an explicit restore is exempt
/// (only it may revive a tombstone), and all of it commits inside the one pull
/// transaction — a fault anywhere in the page leaves no artifact and no settled
/// group behind, and replaying an applied page creates no second artifact.
///
/// **Validates: Requirements 1.11, 1.12, 2.11, 2.12, 3.3, 3.4, 3.12**
/// **Validates: Requirements R-GEN-003, R-SYNC-003, R-SYNC-004, NFR-REL-002**
library;

import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/repositories/sync_write_repositories.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/sync/pull_apply_coordinator.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/application/sync_serialization.dart';
import 'package:forge/features/sync/application/sync_transport.dart';
import 'package:forge/features/sync/domain/conflict/conflict_artifact.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';
import '../../helpers/evidence.dart';
import '../../helpers/fake_clock.dart';
import '../schema/schema_test_database.dart';

const String _profileId = 'profile-1';
const String _remoteProfileId = 'remote-1';
const String _backend = 'supabase';
const String _tagId = 'tag-1';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-TOMBSTONELOSER-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.8'),
  requirements: <RequirementId>[
    RequirementId('R-GEN-003'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-SYNC-004'),
    RequirementId('NFR-REL-002'),
  ],
);

void main() {
  late _Harness h;

  setUp(() async {
    h = await _Harness.open();
  });

  tearDown(() => h.close());

  group('given a pulled tombstone racing an unsettled local update', () {
    testWithEvidence(
      _evidence('DELETE-DOMINATES'),
      'then the delete wins the visible state and the update survives in a '
      'durable artifact instead of being replayed as a resurrection',
      () async {
        await h.enqueueIntent(
          groupId: 'g-update',
          operationId: 'op-update',
          opKind: 'patch',
          changedFields: 'display_name',
          payload: '{"display_name":"Local edit"}',
        );

        final PullApplyResult result = await h.applyTombstone();

        expect(result.outcome, PullApplyOutcome.applied);
        // Visible state: the tombstone won.
        expect(await h.tagCount(), 0);
        // The losing value is recoverable, value by value.
        final ConflictArtifact? artifact = await h.artifact(
          'tombstone-conflict-op-update',
        );
        expect(artifact, isNotNull);
        expect(artifact!.policy, ConflictPolicyKind.tombstoneUpdatePreserved);
        expect(artifact.entityType, 'tag');
        expect(artifact.entityId, _tagId);
        expect(artifact.fields, <String>['display_name']);
        expect(artifact.localSnapshot, <String, Object?>{
          'display_name': 'Local edit',
        });
        // Rule 8 decided this: the tombstone wins the visible state and the
        // concurrent update is preserved below. There is nothing for the user to
        // choose, so the artifact is SETTLED rather than left open — an open row
        // would have reported "needs attention" for an outcome already fixed.
        expect(artifact.isResolved, isTrue);
        expect(artifact.resolution, kAutoResolvedByPolicy);
        // And the intent can no longer resurrect the tombstone.
        expect(await h.outboxState('g-update'), 'terminal_conflict');
        expect(await h.journalState('g-update'), 'terminal_conflict');
      },
    );

    testWithEvidence(
      _evidence('WHOLE-GROUP-PRESERVED'),
      'then every operation of the settled group is preserved, not only the one '
      'addressing the deleted entity',
      () async {
        await h.enqueueIntent(
          groupId: 'g-multi',
          operationId: 'op-multi-0',
          opKind: 'patch',
          changedFields: 'display_name',
          payload: '{"display_name":"Local edit"}',
        );
        await h.enqueueIntent(
          groupId: 'g-multi',
          operationId: 'op-multi-1',
          groupIndex: 1,
          groupCount: 2,
          entityId: 'tag-2',
          opKind: 'patch',
          changedFields: 'display_name',
          payload: '{"display_name":"Sibling edit"}',
        );

        await h.applyTombstone();

        expect(
          await h.artifact('tombstone-conflict-op-multi-0'),
          isNotNull,
          reason: 'the colliding operation must be preserved',
        );
        final ConflictArtifact? sibling = await h.artifact(
          'tombstone-conflict-op-multi-1',
        );
        expect(
          sibling,
          isNotNull,
          reason: 'settling the group must not lose its other values',
        );
        expect(sibling!.entityId, 'tag-2');
      },
    );

    testWithEvidence(
      _evidence('EXPLICIT-RESTORE-EXEMPT'),
      'then an explicit restore stays queued, because clearing deleted_at_utc '
      'is the one intent allowed to revive a tombstone',
      () async {
        await h.enqueueIntent(
          groupId: 'g-restore',
          operationId: 'op-restore',
          opKind: 'patch',
          changedFields: 'deleted_at_utc',
          payload: '{"deleted_at_utc":null}',
        );

        await h.applyTombstone();

        expect(await h.outboxState('g-restore'), 'pending');
        expect(await h.journalState('g-restore'), 'pending');
        expect(await h.artifactCount(), 0);
      },
    );

    testWithEvidence(
      _evidence('DELETE-VS-DELETE'),
      'then a local delete needs no artifact and stays queued as an idempotent '
      'duplicate intent',
      () async {
        await h.enqueueIntent(
          groupId: 'g-delete',
          operationId: 'op-delete',
          opKind: 'delete',
          payload: '{"deleted_at_utc":5}',
        );

        await h.applyTombstone();

        expect(await h.artifactCount(), 0);
        expect(await h.outboxState('g-delete'), 'pending');
      },
    );

    testWithEvidence(
      _evidence('ATOMIC-WITH-PAGE'),
      'then a fault later in the page rolls the artifact and the settled group '
      'back with the cursor',
      () async {
        await h.enqueueIntent(
          groupId: 'g-update',
          operationId: 'op-update',
          opKind: 'patch',
          changedFields: 'display_name',
          payload: '{"display_name":"Local edit"}',
        );

        await expectLater(
          h.applyTombstone(failAt: PullApplyPhase.afterDirtyMarkers),
          throwsA(isA<StateError>()),
        );

        expect(await h.artifactCount(), 0);
        expect(await h.outboxState('g-update'), 'pending');
        expect(await h.journalState('g-update'), 'pending');
        expect(await h.tagCount(), 1);
        expect((await h.cursor()).serverSeq.value, 0);

        // A clean retry converges: one artifact, one settled group, cursor at
        // the page end.
        final PullApplyResult recovered = await h.applyTombstone();
        expect(recovered.outcome, PullApplyOutcome.applied);
        expect(await h.artifactCount(), 1);
        expect(await h.outboxState('g-update'), 'terminal_conflict');
        expect((await h.cursor()).serverSeq.value, 1);
      },
    );

    testWithEvidence(
      _evidence('REPLAY-STABLE'),
      'then replaying the same page is a duplicate no-op that forks no second '
      'copy of the same losing value',
      () async {
        await h.enqueueIntent(
          groupId: 'g-update',
          operationId: 'op-update',
          opKind: 'patch',
          changedFields: 'display_name',
          payload: '{"display_name":"Local edit"}',
        );

        await h.applyTombstone();
        final int artifacts = await h.artifactCount();
        final PullApplyResult replay = await h.applyTombstone();

        expect(replay.outcome, PullApplyOutcome.duplicate);
        expect(await h.artifactCount(), artifacts);
        expect(await h.outboxState('g-update'), 'terminal_conflict');
      },
    );
  });
}

/// Real Drift schema, a linked profile, a tag row, and a [PullApplyCoordinator]
/// whose only applier deletes the tag on a tombstone.
final class _Harness {
  _Harness._(this.db, this.unitOfWork, this.translator, this.clock);

  static Future<_Harness> open() async {
    final ForgeSchemaDatabase db = openSchemaDatabase();
    await insertProfile(db, id: _profileId);
    await insertTag(db, _profileId, id: _tagId);
    await insertTag(db, _profileId, id: 'tag-2', normalizedName: 'other');
    final DriftUnitOfWork unitOfWork = DriftUnitOfWork(
      db,
      activeProfileResolver: () => _profileId,
    );
    final PullTranslator translator = PullTranslator(
      SyncIdentityTranslator(
        SyncProfileLink(
          localProfileId: ProfileId(_profileId),
          backend: _backend,
          ownerUserId: OwnerUserId('owner-1'),
          remoteProfileId: RemoteProfileId(_remoteProfileId),
          state: SyncLinkState.linked,
        ),
      ),
    );
    return _Harness._(
      db,
      unitOfWork,
      translator,
      FakeClock(initialUtc: DateTime.utc(2026, 8, 5)),
    );
  }

  final ForgeSchemaDatabase db;
  final DriftUnitOfWork unitOfWork;
  final PullTranslator translator;
  final FakeClock clock;

  Future<void> close() => db.close();

  /// Enqueues one durable local intent plus its journal entry, exactly as a
  /// committed command would have left them.
  Future<void> enqueueIntent({
    required String groupId,
    required String operationId,
    required String opKind,
    required String payload,
    String entityId = _tagId,
    String? changedFields,
    int groupIndex = 0,
    int groupCount = 1,
  }) async {
    await db.customStatement(
      'INSERT INTO outbox_mutations '
      '(operation_id, profile_id, group_id, group_index, group_count, '
      'entity_type, entity_id, op_kind, changed_fields, base_row_version, '
      'base_field_versions, snapshot_epoch, payload, next_attempt_utc, state, '
      "created_at_utc, updated_at_utc) "
      "VALUES (?, ?, ?, ?, ?, 'tag', ?, ?, ?, NULL, NULL, 0, ?, 0, 'pending', "
      '0, 0)',
      <Object?>[
        operationId,
        _profileId,
        groupId,
        groupIndex,
        groupCount,
        entityId,
        opKind,
        changedFields,
        payload,
      ],
    );
    if (groupIndex != 0) {
      return;
    }
    await db.customStatement(
      'INSERT INTO pending_command_journal '
      '(profile_id, command_id, command_type, schema_version, '
      'canonical_payload, original_result_code, original_payload_version, '
      'base_versions, commit_seq, sync_group_id, state, acknowledged_at_utc, '
      'retained_until_utc, created_at_utc) '
      "VALUES (?, ?, 'tag.update', 1, ?, 'ok', 1, NULL, 1, ?, 'pending', NULL, "
      'NULL, 0)',
      <Object?>[_profileId, 'cmd-$groupId', payload, groupId],
    );
  }

  /// Applies a one-change page whose only member is a tombstone for [_tagId].
  Future<PullApplyResult> applyTombstone({PullApplyPhase? failAt}) async {
    final SyncCursor cursor = await this.cursor();
    final PullPage page = PullPage(
      remoteProfileId: RemoteProfileId(_remoteProfileId),
      epoch: SnapshotEpoch(0),
      fromSeq: ServerSeq(0),
      toSeq: ServerSeq(1),
      changes: <RemoteChange>[
        RemoteChange(
          changeId: 'chg-delete-1',
          entityType: 'tag',
          entityId: _tagId,
          kind: SyncOperationKind.delete,
          serverSeq: ServerSeq(1),
          serverVersion: 2,
          payload: const <String, Object?>{},
          tombstone: true,
        ),
      ],
      nextCursor: SyncCursor(
        epoch: SnapshotEpoch(0),
        serverSeq: ServerSeq(1),
        opaqueToken: 'next-0-1',
      ),
    );
    final PullApplyCoordinator coordinator = PullApplyCoordinator(
      unitOfWork: unitOfWork,
      appliers: RemoteApplierRegistry(<RemoteApplier>[_TagApplier(db)]),
      clock: clock,
      fault: failAt == null
          ? null
          : (PullApplyPhase phase) async {
              if (phase == failAt) {
                throw StateError('injected crash at ${phase.name}');
              }
            },
    );
    return coordinator.applyPage(
      PullApplyRequest(
        page: translator.translate(page: page, cursor: cursor),
        backend: _backend,
      ),
    );
  }

  Future<SyncCursor> cursor() async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT epoch, server_seq, cursor FROM sync_cursors '
          'WHERE profile_id = ? AND backend = ?',
          variables: <Variable<Object>>[
            Variable<String>(_profileId),
            Variable<String>(_backend),
          ],
        )
        .get();
    if (rows.isEmpty) {
      return SyncCursor.initial();
    }
    final Map<String, Object?> row = rows.single.data;
    return SyncCursor(
      epoch: SnapshotEpoch(row['epoch'] as int),
      serverSeq: ServerSeq((row['server_seq'] as int?) ?? 0),
      opaqueToken: row['cursor'] as String?,
    );
  }

  Future<int> tagCount() => _scalar(
    'SELECT COUNT(*) AS n FROM tags WHERE profile_id = ? AND id = ?',
    <Object?>[_profileId, _tagId],
  );

  Future<int> artifactCount() =>
      _scalar('SELECT COUNT(*) AS n FROM sync_conflicts', const <Object?>[]);

  Future<ConflictArtifact?> artifact(String remoteArtifactId) =>
      unitOfWork.transaction<ConflictArtifact?>(
        (TransactionSession session) => session.repositories
            .resolve<SyncConflictRepository>()
            .findByArtifactId(_profileId, remoteArtifactId),
      );

  Future<String?> outboxState(String groupId) =>
      _state('SELECT state FROM outbox_mutations WHERE group_id = ?', groupId);

  Future<String?> journalState(String groupId) => _state(
    'SELECT state FROM pending_command_journal WHERE sync_group_id = ?',
    groupId,
  );

  Future<String?> _state(String sql, String groupId) async {
    final List<QueryRow> rows = await db
        .customSelect(
          sql,
          variables: <Variable<Object>>[Variable<String>(groupId)],
        )
        .get();
    return rows.isEmpty ? null : rows.first.read<String>('state');
  }

  Future<int> _scalar(String sql, List<Object?> args) async {
    final List<QueryRow> rows = await db
        .customSelect(
          sql,
          variables: <Variable<Object>>[
            for (final Object? arg in args) Variable<Object>(arg as Object),
          ],
        )
        .get();
    return rows.single.data['n'] as int;
  }
}

/// An idempotent `tag` applier: upsert on a change, delete on a tombstone.
final class _TagApplier implements RemoteApplier {
  _TagApplier(this.db);

  final ForgeSchemaDatabase db;

  @override
  String get entityType => 'tag';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    if (change.tombstone || change.kind == SyncOperationKind.delete) {
      await db.customStatement(
        'DELETE FROM tags WHERE id = ? AND profile_id = ?',
        <Object?>[change.entityId, _profileId],
      );
      return;
    }
    final String name =
        (change.payload['normalized_name'] as String?) ?? change.entityId;
    await db.customStatement(
      'INSERT INTO tags '
      '(id, profile_id, normalized_name, display_name, created_at_utc, '
      'updated_at_utc) VALUES (?, ?, ?, ?, 0, 0) '
      'ON CONFLICT(id) DO UPDATE SET normalized_name = excluded.normalized_name',
      <Object?>[change.entityId, _profileId, name, name],
    );
  }
}
