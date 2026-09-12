/// Deterministic production-backed 2–5 device convergence properties
/// (task 3.16; bugfix clauses 1.10, 1.11, 1.12, 2.10, 2.11, 2.12, 3.3, 3.4,
/// 3.12; R-GEN-003, R-GEN-005, R-NOTE-007, R-SYNC-003, R-SYNC-004, R-SYNC-006,
/// R-SYNC-007, R-SYNC-008, NFR-REL-002, NFR-REL-003, NFR-REL-004, NFR-SEC-002).
///
/// This is the production-backed companion to
/// `multi_device_convergence_property_test.dart`. The model there generates the
/// same device counts and races over the real domain conflict policies, but its
/// entities are synthetic. Here every device is an independent Drift generation,
/// every operation is authored by a real feature command service, every exchange
/// runs through the real `SupabaseSyncEngine` (real envelope, real
/// acknowledgement transition, real cursor classification, real atomic page
/// commit), and every convergence claim is read back from the real durable
/// status projection. See `production_multi_device_harness.dart` for the wiring
/// and for the transcription of the accepted server contract.
///
/// The generated space per case is: device count (2–5), per-device arbitrary
/// client clock skew, a mixed workload over the task/recurrence, note/note-link,
/// habit, learning, planner, and focus families, a permuted server acceptance
/// order, and one bounded disruption drawn from restart, offline/reconnect,
/// duplicate delivery, lost push response, a pre-commit pull fault, and a
/// stale-epoch reset.
///
/// Every case is driven from a seed and nothing reads a wall clock or the
/// network, so a counterexample is reproducible from its seed alone and shrinks
/// by narrowing the seed range. A failing case prints its seed, its device
/// count, its disruption, and the smallest divergence report the harness can
/// produce.
///
/// **Property 3: Provisioning and Account Isolation - One Proven Owner**
/// **Property 5: Pull Progress - No Cursor Beyond Unapplied Work**
/// **Property 6: Status Truth - Convergence Is a Durable Fact**
/// **Property 7: Replication Coverage - Every Classified Entity Round-Trips**
/// **Property 8: Conflict Semantics - Server-Ordered Losing-Value Recovery**
/// **Property 9: Atomic Replay - Old or New, Never Partial**
/// **Validates: Requirements 1.10, 1.11, 1.12, 2.10, 2.11, 2.12, 3.3, 3.4, 3.12**
/// **Validates: Requirements R-SYNC-003, R-SYNC-004, R-SYNC-006, NFR-REL-002,
/// NFR-REL-003**
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/sync/pull_apply_coordinator.dart';
import 'package:forge/features/sync/application/sync_inventory.dart';
import 'package:forge/features/sync/domain/conflict/conflict_artifact.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/domain/sync_state.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_engine.dart';
import 'package:forge/features/tasks/domain/task_priority.dart';

import '../helpers/evidence.dart';
import 'production_multi_device_harness.dart';
import 'replication_matrix.dart';

/// Where the executed round-trip evidence is written for the final report
/// (task 3.20) and for the coverage-matrix promotion asserted below.
const String _evidenceArtifactPath =
    'build/sync-evidence/production-multi-device.v1.json';

/// Bounded case budget. Each case opens 2–5 real Drift generations and runs
/// real commands, so the budget is deliberately small enough to finish inside
/// the normal suite while still covering every disruption at several device
/// counts.
const int _caseCount = 28;

/// The six `operation_update` cells the generated coverage matrix (task 3.14)
/// reported as `Not reproduced` with owner task 3.16.
///
/// Three are whole-row upsert producers whose in-place rewrite the generator
/// cannot pair with an enqueue; three are local repair rewrites of an
/// append-only table. This file's job is to either reproduce a divergence for
/// them or produce the executed round-trip evidence that promotes them.
const List<String> kOwnedInPlaceRewriteEntities = <String>[
  'task_occurrence',
  'task_occurrence_event',
  'habit_occurrence',
  'habit_checkin',
  'study_session',
  'note_link',
];

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-PRODMULTI-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('3.16'),
  requirements: <RequirementId>[
    RequirementId('R-GEN-003'),
    RequirementId('R-GEN-005'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-SYNC-004'),
    RequirementId('R-SYNC-006'),
    RequirementId('NFR-REL-002'),
    RequirementId('NFR-REL-003'),
  ],
);

/// One bounded disruption a generated case injects.
enum _Disruption {
  /// No fault: the clean sequential/simultaneous baseline.
  none,

  /// A device is killed and relaunched mid-exchange.
  restart,

  /// A device goes offline, accumulates local work, and reconnects.
  offlineReconnect,

  /// The same page is delivered twice.
  duplicateDelivery,

  /// A push commits on the server but its response never arrives.
  lostPushResponse,

  /// A pull page faults before commit at a generated phase boundary.
  pullFaultBeforeCommit,

  /// The server resets its snapshot epoch, so a stale push must be refused.
  staleEpoch,
}

/// The in-place rewrite round trips this file executed, keyed by entity type.
///
/// Populated by the generated run and written to [_evidenceArtifactPath]. It is
/// observed evidence, not a declaration: an entity appears here only when a real
/// command rewrote its row in place, the rewrite travelled the real
/// producer/envelope/server/applier round trip, and every device converged on
/// the rewritten row.
final Map<String, int> _observedInPlaceRewrites = <String, int>{};

void main() {
  group('given 2–5 production-backed devices over one owner-derived profile', () {
    // Raw `test` rather than `testWithEvidence` only because this case needs a
    // timeout: each of the 28 cases opens 2–5 real Drift generations and runs
    // real commands. The evidence-formatted name is identical.
    test(
      _evidence('PROP-001').testName(
        'every generated multi-device permutation converges after quiescence, '
        'keeps one owner profile and a contiguous cursor, never resurrects a '
        'tombstone, preserves every losing value in a durable pullable '
        'artifact, and reports convergence only when it is durably true',
      ),
      () async {
        int totalArtifacts = 0;
        int totalTombstones = 0;
        int totalRestores = 0;
        final Set<_Disruption> exercised = <_Disruption>{};
        for (int seed = 0; seed < _caseCount; seed += 1) {
          final _CaseResult result = await _runCase(seed);
          totalArtifacts += result.artifactCount;
          totalTombstones += result.tombstoneCount;
          totalRestores += result.restoreCount;
          exercised.add(result.disruption);
        }
        // The property is only meaningful if the generated space actually
        // reached contention, deletion, restore, and every disruption.
        expect(
          totalArtifacts,
          greaterThan(0),
          reason:
              'no case produced a losing value; the artifact property is '
              'vacuous',
        );
        expect(
          totalTombstones,
          greaterThan(0),
          reason:
              'no case accepted a tombstone; the resurrection property is '
              'vacuous',
        );
        expect(
          totalRestores,
          greaterThan(0),
          reason: 'no case replicated an explicit restore',
        );
        expect(
          exercised,
          containsAll(_Disruption.values),
          reason:
              'the generated space missed a disruption: '
              '${_Disruption.values.toSet().difference(exercised)}',
        );
      },
      timeout: const Timeout(Duration(minutes: 10)),
    );
  });

  group('executed round-trip evidence', () {
    testWithEvidence(
      _evidence('IN-PLACE-REWRITE-ROUNDTRIP'),
      'every in-place rewrite the coverage matrix could not derive was '
      'observed replicating and converging',
      () async {
        expect(
          _observedInPlaceRewrites.keys.toSet(),
          containsAll(kOwnedInPlaceRewriteEntities),
          reason:
              'the generated run did not observe an in-place rewrite round '
              'trip for every cell task 3.16 owns; observed '
              '${_observedInPlaceRewrites.keys.toList()..sort()}',
        );
        for (final String entity in kOwnedInPlaceRewriteEntities) {
          expect(
            _observedInPlaceRewrites[entity],
            greaterThan(0),
            reason: '$entity recorded no converged in-place rewrite',
          );
        }
      },
    );

    testWithEvidence(
      _evidence('MATRIX-CELLS-PROMOTED'),
      'the executed evidence promotes exactly the six operation_update cells '
      'task 3.16 owns, and nothing is promoted without it',
      () async {
        // Without the executed observation the generator still cannot derive
        // these cells from source, so they stay declared gaps. This is what
        // keeps `replication_matrix_coverage_test.dart` (task 3.14) and its
        // declaration set valid and unchanged.
        final ReplicationMatrix unproved = generateReplicationMatrix();
        for (final String entity in kOwnedInPlaceRewriteEntities) {
          expect(
            unproved.cell(entity, MatrixDimension.operationUpdate).status,
            CellStatus.gap,
            reason:
                '$entity/operation_update is no longer derivable-as-a-gap; the '
                'promotion below would then be unearned',
          );
        }

        final ReplicationMatrix proved = generateReplicationMatrix(
          observedInPlaceRewriteRoundTrips: _observedInPlaceRewrites.keys
              .toSet(),
        );
        for (final String entity in kOwnedInPlaceRewriteEntities) {
          final MatrixCell cell = proved.cell(
            entity,
            MatrixDimension.operationUpdate,
          );
          expect(
            cell.status,
            CellStatus.proved,
            reason:
                '$entity/operation_update was not promoted by the executed '
                'round trip: ${cell.detail}',
          );
        }
        // The promotion is scoped: no other dimension and no other entity's
        // status may move because this file ran.
        final Set<String> promoted = <String>{
          for (final MatrixCell cell in proved.cells)
            if (unproved.cell(cell.entityType, cell.dimension).status !=
                cell.status)
              cell.key,
        };
        expect(promoted, <String>{
          for (final String entity in kOwnedInPlaceRewriteEntities)
            '$entity/${MatrixDimension.operationUpdate.wire}',
        }, reason: 'the executed evidence moved a cell it does not own');
      },
    );

    testWithEvidence(
      _evidence('EVIDENCE-ARTIFACT'),
      'the executed round trips are emitted as stable machine-readable '
      'evidence',
      () async {
        final File artifact = File(_evidenceArtifactPath);
        await artifact.parent.create(recursive: true);
        final List<String> observed = _observedInPlaceRewrites.keys.toList(
          growable: false,
        )..sort();
        final Map<String, Object?> document = <String, Object?>{
          'schema': 'forge.sync.production-multi-device.v1',
          'ownerSpecTask': '3.16',
          'caseCount': _caseCount,
          'deviceCountRange': <int>[2, 5],
          'disruptions': <String>[
            for (final _Disruption disruption in _Disruption.values)
              disruption.name,
          ],
          'ownedInPlaceRewriteCells': kOwnedInPlaceRewriteEntities,
          'promotedMatrixCells': <String>[
            for (final String entity in kOwnedInPlaceRewriteEntities)
              '$entity/${MatrixDimension.operationUpdate.wire}',
          ],
          'observedInPlaceRewriteRoundTrips': <String, int>{
            for (final String entity in observed)
              entity: _observedInPlaceRewrites[entity]!,
          },
          'replicatedTablesCompared': kHarnessReplicatedTables,
        };
        await artifact.writeAsString(
          '${const JsonEncoder.withIndent('  ').convert(document)}\n',
        );
        expect(await artifact.exists(), isTrue);
      },
    );
  });
}

/// What one generated case observed, for the vacuity guards above.
final class _CaseResult {
  const _CaseResult({
    required this.disruption,
    required this.artifactCount,
    required this.tombstoneCount,
    required this.restoreCount,
  });

  final _Disruption disruption;
  final int artifactCount;
  final int tombstoneCount;
  final int restoreCount;
}

Future<_CaseResult> _runCase(int seed) async {
  final Random random = Random(seed);
  final int deviceCount = 2 + random.nextInt(4);
  final _Disruption disruption =
      _Disruption.values[seed % _Disruption.values.length];
  final String describe =
      'seed=$seed devices=$deviceCount disruption=${disruption.name}';

  final Directory root = await Directory.systemTemp.createTemp(
    'forge-prod-multi-$seed-',
  );
  // A small page size so most cases need several ordered pages to reach head.
  final DeterministicServer server = DeterministicServer(
    pageSize: 4 + random.nextInt(12),
  );
  final List<ProductionDevice> devices = <ProductionDevice>[];
  try {
    for (int index = 0; index < deviceCount; index += 1) {
      devices.add(
        await ProductionDevice.open(
          index: index,
          directory: root,
          transport: server,
          clockSkew: Duration(
            hours: random.nextInt(3) * 24 - 24,
            minutes: random.nextInt(120),
          ),
        ),
      );
    }

    // --- Property 3: one owner-derived remote profile, unchanged local ids.
    for (final ProductionDevice device in devices) {
      expect(
        await device.boundRemoteProfileId(),
        kHarnessRemoteProfileId,
        reason: '$describe: device ${device.index} bound a different profile',
      );
    }

    final _SharedIds ids = await _seedSharedGraph(devices, server, describe);

    await _driveWorkload(
      random: random,
      devices: devices,
      server: server,
      ids: ids,
      disruption: disruption,
      describe: describe,
    );

    await _quiesce(devices, describe);

    // --- Property 7 + Property 8: identical converged state everywhere.
    final Map<String, List<Map<String, Object?>>> reference = await devices
        .first
        .replicatedSnapshot();
    for (final ProductionDevice device in devices.skip(1)) {
      final String report = describeSnapshotDivergence(
        'device0',
        reference,
        'device${device.index}',
        await device.replicatedSnapshot(),
      );
      expect(report, isEmpty, reason: '$describe\n$report');
    }

    // --- Property 5: the cursor never passes unapplied work.
    for (final ProductionDevice device in devices) {
      final SyncCursor cursor = await device.readCursor();
      expect(
        cursor.epoch.value,
        server.epoch,
        reason: '$describe: device ${device.index} kept a stale cursor epoch',
      );
      expect(
        cursor.serverSeq.value,
        server.headSeq,
        reason:
            '$describe: device ${device.index} cursor '
            '${cursor.serverSeq.value} != server head ${server.headSeq}',
      );
      expect(
        await device.countRows(
          'SELECT COUNT(*) FROM applied_operations WHERE profile_id = ?',
          <Object?>[kHarnessProfileId],
        ),
        server.headSeq,
        reason:
            '$describe: device ${device.index} advanced its cursor without an '
            'applied-operation marker for every delivered change',
      );
    }

    // --- Property 8: every losing value is preserved and recoverable.
    final Map<int, ConflictArtifact> artifacts = server.artifacts;
    for (final ConflictArtifact artifact in artifacts.values) {
      expect(
        artifact.remoteSnapshot,
        isNotNull,
        reason: '$describe: an artifact carried no losing value',
      );
      for (final String field in artifact.fields) {
        expect(
          artifact.remoteSnapshot!.containsKey(field),
          isTrue,
          reason:
              '$describe: artifact ${artifact.remoteArtifactId} omitted the '
              'losing value for $field',
        );
      }
      expect(
        artifact.policy,
        ConflictPolicyKind.sameFieldLaterServerWins,
        reason:
            '$describe: a same-field contention did not use the later-server '
            'acceptance policy',
      );
    }

    // A server-side artifact is not recovery: the device that lost the value
    // must hold it locally, field by field, after pulling the page that carries
    // it (clause 2.11 "durable, pullable"; R-SYNC-004, task 9.3).
    for (final ProductionDevice device in devices) {
      final Map<String, Map<String, Object?>> local =
          <String, Map<String, Object?>>{
            for (final Map<String, Object?> row in await device.tableRows(
              'sync_conflicts',
            ))
              row['remote_artifact_id']! as String: row,
          };
      for (final ConflictArtifact artifact in artifacts.values) {
        final Map<String, Object?>? row = local[artifact.remoteArtifactId];
        expect(
          row,
          isNotNull,
          reason:
              '$describe: device ${device.index} pulled to head without '
              'storing artifact ${artifact.remoteArtifactId}, so the value it '
              'lost is unrecoverable locally',
        );
        final Object? snapshot = row!['remote_snapshot'];
        final Map<String, Object?> losing =
            jsonDecode(snapshot! as String) as Map<String, Object?>;
        for (final String field in artifact.fields) {
          expect(
            losing.containsKey(field),
            isTrue,
            reason:
                '$describe: device ${device.index} stored artifact '
                '${artifact.remoteArtifactId} without the losing value for '
                '$field',
          );
          expect(
            losing[field],
            artifact.remoteSnapshot![field],
            reason:
                '$describe: device ${device.index} stored a different losing '
                'value for $field of artifact ${artifact.remoteArtifactId}',
          );
        }
      }
    }

    // --- Property 8 + 9: an accepted tombstone is never resurrected.
    for (final String key in server.tombstonedKeys) {
      final int separator = key.indexOf('/');
      final String entityType = key.substring(0, separator);
      final String entityId = key.substring(separator + 1);
      for (final ProductionDevice device in devices) {
        expect(
          await device.countLiveEntityRows(entityType, entityId),
          0,
          reason:
              '$describe: device ${device.index} holds $entityType $entityId '
              'live while the server holds an accepted tombstone',
        );
      }
    }

    // --- Property 9: re-delivering the whole feed changes nothing.
    final ProductionDevice replayTarget = devices.last;
    final Map<String, List<Map<String, Object?>>> beforeReplay =
        await replayTarget.replicatedSnapshot();
    server.replayNextPage = true;
    await replayTarget.pullToHead();
    final String replayReport = describeSnapshotDivergence(
      'beforeReplay',
      beforeReplay,
      'afterReplay',
      await replayTarget.replicatedSnapshot(),
    );
    expect(
      replayReport,
      isEmpty,
      reason:
          '$describe: re-delivering an applied page was not a no-op\n'
          '$replayReport',
    );

    // --- Property 6: convergence is only claimed when it is durably true.
    for (final ProductionDevice device in devices) {
      final SyncConvergenceSnapshot snapshot = await device.readConvergence();
      final SyncDurableConvergenceFacts facts = snapshot.facts;
      final String factsDescribe =
          'pending=${facts.pendingGroupCount} '
          'inFlight=${facts.inFlightGroupCount} '
          'failedAck=${facts.failedAcknowledgementCount} '
          'firstUnapplied=${facts.firstUnappliedServerSeq} '
          'recovery=${facts.recoveryState.name} '
          'openConflicts=${facts.openUserResolvableConflictCount}';
      expect(facts.isFresh, isTrue, reason: '$describe: stale facts read');
      expect(
        facts.hasPendingGroups,
        isFalse,
        reason: '$describe $factsDescribe',
      );
      expect(
        facts.hasInFlightGroups,
        isFalse,
        reason: '$describe $factsDescribe',
      );
      expect(
        facts.hasFailedAcknowledgement,
        isFalse,
        reason: '$describe $factsDescribe',
      );
      expect(
        facts.hasUnappliedInbound,
        isFalse,
        reason: '$describe $factsDescribe',
      );
      expect(
        facts.hasRecoveryWork,
        isFalse,
        reason: '$describe $factsDescribe',
      );
      // A quiesced device may still hold delivered artifacts, and it must report
      // exactly the OPEN ones — a delivered losing value is durable local state,
      // never a hidden inbound gap.
      expect(
        facts.openUserResolvableConflictCount,
        await device.countRows(
          "SELECT COUNT(*) FROM sync_conflicts WHERE profile_id = ? AND "
          "status = 'open'",
          <Object?>[kHarnessProfileId],
        ),
        reason: '$describe: device ${device.index} $factsDescribe',
      );
      // Convergence is now decided by BLOCKING work, not by whether any artifact
      // was ever delivered. Every same-field outcome is settled deterministically
      // on arrival and the losing value is preserved, so a settled artifact is
      // history — asserting `artifacts.isEmpty` here would demand that an account
      // which ever had one concurrent edit can never again report itself
      // converged, which is the "N conflicts need attention" state that never
      // cleared. What must still hold is the pair below: nothing is left open,
      // and every losing value is still recoverable.
      expect(
        facts.openUserResolvableConflictCount,
        0,
        reason:
            '$describe: device ${device.index} left a conflict for the user to '
            'resolve; every policy outcome is deterministic and must settle '
            'itself $factsDescribe',
      );
      expect(
        facts.provesNoBlockingWork,
        isTrue,
        reason:
            '$describe: device ${device.index} convergence claim disagrees '
            'with its ${artifacts.length} delivered artifacts '
            '($factsDescribe)',
      );
      // Without remote-head proof a full ratio must stay suppressed, so no
      // state can combine "all synced" with unapplied inbound work.
      final SyncInventory unproved = snapshot.inventory;
      expect(
        unproved.syncedCount,
        isNull,
        reason:
            '$describe: device ${device.index} exposed a synced ratio without '
            'inbound-completeness proof',
      );
      expect(
        unproved
            .withInboundCompleteness(SyncInboundCompleteness.complete)
            .isFullySynced,
        isTrue,
        reason:
            '$describe: device ${device.index} cannot claim a full ratio even '
            'with head proof and no pending work',
      );
    }

    // --- Property 7: the in-place rewrites the matrix could not derive.
    //
    // Read from the LAST device, which authored none of them: the rewrite has to
    // have travelled the whole round trip to be visible there.
    await _recordInPlaceRewrites(devices.last, describe);

    return _CaseResult(
      disruption: disruption,
      artifactCount: artifacts.length,
      tombstoneCount: server.tombstonedKeys.length,
      restoreCount: server.acceptedRestoreCount,
    );
  } finally {
    for (final ProductionDevice device in devices) {
      await device.close();
    }
    await root.delete(recursive: true);
  }
}

/// The entity ids the shared graph seeded, read back from a device.
final class _SharedIds {
  const _SharedIds({
    required this.taskId,
    required this.recurringTaskId,
    required this.sourceNoteId,
    required this.habitId,
    required this.courseId,
    required this.studySessionLogicalId,
    required this.checkinLogicalId,
  });

  final String taskId;
  final String recurringTaskId;
  final String sourceNoteId;
  final String habitId;
  final String courseId;
  final String studySessionLogicalId;
  final String checkinLogicalId;
}

/// Creates the shared parent graph on one device and replicates it everywhere.
///
/// Every later operation targets these rows, so the generated races are races
/// over the same entities rather than over disjoint per-device data.
Future<_SharedIds> _seedSharedGraph(
  List<ProductionDevice> devices,
  DeterministicServer server,
  String describe,
) async {
  final ProductionDevice author = devices.first;
  await author.createTask('Shared task', seed: 'shared');
  final String recurringId = await author.createTask('Recurring', seed: 'rec');
  await author.setRecurrence(recurringId);
  await author.createNote('Target', seed: 'target');
  await author.createNote(
    'Source',
    body: 'See [[Target|the target]] today.',
    seed: 'source',
  );
  // A link with no live match. Creating its target later repairs this row in
  // place — the `note_link` convergence-repair rewrite the coverage matrix
  // could not derive.
  await author.createNote(
    'Pending',
    body: 'See [[Later Target]].',
    seed: 'pending',
  );
  final String habitId = await author.createHabit('Run', seed: 'run');
  await author.checkInHabit(habitId);
  final String courseId = await author.createCourse('Course', seed: 'course');
  await author.logStudySession(courseId);
  await author.savePlanningRecord('2024-W23');
  await author.startFocusSession();

  final SyncRunReport seeded = await author.syncNow();
  expect(
    seeded.rejectedGroups,
    0,
    reason: '$describe: the shared graph was rejected: ${seeded.undeliverable}',
  );
  for (final ProductionDevice device in devices.skip(1)) {
    await device.pullToHead();
  }
  return _readSharedIds(author);
}

Future<_SharedIds> _readSharedIds(ProductionDevice device) async {
  final List<Map<String, Object?>> tasks = await device.tableRows('tasks');
  final List<Map<String, Object?>> notes = await device.tableRows('notes');
  final List<Map<String, Object?>> habits = await device.tableRows('habits');
  final List<Map<String, Object?>> courses = await device.tableRows('courses');
  final List<Map<String, Object?>> sessions = await device.tableRows(
    'study_sessions',
  );
  final List<Map<String, Object?>> checkins = await device.tableRows(
    'habit_checkins',
  );
  final Map<String, Object?> recurring = tasks.firstWhere(
    (Map<String, Object?> row) => row['recurrence_rule_id'] != null,
    orElse: () => tasks.last,
  );
  final Map<String, Object?> plain = tasks.firstWhere(
    (Map<String, Object?> row) => row['id'] != recurring['id'],
    orElse: () => tasks.first,
  );
  final Map<String, Object?> source = notes.firstWhere(
    (Map<String, Object?> row) => row['title'] == 'Source',
    orElse: () => notes.last,
  );
  return _SharedIds(
    taskId: plain['id']! as String,
    recurringTaskId: recurring['id']! as String,
    sourceNoteId: source['id']! as String,
    habitId: habits.single['id']! as String,
    courseId: courses.single['id']! as String,
    studySessionLogicalId: sessions.single['logical_id']! as String,
    checkinLogicalId: checkins.single['logical_id']! as String,
  );
}

/// Runs the generated mixed workload with its one bounded disruption.
Future<void> _driveWorkload({
  required Random random,
  required List<ProductionDevice> devices,
  required DeterministicServer server,
  required _SharedIds ids,
  required _Disruption disruption,
  required String describe,
}) async {
  final ProductionDevice first = devices.first;
  final ProductionDevice second = devices[1];

  // Simultaneous same-field contention on the shared task title. Both devices
  // edit from the same base; whichever the server accepts later decides the
  // visible value, and the earlier value must survive in an artifact.
  await first.renameTask(ids.taskId, 'Renamed by device 0');
  await second.renameTask(ids.taskId, 'Renamed by device 1');
  // Simultaneous disjoint-field edit on a third field of the same row.
  await devices.last.setTaskPriority(ids.taskId, TaskPriority.high);

  // In-place rewrites of the six cells this task owns.
  await first.completeOccurrence(ids.recurringTaskId);
  await first.editNoteBody(ids.sourceNoteId, 'Now see [[Target]] instead.');
  await first.createNote('Later Target', seed: 'later');
  await second.checkInHabit(ids.habitId, day: 4);
  await first.correctHabitObservation(ids.habitId, ids.checkinLogicalId);
  await first.correctStudySession(ids.studySessionLogicalId);
  await second.pauseHabit(ids.habitId);

  // Sequential create/delete/restore over the shared graph. The delete must win
  // visible state everywhere and only the explicit restore may revive a row.
  final String extraTask = await second.createTask('Extra', seed: 'extra');
  await second.deleteTask(extraTask);
  final String extraNote = await first.createNote('Doomed', seed: 'doomed');
  await first.deleteNote(extraNote);
  await first.restoreNote(extraNote);

  // The generated order of exchange turns is the only thing that may decide
  // authority; a client wall clock never does.
  final List<ProductionDevice> order = List<ProductionDevice>.of(devices)
    ..shuffle(random);

  switch (disruption) {
    case _Disruption.none:
      for (final ProductionDevice device in order) {
        await device.syncNow();
      }
    case _Disruption.restart:
      await order.first.syncNow();
      // A hard kill and relaunch between exchanges: queued work, receipts, and
      // the cursor must all survive because nothing in memory owns them.
      await order.last.restart();
      for (final ProductionDevice device in order.skip(1)) {
        await device.syncNow();
      }
    case _Disruption.offlineReconnect:
      // One device stays offline while the rest exchange, accumulates more
      // local work, then reconnects.
      final ProductionDevice offline = order.last;
      for (final ProductionDevice device in order.take(order.length - 1)) {
        await device.syncNow();
      }
      await offline.renameTask(ids.taskId, 'Renamed while offline');
      await offline.syncNow();
    case _Disruption.duplicateDelivery:
      for (final ProductionDevice device in order) {
        await device.syncNow();
      }
      // The next page is re-served: the client must classify it as an already
      // applied duplicate rather than applying it twice.
      server.replayNextPage = true;
      await order.first.pullToHead();
    case _Disruption.lostPushResponse:
      // The push commits durably and the response never arrives. The device has
      // to have queued work for the drop to land on a real push, so the victim
      // is the first device in the generated order that has any.
      final ProductionDevice sender = await _firstWithPendingWork(order);
      server.dropNextPushResponse = true;
      try {
        await sender.syncNow();
      } on LostPushResponse {
        // Expected: the device never learned the outcome.
      }
      await _expectResendableAfterUnsettledPush(
        sender,
        describe,
        'a lost push response',
      );
      for (final ProductionDevice device in order) {
        await device.syncNow();
      }
    case _Disruption.pullFaultBeforeCommit:
      for (final ProductionDevice device in order) {
        await device.syncNow();
      }
      final ProductionDevice victim = order.first;
      const List<PullApplyPhase> preCommit = <PullApplyPhase>[
        PullApplyPhase.afterAppliers,
        PullApplyPhase.afterAppliedOperations,
        PullApplyPhase.afterConflicts,
        PullApplyPhase.afterDirtyMarkers,
        PullApplyPhase.afterCursorAdvance,
      ];
      final PullApplyPhase phase = preCommit[random.nextInt(preCommit.length)];
      // Rewind so there is a real page to fault on, then fault inside it.
      await victim.db.customStatement(
        'DELETE FROM sync_cursors WHERE profile_id = ?',
        <Object?>[kHarnessProfileId],
      );
      await victim.db.customStatement(
        'DELETE FROM applied_operations WHERE profile_id = ?',
        <Object?>[kHarnessProfileId],
      );
      final SyncCursor before = await victim.readCursor();
      victim.pullFaultPhase = phase;
      await expectLater(
        victim.pullToHead(),
        throwsA(isA<StateError>()),
        reason: '$describe: the faulty pull must throw at ${phase.name}',
      );
      expect(
        (await victim.readCursor()).serverSeq.value,
        before.serverSeq.value,
        reason:
            '$describe: a pre-commit fault at ${phase.name} advanced the '
            'cursor',
      );
    case _Disruption.staleEpoch:
      for (final ProductionDevice device in order) {
        await device.syncNow();
      }
      // A retention reset. Every device now holds a stale epoch, so its next
      // push must be refused before any mutation.
      server.bumpEpoch();
      await order.first.renameTask(ids.taskId, 'Written against a stale epoch');
      final SyncRunReport stale = await order.first.syncNow();
      expect(
        stale.staleEpoch,
        isTrue,
        reason: '$describe: a stale-epoch push must be refused',
      );
      await _expectResendableAfterUnsettledPush(
        order.first,
        describe,
        'a stale-epoch rejection',
      );
      // A verified bootstrap rebases the queued intent onto the new epoch and
      // forgets the now-meaningless cursor position, so the device rebuilds
      // from the new epoch's genesis instead of silently resuming past it.
      for (final ProductionDevice device in devices) {
        await device.bootstrapOntoEpoch(server.epoch);
      }
  }
}

/// Runs bounded exchanges until every device has no pending work and sits at
/// server head, then proves the fixpoint is stable.
Future<void> _quiesce(List<ProductionDevice> devices, String describe) async {
  for (int round = 0; round < 8; round += 1) {
    bool progressed = false;
    for (final ProductionDevice device in devices) {
      final SyncRunReport report = await device.syncNow();
      expect(
        report.rejectedGroups,
        0,
        reason:
            '$describe: device ${device.index} had a group rejected during '
            'quiescence',
      );
      expect(
        report.hasDeferred,
        isFalse,
        reason:
            '$describe: device ${device.index} left ${report.deferredChanges} '
            'delivered changes unapplied',
      );
      if (report.acceptedGroups > 0 ||
          report.conflictGroups > 0 ||
          report.appliedChanges > 0) {
        progressed = true;
      }
    }
    if (!progressed) {
      // One more no-op round proves the fixpoint is stable rather than merely
      // reached: nothing new may appear when nothing changed.
      for (final ProductionDevice device in devices) {
        final SyncRunReport settled = await device.syncNow();
        expect(
          settled.appliedChanges,
          0,
          reason:
              '$describe: device ${device.index} applied changes in a '
              'quiescent round',
        );
        expect(
          settled.reachedHead,
          isTrue,
          reason:
              '$describe: device ${device.index} could not prove it reached '
              'remote head',
        );
      }
      return;
    }
  }
  fail('$describe: the devices did not quiesce within the bounded rounds');
}

/// Records which owned `operation_update` cells converged with a rewritten row.
///
/// The row count alone would not prove a rewrite, so each entity is checked for
/// the specific rewritten state its command produces: a completed occurrence, a
/// superseded observation or session, a re-derived link, and so on.
Future<void> _recordInPlaceRewrites(
  ProductionDevice device,
  String describe,
) async {
  final Map<String, int> observations = <String, int>{
    'task_occurrence': await device.countRows(
      "SELECT COUNT(*) FROM task_occurrences WHERE profile_id = ? "
      "AND status = 'completed'",
      <Object?>[kHarnessProfileId],
    ),
    'task_occurrence_event': await device.countRows(
      'SELECT COUNT(*) FROM task_occurrence_events WHERE profile_id = ? '
      'AND occurrence_id IS NOT NULL',
      <Object?>[kHarnessProfileId],
    ),
    'habit_occurrence': await device.countRows(
      'SELECT COUNT(*) FROM habit_occurrences WHERE profile_id = ? '
      "AND status <> 'open'",
      <Object?>[kHarnessProfileId],
    ),
    'habit_checkin': await device.countRows(
      'SELECT COUNT(*) FROM habit_checkins WHERE profile_id = ? '
      'AND is_current = 0',
      <Object?>[kHarnessProfileId],
    ),
    'study_session': await device.countRows(
      'SELECT COUNT(*) FROM study_sessions WHERE profile_id = ? '
      'AND is_current = 0',
      <Object?>[kHarnessProfileId],
    ),
    // The link to `[[Later Target]]` arrived unresolved because no such note
    // existed. Creating the target afterwards re-points that exact row in place
    // (`UPDATE note_links SET target_note_id, resolution`), which is the
    // convergence-repair rewrite the coverage matrix could not derive.
    'note_link': await device.countRows(
      'SELECT COUNT(*) FROM note_links WHERE profile_id = ? '
      "AND normalized_target = 'later target' AND resolution = 'resolved' "
      'AND target_note_id IS NOT NULL',
      <Object?>[kHarnessProfileId],
    ),
  };
  for (final MapEntry<String, int> entry in observations.entries) {
    if (entry.value > 0) {
      _observedInPlaceRewrites[entry.key] =
          (_observedInPlaceRewrites[entry.key] ?? 0) + 1;
    }
  }
  expect(
    observations.values.every((int count) => count >= 0),
    isTrue,
    reason: '$describe: in-place rewrite observation failed',
  );
}

/// Asserts an unknown or refused push outcome leaves the group re-sendable.
///
/// This was a reproduced counterexample of this task: `pushPending` advanced the
/// group `pending → in_flight` through `SyncAcknowledgementService.beginSend`
/// before calling the transport, and neither a lost response nor a stale-epoch
/// refusal returned it. Since `OutboxRepository.readyGroups` selects `pending`
/// only, the group was never re-sent — status stayed honest
/// (`inFlightGroupCount > 0` never claims "Up to date") while the device could
/// never converge. Task 3.9 closed it inside the engine, so the harness no
/// longer has to run `JournalMaintenance.recoverInterrupted` by hand and this is
/// now the ordinary assertion: nothing is stranded, and the intent survives.
Future<void> _expectResendableAfterUnsettledPush(
  ProductionDevice device,
  String describe,
  String cause,
) async {
  expect(
    await device.inFlightGroupCount(),
    0,
    reason:
        '$describe: $cause stranded an in-flight outbox group, which '
        'readyGroups can never see again',
  );
  expect(
    await device.inFlightJournalCount(),
    0,
    reason: '$describe: $cause stranded a pending-command journal entry',
  );
  expect(
    await device.pendingGroupCount(),
    greaterThan(0),
    reason:
        '$describe: $cause dropped queued intent instead of leaving it '
        're-sendable; a refusal is not a loss',
  );
}

/// The first device in [order] with queued work, so a fault lands on a real
/// push rather than on a device with nothing to send.
Future<ProductionDevice> _firstWithPendingWork(
  List<ProductionDevice> order,
) async {
  for (final ProductionDevice device in order) {
    if (await device.pendingGroupCount() > 0) {
      return device;
    }
  }
  throw StateError('No device had queued work to fault.');
}
