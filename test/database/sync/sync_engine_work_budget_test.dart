/// Production engine work-budget tests for Task 3.6.
///
/// **Validates: Requirements 2.5, 2.15, 3.7, 3.9**
library;

import 'dart:convert';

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
import 'package:forge/features/sync/infrastructure/supabase_sync_transport.dart';
import 'package:http/http.dart' as http;

import '../../helpers/evidence.dart';
import '../../helpers/fake_clock.dart';
import '../schema/schema_test_database.dart';

const String _profileId = 'profile-budget';
const String _remoteProfileId = 'remote-budget';
const String _deviceId = 'device-budget';
const String _backend = 'supabase';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-WORK-BUDGET-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.6'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-005'),
    RequirementId('NFR-PERF-001'),
    RequirementId('NFR-PERF-004'),
    RequirementId('NFR-PERF-005'),
    RequirementId('NFR-REL-004'),
  ],
);

final class _RecordingTransport implements SyncTransport {
  _RecordingTransport({this.alwaysHasMore = false});

  final bool alwaysHasMore;
  final List<PushBatch> batches = <PushBatch>[];
  int pullCalls = 0;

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
  Future<PullPage> pull(SyncCursor cursor) async {
    pullCalls += 1;
    return PullPage(
      remoteProfileId: RemoteProfileId(_remoteProfileId),
      epoch: cursor.epoch,
      fromSeq: cursor.serverSeq,
      toSeq: cursor.serverSeq,
      changes: const <RemoteChange>[],
      nextCursor: cursor,
      hasMore: alwaysHasMore,
    );
  }

  Set<String> get pushedGroupIds => batches
      .expand((PushBatch batch) => batch.groups)
      .map((SemanticGroup group) => group.groupId)
      .toSet();
}

final class _CapturingClient extends http.BaseClient {
  String? requestBody;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requestBody = await request.finalize().bytesToString();
    return http.StreamedResponse(
      Stream<List<int>>.value(utf8.encode('{"server_epoch":0,"results":[]}')),
      200,
      headers: const <String, String>{'content-type': 'application/json'},
    );
  }
}

void main() {
  late ForgeSchemaDatabase db;
  late DriftUnitOfWork unitOfWork;
  late FakeClock clock;
  late SyncIdentityTranslator identity;
  late PushEnvelopeBuilder envelopeBuilder;

  setUp(() async {
    db = openSchemaDatabase();
    await insertProfile(db, id: _profileId);
    unitOfWork = DriftUnitOfWork(db, activeProfileResolver: () => _profileId);
    clock = FakeClock(initialUtc: DateTime.utc(2026, 8, 6));
    identity = SyncIdentityTranslator(
      SyncProfileLink(
        localProfileId: ProfileId(_profileId),
        backend: _backend,
        ownerUserId: OwnerUserId('owner-budget'),
        remoteProfileId: RemoteProfileId(_remoteProfileId),
        state: SyncLinkState.linked,
      ),
    );
    envelopeBuilder = PushEnvelopeBuilder(
      translator: identity,
      manifest: buildForgeReplicationManifestV1(),
    );
  });

  tearDown(() => db.close());

  SupabaseSyncEngine buildEngine({
    required _RecordingTransport transport,
    required SyncEngineWorkBudget budget,
  }) => SupabaseSyncEngine(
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
    deviceId: DeviceId(_deviceId),
    backend: _backend,
    workBudget: budget,
  );

  PushBatch batchFor(String groupId, String displayName) {
    final SemanticGroup group = SemanticGroup(
      groupId: groupId,
      snapshotEpoch: 0,
      operations: <SyncOperation>[
        SyncOperation(
          operationId: 'op-$groupId',
          index: 0,
          entityType: 'tag',
          entityId: 'entity-$groupId',
          kind: SyncOperationKind.insert,
          payload: <String, Object?>{
            'normalized_name': displayName.toLowerCase(),
            'display_name': displayName,
          },
        ),
      ],
    );
    return envelopeBuilder.build(
      localProfileId: ProfileId(_profileId),
      deviceId: _deviceId,
      epoch: SnapshotEpoch.genesis,
      groups: <SemanticGroup>[group],
    );
  }

  Future<void> enqueue(
    String groupId,
    String displayName,
  ) => db.customStatement(
    'INSERT INTO outbox_mutations '
    '(operation_id, profile_id, group_id, group_index, group_count, '
    'entity_type, entity_id, op_kind, changed_fields, base_row_version, '
    'base_field_versions, snapshot_epoch, payload, next_attempt_utc, state, '
    'created_at_utc, updated_at_utc) '
    "VALUES (?, ?, ?, 0, 1, 'tag', ?, 'insert', NULL, NULL, NULL, 0, ?, 0, "
    "'pending', 0, 0)",
    <Object?>[
      'op-$groupId',
      _profileId,
      groupId,
      'entity-$groupId',
      jsonEncode(<String, Object?>{
        'normalized_name': displayName.toLowerCase(),
        'display_name': displayName,
      }),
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

  testWithEvidence(
    _evidence('WIRE-BYTE-PARITY'),
    'budget serialization exactly matches concrete transport HTTP body',
    () async {
      final PushBatch batch = batchFor('g-wire', 'Wire');
      final _CapturingClient client = _CapturingClient();
      final SupabaseSyncTransport transport = SupabaseSyncTransport(
        baseUrl: Uri.parse('https://example.invalid'),
        anonKey: 'synthetic-anon-key',
        session: MutableSupabaseSyncSession(
          accessToken: 'synthetic-token',
          remoteProfileId: RemoteProfileId(_remoteProfileId),
        ),
        client: client,
      );

      await transport.push(batch);

      final String expected = SupabaseSyncEngine.serializePushEnvelope(batch);
      expect(client.requestBody, expected);
      expect(
        SupabaseSyncEngine.serializedPushEnvelopeBytes(batch),
        utf8.encode(client.requestBody!).length,
      );
    },
  );

  testWithEvidence(
    _evidence('OVERSIZED-ATOMIC-GROUP-DEFERRED'),
    'oversized group stays pending while later fitting group is sent safely',
    () async {
      final String largeName = List<String>.filled(2000, 'x').join();
      const String smallName = 'small';
      final int smallBytes = SupabaseSyncEngine.serializedPushEnvelopeBytes(
        batchFor('g2-small', smallName),
      );
      expect(
        SupabaseSyncEngine.serializedPushEnvelopeBytes(
          batchFor('g1-large', largeName),
        ),
        greaterThan(smallBytes),
      );
      await enqueue('g1-large', largeName);
      await enqueue('g2-small', smallName);
      final _RecordingTransport transport = _RecordingTransport();
      final SupabaseSyncEngine engine = buildEngine(
        transport: transport,
        budget: SyncEngineWorkBudget(
          maxPullPages: 1,
          maxPushGroups: 2,
          maxSerializedPushBytes: smallBytes,
        ),
      );

      final PushSummary summary = await engine.pushPending();

      expect(transport.pushedGroupIds, <String>{'g2-small'});
      expect(summary.serializedBytes, smallBytes);
      expect(summary.undeliverable, hasLength(1));
      expect(
        summary.undeliverable.single.classification,
        UndeliverableGroupClassification.serializedEnvelopeOverBudget,
      );
      expect(
        summary.undeliverable.single.reason,
        'serialized_envelope_exceeds_hard_cap',
      );
      expect(await stateOf('g1-large'), 'pending');
      expect(await stateOf('g2-small'), 'acknowledged');
    },
  );

  testWithEvidence(
    _evidence('CUMULATIVE-BYTE-WORK-BOUND'),
    'one run stops before cumulative serialized bytes breach hard cap',
    () async {
      const String name = 'same';
      final int firstBytes = SupabaseSyncEngine.serializedPushEnvelopeBytes(
        batchFor('g1', name),
      );
      await enqueue('g1', name);
      await enqueue('g2', name);
      await enqueue('g3', name);
      final _RecordingTransport transport = _RecordingTransport();
      final SupabaseSyncEngine engine = buildEngine(
        transport: transport,
        budget: SyncEngineWorkBudget(
          maxPullPages: 1,
          maxPushGroups: 3,
          maxSerializedPushBytes: firstBytes,
        ),
      );

      final PushSummary summary = await engine.pushPending();

      expect(transport.pushedGroupIds, <String>{'g1'});
      expect(summary.pushed, 1);
      expect(summary.serializedBytes, firstBytes);
      expect(await stateOf('g2'), 'pending');
      expect(await stateOf('g3'), 'pending');
    },
  );

  testWithEvidence(
    _evidence('PUSH-GROUP-WORK-BOUND'),
    'one push operation enumerates and sends no more than configured groups',
    () async {
      for (int i = 0; i < 5; i += 1) {
        await enqueue('g$i', 'name-$i');
      }
      final _RecordingTransport transport = _RecordingTransport();
      final SupabaseSyncEngine engine = buildEngine(
        transport: transport,
        budget: SyncEngineWorkBudget(
          maxPullPages: 1,
          maxPushGroups: 2,
          maxSerializedPushBytes: 1 << 20,
        ),
      );

      final PushSummary summary = await engine.pushPending();

      expect(summary.pushed, 2);
      expect(transport.pushedGroupIds, <String>{'g0', 'g1'});
      expect(await stateOf('g2'), 'pending');
      expect(await stateOf('g4'), 'pending');
    },
  );

  testWithEvidence(
    _evidence('CONFIGURED-PULL-PAGE-CAP'),
    'configured lower pull cap bounds one operation without claiming head',
    () async {
      final _RecordingTransport transport = _RecordingTransport(
        alwaysHasMore: true,
      );
      final SupabaseSyncEngine engine = buildEngine(
        transport: transport,
        budget: SyncEngineWorkBudget(
          maxPullPages: 3,
          maxPushGroups: 1,
          maxSerializedPushBytes: 1024,
        ),
      );

      final PullSummary summary = await engine.pullToHead();

      expect(summary.pages, 3);
      expect(summary.reachedHead, isFalse);
      expect(transport.pullCalls, 3);
    },
  );

  testWithEvidence(
    _evidence('ABSOLUTE-PULL-PAGE-CAP'),
    'configured higher pull cap cannot exceed historical 64-page ceiling',
    () async {
      final _RecordingTransport transport = _RecordingTransport(
        alwaysHasMore: true,
      );
      final SupabaseSyncEngine engine = buildEngine(
        transport: transport,
        budget: SyncEngineWorkBudget(
          maxPullPages: 1000,
          maxPushGroups: 1,
          maxSerializedPushBytes: 1024,
        ),
      );

      final PullSummary summary = await engine.pullToHead();

      expect(summary.pages, SyncEngineWorkBudget.absoluteMaxPullPages);
      expect(summary.reachedHead, isFalse);
      expect(transport.pullCalls, SyncEngineWorkBudget.absoluteMaxPullPages);
    },
  );

  testWithEvidence(
    _evidence('REMOTE-HEAD-PROVED'),
    'a terminal pull page proves inbound completeness',
    () async {
      final _RecordingTransport transport = _RecordingTransport();
      final SupabaseSyncEngine engine = buildEngine(
        transport: transport,
        budget: SyncEngineWorkBudget(
          maxPullPages: 3,
          maxPushGroups: 1,
          maxSerializedPushBytes: 1024,
        ),
      );

      final PullSummary summary = await engine.pullToHead();

      expect(summary.pages, 1);
      expect(summary.reachedHead, isTrue);
      expect(transport.pullCalls, 1);
    },
  );

  testWithEvidence(
    _evidence('POSITIVE-LIMITS-REQUIRED'),
    'all engine work budgets reject non-positive values',
    () {
      expect(
        () => SyncEngineWorkBudget(maxPullPages: 0),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => SyncEngineWorkBudget(maxPushGroups: 0),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => SyncEngineWorkBudget(maxSerializedPushBytes: 0),
        throwsA(isA<ArgumentError>()),
      );
    },
  );
}
