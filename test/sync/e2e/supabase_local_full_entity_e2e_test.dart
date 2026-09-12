/// The full-entity local Supabase gate (task 3.17; bugfix clauses 1.9, 1.10,
/// 1.12, 2.9, 2.10, 2.12, 3.10, 3.12; R-GEN-005, R-SYNC-002, R-SYNC-003,
/// R-SYNC-004, R-SYNC-006, R-SYNC-007, NFR-MAIN-001, NFR-MAIN-002, NFR-REL-002,
/// NFR-REL-003, NFR-REL-004, NFR-SEC-002).
///
/// ## What this gate is for
///
/// `production_multi_device_convergence_property_test.dart` (task 3.16) runs the
/// real client stack — real Drift generations, real command producers, the real
/// `SupabaseSyncEngine` — against a Dart *transcription* of the server contract.
/// A transcription can only ever prove that the client agrees with our reading
/// of `supabase/migrations/*.sql`. This gate replaces exactly one component of
/// that harness, the transport, with a real `SupabaseSyncTransport` against a
/// running local Supabase, so the same workload is decided by the real
/// PostgreSQL functions, the real per-owner allocator, the real RLS policies,
/// and the real GoTrue Auth.
///
/// It therefore asserts, against a real server:
///
///  * real Auth sign-up/sign-in and owner-derived idempotent provisioning;
///  * one owner-derived remote profile shared by 2–5 logical devices whose local
///    profile id and entity ids never change;
///  * gap-free owner sequencing, group-atomic acceptance, the ordered change
///    feed, and persisted per-field versions;
///  * durable conflict artifacts for every same-field loser;
///  * a contiguous cursor that never passes an unapplied change, including
///    under a pre-commit fault, duplicate delivery, restart, offline/reconnect,
///    a stale-epoch refusal, and a verified bootstrap onto a new epoch;
///  * every generated entity classification exercised through the real server;
///  * account/profile isolation and negative RLS, with a positive control so
///    the negative is not vacuous;
///  * that no client ever holds a service-role secret; and
///  * that nothing this run makes observable carries a payload, token, content
///    value, secret, or external path.
///
/// ## Running it
///
/// It is **selector-gated** (`test/sync/e2e/local_supabase_gate.dart`): the
/// default `flutter test test/` skips it and stays hermetic, and a *selected*
/// run fails — never skips — when the backend, its configuration, or the
/// cleanup path is missing. See `docs/support/local-supabase-sync-gate.md`.
///
/// **Property 3: Provisioning and Account Isolation - One Proven Owner**
/// **Property 5: Pull Progress - No Cursor Beyond Unapplied Work**
/// **Property 6: Status Truth - Convergence Is a Durable Fact**
/// **Property 7: Replication Coverage - Every Classified Entity Round-Trips**
/// **Property 8: Conflict Semantics - Server-Ordered Losing-Value Recovery**
/// **Property 9: Atomic Replay - Old or New, Never Partial**
/// **Validates: Requirements 1.9, 1.10, 1.12, 2.9, 2.10, 2.12, 3.10, 3.12**
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/sync/pull_apply_coordinator.dart';
import 'package:forge/features/sync/application/forge_replication_manifest.dart';
import 'package:forge/features/sync/application/sync_server_contract.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_state.dart';
import 'package:forge/features/sync/infrastructure/supabase_remote_profile_gateway.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_engine.dart';
import 'package:http/http.dart' as http;

import '../../helpers/evidence.dart';
import '../production_multi_device_harness.dart';
import '../replication_matrix.dart';
import 'local_supabase_gate.dart';
import 'supabase_gate_harness.dart';

/// Where the executed local-backend evidence is written for the final report
/// (task 3.20). `build/` is gitignored, so nothing an unexecuted run could
/// masquerade as evidence is ever committed.
const String _artifactPath =
    'build/sync-evidence/local-supabase-full-entity.v1.json';

/// The logical device counts the workload runs at: both ends of the
/// two-to-five range clause 2.10 requires.
const List<int> _deviceCounts = <int>[2, 5];

/// The executed run, or null when the gate could not be resolved at all.
_GateRun? _started;

/// The executed run every assertion reads.
// ignore: library_private_types_in_public_api
_GateRun get _run => _started!;

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-LOCALGATE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('3.17'),
  requirements: <RequirementId>[
    RequirementId('R-GEN-005'),
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-SYNC-004'),
    RequirementId('R-SYNC-006'),
    RequirementId('R-SYNC-007'),
    RequirementId('NFR-REL-002'),
    RequirementId('NFR-REL-003'),
    RequirementId('NFR-SEC-002'),
  ],
);

void main() {
  // Several independent generations are opened on purpose (one per logical
  // device); silence the benign multiple-database debug warning.
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  if (!localGateSelected()) {
    group('the local Supabase full-entity gate', () {
      test(
        _evidence('SELECTOR').testName(
          'is skipped only because its explicit selector is absent, so the '
          'default suite stays hermetic',
        ),
        () {
          skipUnselectedGate();
        },
      );
    });
    return;
  }

  // --- Selected. From here an unavailable backend is a failure. -------------
  group('given the local Supabase gate is selected', () {
    setUpAll(() async {
      _started = await _GateRun.execute();
    });

    tearDownAll(() async {
      // Null when resolution itself failed, so that failure keeps its own
      // actionable message instead of being buried under a teardown error.
      await _started?.dispose();
    });

    testWithEvidence(
      _evidence('AUTH-PROVISION'),
      'real Auth and the real provisioning RPC bind every device to exactly '
      'one owner-derived remote profile without rekeying a local id',
      () {
        expect(_run.signedInUserId, _run.signedUpUserId);
        expect(_run.ownerRemoteProfileId, isNotEmpty);
        expect(
          _run.provisionCreatedFirst,
          isTrue,
          reason: 'the first provisioning call must create the profile',
        );
        expect(
          _run.provisionCreatedSecond,
          isFalse,
          reason: 'provisioning must be idempotent for the same owner',
        );
        expect(_run.provisionSecondId, _run.ownerRemoteProfileId);
        expect(
          _run.otherRemoteProfileId,
          isNot(_run.ownerRemoteProfileId),
          reason: 'two accounts must never share a remote profile',
        );
        for (final _WorkloadObservation workload in _run.workloads) {
          for (final GateDeviceObservation device in workload.devices) {
            expect(
              device.boundRemoteProfileId,
              _run.ownerRemoteProfileId,
              reason:
                  '${workload.label}: device ${device.index} bound a different '
                  'remote profile',
            );
            expect(
              device.localProfileId,
              kHarnessProfileId,
              reason:
                  '${workload.label}: device ${device.index} rekeyed its local '
                  'profile id',
            );
          }
        }
      },
    );

    testWithEvidence(
      _evidence('CONVERGENCE'),
      'the real server converges every logical device on identical replicated '
      'content with a cursor that never passes an unapplied change',
      () {
        for (final _WorkloadObservation workload in _run.workloads) {
          expect(
            workload.devices.length,
            workload.deviceCount,
            reason: '${workload.label}: a device was lost',
          );
          expect(workload.divergenceReports, isEmpty, reason: workload.label);
          for (final GateDeviceObservation device in workload.devices) {
            expect(
              device.cursorServerSeq,
              workload.serverHeadSeq,
              reason:
                  '${workload.label}: device ${device.index} sits at '
                  '${device.cursorServerSeq} while the real server head is '
                  '${workload.serverHeadSeq}',
            );
            expect(
              device.appliedOperationCount,
              workload.serverHeadSeq,
              reason:
                  '${workload.label}: device ${device.index} advanced its '
                  'cursor without an applied marker for every delivered change',
            );
            expect(
              device.pendingGroupCount,
              0,
              reason:
                  '${workload.label}: device ${device.index} still has queued '
                  'work after quiescence',
            );
            expect(
              device.inFlightGroupCount,
              0,
              reason:
                  '${workload.label}: device ${device.index} stranded an '
                  'in-flight group',
            );
          }
          // The server's own facts: gap-free sequencing, persisted per-field
          // versions, accepted tombstones, and durable losing values.
          expect(
            workload.serverFeedRowCount,
            workload.serverHeadSeq,
            reason:
                '${workload.label}: the change feed has '
                '${workload.serverFeedRowCount} rows for a head of '
                '${workload.serverHeadSeq}, so acceptance order has a gap',
          );
          expect(
            workload.serverFieldVersionCount,
            greaterThan(0),
            reason: '${workload.label}: the server persisted no field version',
          );
          expect(
            workload.serverTombstoneCount,
            greaterThan(0),
            reason:
                '${workload.label}: no tombstone was accepted, so the '
                'resurrection property is vacuous here',
          );
          expect(
            workload.serverConflictArtifactCount,
            greaterThan(0),
            reason:
                '${workload.label}: the same-field race produced no durable '
                'losing value',
          );
          expect(
            workload.localConflictArtifactCount,
            greaterThan(0),
            reason:
                '${workload.label}: no device pulled a durable conflict '
                'artifact, so a losing value is not locally recoverable',
          );
          expect(
            workload.observedEntityTypes,
            isNotEmpty,
            reason: '${workload.label}: the feed carried no entity at all',
          );
        }
      },
    );

    testWithEvidence(
      _evidence('STATUS-TRUTH'),
      'the durable convergence projection claims no blocking work only when '
      'the real backend left none',
      () {
        for (final _WorkloadObservation workload in _run.workloads) {
          for (final GateDeviceObservation device in workload.devices) {
            expect(
              device.provesNoBlockingWorkBesidesConflicts,
              isTrue,
              reason:
                  '${workload.label}: device ${device.index} still reports '
                  'unfinished exchange work after quiescence',
            );
            // A pulled losing value is the one thing a quiesced device may
            // still report, and it must be the only one: convergence is
            // claimed exactly when no artifact is open.
            expect(
              device.provesNoBlockingWork,
              device.openConflictCount == 0,
              reason:
                  '${workload.label}: device ${device.index} convergence claim '
                  'disagrees with its ${device.openConflictCount} open '
                  'conflict artifact(s)',
            );
            expect(
              device.exposedSyncedRatioWithoutHeadProof,
              isFalse,
              reason:
                  '${workload.label}: device ${device.index} exposed a synced '
                  'ratio without inbound-completeness proof',
            );
          }
        }
      },
    );

    testWithEvidence(
      _evidence('FAULTS'),
      'a pre-commit fault, duplicate delivery, a stale-epoch refusal, and a '
      'verified bootstrap all leave an old or new valid state on the real '
      'backend',
      () {
        final _FaultObservation faults = _run.faults;
        expect(
          faults.cursorAfterPreCommitFault,
          faults.cursorBeforePreCommitFault,
          reason:
              'a pre-commit fault advanced the cursor against the real backend',
        );
        expect(
          faults.preCommitFaultThrew,
          isTrue,
          reason: 'the injected pre-commit fault did not surface',
        );
        expect(
          faults.recoveredDivergenceReport,
          isEmpty,
          reason:
              'the faulted device did not re-converge after the fault cleared:'
              '\n${faults.recoveredDivergenceReport}',
        );
        expect(
          faults.duplicateDeliveryDivergenceReport,
          isEmpty,
          reason:
              're-delivering already applied changes was not a no-op:\n'
              '${faults.duplicateDeliveryDivergenceReport}',
        );
        expect(
          faults.duplicateDeliveryCursorRestored,
          isTrue,
          reason: 'the duplicate page left the cursor short of head',
        );
        expect(
          faults.staleEpochRefused,
          isTrue,
          reason: 'the real server accepted a push behind its snapshot epoch',
        );
        expect(
          faults.staleEpochFeedRowsAdded,
          0,
          reason: 'a stale-epoch push mutated the change feed before refusing',
        );
        expect(
          faults.pendingGroupsAfterStaleEpoch,
          greaterThan(0),
          reason: 'a refusal dropped queued intent instead of keeping it',
        );
        expect(
          faults.inFlightGroupsAfterStaleEpoch,
          0,
          reason: 'a refusal stranded an in-flight group',
        );
        expect(
          faults.epochAfterBump,
          greaterThan(faults.epochBeforeBump),
          reason: 'the retention reset did not advance the server epoch',
        );
        expect(
          faults.postBootstrapDivergenceReports,
          isEmpty,
          reason: 'the devices did not re-converge after a verified bootstrap',
        );
        for (final int epoch in faults.postBootstrapCursorEpochs) {
          expect(
            epoch,
            faults.epochAfterBump,
            reason: 'a device kept a stale cursor epoch after bootstrap',
          );
        }
      },
    );

    testWithEvidence(
      _evidence('ISOLATION'),
      'the real RLS surface keeps one account out of another account profile '
      'while the owner can still read its own',
      () {
        final GateIsolationObservation isolation = _run.isolation;
        expect(
          isolation.foreignPushDenied,
          isTrue,
          reason: 'a push against another account remote profile was accepted',
        );
        expect(
          isolation.foreignPullDenied,
          isTrue,
          reason: 'a pull against another account remote profile was accepted',
        );
        expect(
          isolation.foreignEntityRowsVisible,
          0,
          reason: 'RLS exposed another account entity rows',
        );
        expect(
          isolation.ownerEntityRowsVisible,
          greaterThan(0),
          reason:
              'the owner could not read its own rows, so the negative result '
              'above proves nothing',
        );
        expect(
          isolation.directTableWriteStatus,
          isNot(inInclusiveRange(200, 299)),
          reason:
              'a direct table write succeeded; the RPCs must be the only '
              'sanctioned write path',
        );
        expect(
          isolation.clientHeldServiceRoleKey,
          isFalse,
          reason: 'a client was configured with service-role authority',
        );
      },
    );

    testWithEvidence(
      _evidence('FULL-ENTITY'),
      'every generated entity classification is exercised through the real '
      'local server contract, not just one synthetic entity',
      () {
        final GateEntityProbeObservation probe = _run.probe;
        expect(
          probe.entityTypes.toSet(),
          kReplicatedV1Entities.toSet(),
          reason: 'the probe did not cover every manifest entity',
        );
        expect(
          probe.serverAllowlistRejections,
          isEmpty,
          reason:
              'the real server refused an entity the client manifest '
              'replicates: ${probe.serverAllowlistRejections}',
        );
        for (final String entity in probe.entityTypes) {
          final GateEntityProbeResult result = probe.results[entity]!;
          expect(
            result.insertAccepted,
            isTrue,
            reason: '$entity: the real server refused an insert',
          );
          expect(
            result.patchAccepted,
            isTrue,
            reason: '$entity: the real server refused a field patch',
          );
          expect(
            result.deleteAccepted,
            isTrue,
            reason: '$entity: the real server refused a delete',
          );
          expect(
            result.restoreAccepted,
            isTrue,
            reason: '$entity: the real server refused an explicit restore',
          );
          expect(
            result.feedKinds,
            containsAll(<String>['insert', 'patch', 'delete']),
            reason:
                '$entity: the ordered feed did not carry every accepted kind '
                '(${result.feedKinds})',
          );
          expect(
            result.insertFieldVersions,
            greaterThan(0),
            reason: '$entity: the insert feed row carried no field version',
          );
          expect(
            result.patchBumpedFieldVersion,
            isTrue,
            reason: '$entity: a patch did not advance the per-field version',
          );
          expect(
            result.deleteReportedTombstone,
            isTrue,
            reason:
                '$entity: an accepted delete was not reported as a '
                'tombstone',
          );
          expect(
            result.restoreClearedTombstone,
            isTrue,
            reason:
                '$entity: the explicit restore did not clear the tombstone, or '
                'something other than a restore did',
          );
          expect(
            result.restoreCarriedFullPayload,
            isTrue,
            reason: '$entity: the restore feed row carried no server payload',
          );
          expect(
            result.classification,
            isNotNull,
            reason: '$entity: the matrix produced no classification',
          );
          expect(
            result.appliableByCompositionRoot,
            result.classificationExpectsApplier,
            reason:
                '$entity: the composition root applier registry disagrees with '
                'the generated ${result.classification} classification',
          );
        }
        // Pagination is observed, not assumed: the probe deliberately pushes
        // more changes than one page can carry.
        expect(
          probe.pagesPulled,
          greaterThan(1),
          reason: 'the ordered feed never needed a second page',
        );
        expect(
          probe.observedHasMore,
          isTrue,
          reason: 'no page reported more work behind it',
        );
        expect(
          probe.feedSequenceGaps,
          isEmpty,
          reason:
              'the real feed delivered a non-contiguous sequence: '
              '${probe.feedSequenceGaps}',
        );
        expect(
          probe.epochMismatchClassified,
          isTrue,
          reason:
              'a pull at the wrong epoch was not reported as a bootstrap '
              'condition',
        );
        expect(
          probe.duplicatePushOutcomesStable,
          isTrue,
          reason: 'replaying an accepted group returned a different result',
        );
        expect(
          probe.reusedGroupIdRejected,
          isTrue,
          reason: 'the same group id with a different request was not rejected',
        );
      },
    );

    testWithEvidence(
      _evidence('MATRIX-PROMOTION'),
      'the executed local-backend evidence promotes exactly the '
      'evidence_local_backend cells, and nothing is promoted without it',
      () {
        // Without the executed run the generator still cannot derive a
        // local-backend result from source, so the cells stay declared gaps.
        // That is what keeps task 3.14 declaration set honest.
        final ReplicationMatrix unproved = generateReplicationMatrix();
        for (final String entity in kReplicatedV1Entities) {
          expect(
            unproved.cell(entity, MatrixDimension.evidenceLocalBackend).status,
            CellStatus.gap,
            reason:
                '$entity/evidence_local_backend is no longer derivable as a '
                'gap, so the promotion below would be unearned',
          );
        }
        final ReplicationMatrix proved = generateReplicationMatrix(
          observedLocalBackendEntities: _run.probe.entityTypes.toSet(),
        );
        final Set<String> promoted = <String>{
          for (final MatrixCell cell in proved.cells)
            if (unproved.cell(cell.entityType, cell.dimension).status !=
                cell.status)
              cell.key,
        };
        expect(promoted, <String>{
          for (final String entity in kReplicatedV1Entities)
            '$entity/${MatrixDimension.evidenceLocalBackend.wire}',
        }, reason: 'the executed evidence moved a cell it does not own');
      },
    );

    testWithEvidence(
      _evidence('REDACTION'),
      'nothing this run made observable carries a payload value, token, '
      'secret, content string, or external path',
      () {
        expect(
          _run.scanner.observedCount,
          greaterThan(0),
          reason: 'the scan is vacuous: the run emitted nothing to scan',
        );
        expect(
          _run.scanner.findLeaks(),
          isEmpty,
          reason: 'a value that must never leave the device was emitted',
        );
      },
    );

    testWithEvidence(
      _evidence('CLEANUP'),
      'cleanup is idempotent and does not depend on the previous run having '
      'succeeded',
      () {
        expect(
          _run.secondPreCleanRowCount,
          0,
          reason:
              'the second cleanup of the same state deleted rows again, so it '
              'is not idempotent',
        );
        expect(
          _run.cleanupRanBeforeAnyAccountExisted,
          isTrue,
          reason:
              'cleanup must run before the run creates anything, so a crashed '
              'previous run cannot poison this one',
        );
      },
    );

    testWithEvidence(
      _evidence('EVIDENCE-ARTIFACT'),
      'the executed local-backend run is emitted as stable machine-readable '
      'evidence',
      () async {
        final File artifact = File(_artifactPath);
        await artifact.parent.create(recursive: true);
        await artifact.writeAsString(
          '${const JsonEncoder.withIndent('  ').convert(_run.toJson())}\n',
        );
        expect(await artifact.exists(), isTrue);
        // The artifact is emitted output too, so it is held to the same rule.
        _run.scanner.observe(await artifact.readAsString());
        expect(_run.scanner.findLeaks(), isEmpty);
      },
    );
  });
}

// ---------------------------------------------------------------------------
// Recorded observations
// ---------------------------------------------------------------------------

/// One workload leg at a fixed logical device count.
final class _WorkloadObservation {
  const _WorkloadObservation({
    required this.deviceCount,
    required this.devices,
    required this.divergenceReports,
    required this.serverHeadSeq,
    required this.serverFeedRowCount,
    required this.serverFieldVersionCount,
    required this.serverTombstoneCount,
    required this.serverConflictArtifactCount,
    required this.localConflictArtifactCount,
    required this.observedEntityTypes,
  });

  final int deviceCount;
  final List<GateDeviceObservation> devices;

  /// Non-empty entries are per-device divergence reports; empty is the pass.
  final List<String> divergenceReports;
  final int serverHeadSeq;
  final int serverFeedRowCount;
  final int serverFieldVersionCount;
  final int serverTombstoneCount;
  final int serverConflictArtifactCount;
  final int localConflictArtifactCount;
  final List<String> observedEntityTypes;

  String get label => '$deviceCount-device workload';

  Map<String, Object?> toJson() => <String, Object?>{
    'deviceCount': deviceCount,
    'serverHeadSeq': serverHeadSeq,
    'serverFeedRowCount': serverFeedRowCount,
    'serverFieldVersionCount': serverFieldVersionCount,
    'serverTombstoneCount': serverTombstoneCount,
    'serverConflictArtifactCount': serverConflictArtifactCount,
    'localConflictArtifactCount': localConflictArtifactCount,
    'observedEntityTypes': observedEntityTypes,
    'devices': <Map<String, Object?>>[
      for (final GateDeviceObservation device in devices) device.toJson(),
    ],
  };
}

/// The fault leg: a pre-commit fault, duplicate delivery, a stale epoch, and a
/// verified bootstrap, all against the real backend.
final class _FaultObservation {
  const _FaultObservation({
    required this.preCommitFaultThrew,
    required this.cursorBeforePreCommitFault,
    required this.cursorAfterPreCommitFault,
    required this.recoveredDivergenceReport,
    required this.duplicateDeliveryDivergenceReport,
    required this.duplicateDeliveryCursorRestored,
    required this.staleEpochRefused,
    required this.staleEpochFeedRowsAdded,
    required this.pendingGroupsAfterStaleEpoch,
    required this.inFlightGroupsAfterStaleEpoch,
    required this.epochBeforeBump,
    required this.epochAfterBump,
    required this.postBootstrapDivergenceReports,
    required this.postBootstrapCursorEpochs,
  });

  final bool preCommitFaultThrew;
  final int cursorBeforePreCommitFault;
  final int cursorAfterPreCommitFault;
  final String recoveredDivergenceReport;
  final String duplicateDeliveryDivergenceReport;
  final bool duplicateDeliveryCursorRestored;
  final bool staleEpochRefused;
  final int staleEpochFeedRowsAdded;
  final int pendingGroupsAfterStaleEpoch;
  final int inFlightGroupsAfterStaleEpoch;
  final int epochBeforeBump;
  final int epochAfterBump;
  final List<String> postBootstrapDivergenceReports;
  final List<int> postBootstrapCursorEpochs;

  Map<String, Object?> toJson() => <String, Object?>{
    'preCommitFaultHeldCursor':
        cursorBeforePreCommitFault == cursorAfterPreCommitFault,
    'duplicateDeliveryWasNoOp': duplicateDeliveryDivergenceReport.isEmpty,
    'staleEpochRefused': staleEpochRefused,
    'staleEpochFeedRowsAdded': staleEpochFeedRowsAdded,
    'epochBeforeBump': epochBeforeBump,
    'epochAfterBump': epochAfterBump,
    'reconvergedAfterBootstrap': postBootstrapDivergenceReports.isEmpty,
  };
}

// ---------------------------------------------------------------------------
// The run
// ---------------------------------------------------------------------------

/// Executes the whole gate once and records what the real backend did.
///
/// Every phase performs actions and records facts; no phase asserts. The tests
/// above own the assertions, so an ordering change in the suite cannot turn a
/// missing observation into a pass.
final class _GateRun {
  _GateRun._({
    required this.config,
    required this.scanner,
    required this.firstPreCleanRowCount,
    required this.secondPreCleanRowCount,
  });

  final LocalSupabaseGateConfig config;
  final SensitiveValueScanner scanner;
  final int firstPreCleanRowCount;
  final int secondPreCleanRowCount;

  bool cleanupRanBeforeAnyAccountExisted = false;
  late String signedUpUserId;
  late String signedInUserId;
  late String ownerRemoteProfileId;
  late String otherRemoteProfileId;
  late bool provisionCreatedFirst;
  late bool provisionCreatedSecond;
  late String provisionSecondId;

  final List<_WorkloadObservation> workloads = <_WorkloadObservation>[];
  late _FaultObservation faults;
  late GateIsolationObservation isolation;
  late GateEntityProbeObservation probe;

  /// The real backend's server version, so the archived evidence names what
  /// decided the run (task `4.2`). The origin is deliberately never recorded:
  /// it is registered with the redaction scanner as a secret URL.
  String? backendServerVersion;

  /// Wall-clock duration of each executed phase, in milliseconds (task `4.2`).
  final Map<String, int> phaseTimingsMs = <String, int>{};

  final List<Directory> _tempRoots = <Directory>[];
  final List<ProductionDevice> _openDevices = <ProductionDevice>[];
  final http.Client _rawClient = http.Client();

  static Future<_GateRun> execute() async {
    final LocalSupabaseGateConfig config = await requireSelectedGate();
    // Cleanup FIRST, twice: a crashed previous run must not poison this one,
    // and the second call proves the cleanup is idempotent.
    final int first = await cleanupSyntheticAccounts(config);
    final int second = await cleanupSyntheticAccounts(config);
    final _GateRun executed = _GateRun._(
      config: config,
      scanner: SensitiveValueScanner(),
      firstPreCleanRowCount: first,
      secondPreCleanRowCount: second,
    );
    executed.cleanupRanBeforeAnyAccountExisted = true;
    executed.scanner.forbid('the configured publishable key', config.anonKey);
    await executed._runPhases();
    return executed;
  }

  /// Times one phase without changing what it returns, so a slow leg is visible
  /// in the archived evidence instead of being inferred from a wall clock.
  Future<T> _timed<T>(String phase, Future<T> Function() body) async {
    final Stopwatch stopwatch = Stopwatch()..start();
    try {
      return await body();
    } finally {
      phaseTimingsMs[phase] = stopwatch.elapsedMilliseconds;
    }
  }

  /// The backend server version, or null when the operator query cannot answer.
  /// A missing version is recorded as null rather than failing the run: the
  /// gate's verdict must not depend on a bookkeeping field.
  Future<String?> _serverVersion() async {
    final ProcessResult result = await runOperatorSql(
      config,
      'show server_version;',
    );
    if (result.exitCode != 0) {
      return null;
    }
    final String value = const LineSplitter()
        .convert(result.stdout.toString())
        .map((String line) => line.trim())
        .firstWhere((String line) => line.isNotEmpty, orElse: () => '');
    return value.isEmpty ? null : value;
  }

  /// SHA-256 of the matrix this run promoted, so the archived evidence pins the
  /// exact coverage shape it was measured against.
  String _generatedMatrixDigest() => sha256
      .convert(
        utf8.encode(
          generateReplicationMatrix(
            observedLocalBackendEntities: probe.entityTypes.toSet(),
          ).toPrettyJson(),
        ),
      )
      .toString();

  Future<void> _runPhases() async {
    backendServerVersion = await _serverVersion();
    final GateAccount owner = await _openAccount('owner');
    signedUpUserId = owner.signedUpUserId;
    signedInUserId = owner.userId;
    scanner.forbid('the owner access token', owner.accessToken);
    scanner.forbid('the owner e-mail address', owner.email);

    final RemoteProfileProvision firstProvision = await owner.gateway
        .ensureRemoteProfile(RemoteProfileId(owner.userId));
    provisionCreatedFirst = firstProvision.created;
    ownerRemoteProfileId = firstProvision.remoteProfileId.value;
    final RemoteProfileProvision secondProvision = await owner.gateway
        .ensureRemoteProfile(RemoteProfileId(owner.userId));
    provisionCreatedSecond = secondProvision.created;
    provisionSecondId = secondProvision.remoteProfileId.value;
    owner.session.remoteProfileId = RemoteProfileId(ownerRemoteProfileId);

    for (int leg = 0; leg < _deviceCounts.length; leg += 1) {
      workloads.add(
        await _timed(
          'workload-${_deviceCounts[leg]}-devices',
          () => _runWorkload(owner, _deviceCounts[leg], leg),
        ),
      );
    }
    faults = await _timed('faults', _runFaults);

    final GateAccount other = await _openAccount('other');
    scanner.forbid('the second account access token', other.accessToken);
    scanner.forbid('the second account e-mail address', other.email);
    final RemoteProfileProvision otherProvision = await other.gateway
        .ensureRemoteProfile(RemoteProfileId(other.userId));
    otherRemoteProfileId = otherProvision.remoteProfileId.value;
    other.session.remoteProfileId = RemoteProfileId(otherRemoteProfileId);

    isolation = await _timed(
      'isolation',
      () => runGateIsolationLeg(
        baseUrl: config.baseUrl,
        anonKey: config.anonKey,
        client: _rawClient,
        owner: owner,
        other: other,
        ownerRemoteProfileId: ownerRemoteProfileId,
        otherRemoteProfileId: otherRemoteProfileId,
        observe: scanner.observe,
      ),
    );
    probe = await _timed(
      'entity-probe',
      () => runGateEntityProbe(
        account: other,
        remoteProfileId: otherRemoteProfileId,
        epoch: otherProvision.snapshotEpoch.value,
        observe: scanner.observe,
      ),
    );
  }

  // --- phases -------------------------------------------------------------

  Future<_WorkloadObservation> _runWorkload(
    GateAccount owner,
    int deviceCount,
    int leg,
  ) async {
    final Directory root = await Directory.systemTemp.createTemp(
      'forge-local-gate-$deviceCount-',
    );
    _tempRoots.add(root);
    final List<ProductionDevice> devices = <ProductionDevice>[];
    for (int index = 0; index < deviceCount; index += 1) {
      devices.add(
        await ProductionDevice.open(
          index: index,
          directory: root,
          transport: owner.transport,
          remoteProfileId: ownerRemoteProfileId,
          ownerUserId: owner.userId,
          // The real server casts the wire device id to uuid.
          deviceId: syntheticGateUuid(0x100000 + leg * 100 + index),
          // Disjoint id ranges across legs as well as across devices: two legs
          // share one owner, so a reused entity id would look like convergence.
          idSequenceStart: 1 + (leg * 50 + index) * 100000,
          clockSkew: Duration(hours: index * 24 - 24, minutes: index * 7),
          onProgress: (SyncActivity activity) => scanner.observe(
            'progress phase=${activity.phase.name} '
            'pushed=${activity.pushedGroups}/${activity.totalGroups} '
            'applied=${activity.appliedChanges} pages=${activity.pulledPages}',
          ),
        ),
      );
    }
    _openDevices.addAll(devices);

    _seedIds = await seedSharedGateGraph(devices, scanner.observe);
    await driveMixedGateWorkload(devices, _seedIds, scanner.observe);
    await quiesceGateDevices(devices, scanner.observe);

    final Map<String, List<Map<String, Object?>>> reference = await devices
        .first
        .replicatedSnapshot();
    final List<String> divergences = <String>[];
    for (final ProductionDevice device in devices.skip(1)) {
      final String report = describeSnapshotDivergence(
        'device0',
        reference,
        'device${device.index}',
        await device.replicatedSnapshot(),
      );
      if (report.isNotEmpty) {
        divergences.add(report);
      }
    }

    final List<GateDeviceObservation> observations = <GateDeviceObservation>[];
    for (final ProductionDevice device in devices) {
      observations.add(await observeGateDevice(device));
    }
    final int head = await _serverInt(
      'select coalesce(max(server_seq), 0) from forge.change_feed '
      "where remote_profile_id = '$ownerRemoteProfileId'",
    );
    final List<String> entityTypes = await _serverEntityTypes();
    return _WorkloadObservation(
      deviceCount: deviceCount,
      devices: observations,
      divergenceReports: divergences,
      serverHeadSeq: head,
      serverFeedRowCount: await _serverInt(
        'select count(*) from forge.change_feed '
        "where remote_profile_id = '$ownerRemoteProfileId'",
      ),
      serverFieldVersionCount: await _serverInt(
        'select count(*) from forge.entity_field_versions '
        "where remote_profile_id = '$ownerRemoteProfileId'",
      ),
      serverTombstoneCount: await _serverInt(
        'select count(*) from forge.entities '
        "where remote_profile_id = '$ownerRemoteProfileId' and tombstone",
      ),
      serverConflictArtifactCount: await _serverInt(
        'select count(*) from forge.sync_conflicts '
        "where remote_profile_id = '$ownerRemoteProfileId'",
      ),
      localConflictArtifactCount: await devices.first.countRows(
        'SELECT COUNT(*) FROM sync_conflicts WHERE profile_id = ?',
        <Object?>[kHarnessProfileId],
      ),
      observedEntityTypes: entityTypes,
    );
  }

  late GateSeedIds _seedIds;

  Future<_FaultObservation> _runFaults() async {
    // The last workload leg's devices are still open and converged.
    final List<ProductionDevice> devices = _openDevices
        .skip(_openDevices.length - _deviceCounts.last)
        .toList(growable: false);
    final ProductionDevice victim = devices.first;
    final Map<String, List<Map<String, Object?>>> converged = await victim
        .replicatedSnapshot();

    // 1) A pre-commit fault inside a real page. Rewind pull progress so there
    //    is a page to fault on, then fault before the commit.
    await victim.resetPullProgress();
    final SyncCursor before = await victim.readCursor();
    victim.pullFaultPhase = PullApplyPhase.afterCursorAdvance;
    bool threw = false;
    try {
      await victim.pullToHead();
    } on StateError {
      threw = true;
    }
    final SyncCursor after = await victim.readCursor();
    victim.pullFaultPhase = null;
    await victim.pullToHead();
    final String recovered = describeSnapshotDivergence(
      'beforeFault',
      converged,
      'afterRecovery',
      await victim.replicatedSnapshot(),
    );

    // 2) Duplicate delivery: forget only the cursor, keep the applied markers,
    //    and let the real server re-deliver everything it already delivered.
    final ProductionDevice duplicate = devices.last;
    final Map<String, List<Map<String, Object?>>> beforeReplay = await duplicate
        .replicatedSnapshot();
    final SyncCursor cursorBeforeReplay = await duplicate.readCursor();
    await duplicate.db.customStatement(
      'DELETE FROM sync_cursors WHERE profile_id = ?',
      <Object?>[kHarnessProfileId],
    );
    await duplicate.pullToHead();
    final SyncCursor cursorAfterReplay = await duplicate.readCursor();
    final String replayReport = describeSnapshotDivergence(
      'beforeReplay',
      beforeReplay,
      'afterReplay',
      await duplicate.replicatedSnapshot(),
    );

    // 3) A retention reset bumps the server epoch out of band, exactly as a
    //    backend operator would. Every device now holds a stale epoch, so its
    //    next push must be refused before any mutation.
    final int epochBefore = await _serverInt(
      'select snapshot_epoch from forge.remote_profiles '
      "where id = '$ownerRemoteProfileId'",
    );
    final int feedBefore = await _serverInt(
      'select count(*) from forge.change_feed '
      "where remote_profile_id = '$ownerRemoteProfileId'",
    );
    await _operatorSql(
      'update forge.remote_profiles set snapshot_epoch = snapshot_epoch + 1 '
      "where id = '$ownerRemoteProfileId'",
    );
    final int epochAfter = await _serverInt(
      'select snapshot_epoch from forge.remote_profiles '
      "where id = '$ownerRemoteProfileId'",
    );
    await victim.renameTask(_seedIds.taskId, 'Written against a stale epoch');
    final SyncRunReport stale = await victim.syncNow();
    scanner.observe(describeGateRun(stale));
    final int feedAfterStale = await _serverInt(
      'select count(*) from forge.change_feed '
      "where remote_profile_id = '$ownerRemoteProfileId'",
    );
    final int pendingAfterStale = await victim.pendingGroupCount();
    final int inFlightAfterStale = await victim.inFlightGroupCount();

    // 4) A verified bootstrap onto the new epoch, then re-quiescence.
    for (final ProductionDevice device in devices) {
      await device.bootstrapOntoEpoch(epochAfter);
    }
    await quiesceGateDevices(devices, scanner.observe);
    final Map<String, List<Map<String, Object?>>> reference = await devices
        .first
        .replicatedSnapshot();
    final List<String> postBootstrap = <String>[];
    final List<int> epochs = <int>[];
    for (final ProductionDevice device in devices) {
      epochs.add((await device.readCursor()).epoch.value);
      if (device.index == devices.first.index) {
        continue;
      }
      final String report = describeSnapshotDivergence(
        'device0',
        reference,
        'device${device.index}',
        await device.replicatedSnapshot(),
      );
      if (report.isNotEmpty) {
        postBootstrap.add(report);
      }
    }

    return _FaultObservation(
      preCommitFaultThrew: threw,
      cursorBeforePreCommitFault: before.serverSeq.value,
      cursorAfterPreCommitFault: after.serverSeq.value,
      recoveredDivergenceReport: recovered,
      duplicateDeliveryDivergenceReport: replayReport,
      duplicateDeliveryCursorRestored:
          cursorAfterReplay.serverSeq.value >=
          cursorBeforeReplay.serverSeq.value,
      staleEpochRefused: stale.staleEpoch,
      staleEpochFeedRowsAdded: feedAfterStale - feedBefore,
      pendingGroupsAfterStaleEpoch: pendingAfterStale,
      inFlightGroupsAfterStaleEpoch: inFlightAfterStale,
      epochBeforeBump: epochBefore,
      epochAfterBump: epochAfter,
      postBootstrapDivergenceReports: postBootstrap,
      postBootstrapCursorEpochs: epochs,
    );
  }

  // --- helpers ------------------------------------------------------------

  /// One synthetic account against the resolved local backend, minted in the
  /// reserved cleanup domain so the idempotent purge can always find it.
  Future<GateAccount> _openAccount(String role) => openGateAccount(
    baseUrl: config.baseUrl,
    anonKey: config.anonKey,
    emailDomain: kSyntheticEmailDomain,
    role: role,
  );

  Future<void> _operatorSql(String sql) async {
    final ProcessResult result = await runOperatorSql(config, sql);
    if (result.exitCode != 0) {
      throw StateError('operator SQL failed with exit ${result.exitCode}');
    }
  }

  Future<int> _serverInt(String sql) async {
    final ProcessResult result = await runOperatorSql(config, '$sql;');
    if (result.exitCode != 0) {
      throw StateError('operator query failed with exit ${result.exitCode}');
    }
    return int.parse(result.stdout.toString().trim());
  }

  Future<List<String>> _serverEntityTypes() async {
    final ProcessResult result = await runOperatorSql(
      config,
      'select distinct entity_type from forge.change_feed '
      "where remote_profile_id = '$ownerRemoteProfileId' order by entity_type;",
    );
    if (result.exitCode != 0) {
      throw StateError('operator query failed with exit ${result.exitCode}');
    }
    return const LineSplitter()
        .convert(result.stdout.toString())
        .map((String line) => line.trim())
        .where((String line) => line.isNotEmpty)
        .toList(growable: false);
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'schema': 'forge.sync.local-supabase-full-entity.v1',
    'ownerSpecTask': '3.17',
    'selector': kGateSelectorVariable,
    // Backend identity without the origin: the version names what decided the
    // run, while the origin stays a secret URL (task 4.2, NFR-SEC-003).
    'backend': <String, Object?>{
      'kind': 'local-supabase',
      'serverVersion': backendServerVersion,
    },
    'generatedMatrixSha256': _generatedMatrixDigest(),
    'phaseTimingsMs': phaseTimingsMs,
    'deviceCounts': _deviceCounts,
    'entityCount': kReplicatedV1Entities.length,
    'pullPageLimit': SyncProtocolLimits.maxChangesPerPullPage,
    'cleanup': <String, Object?>{
      'firstPreCleanRows': firstPreCleanRowCount,
      'secondPreCleanRows': secondPreCleanRowCount,
      'idempotent': secondPreCleanRowCount == 0,
    },
    'workloads': <Map<String, Object?>>[
      for (final _WorkloadObservation workload in workloads) workload.toJson(),
    ],
    'faults': faults.toJson(),
    'isolation': isolation.toJson(),
    'entityProbe': probe.toJson(),
    'redaction': <String, Object?>{
      'observedEmissions': scanner.observedCount,
      'forbiddenValueClasses': scanner.forbiddenLabels,
      'leaks': scanner.findLeaks(),
    },
  };

  Future<void> dispose() async {
    for (final ProductionDevice device in _openDevices) {
      await device.close();
    }
    for (final Directory root in _tempRoots) {
      if (root.existsSync()) {
        await root.delete(recursive: true);
      }
    }
    _rawClient.close();
    // Idempotent by construction, so a failed run cleans up just as well.
    await cleanupSyntheticAccounts(config);
  }
}
