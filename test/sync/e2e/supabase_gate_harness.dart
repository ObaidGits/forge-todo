/// The executed legs both Supabase end-to-end gates run, against whichever real
/// backend they were pointed at (tasks 3.17 and 3.18; bugfix clauses 1.9, 1.10,
/// 1.12, 2.9, 2.10, 2.12, 2.15, 3.8, 3.10, 3.12).
///
/// The local gate and the hosted gate exercise the same client stack — the same
/// Drift generations, the same command producers, the same `SupabaseSyncEngine`,
/// the same typed appliers — and differ only in which server decides the
/// outcome. Every leg that is pure protocol therefore lives here: synthetic
/// account sign-up, the shared parent graph, the mixed sequential/simultaneous
/// workload, quiescence, the generated full-entity probe, and the negative-RLS
/// isolation probe. A leg that needs an operator-side path (bumping a snapshot
/// epoch, deleting synthetic accounts) stays with its own gate, because the
/// sanctioned way to reach it is exactly what differs between a local container
/// and an isolated hosted project.
///
/// Nothing here asserts. Each leg performs actions and records facts; the gate
/// test files own every assertion, so a missing observation can never read as a
/// pass.
library;

import 'dart:convert';

import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/forge_replication_manifest.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/application/sync_inventory.dart';
import 'package:forge/features/sync/application/sync_transport.dart';
import 'package:forge/features/sync/domain/field_version.dart';
import 'package:forge/features/sync/domain/replication_manifest.dart';
import 'package:forge/features/sync/domain/semantic_group.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';
import 'package:forge/features/sync/infrastructure/gotrue_auth_client.dart';
import 'package:forge/features/sync/infrastructure/supabase_remote_profile_gateway.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_engine.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_transport.dart';
import 'package:forge/features/tasks/domain/task_priority.dart';
import 'package:http/http.dart' as http;

import '../production_multi_device_harness.dart';
import '../replication_matrix.dart';
import 'supabase_gate_shared.dart';

/// Extra synthetic `tag` inserts the entity probe pushes so the ordered feed
/// exceeds one pull page and real pagination is exercised rather than assumed.
const int kGatePaginationFillerOps = 400;

/// The single synthetic field the entity probe writes. Never user content.
const String kGateProbeField = 'probe_field';

/// One synthetic account, its session, and the real adapters bound to it.
final class GateAccount {
  const GateAccount({
    required this.email,
    required this.signedUpUserId,
    required this.userId,
    required this.accessToken,
    required this.session,
    required this.gateway,
    required this.transport,
  });

  final String email;
  final String signedUpUserId;
  final String userId;
  final String accessToken;
  final MutableSupabaseSyncSession session;
  final SupabaseRemoteProfileGateway gateway;
  final SupabaseSyncTransport transport;
}

/// Signs up and signs in one synthetic account against a real backend, and
/// binds the real gateway and transport adapters to its session.
Future<GateAccount> openGateAccount({
  required Uri baseUrl,
  required String anonKey,
  required String emailDomain,
  required String role,
}) async {
  final GoTrueAuthClient auth = GoTrueAuthClient(
    baseUrl: baseUrl,
    anonKey: anonKey,
  );
  final String email = syntheticGateEmail(emailDomain, role);
  final GoTrueSession signedUp = await auth.signUpWithPassword(
    email: email,
    password: kSyntheticGatePassword,
  );
  final GoTrueSession signedIn = await auth.signInWithPassword(
    email: email,
    password: kSyntheticGatePassword,
  );
  final MutableSupabaseSyncSession session = MutableSupabaseSyncSession(
    accessToken: signedIn.accessToken.reveal(),
    remoteProfileId: RemoteProfileId(signedIn.userId),
  );
  return GateAccount(
    email: email,
    signedUpUserId: signedUp.userId,
    userId: signedIn.userId,
    accessToken: signedIn.accessToken.reveal(),
    session: session,
    gateway: SupabaseRemoteProfileGateway(
      baseUrl: baseUrl,
      anonKey: anonKey,
      session: session,
    ),
    transport: SupabaseSyncTransport(
      baseUrl: baseUrl,
      anonKey: anonKey,
      session: session,
    ),
  );
}

/// A run report rendered exactly as an observable channel would render it, so
/// the redaction scan sees what a maintainer would see.
String describeGateRun(SyncRunReport report) =>
    'run pushed=${report.pushedGroups} accepted=${report.acceptedGroups} '
    'conflict=${report.conflictGroups} rejected=${report.rejectedGroups} '
    'pages=${report.pulledPages} applied=${report.appliedChanges} '
    'deferred=${report.deferredChanges} stale=${report.staleEpoch} '
    'bootstrap=${report.bootstrapRequired} '
    'stop=${report.pullStopOutcome?.name} '
    'evidence=${report.pullFailureEvidence?.errorClass}';

/// The shared entity ids the workload seeded.
final class GateSeedIds {
  const GateSeedIds({
    required this.taskId,
    required this.recurringTaskId,
    required this.habitId,
    required this.courseId,
  });

  final String taskId;
  final String recurringTaskId;
  final String habitId;
  final String courseId;
}

/// The real producers author the shared parent graph on one device, and every
/// other device receives it by replication alone.
Future<GateSeedIds> seedSharedGateGraph(
  List<ProductionDevice> devices,
  void Function(String) observe,
) async {
  final ProductionDevice author = devices.first;
  final String taskId = await author.createTask('Shared task', seed: 'sh');
  final String recurring = await author.createTask('Recurring', seed: 'rec');
  await author.setRecurrence(recurring);
  await author.createNote('Target', seed: 'target');
  await author.createNote(
    'Source',
    body: 'See [[Target|the target]] today.',
    seed: 'source',
  );
  await author.createNote(
    'Pending',
    body: 'See [[Later Target]].',
    seed: 'pending',
  );
  final String habitId = await author.createHabit('Run', seed: 'run');
  await author.checkInHabit(habitId);
  final String courseId = await author.createCourse('Course', seed: 'crs');
  await author.logStudySession(courseId);
  await author.savePlanningRecord('2024-W23');
  await author.startFocusSession();
  observe(describeGateRun(await author.syncNow()));
  for (final ProductionDevice device in devices.skip(1)) {
    await device.pullToHead();
  }
  return GateSeedIds(
    taskId: taskId,
    recurringTaskId: recurring,
    habitId: habitId,
    courseId: courseId,
  );
}

/// Sequential and simultaneous work over the shared graph, plus restart and
/// offline/reconnect, all decided by the real server acceptance order.
Future<void> driveMixedGateWorkload(
  List<ProductionDevice> devices,
  GateSeedIds seed,
  void Function(String) observe,
) async {
  final ProductionDevice first = devices.first;
  final ProductionDevice second = devices[1];
  final ProductionDevice last = devices.last;
  final String taskId = seed.taskId;

  // Simultaneous same-field contention plus a disjoint-field edit of the same
  // row: the server decides the visible value and preserves the loser.
  await first.renameTask(taskId, 'Renamed by device 0');
  await second.renameTask(taskId, 'Renamed by device 1');
  await last.setTaskPriority(taskId, TaskPriority.high);

  // In-place rewrites of the parent/child families.
  await first.completeOccurrence(seed.recurringTaskId);
  await first.createNote('Later Target', seed: 'later');
  await second.checkInHabit(seed.habitId, day: 4);
  await second.pauseHabit(seed.habitId);

  // Delete and explicit restore. A delete must win visible state everywhere and
  // only the restore may revive the row.
  final String doomed = await second.createTask('Doomed', seed: 'doom');
  await second.deleteTask(doomed);
  final String revived = await first.createNote('Revived', seed: 'rev');
  await first.deleteNote(revived);
  await first.restoreNote(revived);

  // One device syncs, one restarts hard between exchanges, one stays offline and
  // accumulates more local work before reconnecting.
  observe(describeGateRun(await first.syncNow()));
  await second.restart();
  observe(describeGateRun(await second.syncNow()));
  await last.renameTask(taskId, 'Renamed while offline');
  observe(describeGateRun(await last.syncNow()));
}

/// Bounded exchanges until nothing progresses, then one stable no-op round.
Future<void> quiesceGateDevices(
  List<ProductionDevice> devices,
  void Function(String) observe, {
  int maxRounds = 8,
}) async {
  for (int round = 0; round < maxRounds; round += 1) {
    bool progressed = false;
    for (final ProductionDevice device in devices) {
      final SyncRunReport report = await device.syncNow();
      observe(describeGateRun(report));
      if (report.acceptedGroups > 0 ||
          report.conflictGroups > 0 ||
          report.appliedChanges > 0) {
        progressed = true;
      }
    }
    if (!progressed) {
      for (final ProductionDevice device in devices) {
        observe(describeGateRun(await device.syncNow()));
      }
      return;
    }
  }
}

/// What one logical device looked like after a workload quiesced.
final class GateDeviceObservation {
  const GateDeviceObservation({
    required this.index,
    required this.localProfileId,
    required this.boundRemoteProfileId,
    required this.cursorEpoch,
    required this.cursorServerSeq,
    required this.appliedOperationCount,
    required this.pendingGroupCount,
    required this.inFlightGroupCount,
    required this.provesNoBlockingWork,
    required this.provesNoBlockingWorkBesidesConflicts,
    required this.openConflictCount,
    required this.exposedSyncedRatioWithoutHeadProof,
  });

  final int index;
  final String localProfileId;
  final String? boundRemoteProfileId;
  final int cursorEpoch;
  final int cursorServerSeq;
  final int appliedOperationCount;
  final int pendingGroupCount;
  final int inFlightGroupCount;
  final bool provesNoBlockingWork;

  /// Whether every durable fact *except* open conflict artifacts is clear.
  ///
  /// A delivered artifact is durable local state, not unfinished exchange work,
  /// so it is separated: an exchange that left nothing outstanding must prove
  /// this true even while a pulled losing value keeps the device in a state the
  /// user can act on (R-SYNC-004, task 9.3).
  final bool provesNoBlockingWorkBesidesConflicts;

  final int openConflictCount;
  final bool exposedSyncedRatioWithoutHeadProof;

  Map<String, Object?> toJson() => <String, Object?>{
    'index': index,
    'cursorEpoch': cursorEpoch,
    'cursorServerSeq': cursorServerSeq,
    'appliedOperationCount': appliedOperationCount,
    'pendingGroupCount': pendingGroupCount,
    'inFlightGroupCount': inFlightGroupCount,
    'provesNoBlockingWork': provesNoBlockingWork,
    'provesNoBlockingWorkBesidesConflicts':
        provesNoBlockingWorkBesidesConflicts,
    'openConflictCount': openConflictCount,
  };
}

/// Reads one device's durable cursor, bookkeeping, and status projection.
///
/// Nothing here is derived from the run's own memory of what it did: every value
/// comes from the device's own committed state, so a device that only *believes*
/// it converged cannot report that it did.
Future<GateDeviceObservation> observeGateDevice(ProductionDevice device) async {
  final SyncCursor cursor = await device.readCursor();
  final SyncConvergenceSnapshot convergence = await device.readConvergence();
  return GateDeviceObservation(
    index: device.index,
    localProfileId: device.profileId.value,
    boundRemoteProfileId: await device.boundRemoteProfileId(),
    cursorEpoch: cursor.epoch.value,
    cursorServerSeq: cursor.serverSeq.value,
    appliedOperationCount: await device.countRows(
      'SELECT COUNT(*) FROM applied_operations WHERE profile_id = ?',
      <Object?>[kHarnessProfileId],
    ),
    pendingGroupCount: await device.pendingGroupCount(),
    inFlightGroupCount: await device.inFlightGroupCount(),
    provesNoBlockingWork: convergence.facts.provesNoBlockingWork,
    provesNoBlockingWorkBesidesConflicts: convergence.facts
        .copyWith(openUserResolvableConflictCount: 0)
        .provesNoBlockingWork,
    openConflictCount: convergence.facts.openUserResolvableConflictCount,
    exposedSyncedRatioWithoutHeadProof:
        convergence.inventory.syncedCount != null,
  );
}

/// What the real server did with one entity type.
final class GateEntityProbeResult {
  GateEntityProbeResult({
    required this.entityType,
    required this.classification,
    required this.appliableByCompositionRoot,
    required this.classificationExpectsApplier,
  });

  final String entityType;
  final String? classification;
  final bool appliableByCompositionRoot;
  final bool classificationExpectsApplier;

  bool insertAccepted = false;
  bool patchAccepted = false;
  bool deleteAccepted = false;
  bool restoreAccepted = false;
  final Set<String> feedKinds = <String>{};
  int insertFieldVersions = 0;
  bool patchBumpedFieldVersion = false;
  bool deleteReportedTombstone = false;
  bool restoreClearedTombstone = false;
  bool restoreCarriedFullPayload = false;

  Map<String, Object?> toJson() => <String, Object?>{
    'entityType': entityType,
    'classification': classification,
    'appliableByCompositionRoot': appliableByCompositionRoot,
    'insertAccepted': insertAccepted,
    'patchAccepted': patchAccepted,
    'deleteAccepted': deleteAccepted,
    'restoreAccepted': restoreAccepted,
    'feedKinds': feedKinds.toList(growable: false)..sort(),
    'insertFieldVersions': insertFieldVersions,
    'patchBumpedFieldVersion': patchBumpedFieldVersion,
    'deleteReportedTombstone': deleteReportedTombstone,
    'restoreClearedTombstone': restoreClearedTombstone,
    'restoreCarriedFullPayload': restoreCarriedFullPayload,
  };
}

/// The generated full-entity probe leg.
final class GateEntityProbeObservation {
  const GateEntityProbeObservation({
    required this.entityTypes,
    required this.results,
    required this.serverAllowlistRejections,
    required this.pagesPulled,
    required this.observedHasMore,
    required this.feedSequenceGaps,
    required this.epochMismatchClassified,
    required this.duplicatePushOutcomesStable,
    required this.reusedGroupIdRejected,
  });

  final List<String> entityTypes;
  final Map<String, GateEntityProbeResult> results;
  final List<String> serverAllowlistRejections;
  final int pagesPulled;
  final bool observedHasMore;
  final List<String> feedSequenceGaps;
  final bool epochMismatchClassified;
  final bool duplicatePushOutcomesStable;
  final bool reusedGroupIdRejected;

  Map<String, Object?> toJson() => <String, Object?>{
    'entityCount': entityTypes.length,
    'pagesPulled': pagesPulled,
    'observedHasMore': observedHasMore,
    'epochMismatchClassified': epochMismatchClassified,
    'duplicatePushOutcomesStable': duplicatePushOutcomesStable,
    'reusedGroupIdRejected': reusedGroupIdRejected,
    'serverAllowlistRejections': serverAllowlistRejections,
    'results': <Map<String, Object?>>[
      for (final String entity in entityTypes) results[entity]!.toJson(),
    ],
  };
}

/// Drives create/update/delete/restore for EVERY manifest entity through the
/// real push RPC, then reads the real ordered feed back.
Future<GateEntityProbeObservation> runGateEntityProbe({
  required GateAccount account,
  required String remoteProfileId,
  required int epoch,
  required void Function(String) observe,
  int deviceIdSeed = 0x300001,
  int idSeedStart = 0x200000,
  int paginationFillerOps = kGatePaginationFillerOps,
}) async {
  final ReplicationMatrix matrix = generateReplicationMatrix();
  final RemoteApplierRegistry registry = RemoteApplierRegistry(
    harnessRemoteAppliers(ProfileId(kHarnessProfileId)),
  );
  final ReplicationManifest manifest = buildForgeReplicationManifestV1();
  final List<String> entities = kReplicatedV1Entities.toList()..sort();
  final Map<String, GateEntityProbeResult> results =
      <String, GateEntityProbeResult>{};
  final Map<String, String> entityIds = <String, String>{};
  final List<String> rejections = <String>[];
  final String deviceId = syntheticGateUuid(deviceIdSeed);
  int seed = idSeedStart;

  Future<PushResponse> push(SemanticGroup group) => account.transport.push(
    PushBatch(
      remoteProfileId: RemoteProfileId(remoteProfileId),
      deviceId: deviceId,
      snapshotEpoch: SnapshotEpoch(epoch),
      groups: <SemanticGroup>[group],
    ),
  );

  for (final String entity in entities) {
    final String classification = matrix.classifications[entity]!.wire;
    final bool appliable = registry.supports(entity);
    results[entity] = GateEntityProbeResult(
      entityType: entity,
      classification: classification,
      appliableByCompositionRoot: appliable,
      // The generated classification is what decides whether a typed applier
      // must exist: only an ordinary or receive-only entity can be applied.
      classificationExpectsApplier:
          classification == EntityClassification.ordinary.wire ||
          classification == EntityClassification.receiveOnly.wire,
    );
    final String entityId = syntheticGateUuid(seed += 1);
    entityIds[entity] = entityId;

    // insert → patch → delete → restore, each its own semantic group so a
    // rejection is attributable to exactly one intent.
    final PushResponse inserted = await push(
      gateProbeGroup(
        entityType: entity,
        entityId: entityId,
        kind: SyncOperationKind.insert,
        epoch: epoch,
        seed: seed += 1,
      ),
    );
    results[entity]!.insertAccepted = gateProbeAccepted(inserted);
    if (!results[entity]!.insertAccepted) {
      rejections.add('$entity: ${inserted.results.single.rejectionReason}');
      continue;
    }
    final PushResponse patched = await push(
      gateProbeGroup(
        entityType: entity,
        entityId: entityId,
        kind: SyncOperationKind.patch,
        epoch: epoch,
        seed: seed += 1,
      ),
    );
    results[entity]!.patchAccepted = gateProbeAccepted(patched);
    final PushResponse deleted = await push(
      gateProbeGroup(
        entityType: entity,
        entityId: entityId,
        kind: SyncOperationKind.delete,
        epoch: epoch,
        seed: seed += 1,
      ),
    );
    results[entity]!.deleteAccepted = gateProbeAccepted(deleted);
    final PushResponse restored = await push(
      gateProbeGroup(
        entityType: entity,
        entityId: entityId,
        kind: SyncOperationKind.restore,
        epoch: epoch,
        seed: seed += 1,
      ),
    );
    results[entity]!.restoreAccepted = gateProbeAccepted(restored);
  }

  // Duplicate delivery and same-id/different-request rejection, at the protocol
  // boundary rather than in a model.
  final SemanticGroup replayable = gateProbeGroup(
    entityType: 'tag',
    entityId: syntheticGateUuid(seed += 1),
    kind: SyncOperationKind.insert,
    epoch: epoch,
    seed: seed += 1,
  );
  final PushResponse once = await push(replayable);
  final PushResponse twice = await push(replayable);
  final bool stable =
      once.results.single.outcome == twice.results.single.outcome &&
      once.results.single.groupId == twice.results.single.groupId;
  final SemanticGroup collided = SemanticGroup(
    groupId: replayable.groupId,
    snapshotEpoch: epoch,
    operations: <SyncOperation>[
      SyncOperation(
        operationId: syntheticGateUuid(seed += 1),
        index: 0,
        entityType: 'tag',
        entityId: syntheticGateUuid(seed += 1),
        kind: SyncOperationKind.insert,
        payload: const <String, Object?>{kGateProbeField: 'different request'},
      ),
    ],
  );
  final PushResponse reused = await push(collided);
  final bool reusedRejected =
      reused.results.single.outcome == SemanticGroupOutcome.rejected;

  // Enough extra changes that the ordered feed cannot fit in one page, so
  // pagination is observed instead of assumed.
  final List<SyncOperation> filler = <SyncOperation>[
    for (int i = 0; i < paginationFillerOps; i += 1)
      SyncOperation(
        operationId: syntheticGateUuid(seed += 1),
        index: i,
        entityType: 'tag',
        entityId: syntheticGateUuid(seed += 1),
        kind: SyncOperationKind.insert,
        payload: const <String, Object?>{kGateProbeField: 'filler'},
      ),
  ];
  await push(
    SemanticGroup(
      groupId: syntheticGateUuid(seed += 1),
      snapshotEpoch: epoch,
      operations: filler,
    ),
  );

  // Read the real ordered feed back, page by page, and record what each
  // entity's changes looked like on the wire.
  int pages = 0;
  bool sawHasMore = false;
  final List<String> gaps = <String>[];
  final Map<String, int> insertVersions = <String, int>{};
  // The probe pushed exactly insert → patch → delete → restore per entity, in
  // that order, so the row's ordinal within its entity identifies the intent it
  // came from. Guessing from the row's own shape instead would confuse the
  // restore projection with the ordinary patch.
  final Map<String, int> ordinals = <String, int>{};
  SyncCursor cursor = SyncCursor(
    epoch: SnapshotEpoch(epoch),
    serverSeq: ServerSeq.zero,
  );
  int expectedSeq = 1;
  for (int page = 0; page < 32; page += 1) {
    final PullPage pulled = await account.transport.pull(cursor);
    pages += 1;
    if (pulled.hasMore) {
      sawHasMore = true;
    }
    for (final RemoteChange change in pulled.changes) {
      if (change.serverSeq.value != expectedSeq) {
        gaps.add('expected $expectedSeq but got ${change.serverSeq.value}');
      }
      expectedSeq = change.serverSeq.value + 1;
      final GateEntityProbeResult? result = results[change.entityType];
      if (result == null) {
        continue;
      }
      if (change.entityId != entityIds[change.entityType]) {
        continue;
      }
      result.feedKinds.add(change.kind.wire);
      final FieldVersionMap? versions = change.fieldVersions;
      final int ordinal = ordinals[change.entityType] =
          (ordinals[change.entityType] ?? 0) + 1;
      switch (ordinal) {
        case 1:
          result.insertFieldVersions = versions?.fields.length ?? 0;
          insertVersions[change.entityType] =
              versions?[kGateProbeField]?.version ?? 0;
        case 2:
          result.patchBumpedFieldVersion =
              !change.tombstone &&
              (versions?[kGateProbeField]?.version ?? 0) >
                  (insertVersions[change.entityType] ?? 0);
        case 3:
          result.deleteReportedTombstone =
              change.kind == SyncOperationKind.delete && change.tombstone;
        case 4:
          // An accepted restore is reported as a `patch` carrying the entity's
          // full server payload with the tombstone cleared, so a client of any
          // version converges on a revived row.
          result.restoreClearedTombstone = !change.tombstone;
          result.restoreCarriedFullPayload = change.payload.containsKey(
            kGateProbeField,
          );
      }
    }
    cursor = pulled.nextCursor;
    if (!pulled.hasMore) {
      break;
    }
  }

  // A pull at the wrong epoch must classify as a bootstrap condition rather than
  // silently resume.
  final PullPage mismatched = await account.transport.pull(
    SyncCursor(epoch: SnapshotEpoch(epoch + 7), serverSeq: ServerSeq.zero),
  );
  final bool epochMismatchClassified =
      mismatched.epoch.value == epoch && mismatched.changes.isEmpty;

  // The one classification the client half must keep special: remote profile
  // metadata is a projection, never an ordinary `profiles` row.
  observe(
    'manifest ordinaryProfilesReplicated='
    '${manifest.isEntityReplicated(ReplicationManifest.ordinaryProfilesEntity)} '
    'profileMetadataEntity=${ReplicationManifest.profileMetadataEntity}',
  );

  return GateEntityProbeObservation(
    entityTypes: entities,
    results: results,
    serverAllowlistRejections: rejections,
    pagesPulled: pages,
    observedHasMore: sawHasMore,
    feedSequenceGaps: gaps,
    epochMismatchClassified: epochMismatchClassified,
    duplicatePushOutcomesStable: stable,
    reusedGroupIdRejected: reusedRejected,
  );
}

/// The account/profile isolation leg.
final class GateIsolationObservation {
  const GateIsolationObservation({
    required this.foreignPushDenied,
    required this.foreignPullDenied,
    required this.foreignEntityRowsVisible,
    required this.ownerEntityRowsVisible,
    required this.directTableWriteStatus,
    required this.clientHeldServiceRoleKey,
  });

  final bool foreignPushDenied;
  final bool foreignPullDenied;
  final int foreignEntityRowsVisible;
  final int ownerEntityRowsVisible;
  final int directTableWriteStatus;
  final bool clientHeldServiceRoleKey;

  Map<String, Object?> toJson() => <String, Object?>{
    'foreignPushDenied': foreignPushDenied,
    'foreignPullDenied': foreignPullDenied,
    'foreignEntityRowsVisible': foreignEntityRowsVisible,
    'ownerEntityRowsVisible': ownerEntityRowsVisible,
    'directTableWriteStatus': directTableWriteStatus,
    'clientHeldServiceRoleKey': clientHeldServiceRoleKey,
  };
}

/// Aims a second synthetic account at the first account's remote profile, and
/// records what the real RLS surface did — with a positive control so a denial
/// cannot be vacuous.
Future<GateIsolationObservation> runGateIsolationLeg({
  required Uri baseUrl,
  required String anonKey,
  required http.Client client,
  required GateAccount owner,
  required GateAccount other,
  required String ownerRemoteProfileId,
  required String otherRemoteProfileId,
  required void Function(String) observe,
}) async {
  // The server derives the owner from auth.uid(), so this must be denied.
  bool pushDenied = false;
  try {
    await other.transport.push(
      PushBatch(
        remoteProfileId: RemoteProfileId(ownerRemoteProfileId),
        deviceId: syntheticGateUuid(0x900001),
        snapshotEpoch: SnapshotEpoch.genesis,
        groups: <SemanticGroup>[
          gateProbeGroup(
            entityType: 'tag',
            entityId: syntheticGateUuid(0x900002),
            kind: SyncOperationKind.insert,
            epoch: 0,
            seed: 0x900003,
          ),
        ],
      ),
    );
  } on SupabaseSyncTransportException catch (error) {
    pushDenied = error.kind == SyncTransportErrorKind.authentication;
    observe('foreign push refused kind=${error.kind.name}');
  }

  bool pullDenied = false;
  other.session.remoteProfileId = RemoteProfileId(ownerRemoteProfileId);
  try {
    await other.transport.pull(SyncCursor.initial());
  } on SupabaseSyncTransportException catch (error) {
    pullDenied = error.kind == SyncTransportErrorKind.authentication;
    observe('foreign pull refused kind=${error.kind.name}');
  }
  other.session.remoteProfileId = RemoteProfileId(otherRemoteProfileId);

  Future<int> rawRowCount(GateAccount account) async {
    final http.Response response = await client.get(
      baseUrl.resolve(
        '/rest/v1/entities?select=entity_id'
        '&remote_profile_id=eq.$ownerRemoteProfileId',
      ),
      headers: <String, String>{
        'apikey': anonKey,
        'Authorization': 'Bearer ${account.accessToken}',
        'Accept-Profile': 'forge',
      },
    );
    observe('raw entity read status=${response.statusCode}');
    if (response.statusCode < 200 || response.statusCode >= 300) {
      return 0;
    }
    final Object? decoded = jsonDecode(response.body);
    return decoded is List<Object?> ? decoded.length : 0;
  }

  final int foreignVisible = await rawRowCount(other);
  final int ownerVisible = await rawRowCount(owner);

  final http.Response write = await client.post(
    baseUrl.resolve('/rest/v1/entities'),
    headers: <String, String>{
      'apikey': anonKey,
      'Authorization': 'Bearer ${owner.accessToken}',
      'Content-Type': 'application/json',
      'Content-Profile': 'forge',
    },
    body: jsonEncode(<String, Object?>{
      'remote_profile_id': ownerRemoteProfileId,
      'entity_id': syntheticGateUuid(0x400001),
      'entity_type': 'tag',
      'snapshot_epoch': 0,
      'last_server_seq': 1,
    }),
  );
  observe('raw entity write status=${write.statusCode}');

  return GateIsolationObservation(
    foreignPushDenied: pushDenied,
    foreignPullDenied: pullDenied,
    foreignEntityRowsVisible: foreignVisible,
    ownerEntityRowsVisible: ownerVisible,
    directTableWriteStatus: write.statusCode,
    clientHeldServiceRoleKey: isServiceRoleKey(anonKey),
  );
}

/// True when the server accepted (or conflict-resolved) the single group.
bool gateProbeAccepted(PushResponse response) =>
    response.results.isNotEmpty &&
    (response.results.single.outcome == SemanticGroupOutcome.accepted ||
        response.results.single.outcome == SemanticGroupOutcome.conflict);

/// One synthetic single-operation group for [entityType].
///
/// The server never interprets a payload — the client's typed appliers do — so
/// one synthetic field is enough to exercise the server half of every entity's
/// contract, and it keeps the probe free of anything resembling user content.
SemanticGroup gateProbeGroup({
  required String entityType,
  required String entityId,
  required SyncOperationKind kind,
  required int epoch,
  required int seed,
}) {
  final Map<String, Object?> payload = switch (kind) {
    SyncOperationKind.insert => <String, Object?>{
      kGateProbeField: 'synthetic-1',
    },
    SyncOperationKind.patch => <String, Object?>{
      kGateProbeField: 'synthetic-2',
    },
    SyncOperationKind.delete => const <String, Object?>{},
    SyncOperationKind.restore => const <String, Object?>{},
  };
  return SemanticGroup(
    groupId: syntheticGateUuid(seed * 7 + 1),
    snapshotEpoch: epoch,
    operations: <SyncOperation>[
      SyncOperation(
        operationId: syntheticGateUuid(seed * 7 + 2),
        index: 0,
        entityType: entityType,
        entityId: entityId,
        kind: kind,
        payload: payload,
        changedFields: kind == SyncOperationKind.patch
            ? const <String>[kGateProbeField]
            : const <String>[],
      ),
    ],
  );
}

/// A deterministic UUIDv7-shaped value. A real server casts ids to `uuid`, so
/// every id a gate mints has to be one.
String syntheticGateUuid(int sequence) {
  final String suffix = sequence.toRadixString(16).padLeft(12, '0');
  return '018f0e0e-0000-7000-8000-${suffix.substring(suffix.length - 12)}';
}
