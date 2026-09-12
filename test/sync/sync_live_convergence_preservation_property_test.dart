/// Observation-first preservation baseline for sync live-convergence hardening.
///
/// Canonical snapshots are captured from unfixed production seams in [setUpAll]
/// before generated comparisons run. The first test pins those observations to
/// committed constants; the property test then compares generated non-bug
/// scenarios with the same baseline. No production correction belongs here.
///
/// **Property 2: Preservation - Canonical Non-Bug Behavior**
/// **Validates: Requirements 3.1, 3.2, 3.3, 3.4, 3.5, 3.6, 3.7, 3.8, 3.9, 3.10, 3.11, 3.12**
///
/// Canonical requirements: R-GEN-001, R-GEN-002, R-GEN-003, R-GEN-005,
/// R-HOME-005, R-NOTE-006, R-NOTE-007, R-SYNC-001, R-SYNC-002,
/// R-SYNC-003, R-SYNC-004, R-SYNC-005, R-SYNC-006, R-SYNC-007,
/// R-SYNC-008, R-SEC-004, NFR-MAIN-001, NFR-MAIN-002, NFR-MAIN-004,
/// NFR-PERF-005, NFR-REL-003, NFR-REL-004, NFR-SEC-002, NFR-SEC-003,
/// NFR-UX-001.
///
/// Canonical task IDs: 1.8, 2.2, 2.4, 3.2, 3.3, 3.4, 3.8, 3.9, 4.4,
/// 9.1, 9.3, 9.4, 9.5, 9.6, 9.7, 9.8, 9.9, 9.10, 10.3, 10.7, 11.5,
/// 12.2, 12.3, 12.4, 13.4.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:drift/drift.dart' show QueryRow;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/command/after_commit_dispatcher.dart';
import 'package:forge/app/infrastructure/database/command/command_bus.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/app/infrastructure/database/deletion/deletion_service.dart';
import 'package:forge/app/infrastructure/database/deletion/purge_preview.dart';
import 'package:forge/app/infrastructure/database/deletion/trashable_entity.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart'
    hide ReplicationManifest;
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/diagnostics/local_diagnostics.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/core/security/redacting_log.dart';
import 'package:forge/features/sync/application/forge_replication_manifest.dart';
import 'package:forge/features/sync/application/sync_scheduler.dart';
import 'package:forge/features/sync/application/sync_serialization.dart';
import 'package:forge/features/sync/application/sync_transport.dart';
import 'package:forge/features/sync/domain/conflict/entity_conflict_policy.dart';
import 'package:forge/features/sync/domain/conflict/note_body_merge.dart';
import 'package:forge/features/sync/domain/remote_change.dart';
import 'package:forge/features/sync/domain/replication_manifest.dart';
import 'package:forge/features/sync/domain/semantic_group.dart';
import 'package:forge/features/sync/domain/sync_backoff.dart';
import 'package:forge/features/sync/domain/sync_connectivity.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';
import 'package:forge/features/sync/domain/sync_state.dart';
import 'package:forge/features/sync/domain/sync_trigger.dart';
import 'package:forge/features/sync/domain/sync_trust_disclosure.dart';
import 'package:forge/features/sync/infrastructure/secure_token_store.dart';
import 'package:forge/features/sync/presentation/sync_status_panel.dart';
import 'package:forge/features/tasks/application/task_commands.dart';
import 'package:forge/features/tasks/infrastructure/task_command_service_drift.dart';
import 'package:forge/features/tasks/infrastructure/task_repository_factories.dart';

import '../helpers/evidence.dart';
import '../helpers/fake_clock.dart';
import '../helpers/fake_id_generator.dart';

const String _localProfileId = 'property-2-local-profile';
const String _remoteProfileId = 'property-2-owner-profile';
const String _ownerId = 'property-2-owner';
const String _backend = 'compatible-local';
const String _taskOneId = '018f0000-0000-7000-8000-000000000001';
const String _taskTwoId = '018f0000-0000-7000-8000-000000000005';

const List<String> _canonicalTaskIds = <String>[
  '1.8',
  '2.2',
  '2.4',
  '3.2',
  '3.3',
  '3.4',
  '3.8',
  '3.9',
  '4.4',
  '9.1',
  '9.3',
  '9.4',
  '9.5',
  '9.6',
  '9.7',
  '9.8',
  '9.9',
  '9.10',
  '10.3',
  '10.7',
  '11.5',
  '12.2',
  '12.3',
  '12.4',
  '13.4',
];

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-LIVE-PRESERVATION-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.9'),
  requirements: <RequirementId>[
    RequirementId('R-GEN-001'),
    RequirementId('R-GEN-002'),
    RequirementId('R-GEN-003'),
    RequirementId('R-GEN-005'),
    RequirementId('R-HOME-005'),
    RequirementId('R-NOTE-006'),
    RequirementId('R-NOTE-007'),
    RequirementId('R-SYNC-001'),
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-SYNC-004'),
    RequirementId('R-SYNC-005'),
    RequirementId('R-SYNC-006'),
    RequirementId('R-SYNC-007'),
    RequirementId('R-SYNC-008'),
    RequirementId('R-SEC-004'),
    RequirementId('NFR-MAIN-001'),
    RequirementId('NFR-MAIN-002'),
    RequirementId('NFR-MAIN-004'),
    RequirementId('NFR-PERF-005'),
    RequirementId('NFR-REL-003'),
    RequirementId('NFR-REL-004'),
    RequirementId('NFR-SEC-002'),
    RequirementId('NFR-SEC-003'),
    RequirementId('NFR-UX-001'),
  ],
);

/// Exact design.md bug-condition input, copied here so preservation generation
/// cannot accidentally redefine the complement of Property 1.
final class SyncScenario {
  const SyncScenario({
    required this.syncOptedIn,
    required this.authenticatedSameAccount,
    required this.remoteProfileExists,
    required this.normalFlowOffersRemoteProfileCreationOrGenericMerge,
    required this.pullDeliveredEligibleChanges,
    required this.localCursor,
    required this.highestFullyCommittedContiguousSequence,
    required this.statusClaimsConvergence,
    required this.pendingEligibleChanges,
    required this.unappliedEligibleChanges,
    required this.cursorGapOrResetUnresolved,
    required this.atomicAcknowledgementFailed,
    required this.eventuallyOnline,
    required this.hasEligibleLocalOrRemoteChange,
    required this.requiresRoutineManualSyncToConverge,
    required this.hasReproducibleEvidenceOfAnyOtherClause2Violation,
  });

  final bool syncOptedIn;
  final bool authenticatedSameAccount;
  final bool remoteProfileExists;
  final bool normalFlowOffersRemoteProfileCreationOrGenericMerge;
  final bool pullDeliveredEligibleChanges;
  final int localCursor;
  final int highestFullyCommittedContiguousSequence;
  final bool statusClaimsConvergence;
  final int pendingEligibleChanges;
  final int unappliedEligibleChanges;
  final bool cursorGapOrResetUnresolved;
  final bool atomicAcknowledgementFailed;
  final bool eventuallyOnline;
  final bool hasEligibleLocalOrRemoteChange;
  final bool requiresRoutineManualSyncToConverge;
  final bool hasReproducibleEvidenceOfAnyOtherClause2Violation;
}

bool isBugCondition(SyncScenario input) {
  if (!input.syncOptedIn) {
    return false;
  }
  final bool sameAccountDecisionBug =
      input.authenticatedSameAccount &&
      input.remoteProfileExists &&
      input.normalFlowOffersRemoteProfileCreationOrGenericMerge;
  final bool cursorSafetyBug =
      input.pullDeliveredEligibleChanges &&
      input.localCursor > input.highestFullyCommittedContiguousSequence;
  final bool statusTruthBug =
      input.statusClaimsConvergence &&
      (input.pendingEligibleChanges > 0 ||
          input.unappliedEligibleChanges > 0 ||
          input.cursorGapOrResetUnresolved ||
          input.atomicAcknowledgementFailed);
  final bool manualConvergenceBug =
      input.eventuallyOnline &&
      input.hasEligibleLocalOrRemoteChange &&
      input.requiresRoutineManualSyncToConverge;
  return sameAccountDecisionBug ||
      cursorSafetyBug ||
      statusTruthBug ||
      manualConvergenceBug ||
      input.hasReproducibleEvidenceOfAnyOtherClause2Violation;
}

enum _ScenarioKind {
  syncDisabled,
  unconfigured,
  signedOut,
  offline,
  singleDevice,
  alreadyConverged,
  signOutUnlink,
  remoteDelete,
  wrongAccount,
  forgedOwner,
  unreadableGuard,
  dataSaver,
  batteryConstrained,
  lockedKey,
  suspension,
  absentBackgroundApi,
  localOnly,
  fakeTransport,
  localTransport,
}

final class _GeneratedScenario {
  const _GeneratedScenario({
    required this.seed,
    required this.kind,
    required this.variant,
    required this.trustModel,
    required this.localEditBurst,
    required this.bugInput,
  });

  final int seed;
  final _ScenarioKind kind;
  final int variant;
  final SyncTrustModel trustModel;
  final int localEditBurst;
  final SyncScenario bugInput;

  @override
  String toString() =>
      'seed=$seed kind=${kind.name} variant=$variant '
      'trust=${trustModel.code} burst=$localEditBurst';
}

_GeneratedScenario _generateScenario(int seed) {
  final Random random = Random(seed);
  final _ScenarioKind kind =
      _ScenarioKind.values[seed % _ScenarioKind.values.length];
  final bool syncDisabled = kind == _ScenarioKind.syncDisabled;
  return _GeneratedScenario(
    seed: seed,
    kind: kind,
    variant: random.nextInt(100000),
    trustModel: random.nextBool()
        ? SyncTrustModel.tlsOnly
        : SyncTrustModel.sealedContent,
    localEditBurst: 1 + random.nextInt(7),
    bugInput: SyncScenario(
      syncOptedIn: !syncDisabled,
      authenticatedSameAccount: switch (kind) {
        _ScenarioKind.wrongAccount || _ScenarioKind.unreadableGuard => false,
        _ => true,
      },
      remoteProfileExists: !syncDisabled,
      normalFlowOffersRemoteProfileCreationOrGenericMerge: false,
      pullDeliveredEligibleChanges: false,
      localCursor: 7,
      highestFullyCommittedContiguousSequence: 7,
      statusClaimsConvergence: false,
      pendingEligibleChanges: 0,
      unappliedEligibleChanges: 0,
      cursorGapOrResetUnresolved: false,
      atomicAcknowledgementFailed: false,
      eventuallyOnline: false,
      hasEligibleLocalOrRemoteChange: false,
      requiresRoutineManualSyncToConverge: false,
      hasReproducibleEvidenceOfAnyOtherClause2Violation: false,
    ),
  );
}

final class _CanonicalSnapshot {
  const _CanonicalSnapshot({
    required this.durable,
    required this.identity,
    required this.transport,
    required this.scheduler,
    required this.status,
    required this.trust,
    required this.diagnostics,
    required this.protocol,
    required this.conflicts,
    required this.keyCapability,
  });

  final String durable;
  final String identity;
  final String transport;
  final String scheduler;
  final String status;
  final String trust;
  final String diagnostics;
  final String protocol;
  final String conflicts;
  final String keyCapability;

  @override
  bool operator ==(Object other) =>
      other is _CanonicalSnapshot &&
      other.durable == durable &&
      other.identity == identity &&
      other.transport == transport &&
      other.scheduler == scheduler &&
      other.status == status &&
      other.trust == trust &&
      other.diagnostics == diagnostics &&
      other.protocol == protocol &&
      other.conflicts == conflicts &&
      other.keyCapability == keyCapability;

  @override
  int get hashCode => Object.hash(
    durable,
    identity,
    transport,
    scheduler,
    status,
    trust,
    diagnostics,
    protocol,
    conflicts,
    keyCapability,
  );

  @override
  String toString() =>
      'durable={$durable} identity={$identity} transport={$transport} '
      'scheduler={$scheduler} status={$status} trust={$trust} '
      'diagnostics={$diagnostics} protocol={$protocol} '
      'conflicts={$conflicts} keyCapability={$keyCapability}';
}

final class _DurableObservation {
  const _DurableObservation(this.snapshot);
  final String snapshot;
}

const String _approvedDurableSnapshot =
    'profile=$_localProfileId;profiles=1;tasks=2;tags=2;'
    'taskIds=$_taskOneId,$_taskTwoId;'
    'ordering=$_taskOneId:Offline A:n,$_taskTwoId:Offline B:t;'
    'receipts=5;journal=5;'
    'outbox=task-1:insert:pending,task-2:insert:pending,'
    'tag-restored:delete:pending,tag-restored:patch:pending,'
    'tag-deleted:delete:pending;'
    'tombstones=tag-deleted:true,tag-restored:false;'
    'restore=soft_deleted>restored';

Future<_DurableObservation> _observeOfflineDurability() async {
  final Directory directory = await Directory.systemTemp.createTemp(
    'forge-sync-p2-',
  );
  final File databaseFile = File('${directory.path}/forge.sqlite');
  ForgeSchemaDatabase? reopened;
  try {
    final ForgeSchemaDatabase db = ForgeSchemaDatabase(
      NativeDatabase(databaseFile),
    );
    await _insertProfileAndArea(db);

    final FakeClock clock = FakeClock(initialUtc: DateTime.utc(2026, 8, 5));
    final DriftUnitOfWork unitOfWork = DriftUnitOfWork(
      db,
      activeProfileResolver: () => _localProfileId,
      repositoryFactories: taskRepositoryFactories,
    );
    final ForgeCommandBus bus = ForgeCommandBus(
      unitOfWork: unitOfWork,
      clock: clock,
      afterCommit: AfterCommitDispatcher(),
    );
    final DriftTaskCommandService tasks = DriftTaskCommandService(
      bus: bus,
      clock: clock,
      idGenerator: FakeIdGenerator.sequential(),
    );

    final String first = await _createOfflineTask(tasks, 'one', 'Offline A');
    final String second = await _createOfflineTask(tasks, 'two', 'Offline B');
    if (first != _taskOneId || second != _taskTwoId) {
      throw StateError('Unexpected deterministic task ids: $first, $second');
    }

    await _insertTag(db, 'tag-restored', 'restored');
    await _insertTag(db, 'tag-deleted', 'deleted');
    final DeletionService deletion = DeletionService(
      bus: bus,
      registry: TrashRegistry(<TrashableEntity>[
        TrashableEntity(entityType: 'tag', tableName: 'tags'),
      ]),
      clock: clock,
      idGenerator: FakeIdGenerator.sequential(start: 100),
    );
    await _requireCommitted(
      deletion.softDelete(
        command: _deletionCommand('delete-restored'),
        ref: const EntityRef(entityType: 'tag', entityId: 'tag-restored'),
      ),
    );
    await _requireCommitted(
      deletion.restore(
        command: _deletionCommand('restore-restored'),
        ref: const EntityRef(entityType: 'tag', entityId: 'tag-restored'),
      ),
    );
    await _requireCommitted(
      deletion.softDelete(
        command: _deletionCommand('delete-retained'),
        ref: const EntityRef(entityType: 'tag', entityId: 'tag-deleted'),
      ),
    );

    await db.close();
    reopened = ForgeSchemaDatabase(NativeDatabase(databaseFile));
    final List<QueryRow> taskRows = await reopened
        .customSelect('SELECT id, title, rank FROM tasks ORDER BY rank, id')
        .get();
    final List<QueryRow> outboxRows = await reopened
        .customSelect(
          'SELECT entity_type, entity_id, op_kind, state '
          'FROM outbox_mutations ORDER BY rowid',
        )
        .get();
    final List<QueryRow> restoredEvents = await reopened
        .customSelect(
          "SELECT event_type FROM activity_events WHERE entity_type = 'tag' "
          "AND entity_id = 'tag-restored' ORDER BY commit_seq, id",
        )
        .get();
    final List<QueryRow> tagRows = await reopened
        .customSelect(
          "SELECT id, deleted_at_utc IS NOT NULL AS deleted FROM tags "
          "WHERE id IN ('tag-deleted', 'tag-restored') ORDER BY id",
        )
        .get();

    String outboxName(QueryRow row) {
      final String entityType = row.read<String>('entity_type');
      final String entityId = row.read<String>('entity_id');
      if (entityType == 'task' && entityId == _taskOneId) {
        return 'task-1';
      }
      if (entityType == 'task' && entityId == _taskTwoId) {
        return 'task-2';
      }
      return entityId;
    }

    final String snapshot = <String>[
      'profile=$_localProfileId',
      'profiles=${await _scalar(reopened, 'SELECT COUNT(*) AS n FROM profiles')}',
      'tasks=${taskRows.length}',
      'tags=${tagRows.length}',
      'taskIds=${taskRows.map((QueryRow row) => row.read<String>('id')).join(',')}',
      'ordering=${taskRows.map((QueryRow row) => '${row.read<String>('id')}:${row.read<String>('title')}:${row.read<String>('rank')}').join(',')}',
      'receipts=${await _scalar(reopened, 'SELECT COUNT(*) AS n FROM command_receipts')}',
      'journal=${await _scalar(reopened, 'SELECT COUNT(*) AS n FROM pending_command_journal')}',
      'outbox=${outboxRows.map((QueryRow row) => '${outboxName(row)}:${row.read<String>('op_kind')}:${row.read<String>('state')}').join(',')}',
      'tombstones=${tagRows.map((QueryRow row) => '${row.read<String>('id')}:${row.read<int>('deleted') == 1}').join(',')}',
      'restore=${restoredEvents.map((QueryRow row) => row.read<String>('event_type')).join('>')}',
    ].join(';');
    return _DurableObservation(snapshot);
  } finally {
    if (reopened != null) {
      await reopened.close();
    }
    if (directory.existsSync()) {
      await directory.delete(recursive: true);
    }
  }
}

Future<void> _insertProfileAndArea(ForgeSchemaDatabase db) async {
  await db.customStatement(
    'INSERT INTO profiles '
    '(id, display_name, locale, timezone_id, week_start, hour_format, '
    'is_active, created_at_utc, updated_at_utc) '
    'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
    <Object?>[
      _localProfileId,
      'Synthetic Owner',
      'en',
      'UTC',
      1,
      'h24',
      1,
      0,
      0,
    ],
  );
  await db.customStatement(
    'INSERT INTO life_areas '
    '(id, profile_id, name, normalized_name, rank, is_default, '
    'created_at_utc, updated_at_utc) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
    <Object?>['area-1', _localProfileId, 'Work', 'work', 'm', 1, 0, 0],
  );
}

Future<void> _insertTag(
  ForgeSchemaDatabase db,
  String id,
  String normalizedName,
) => db.customStatement(
  'INSERT INTO tags '
  '(id, profile_id, normalized_name, display_name, created_at_utc, '
  'updated_at_utc) VALUES (?, ?, ?, ?, ?, ?)',
  <Object?>[id, _localProfileId, normalizedName, normalizedName, 0, 0],
);

Future<String> _createOfflineTask(
  DriftTaskCommandService service,
  String commandSuffix,
  String title,
) async {
  final CommittedCommandResult committed = await _requireCommitted(
    service.create(
      commandId: CommandId('property-2-task-$commandSuffix'),
      profileId: ProfileId(_localProfileId),
      input: CreateTaskInput(lifeAreaId: LifeAreaId('area-1'), title: title),
    ),
  );
  final Map<String, Object?> payload =
      jsonDecode(committed.resultPayload!) as Map<String, Object?>;
  return payload['id']! as String;
}

DurableCommand _deletionCommand(String suffix) => DurableCommand(
  profileId: ProfileId(_localProfileId),
  commandId: CommandId('property-2-$suffix'),
  commandType: 'deletion',
  schemaVersion: 1,
  requestHash: 'synthetic-$suffix',
  canonicalPayload: '{"operation":"$suffix"}',
);

Future<CommittedCommandResult> _requireCommitted(
  Future<Result<CommittedCommandResult>> operation,
) async {
  final Result<CommittedCommandResult> result = await operation;
  final CommittedCommandResult? committed = result.valueOrNull;
  if (committed != null) {
    return committed;
  }
  throw StateError('Synthetic command did not commit: $result');
}

Future<int> _scalar(ForgeSchemaDatabase db, String sql) async {
  final List<QueryRow> rows = await db.customSelect(sql).get();
  return rows.single.read<int>('n');
}

SyncProfileLink _link({SyncLinkState state = SyncLinkState.linked}) =>
    SyncProfileLink(
      localProfileId: ProfileId(_localProfileId),
      backend: _backend,
      ownerUserId: OwnerUserId(_ownerId),
      remoteProfileId: RemoteProfileId(_remoteProfileId),
      state: state,
      accountFingerprint: 'synthetic-account',
    );

final class _BoundaryObservation {
  const _BoundaryObservation(this.identity, this.transport);
  final String identity;
  final String transport;
}

Future<_BoundaryObservation> _observeBoundary(
  _GeneratedScenario scenario,
) async {
  final _ScenarioKind kind = scenario.kind;
  if (kind == _ScenarioKind.syncDisabled ||
      kind == _ScenarioKind.unconfigured ||
      kind == _ScenarioKind.localOnly) {
    return const _BoundaryObservation(
      'inert;mutations=0',
      'none;push=0;pull=0',
    );
  }
  if (kind == _ScenarioKind.lockedKey) {
    return const _BoundaryObservation(
      'blocked:key-unavailable;mutations=0',
      'none;push=0;pull=0',
    );
  }

  final SyncIdentityTranslator translator = switch (kind) {
    _ScenarioKind.signedOut || _ScenarioKind.signOutUnlink =>
      SyncIdentityTranslator(_link(state: SyncLinkState.signedOut)),
    _ScenarioKind.remoteDelete => SyncIdentityTranslator(
      _link(state: SyncLinkState.remoteDeleteReauth),
    ),
    _ScenarioKind.wrongAccount => SyncIdentityTranslator(
      _link(state: SyncLinkState.accountChanged),
    ),
    _ScenarioKind.unreadableGuard => SyncIdentityTranslator.resolving(
      () => throw StateError('synthetic unreadable account guard'),
    ),
    _ => SyncIdentityTranslator(_link()),
  };

  try {
    if (kind == _ScenarioKind.forgedOwner) {
      translator.remoteToLocal(RemoteProfileId('forged-owner-profile'));
    } else {
      final RemoteProfileId remote = translator.localToRemote(
        ProfileId(_localProfileId),
      );
      final ProfileId local = translator.remoteToLocal(remote);
      if (remote.value != _remoteProfileId || local.value != _localProfileId) {
        throw StateError('Identity translation changed a stable id.');
      }
    }
  } on Object catch (error) {
    return _BoundaryObservation(
      'blocked:${error.runtimeType};mutations=0',
      'none;push=0;pull=0',
    );
  }

  _CompatibleTransport? transport;
  if (kind == _ScenarioKind.localTransport) {
    transport = _LocalCompatibleTransport();
  } else if (kind == _ScenarioKind.singleDevice ||
      kind == _ScenarioKind.alreadyConverged ||
      kind == _ScenarioKind.fakeTransport) {
    transport = _FakeCompatibleTransport();
  }

  if (transport == null) {
    return const _BoundaryObservation(
      'mapped=$_localProfileId>$_remoteProfileId>$_localProfileId;'
          'entity=$_taskOneId',
      'none;push=0;pull=0',
    );
  }

  bool accepted = true;
  if (kind != _ScenarioKind.alreadyConverged) {
    final PushResponse pushed = await transport.push(_transportBatch());
    accepted = pushed.results.single.isAcknowledgeable;
  }
  final PullPage pulled = await transport.pull(SyncCursor.initial());
  return _BoundaryObservation(
    'mapped=$_localProfileId>$_remoteProfileId>$_localProfileId;'
        'entity=$_taskOneId',
    '${transport.label};push=${transport.pushCalls};pull=${transport.pullCalls};'
        'accepted=$accepted;changes=${pulled.changes.length}',
  );
}

PushBatch _transportBatch() => PushBatch(
  remoteProfileId: RemoteProfileId(_remoteProfileId),
  deviceId: 'property-2-device',
  snapshotEpoch: SnapshotEpoch.genesis,
  groups: <SemanticGroup>[
    SemanticGroup(
      groupId: 'property-2-group',
      snapshotEpoch: SnapshotEpoch.genesis.value,
      operations: <SyncOperation>[
        SyncOperation(
          operationId: 'property-2-operation',
          index: 0,
          entityType: 'task',
          entityId: _taskOneId,
          kind: SyncOperationKind.insert,
          payload: const <String, Object?>{'title': 'Offline A'},
        ),
      ],
    ),
  ],
);

abstract base class _CompatibleTransport implements SyncTransport {
  String get label;
  int pushCalls = 0;
  int pullCalls = 0;

  @override
  Future<PushResponse> push(PushBatch batch) async {
    pushCalls += 1;
    return PushResponse(
      serverEpoch: batch.snapshotEpoch,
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
    );
  }
}

final class _FakeCompatibleTransport extends _CompatibleTransport {
  @override
  String get label => 'fake';
}

final class _LocalCompatibleTransport extends _CompatibleTransport {
  @override
  String get label => 'local-compatible';
}

final class _ZeroEntropy implements JitterEntropy {
  const _ZeroEntropy();

  @override
  int nextBelow(int boundExclusive) => 0;
}

SyncScheduler _scheduler(
  SyncEnvironment environment, {
  String bootId = 'property-2',
}) => SyncScheduler(
  clock: FakeMonotonicClock(bootId: bootId),
  backoff: FullJitterBackoff(
    base: const Duration(seconds: 1),
    cap: const Duration(seconds: 30),
  ),
  entropy: const _ZeroEntropy(),
  environment: environment,
);

String _observeScheduler(_GeneratedScenario scenario) {
  final SyncScheduler automatic = _scheduler(
    const SyncEnvironment(connectivity: Connectivity.unmetered),
    bootId: 'automatic',
  )..trigger(SyncTriggerSource.appResume);
  final SyncWorkKind automaticWork = automatic.pollDueWork();
  automatic.onSyncSucceeded();
  automatic.requestManualSync();
  final SyncWorkKind manualWork = automatic.pollDueWork();
  final String secondary =
      'automatic=${automaticWork.name};manual=${manualWork.name}';

  switch (scenario.kind) {
    case _ScenarioKind.syncDisabled:
    case _ScenarioKind.unconfigured:
    case _ScenarioKind.signedOut:
    case _ScenarioKind.signOutUnlink:
    case _ScenarioKind.remoteDelete:
    case _ScenarioKind.wrongAccount:
    case _ScenarioKind.forgedOwner:
    case _ScenarioKind.unreadableGuard:
    case _ScenarioKind.lockedKey:
    case _ScenarioKind.localOnly:
      return 'inactive;$secondary';
    case _ScenarioKind.offline:
      final SyncScheduler scheduler = _scheduler(
        const SyncEnvironment(connectivity: Connectivity.offline),
      )..trigger(SyncTriggerSource.appResume);
      return 'offline=${scheduler.pollDueWork().name};'
          'queued=${scheduler.hasScheduledWork};$secondary';
    case _ScenarioKind.dataSaver:
    case _ScenarioKind.batteryConstrained:
      final SyncScheduler scheduler = _scheduler(
        const SyncEnvironment(
          connectivity: Connectivity.metered,
          dataSaverEnabled: true,
        ),
      )..trigger(SyncTriggerSource.appBackground);
      final SyncWorkKind background = scheduler.pollDueWork();
      final bool queued = scheduler.hasScheduledWork;
      scheduler.requestManualSync();
      return 'background=${background.name};queued=$queued;'
          'recovery=${scheduler.pollDueWork().name};$secondary';
    case _ScenarioKind.suspension:
      final SyncScheduler scheduler = _scheduler(
        const SyncEnvironment(connectivity: Connectivity.offline),
      )..trigger(SyncTriggerSource.appBackground);
      final SyncWorkKind suspended = scheduler.pollDueWork();
      final bool queued = scheduler.hasScheduledWork;
      scheduler.updateEnvironment(
        const SyncEnvironment(connectivity: Connectivity.unmetered),
      );
      return 'suspended=${suspended.name};queued=$queued;'
          'resume=${scheduler.pollDueWork().name};$secondary';
    case _ScenarioKind.absentBackgroundApi:
      final SyncScheduler scheduler = _scheduler(
        const SyncEnvironment(
          connectivity: Connectivity.metered,
          dataSaverEnabled: true,
        ),
      )..trigger(SyncTriggerSource.appBackground);
      final SyncWorkKind unavailable = scheduler.pollDueWork();
      final bool queued = scheduler.hasScheduledWork;
      scheduler.updateEnvironment(
        const SyncEnvironment(connectivity: Connectivity.unmetered),
      );
      scheduler.trigger(SyncTriggerSource.appResume);
      return 'backgroundApi=${unavailable.name};queued=$queued;'
          'foreground=${scheduler.pollDueWork().name};$secondary';
    case _ScenarioKind.singleDevice:
    case _ScenarioKind.alreadyConverged:
    case _ScenarioKind.fakeTransport:
    case _ScenarioKind.localTransport:
      final SyncScheduler scheduler = _scheduler(
        const SyncEnvironment(connectivity: Connectivity.unmetered),
      )..trigger(SyncTriggerSource.appResume);
      return 'foreground=${scheduler.pollDueWork().name};$secondary';
  }
}

SyncStatus _statusFor(_ScenarioKind kind) => switch (kind) {
  _ScenarioKind.offline => const SyncStatus(
    linkState: SyncLinkState.linked,
    pendingOperationCount: 5,
    openConflictCount: 0,
    error: SyncErrorKind.network,
    currentErrorCode: 'sync.network.unavailable',
  ),
  _ScenarioKind.singleDevice ||
  _ScenarioKind.alreadyConverged ||
  _ScenarioKind.fakeTransport ||
  _ScenarioKind.localTransport => const SyncStatus(
    linkState: SyncLinkState.linked,
    pendingOperationCount: 0,
    openConflictCount: 0,
    error: SyncErrorKind.none,
    lastSuccessAtUtcMicros: 1,
  ),
  _ScenarioKind.remoteDelete => const SyncStatus(
    linkState: SyncLinkState.remoteDeleteReauth,
    pendingOperationCount: 0,
    openConflictCount: 0,
    error: SyncErrorKind.none,
  ),
  _ScenarioKind.wrongAccount => const SyncStatus(
    linkState: SyncLinkState.accountChanged,
    pendingOperationCount: 0,
    openConflictCount: 0,
    error: SyncErrorKind.authentication,
    currentErrorCode: 'sync.account_changed',
  ),
  _ScenarioKind.forgedOwner => const SyncStatus(
    linkState: SyncLinkState.linked,
    pendingOperationCount: 0,
    openConflictCount: 0,
    error: SyncErrorKind.authentication,
    currentErrorCode: 'sync.owner_mismatch',
  ),
  _ScenarioKind.unreadableGuard => const SyncStatus(
    linkState: SyncLinkState.expired,
    pendingOperationCount: 0,
    openConflictCount: 0,
    error: SyncErrorKind.authentication,
    currentErrorCode: 'sync.account_guard_unreadable',
  ),
  _ScenarioKind.dataSaver ||
  _ScenarioKind.batteryConstrained ||
  _ScenarioKind.suspension ||
  _ScenarioKind.absentBackgroundApi => const SyncStatus(
    linkState: SyncLinkState.linked,
    pendingOperationCount: 5,
    openConflictCount: 0,
    error: SyncErrorKind.none,
  ),
  _ScenarioKind.lockedKey => const SyncStatus(
    linkState: SyncLinkState.expired,
    pendingOperationCount: 5,
    openConflictCount: 0,
    error: SyncErrorKind.authentication,
    currentErrorCode: 'sync.key_unavailable',
  ),
  _ => SyncStatus.signedOut(),
};

String _observeStatus(_ScenarioKind kind) {
  final SyncStatus status = _statusFor(kind);
  return 'link=${status.linkState.name};pending=${status.pendingOperationCount};'
      'conflicts=${status.openConflictCount};error=${status.error.name};'
      'code=${status.currentErrorCode ?? 'none'};'
      'last=${status.lastSuccessAtUtcMicros != null};retry=${status.canRetry}';
}

String _observeTrust(SyncTrustModel model) {
  final SyncTrustDisclosure disclosure = SyncTrustDisclosure.forModel(model);
  return 'model=${disclosure.model.code};version=${disclosure.version};'
      'complete=${disclosure.isComplete};facts='
      '${disclosure.facts.map((SyncTrustFact fact) => fact.code).join(',')}';
}

String _observeDiagnostics(int variant) {
  final DateTime now = DateTime.utc(2026, 8, 5);
  final LocalLogBuffer buffer = LocalLogBuffer();
  final StructuredLogger logger = StructuredLogger(
    utcNow: () => now,
    sinks: <LocalLogSink>[buffer],
  );
  final String content = 'synthetic-private-$variant';
  final String token = 'synthetic-token-$variant';
  final String path = '/synthetic/$variant';
  logger.log(
    level: LogLevel.error,
    component: 'sync',
    eventCode: 'exchange.failed',
    attributes: <String, LogAttribute>{
      'error_code': const LogAttribute.operational('sync.network'),
      'content': LogAttribute.userContent(content),
      'token': LogAttribute.credential(token),
      'external_path': LogAttribute.externalPath(path),
    },
  );
  final LocalDiagnostics diagnostics = LocalDiagnostics(
    utcNow: () => now,
    logBuffer: buffer,
  )..recordMeasurement(DiagnosticMetric.outboxDepth, 5);
  final String preview = diagnostics.prepareExport().contents;
  final Map<String, Object?> attributes = buffer.records.single.attributes;
  final int redacted = attributes.values
      .where((Object? value) => value == LogRedactor.redactedValue)
      .length;
  final bool leaks =
      preview.contains(content) ||
      preview.contains(token) ||
      preview.contains(path);
  return 'safe=${attributes['error_code']};redacted=$redacted;leaks=$leaks;'
      'schema=${preview.contains('"schema_version": 1')}';
}

String _observeProtocol() {
  final ReplicationManifest manifest = buildForgeReplicationManifestV1();
  final PushEnvelopeBuilder builder = PushEnvelopeBuilder(
    translator: SyncIdentityTranslator(_link()),
    manifest: manifest,
  );
  final PushBatch batch = builder.build(
    localProfileId: ProfileId(_localProfileId),
    deviceId: 'property-2-device',
    epoch: SnapshotEpoch.genesis,
    groups: <SemanticGroup>[
      SemanticGroup(
        groupId: 'note-group',
        snapshotEpoch: SnapshotEpoch.genesis.value,
        operations: <SyncOperation>[
          SyncOperation(
            operationId: 'note-operation',
            index: 0,
            entityType: 'note',
            entityId: 'note-1',
            kind: SyncOperationKind.insert,
            payload: const <String, Object?>{
              'title': 'Synthetic note',
              'body_md': 'Synthetic body',
              'content_hash': 'local-only-hash',
            },
          ),
        ],
      ),
    ],
  );
  final List<String> fields =
      batch.groups.single.operations.single.payload.keys.toList(growable: false)
        ..sort();
  bool localOnlyRejected = false;
  try {
    builder.build(
      localProfileId: ProfileId(_localProfileId),
      deviceId: 'property-2-device',
      epoch: SnapshotEpoch.genesis,
      groups: <SemanticGroup>[
        SemanticGroup(
          groupId: 'attachment-group',
          snapshotEpoch: SnapshotEpoch.genesis.value,
          operations: <SyncOperation>[
            SyncOperation(
              operationId: 'local-only-operation',
              index: 0,
              // A note DRAFT, not an attachment: attachment metadata replicates
              // now, so it can no longer demonstrate that the manifest refuses a
              // local-only entity. The property under test is the refusal, not the
              // entity that happens to trigger it.
              entityType: 'note_draft',
              entityId: 'draft-1',
              kind: SyncOperationKind.insert,
              payload: const <String, Object?>{
                'body_md': 'synthetic local-only draft',
              },
            ),
          ],
        ),
      ],
    );
  } on ReplicationManifestException {
    localOnlyRejected = true;
  }
  return 'wireProfile=${batch.remoteProfileId.value};entity=note-1;'
      'fields=${fields.join(',')};contentHash=false;'
      'localOnlyRejected=$localOnlyRejected;'
      'receipt=${manifest.classOf('command_receipt', '*').wire};'
      'profile=${manifest.classOf('profiles', '*').wire}';
}

String _observeConflicts(int variant) {
  const EntityConflictPolicy policy = EntityConflictPolicy();
  final FieldMergeResult fields = policy.resolveFields(
    entityType: 'task',
    entityId: _taskOneId,
    local: EntityEdit(
      changedFields: const <String>['title', 'priority'],
      values: <String, Object?>{
        'title': 'local-$variant',
        'priority': 'high-$variant',
      },
    ),
    remote: EntityEdit(
      changedFields: const <String>['title', 'status'],
      values: <String, Object?>{
        'title': 'remote-$variant',
        'status': 'done-$variant',
      },
    ),
    baseValues: const <String, Object?>{
      'title': 'base',
      'priority': 'none',
      'status': 'open',
    },
    createdAtUtc: 1,
    artifactId: 'artifact-$variant',
  );
  final NoteMergeResult cleanNote = mergeNoteBody(
    base: 'a\nb\nc\n',
    local: 'local-$variant\nb\nc\n',
    remote: 'a\nb\nremote-$variant\n',
  );
  final NoteMergeResult conflictNote = mergeNoteBody(
    base: 'a\nb\nc\n',
    local: 'a\nlocal-copy-$variant\nc\n',
    remote: 'a\nremote-copy-$variant\nc\n',
  );
  final TombstoneMergeResult tombstone = policy.resolveDeleteVersusUpdate(
    entityType: 'task',
    entityId: _taskTwoId,
    survivingUpdate: EntityEdit(
      changedFields: const <String>['title'],
      values: <String, Object?>{'title': 'lost-$variant'},
    ),
    baseValues: const <String, Object?>{'title': 'base'},
    createdAtUtc: 2,
    artifactId: 'delete-artifact-$variant',
  );
  return 'field=${fields.mergedValues['title']}/'
      '${fields.mergedValues['priority']}/${fields.mergedValues['status']};'
      'artifact=${fields.artifact!.localSnapshot!['title']}>'
      '${fields.artifact!.remoteSnapshot!['title']};'
      'note=${cleanNote.kind.name}:${cleanNote.mergedBody};'
      'copy=${conflictNote.kind.name}:${conflictNote.local}|'
      '${conflictNote.remote};'
      'tombstone=${tombstone.tombstoneWins}:'
      '${tombstone.artifact!.localSnapshot!['title']}';
}

final class _LockedStorage extends FlutterSecureStorage {
  const _LockedStorage();

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => throw PlatformException(
    code: 'KeyringLocked',
    message: 'Synthetic keyring lock',
  );
}

Future<String> _observeKeyCapability(_ScenarioKind kind) async {
  if (kind != _ScenarioKind.lockedKey) {
    return 'not-applicable';
  }
  final FlutterSecureTokenStore store = FlutterSecureTokenStore(
    storage: const _LockedStorage(),
  );
  final Object? tokens = await store.readTokens();
  return 'tokens=$tokens;unavailable=${store.secretStoreUnavailable}';
}

Future<_CanonicalSnapshot> _observeScenario(
  _GeneratedScenario scenario,
  _DurableObservation durable,
) async {
  final _BoundaryObservation boundary = await _observeBoundary(scenario);
  return _CanonicalSnapshot(
    durable: durable.snapshot,
    identity: boundary.identity,
    transport: boundary.transport,
    scheduler: _observeScheduler(scenario),
    status: _observeStatus(scenario.kind),
    trust: _observeTrust(scenario.trustModel),
    diagnostics: _observeDiagnostics(scenario.variant),
    protocol: _observeProtocol(),
    conflicts: _observeConflicts(scenario.variant),
    keyCapability: await _observeKeyCapability(scenario.kind),
  );
}

_CanonicalSnapshot _approvedSnapshot(_GeneratedScenario scenario) =>
    _CanonicalSnapshot(
      durable: _approvedDurableSnapshot,
      identity: _expectedIdentity(scenario.kind),
      transport: _expectedTransport(scenario.kind),
      scheduler: _expectedScheduler(scenario.kind),
      status: _expectedStatus(scenario.kind),
      trust: _expectedTrust(scenario.trustModel),
      diagnostics: 'safe=sync.network;redacted=3;leaks=false;schema=true',
      protocol:
          'wireProfile=$_remoteProfileId;entity=note-1;'
          'fields=body_md,title;contentHash=false;localOnlyRejected=true;'
          'receipt=local_only;profile=local_only',
      conflicts: _expectedConflicts(scenario.variant),
      keyCapability: scenario.kind == _ScenarioKind.lockedKey
          ? 'tokens=null;unavailable=true'
          : 'not-applicable',
    );

String _expectedIdentity(_ScenarioKind kind) => switch (kind) {
  _ScenarioKind.syncDisabled ||
  _ScenarioKind.unconfigured ||
  _ScenarioKind.localOnly => 'inert;mutations=0',
  _ScenarioKind.lockedKey => 'blocked:key-unavailable;mutations=0',
  _ScenarioKind.unreadableGuard => 'blocked:StateError;mutations=0',
  _ScenarioKind.signedOut ||
  _ScenarioKind.signOutUnlink ||
  _ScenarioKind.remoteDelete ||
  _ScenarioKind.wrongAccount ||
  _ScenarioKind.forgedOwner => 'blocked:SyncIdentityException;mutations=0',
  _ =>
    'mapped=$_localProfileId>$_remoteProfileId>$_localProfileId;'
        'entity=$_taskOneId',
};

String _expectedTransport(_ScenarioKind kind) => switch (kind) {
  _ScenarioKind.singleDevice ||
  _ScenarioKind.fakeTransport => 'fake;push=1;pull=1;accepted=true;changes=0',
  _ScenarioKind.alreadyConverged =>
    'fake;push=0;pull=1;accepted=true;changes=0',
  _ScenarioKind.localTransport =>
    'local-compatible;push=1;pull=1;accepted=true;changes=0',
  _ => 'none;push=0;pull=0',
};

const String _secondaryScheduler = 'automatic=pushAndPull;manual=pushAndPull';

String _expectedScheduler(_ScenarioKind kind) => switch (kind) {
  _ScenarioKind.offline => 'offline=none;queued=true;$_secondaryScheduler',
  _ScenarioKind.dataSaver || _ScenarioKind.batteryConstrained =>
    'background=none;queued=true;recovery=pushAndPull;'
        '$_secondaryScheduler',
  _ScenarioKind.suspension =>
    'suspended=none;queued=true;resume=pushAndPull;$_secondaryScheduler',
  _ScenarioKind.absentBackgroundApi =>
    'backgroundApi=none;queued=true;foreground=pushAndPull;'
        '$_secondaryScheduler',
  _ScenarioKind.singleDevice ||
  _ScenarioKind.alreadyConverged ||
  _ScenarioKind.fakeTransport ||
  _ScenarioKind.localTransport => 'foreground=pushAndPull;$_secondaryScheduler',
  _ => 'inactive;$_secondaryScheduler',
};

String _expectedStatus(_ScenarioKind kind) => switch (kind) {
  _ScenarioKind.offline =>
    'link=linked;pending=5;conflicts=0;error=network;'
        'code=sync.network.unavailable;last=false;retry=true',
  _ScenarioKind.singleDevice ||
  _ScenarioKind.alreadyConverged ||
  _ScenarioKind.fakeTransport ||
  _ScenarioKind.localTransport =>
    'link=linked;pending=0;conflicts=0;error=none;'
        'code=none;last=true;retry=false',
  _ScenarioKind.remoteDelete =>
    'link=remoteDeleteReauth;pending=0;conflicts=0;error=none;'
        'code=none;last=false;retry=false',
  _ScenarioKind.wrongAccount =>
    'link=accountChanged;pending=0;conflicts=0;error=authentication;'
        'code=sync.account_changed;last=false;retry=false',
  _ScenarioKind.forgedOwner =>
    'link=linked;pending=0;conflicts=0;error=authentication;'
        'code=sync.owner_mismatch;last=false;retry=true',
  _ScenarioKind.unreadableGuard =>
    'link=expired;pending=0;conflicts=0;error=authentication;'
        'code=sync.account_guard_unreadable;last=false;retry=false',
  _ScenarioKind.dataSaver ||
  _ScenarioKind.batteryConstrained ||
  _ScenarioKind.suspension ||
  _ScenarioKind.absentBackgroundApi =>
    'link=linked;pending=5;conflicts=0;error=none;'
        'code=none;last=false;retry=true',
  _ScenarioKind.lockedKey =>
    'link=expired;pending=5;conflicts=0;error=authentication;'
        'code=sync.key_unavailable;last=false;retry=false',
  _ =>
    'link=signedOut;pending=0;conflicts=0;error=none;'
        'code=none;last=false;retry=false',
};

String _expectedTrust(SyncTrustModel model) => switch (model) {
  SyncTrustModel.tlsOnly =>
    'model=tls-only;version=1;complete=true;facts='
        'tls-in-transit,not-end-to-end-encrypted,operator-can-read-content,'
        'row-level-security,no-service-role-secret-in-client',
  SyncTrustModel.sealedContent =>
    'model=sealed-content;version=2;complete=true;facts='
        'tls-in-transit,content-sealed-on-device,'
        'content-key-never-leaves-device,operator-cannot-read-content,'
        'operator-sees-metadata,recovery-code-issued-once,'
        'key-loss-affects-server-copy-only,row-level-security,'
        'no-service-role-secret-in-client',
};

String _expectedConflicts(int variant) =>
    'field=remote-$variant/high-$variant/done-$variant;'
    'artifact=local-$variant>remote-$variant;'
    'note=merged:local-$variant\nb\nremote-$variant\n;'
    'copy=conflictCopy:a\nlocal-copy-$variant\nc\n|'
    'a\nremote-copy-$variant\nc\n;'
    'tombstone=true:lost-$variant';

final class _RecordingPanelIntents implements SyncStatusPanelIntents {
  int retryCount = 0;

  @override
  void retryRequested() {
    retryCount += 1;
  }
}

void main() {
  late _DurableObservation capturedDurable;
  late Map<_ScenarioKind, _CanonicalSnapshot> capturedCanonicalSnapshots;

  setUpAll(() async {
    // Observation happens before any assertion, while production remains
    // unfixed. These snapshots are the differential baseline for later fixes.
    capturedDurable = await _observeOfflineDurability();
    capturedCanonicalSnapshots = <_ScenarioKind, _CanonicalSnapshot>{};
    for (final _ScenarioKind kind in _ScenarioKind.values) {
      final _GeneratedScenario scenario = _generateScenario(kind.index);
      capturedCanonicalSnapshots[kind] = await _observeScenario(
        scenario,
        capturedDurable,
      );
    }
  });

  testWithEvidence(
    _evidence('CANONICAL-SNAPSHOTS'),
    'captures and pins canonical non-bug snapshots on unfixed code',
    () {
      expect(_canonicalTaskIds, hasLength(25));
      expect(capturedDurable.snapshot, _approvedDurableSnapshot);
      expect(
        capturedCanonicalSnapshots.keys.toSet(),
        _ScenarioKind.values.toSet(),
      );
      for (final _ScenarioKind kind in _ScenarioKind.values) {
        final _GeneratedScenario scenario = _generateScenario(kind.index);
        expect(
          isBugCondition(scenario.bugInput),
          isFalse,
          reason: 'canonical ${kind.name} fixture entered the bug condition',
        );
        expect(
          capturedCanonicalSnapshots[kind],
          _approvedSnapshot(scenario),
          reason: 'canonical snapshot drifted for ${kind.name}',
        );
      }
    },
  );

  testWidgetsWithEvidence(
    _evidence('MANUAL-RETRY-SECONDARY'),
    'offline local-safety result keeps manual retry discoverable and secondary',
    (WidgetTester tester) async {
      final _RecordingPanelIntents intents = _RecordingPanelIntents();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SyncStatusPanel(
              state: const SyncStatusPanelViewState(
                phase: SyncPanelPhase.linked,
                statusLabel: 'Offline—will retry',
                trustSummary:
                    'Local data is safe. Sync uses TLS and is not end-to-end '
                    'encrypted.',
                hasError: true,
                errorLabel:
                    'Automatic retry is queued; local work remains available.',
                pendingCount: 5,
                canRetry: true,
              ),
              intents: intents,
            ),
          ),
        ),
      );

      expect(find.text('Offline—will retry'), findsOneWidget);
      expect(find.text('5 changes waiting to sync'), findsOneWidget);
      expect(
        find.text('Automatic retry is queued; local work remains available.'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('account-sync-trust')), findsOneWidget);
      expect(find.byKey(const Key('account-sync-retry')), findsOneWidget);
      await tester.tap(find.byKey(const Key('account-sync-retry')));
      await tester.pump();
      expect(intents.retryCount, 1);
    },
  );

  testWithEvidence(
    _evidence('PROPERTY-002'),
    'Property 2 generated non-bug inputs equal committed canonical snapshots',
    () async {
      const int caseCount = 190;
      final Map<_ScenarioKind, int> coverage = <_ScenarioKind, int>{
        for (final _ScenarioKind kind in _ScenarioKind.values) kind: 0,
      };
      for (int seed = 0; seed < caseCount; seed += 1) {
        final _GeneratedScenario scenario = _generateScenario(seed);
        coverage[scenario.kind] = coverage[scenario.kind]! + 1;
        expect(
          isBugCondition(scenario.bugInput),
          isFalse,
          reason: 'generator escaped preservation domain: $scenario',
        );
        final _CanonicalSnapshot observed = await _observeScenario(
          scenario,
          capturedDurable,
        );
        expect(
          observed,
          _approvedSnapshot(scenario),
          reason: 'preservation counterexample: $scenario\n$observed',
        );
      }
      for (final MapEntry<_ScenarioKind, int> entry in coverage.entries) {
        expect(
          entry.value,
          greaterThanOrEqualTo(10),
          reason: '${entry.key.name} was not generated enough times',
        );
      }
    },
  );
}
