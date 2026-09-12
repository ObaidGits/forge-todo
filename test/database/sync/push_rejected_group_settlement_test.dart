/// A server-rejected group must be settled, reported, and retryable — never
/// left stranded (R-SYNC-003, R-SYNC-005, NFR-REL-004).
///
/// ## The defect
///
/// `_pushReadyGroups` handled `SemanticGroupOutcome.rejected` by incrementing a
/// counter and nothing else. `beginSend` had already advanced the group's rows to
/// `in_flight`, and `OutboxRepository.readyGroups` selects `pending` only — so a
/// rejected group became permanently invisible to every later push. It was never
/// re-sent, never acknowledged, never marked terminal, and never reported as
/// undeliverable, while the sync surface kept counting it as a change waiting to
/// sync. That is exactly the "N changes waiting" that never clears.
///
/// A rejection is also not a licence to discard: the server wrote nothing, so the
/// queued intent is still the user's data and may well be deliverable once the
/// reference it needs exists. The rows therefore return to `pending` and the run
/// reports the group, so a group that keeps being rejected is visible instead of
/// masquerading as a successful sync.
///
/// **Validates: Requirements R-SYNC-003, R-SYNC-005, NFR-REL-004**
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

import '../../helpers/fake_clock.dart';
import '../schema/schema_test_database.dart';

const String _profileId = 'profile-1';
const String _remoteProfileId = 'remote-1';
const String _backend = 'supabase';

/// Rejects every pushed group, the way the reference backend rejects a group
/// carrying an unresolved reference.
final class _RejectingTransport implements SyncTransport {
  bool reject = true;
  int pushCount = 0;

  @override
  Future<PushResponse> push(PushBatch batch) async {
    pushCount += 1;
    return PushResponse(
      serverEpoch: SnapshotEpoch.genesis,
      results: <SemanticGroupResult>[
        for (final SemanticGroup group in batch.groups)
          if (reject)
            SemanticGroupResult(
              groupId: group.groupId,
              outcome: SemanticGroupOutcome.rejected,
              rejectionReason: 'unresolved parent reference within group',
            )
          else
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
}

void main() {
  late ForgeSchemaDatabase db;
  late DriftUnitOfWork unitOfWork;
  late _RejectingTransport transport;
  late SupabaseSyncEngine engine;

  setUp(() async {
    db = openSchemaDatabase();
    await insertProfile(db, id: _profileId);
    unitOfWork = DriftUnitOfWork(db, activeProfileResolver: () => _profileId);
    final FakeClock clock = FakeClock(initialUtc: DateTime.utc(2026, 8, 10));
    transport = _RejectingTransport();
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
      'created_at_utc, updated_at_utc) '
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

  test('a rejected group is returned to pending, not stranded', () async {
    await enqueue('g-rejected');

    final PushSummary summary = await engine.pushPending();

    expect(summary.rejected, 1);
    expect(
      await outboxState('g-rejected'),
      'pending',
      reason: 'left in_flight, readyGroups can never see it again',
    );
    expect(await journalState('g-rejected'), 'pending');
  });

  test('a rejected group is reported with a stable classification', () async {
    await enqueue('g-reported');

    final PushSummary summary = await engine.pushPending();

    expect(summary.undeliverable, hasLength(1));
    final UndeliverableGroup reported = summary.undeliverable.single;
    expect(reported.groupId, 'g-reported');
    expect(
      reported.classification,
      UndeliverableGroupClassification.serverRejected,
    );
    expect(reported.reason, 'unresolved parent reference within group');
    expect(reported.entityTypes, <String>{'tag'});
  });

  test('a returned group is re-sent and settles once accepted', () async {
    await enqueue('g-retry');
    await engine.pushPending();
    expect(await outboxState('g-retry'), 'pending');

    transport.reject = false;
    final PushSummary retry = await engine.pushPending();

    expect(
      transport.pushCount,
      2,
      reason: 'a stranded group is never re-sent, so this would stay at 1',
    );
    expect(retry.accepted, 1);
    expect(retry.undeliverable, isEmpty);
    expect(await outboxState('g-retry'), 'acknowledged');
  });
}
