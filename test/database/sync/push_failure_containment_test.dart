/// One undeliverable outbox group must not stop every other group from syncing
/// (R-SYNC-002, R-SYNC-003, NFR-REL-002).
///
/// ## The defect
///
/// `pushPending` rebuilt each stored group into a wire group inside the loop with
/// no containment. A row the client cannot serialize — an entity type the manifest
/// does not replicate, or a column that will not decode — threw straight out of
/// the loop, so:
///
///  * every *other* pending group was abandoned, including ones that were
///    perfectly fine and had been waiting behind it;
///  * the pull half never ran either, because `syncNow` awaits push first;
///  * and the surface showed a bare exception name (`FormatException`,
///    `ReplicationManifestException`) with a "Retry sync" button that could only
///    ever fail the same way.
///
/// That is a permanent wedge, not a failure: no amount of retrying moves it, and a
/// single bad row silences sync for the whole installation. Three real causes of
/// it were live in this build at once — a comma-separated `changed_fields` column
/// the reader parsed as JSON, and three command services stamping entity types the
/// manifest does not carry.
///
/// ## What is asserted
///
/// The bad group is skipped and REPORTED (not discarded, not marked terminal — it
/// is the user's data and it genuinely has not been delivered), the good groups go
/// through in the same run, and the run tells the caller which entity types could
/// not be sent so the message can be actionable.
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
  evidenceId: EvidenceId('TEST-SYNC-PUSHCONTAIN-$suffix'),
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

  Future<void> enqueue({
    required String groupId,
    required String entityType,
    String payload = '{"normalized_name":"a","display_name":"A"}',
    String? changedFields,
  }) => db.customStatement(
    'INSERT INTO outbox_mutations '
    '(operation_id, profile_id, group_id, group_index, group_count, '
    'entity_type, entity_id, op_kind, changed_fields, base_row_version, '
    'base_field_versions, snapshot_epoch, payload, next_attempt_utc, state, '
    'created_at_utc, updated_at_utc) '
    "VALUES (?, ?, ?, 0, 1, ?, ?, 'insert', ?, NULL, NULL, 0, ?, 0, "
    "'pending', 0, 0)",
    <Object?>[
      'op-$groupId',
      _profileId,
      groupId,
      entityType,
      'entity-$groupId',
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

  group('given a group whose entity type the manifest does not replicate', () {
    testWithEvidence(
      _evidence('001'),
      'then the healthy groups on either side of it still push',
      () async {
        await enqueue(groupId: 'g1-good', entityType: 'tag');
        // A real one from this build: focus_command_service_drift.dart:63 stamps
        // `settings_device_private`, which the manifest marks local-only.
        await enqueue(groupId: 'g2-bad', entityType: 'settings_device_private');
        await enqueue(groupId: 'g3-good', entityType: 'life_area');

        final PushSummary summary = await engine.pushPending();

        // Before containment, g1 pushed, g2 threw, and g3 never got a chance —
        // and the next run repeated it forever.
        expect(transport.pushedGroupIds, <String>{'g1-good', 'g3-good'});
        expect(summary.accepted, 2);
      },
    );

    testWithEvidence(
      _evidence('002'),
      'then the run reports which entity types could not be sent',
      () async {
        await enqueue(groupId: 'g2-bad', entityType: 'settings_device_private');

        final PushSummary summary = await engine.pushPending();

        // A count alone is not actionable; the entity type is the thing that
        // identifies what to fix.
        expect(summary.undeliverable, hasLength(1));
        expect(summary.undeliverable.single.entityTypes, <String>{
          'settings_device_private',
        });
        expect(summary.undeliverable.single.groupId, 'g2-bad');
      },
    );

    testWithEvidence(
      _evidence('003'),
      'then the row stays pending rather than being discarded or marked sent',
      () async {
        await enqueue(groupId: 'g2-bad', entityType: 'settings_device_private');

        await engine.pushPending();

        // It is the user's data and it has not been delivered. Marking it
        // acknowledged would lose it silently; deleting it would lose it outright.
        // It becomes deliverable the moment the manifest entry exists.
        expect(await stateOf('g2-bad'), 'pending');
      },
    );

    testWithEvidence(
      _evidence('004'),
      'then syncNow still completes and still pulls',
      () async {
        await enqueue(groupId: 'g1-good', entityType: 'tag');
        await enqueue(groupId: 'g2-bad', entityType: 'settings_device_private');

        final SyncRunReport report = await engine.syncNow();

        // The whole run used to abort before pull, so an undeliverable local row
        // also blocked every inbound change.
        expect(report.acceptedGroups, 1);
        expect(report.pulledPages, greaterThan(0));
        expect(report.hasUndeliverable, isTrue);
      },
    );
  });

  group('given a group whose stored payload is unreadable', () {
    testWithEvidence(
      _evidence('005'),
      'then it is contained the same way, naming the decode failure',
      () async {
        await enqueue(groupId: 'g1-good', entityType: 'tag');
        await enqueue(
          groupId: 'g2-corrupt',
          entityType: 'tag',
          payload: 'not json at all',
        );

        final PushSummary summary = await engine.pushPending();

        expect(transport.pushedGroupIds, <String>{'g1-good'});
        expect(summary.undeliverable.single.groupId, 'g2-corrupt');
        expect(
          summary.undeliverable.single.reason,
          contains('OutboxDecodeException'),
        );
        expect(await stateOf('g2-corrupt'), 'pending');
      },
    );
  });

  group('given only healthy groups', () {
    testWithEvidence(
      _evidence('006'),
      'then nothing is reported undeliverable',
      () async {
        await enqueue(groupId: 'g1', entityType: 'tag');
        await enqueue(groupId: 'g2', entityType: 'life_area');

        final PushSummary summary = await engine.pushPending();

        // Containment must not turn ordinary success into a warning.
        expect(summary.undeliverable, isEmpty);
        expect(summary.accepted, 2);
        expect(await stateOf('g1'), 'acknowledged');
      },
    );
  });
}
