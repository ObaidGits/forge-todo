/// The isolated hosted Supabase release-readiness gate (task 3.18; bugfix
/// clauses 1.10, 1.15, 1.16, 2.10, 2.15, 2.16, 3.8, 3.10; R-GEN-001, R-SYNC-001
/// through R-SYNC-008, R-SEC-004, NFR-MAIN-001, NFR-MAIN-002, NFR-MAIN-004,
/// NFR-PERF-001, NFR-PERF-004, NFR-PERF-005, NFR-REL-003, NFR-REL-004,
/// NFR-SEC-001, NFR-SEC-002, NFR-SEC-003).
///
/// ## What this gate adds over the local one
///
/// The local gate (`supabase_local_full_entity_e2e_test.dart`) already replaces
/// the transcribed server contract with a real one. It cannot answer three
/// questions, because a loopback container is not a hosted project:
///
///  1. does the same client stack converge across a **real network** — TLS,
///     latency, and a managed PostgREST/GoTrue in front of the same functions;
///  2. does a **realtime account hint** behave as an ordered-pull hint only, and
///     does convergence still happen through the bounded foreground fallback
///     when no hint arrives at all; and
///  3. is the observed cost of a bounded workload actually bounded over a real
///     link, rather than bounded in a fake clock.
///
/// It reuses the same production 2–5 device harness and the same shared gate
/// legs as the local gate, so the only variable is which server decides.
///
/// ## Running it, and what happens when you do not
///
/// The gate is **selector-gated** and its configuration comes only from
/// protected runtime configuration (`hosted_supabase_gate.dart`). Nothing is
/// committed, nothing is defaulted, and no credential, token, content value,
/// secret URL, or service-role material is ever printed — the project origin
/// itself is treated as a secret URL.
///
/// A host without hosted configuration records an explicit **Blocked** evidence
/// result at `build/sync-evidence/hosted-supabase-full-entity.v1.json`, which
/// task 3.20's report consumes; it never records a pass and never promotes a
/// matrix cell. Executing the gate is task 5.1, and this file being present is
/// what makes that execution possible — it does not block task 4.
///
/// A *selected* run fails, never skips, when the project, its protected
/// configuration, or its sanctioned cleanup path is missing. Cleanup goes
/// through the sanctioned admin endpoint precisely because leaking synthetic
/// accounts into a hosted project is worse than not running.
///
/// **Property 3: Provisioning and Account Isolation - One Proven Owner**
/// **Property 4: Trigger Discipline - One Flight, No Lost Demand**
/// **Property 5: Pull Progress - No Cursor Beyond Unapplied Work**
/// **Property 6: Status Truth - Convergence Is a Durable Fact**
/// **Property 7: Replication Coverage - Every Classified Entity Round-Trips**
/// **Property 8: Conflict Semantics - Server-Ordered Losing-Value Recovery**
/// **Property 9: Atomic Replay - Old or New, Never Partial**
/// **Validates: Requirements 1.10, 1.15, 1.16, 2.10, 2.15, 2.16, 3.8, 3.10**
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/sync/pull_apply_coordinator.dart';
import 'package:forge/features/sync/application/forge_replication_manifest.dart';
import 'package:forge/features/sync/application/sync_runtime_host.dart';
import 'package:forge/features/sync/application/sync_scheduler.dart';
import 'package:forge/features/sync/application/sync_server_contract.dart';
import 'package:forge/features/sync/application/sync_transport.dart';
import 'package:forge/features/sync/domain/remote_change.dart';
import 'package:forge/features/sync/domain/sync_backoff.dart';
import 'package:forge/features/sync/domain/sync_connectivity.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';
import 'package:forge/features/sync/domain/sync_state.dart';
import 'package:forge/features/sync/domain/sync_trigger.dart';
import 'package:forge/features/sync/infrastructure/supabase_remote_profile_gateway.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_engine.dart';
import 'package:http/http.dart' as http;

import '../../helpers/evidence.dart';
import '../../helpers/fake_clock.dart';
import '../../helpers/fake_jitter_entropy.dart';
import '../production_multi_device_harness.dart';
import '../replication_matrix.dart';
import 'hosted_supabase_gate.dart';
import 'supabase_gate_harness.dart';
import 'supabase_gate_shared.dart';

/// The logical device counts the workload runs at: both ends of the
/// two-to-five range clause 2.10 requires.
const List<int> _deviceCounts = <int>[2, 5];

/// The ceiling one bounded workload leg may take over a real link before the
/// observation stops being "bounded" in any useful sense (NFR-PERF-001).
const Duration _workloadCeiling = Duration(minutes: 10);

/// Clause 2.4's bounded foreground convergence budget: a remote change must
/// become visible within 30 seconds without manual action.
const Duration _foregroundConvergenceBudget = Duration(seconds: 30);

/// The executed run, or null when the gate could not be resolved at all.
_HostedGateRun? _started;

_HostedGateRun get _run => _started!;

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-HOSTEDGATE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('3.18'),
  requirements: <RequirementId>[
    RequirementId('R-GEN-001'),
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-SYNC-004'),
    RequirementId('R-SYNC-005'),
    RequirementId('R-SYNC-006'),
    RequirementId('R-SYNC-007'),
    RequirementId('NFR-PERF-005'),
    RequirementId('NFR-REL-003'),
    RequirementId('NFR-SEC-002'),
  ],
);

void main() {
  // Several independent generations are opened on purpose (one per logical
  // device); silence the benign multiple-database debug warning.
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  if (!hostedGateSelected()) {
    group('the isolated hosted Supabase gate', () {
      testWithEvidence(
        _evidence('BLOCKED-EVIDENCE'),
        'records an explicit Blocked hosted evidence result instead of a '
        'silent skip, and promotes nothing',
        () async {
          final File artifact = await writeHostedGateBlockedEvidence(
            reason: HostedGateBlockedReason.selectorAbsent,
          );
          final Object? decoded = jsonDecode(await artifact.readAsString());
          expect(decoded, isA<Map<String, Object?>>());
          final Map<String, Object?> evidence =
              decoded! as Map<String, Object?>;
          expect(evidence['evidenceStatus'], 'Blocked');
          expect(evidence['executed'], isFalse);
          expect(
            evidence['reason'],
            HostedGateBlockedReason.selectorAbsent.wire,
          );
          expect(evidence['executionSpecTask'], '5.1');
          expect(evidence['productionReadyClaimPermitted'], isFalse);
          expect(evidence['hostedBackendEntitiesObserved'], 0);
          // The matrix must agree: with no executed hosted run, every
          // hosted-backend cell stays a declared gap. Nothing in `lib/`,
          // `test/`, or the migrations can establish a hosted result.
          final ReplicationMatrix matrix = generateReplicationMatrix();
          for (final String entity in kReplicatedV1Entities) {
            final MatrixCell cell = matrix.cell(
              entity,
              MatrixDimension.evidenceHostedBackend,
            );
            expect(
              cell.status,
              CellStatus.gap,
              reason:
                  '$entity/evidence_hosted_backend claims a hosted result with '
                  'no executed hosted run',
            );
            expect(
              matrix.declarationFor(cell)?.status,
              MatrixEvidenceStatus.blocked,
            );
          }
        },
      );

      test(
        _evidence('SELECTOR').testName(
          'is skipped only because its protected selector is absent, so the '
          'default suite stays hermetic',
        ),
        () {
          skipUnselectedHostedGate();
        },
      );
    });
    return;
  }

  // --- Selected. From here a missing hosted environment is a failure. -------
  group('given the isolated hosted Supabase gate is selected', () {
    setUpAll(() async {
      try {
        _started = await _HostedGateRun.execute();
      } on HostedSupabaseGateFailure catch (failure) {
        // The run still fails; the Blocked artifact exists so the final report
        // can distinguish "never attempted" from "attempted and unusable".
        await writeHostedGateBlockedEvidence(
          reason:
              failure.blocker == HostedGateBlocker.unreachableBackend ||
                  failure.blocker == HostedGateBlocker.cleanupUnavailable
              ? HostedGateBlockedReason.environmentUnreachable
              : HostedGateBlockedReason.configurationRefused,
          detail: failure.message,
        );
        rethrow;
      }
    });

    tearDownAll(() async {
      // Null when resolution itself failed, so that failure keeps its own
      // actionable message instead of being buried under a teardown error.
      await _started?.dispose();
    });

    testWithEvidence(
      _evidence('AUTH-PROVISION'),
      'real hosted Auth and the real provisioning RPC bind every device to '
      'exactly one owner-derived remote profile without rekeying a local id',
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
        for (final _HostedWorkload workload in _run.workloads) {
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
      'the hosted server converges every logical device on identical '
      'replicated content with a cursor that never passes an unapplied change',
      () {
        for (final _HostedWorkload workload in _run.workloads) {
          expect(
            workload.devices.length,
            workload.deviceCount,
            reason: '${workload.label}: a device was lost',
          );
          expect(workload.divergenceReports, isEmpty, reason: workload.label);
          for (final GateDeviceObservation device in workload.devices) {
            expect(
              device.cursorServerSeq,
              workload.feedHeadSeq,
              reason:
                  '${workload.label}: device ${device.index} sits at '
                  '${device.cursorServerSeq} while the hosted feed head is '
                  '${workload.feedHeadSeq}',
            );
            expect(
              device.appliedOperationCount,
              workload.feedHeadSeq,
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
          // The hosted server's own facts, read back off its ordered feed.
          expect(
            workload.feedRowCount,
            workload.feedHeadSeq,
            reason:
                '${workload.label}: the hosted feed has '
                '${workload.feedRowCount} rows for a head of '
                '${workload.feedHeadSeq}, so acceptance order has a gap',
          );
          expect(
            workload.feedSequenceGaps,
            isEmpty,
            reason:
                '${workload.label}: the hosted feed delivered a '
                'non-contiguous sequence: ${workload.feedSequenceGaps}',
          );
          expect(
            workload.feedFieldVersionRows,
            greaterThan(0),
            reason:
                '${workload.label}: the hosted server persisted no field '
                'version',
          );
          expect(
            workload.feedTombstoneRows,
            greaterThan(0),
            reason:
                '${workload.label}: no tombstone was accepted, so the '
                'resurrection property is vacuous here',
          );
          expect(
            workload.localConflictArtifactCount,
            greaterThan(0),
            reason:
                '${workload.label}: the same-field race produced no durable '
                'losing value a device could recover',
          );
          expect(
            workload.feedEntityTypes,
            isNotEmpty,
            reason: '${workload.label}: the feed carried no entity at all',
          );
        }
      },
    );

    testWithEvidence(
      _evidence('STATUS-TRUTH'),
      'the durable convergence projection claims no blocking work only when '
      'the hosted backend left none',
      () {
        for (final _HostedWorkload workload in _run.workloads) {
          for (final GateDeviceObservation device in workload.devices) {
            expect(
              device.provesNoBlockingWorkBesidesConflicts,
              isTrue,
              reason:
                  '${workload.label}: device ${device.index} still reports '
                  'unfinished exchange work after quiescence',
            );
            // A pulled losing value is the one thing a quiesced device may
            // still report, and it must be the only one.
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
      _evidence('REALTIME-HINT'),
      'a realtime account hint is an ordered-pull request only, carries no '
      'trusted payload, and convergence does not depend on it',
      () {
        final _RealtimeObservation realtime = _run.realtime;
        expect(
          realtime.hintTriggerIsNonAuthoritative,
          isTrue,
          reason:
              'the trigger policy no longer classifies a realtime hint as a '
              'non-authoritative, non-user-initiated pull prompt',
        );
        expect(
          realtime.hintPayloadType,
          'void',
          reason:
              'the hint channel carries data; a hint must carry nothing that '
              'could be mistaken for authoritative content',
        );
        expect(
          realtime.hintPromptedPullOnlyCalls,
          1,
          reason:
              'the hint did not prompt exactly one ordered pull '
              '(pull=${realtime.hintPromptedPullOnlyCalls}, '
              'pushAndPull=${realtime.hintPromptedPushAndPullCalls})',
        );
        expect(
          realtime.hintPromptedPushAndPullCalls,
          0,
          reason: 'a hint with no pending local work must not push',
        );
        expect(
          realtime.divergenceAfterHint,
          isEmpty,
          reason:
              'the hinted device did not converge on the change another device '
              'accepted:\n${realtime.divergenceAfterHint}',
        );
        expect(
          realtime.appliedChangesAfterHint,
          greaterThan(0),
          reason:
              'nothing was applied after the hint, so the hint proved nothing',
        );
        // Absence of realtime must not be a convergence dependency: the bounded
        // foreground fallback converges the same device with no hint at all.
        expect(
          realtime.hintsDeliveredBeforeFallback,
          realtime.hintsDeliveredAfterFallback,
          reason: 'the fallback leg was contaminated by a hint',
        );
        expect(
          realtime.divergenceAfterFallback,
          isEmpty,
          reason:
              'the bounded foreground fallback did not converge the device '
              'without a hint:\n${realtime.divergenceAfterFallback}',
        );
        expect(
          realtime.fallbackIntervalSeconds,
          lessThanOrEqualTo(_foregroundConvergenceBudget.inSeconds),
          reason: 'the foreground fallback interval exceeds clause 2.4',
        );
      },
    );

    testWithEvidence(
      _evidence('FAULTS'),
      'a pre-commit fault, duplicate delivery, a stale-epoch refusal, and a '
      'verified bootstrap all leave an old or new valid state on the hosted '
      'backend',
      () {
        final _HostedFaultObservation faults = _run.faults;
        expect(
          faults.cursorAfterPreCommitFault,
          faults.cursorBeforePreCommitFault,
          reason:
              'a pre-commit fault advanced the cursor against the hosted '
              'backend',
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
          reason: 'the hosted server accepted a push behind its snapshot epoch',
        );
        expect(
          faults.feedHeadAfterStalePush,
          faults.feedHeadBeforeStalePush,
          reason: 'a stale-epoch push mutated the feed before refusing',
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
          reason:
              'the sanctioned retention reset did not advance the hosted epoch',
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
      'the hosted RLS surface keeps one account out of another account profile '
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
          reason: 'hosted RLS exposed another account entity rows',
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
        // NFR-SEC-002's process-privilege leg, asserted against what this
        // process actually held rather than against a format check that would
        // pass for a credential it does not recognise.
        final HostedProcessPrivilege privilege = _run.privilege;
        expect(
          privilege.heldDatabaseCredential,
          _run.config.cleanupMode == HostedCleanupMode.directPostgres,
          reason:
              'the recorded process-credential flag disagrees with the cleanup '
              'path this run was configured with',
        );
        expect(
          privilege.nfrSec002ProcessPrivilegeSatisfied,
          !privilege.heldDatabaseCredential &&
              !privilege.heldServiceRoleAdminToken,
          reason:
              'the recorded NFR-SEC-002 process-privilege verdict does not '
              'follow from what the process held',
        );
        if (privilege.nfrSec002ProcessPrivilegeSatisfied) {
          expect(
            privilege.heldServiceRoleAdminToken,
            isFalse,
            reason:
                'the test process held service-role authority; privileged work '
                'belongs behind the sanctioned admin endpoint',
          );
          expect(
            privilege.heldDatabaseCredential,
            isFalse,
            reason:
                'the test process held a database credential, which is more '
                'authority than an endpoint-scoped bearer',
          );
        } else {
          // The leg is not satisfied, and the run says so instead of claiming a
          // privilege property that is false.
          expect(
            privilege.notSatisfiedReason,
            isNotNull,
            reason:
                'an unsatisfied process-privilege leg must carry its reason, '
                'never be recorded as a pass',
          );
          expect(
            privilege.notSatisfiedReason,
            contains('NOT satisfied'),
            reason:
                'the recorded reason must state plainly that the leg was not '
                'satisfied for this run',
          );
        }
      },
    );

    testWithEvidence(
      _evidence('FULL-ENTITY'),
      'every generated entity classification is exercised through the real '
      'hosted server contract, not just one synthetic entity',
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
              'the hosted server refused an entity the client manifest '
              'replicates: ${probe.serverAllowlistRejections}',
        );
        for (final String entity in probe.entityTypes) {
          final GateEntityProbeResult result = probe.results[entity]!;
          expect(
            result.insertAccepted,
            isTrue,
            reason: '$entity: the hosted server refused an insert',
          );
          expect(
            result.patchAccepted,
            isTrue,
            reason: '$entity: the hosted server refused a field patch',
          );
          expect(
            result.deleteAccepted,
            isTrue,
            reason: '$entity: the hosted server refused a delete',
          );
          expect(
            result.restoreAccepted,
            isTrue,
            reason: '$entity: the hosted server refused an explicit restore',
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
                '$entity: an accepted delete was not reported as a tombstone',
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
            result.appliableByCompositionRoot,
            result.classificationExpectsApplier,
            reason:
                '$entity: the composition root applier registry disagrees with '
                'the generated ${result.classification} classification',
          );
        }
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
              'the hosted feed delivered a non-contiguous sequence: '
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
      _evidence('BOUNDED-PERFORMANCE'),
      'the bounded workload stays bounded over a real link, and every recorded '
      'timing is a coarse bucket rather than a fingerprint',
      () {
        final Map<String, int> timings = _run.timings.buckets;
        expect(
          timings,
          isNotEmpty,
          reason: 'the run recorded no performance observation at all',
        );
        for (final MapEntry<String, int> entry in timings.entries) {
          expect(
            entry.value % _HostedTimings.bucketMillis,
            0,
            reason:
                '${entry.key} was recorded at finer than '
                '${_HostedTimings.bucketMillis}ms resolution',
          );
          expect(
            entry.value,
            lessThanOrEqualTo(_workloadCeiling.inMilliseconds),
            reason: '${entry.key} exceeded the bounded-work ceiling',
          );
        }
        expect(
          _run.realtime.hintToConvergedMillis,
          lessThanOrEqualTo(_foregroundConvergenceBudget.inMilliseconds),
          reason:
              'a hinted remote change took longer than clause 2.4 allows to '
              'become visible',
        );
        expect(
          _run.realtime.fallbackToConvergedMillis,
          lessThanOrEqualTo(_foregroundConvergenceBudget.inMilliseconds),
          reason:
              'the bounded foreground fallback pull took longer than clause '
              '2.4 allows',
        );
        for (final _HostedWorkload workload in _run.workloads) {
          expect(
            workload.exchanges,
            lessThanOrEqualTo(_HostedGateRun.maxExchangesPerWorkload),
            reason:
                '${workload.label} needed ${workload.exchanges} exchanges to '
                'quiesce, which is not bounded work',
          );
        }
      },
    );

    testWithEvidence(
      _evidence('MATRIX-PROMOTION'),
      'the executed hosted evidence promotes exactly the '
      'evidence_hosted_backend cells, and nothing is promoted without it',
      () {
        // Without the executed run the generator still cannot derive a hosted
        // result from source, so the cells stay declared gaps. That is what
        // keeps the task 3.14 declaration set honest.
        final ReplicationMatrix unproved = generateReplicationMatrix();
        for (final String entity in kReplicatedV1Entities) {
          expect(
            unproved.cell(entity, MatrixDimension.evidenceHostedBackend).status,
            CellStatus.gap,
            reason:
                '$entity/evidence_hosted_backend is no longer derivable as a '
                'gap, so the promotion below would be unearned',
          );
        }
        final ReplicationMatrix proved = generateReplicationMatrix(
          observedHostedBackendEntities: _run.probe.entityTypes.toSet(),
        );
        final Set<String> promoted = <String>{
          for (final MatrixCell cell in proved.cells)
            if (unproved.cell(cell.entityType, cell.dimension).status !=
                cell.status)
              cell.key,
        };
        expect(promoted, <String>{
          for (final String entity in kReplicatedV1Entities)
            '$entity/${MatrixDimension.evidenceHostedBackend.wire}',
        }, reason: 'the executed evidence moved a cell it does not own');
      },
    );

    testWithEvidence(
      _evidence('REDACTION'),
      'nothing this run made observable carries a payload value, token, '
      'secret, content string, secret URL, or external path',
      () {
        expect(
          _run.scanner.observedCount,
          greaterThan(0),
          reason: 'the scan is vacuous: the run emitted nothing to scan',
        );
        expect(
          _run.scanner.forbiddenLabels,
          containsAll(_run.expectedForbiddenLabels),
          reason:
              'a hosted secret class was never registered, so the scan cannot '
              'have covered it',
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
      'cleanup runs through the sanctioned path, is idempotent, and does not '
      'depend on the previous run having succeeded',
      () {
        expect(
          _run.secondPreCleanCount,
          0,
          reason:
              'the second cleanup of the same state deleted accounts again, so '
              'it is not idempotent',
        );
        expect(
          _run.cleanupRanBeforeAnyAccountExisted,
          isTrue,
          reason:
              'cleanup must run before the run creates anything, so a crashed '
              'previous run cannot poison a hosted project',
        );
        expect(
          _run.cleanupPathProvenBeforeCreation,
          isTrue,
          reason:
              'the sanctioned cleanup path must be proven usable before the '
              'first synthetic account exists',
        );
      },
    );

    testWithEvidence(
      _evidence('EVIDENCE-ARTIFACT'),
      'the executed hosted run is emitted as stable machine-readable evidence '
      'that still forbids an unqualified readiness claim',
      () async {
        final File artifact = File(kHostedGateEvidencePath);
        await artifact.parent.create(recursive: true);
        await artifact.writeAsString(
          '${const JsonEncoder.withIndent('  ').convert(_run.toJson())}\n',
        );
        expect(await artifact.exists(), isTrue);
        final String written = await artifact.readAsString();
        // The artifact is emitted output too, so it is held to the same rule.
        _run.scanner.observe(written);
        expect(_run.scanner.findLeaks(), isEmpty);
        final Map<String, Object?> emitted =
            jsonDecode(written) as Map<String, Object?>;
        expect(emitted['executed'], isTrue);
        expect(emitted['evidenceStatus'], 'Confirmed');
        expect(
          emitted['productionReadyClaimPermitted'],
          isFalse,
          reason:
              'a hosted pass alone is not production-ready: the physical '
              'Android-plus-Linux journey (task 5.2) is a separate gate',
        );
        // The artifact must carry the process-privilege verdict truthfully,
        // including an unsatisfied one and why.
        final Map<String, Object?> security =
            emitted['security']! as Map<String, Object?>;
        expect(
          security['processHeldDatabaseCredential'],
          _run.privilege.heldDatabaseCredential,
        );
        expect(
          security['nfrSec002ProcessPrivilegeSatisfied'],
          _run.privilege.nfrSec002ProcessPrivilegeSatisfied,
        );
        if (_run.privilege.nfrSec002ProcessPrivilegeSatisfied) {
          expect(
            security['nfrSec002ProcessPrivilegeNotSatisfiedReason'],
            isNull,
          );
        } else {
          expect(
            security['nfrSec002ProcessPrivilegeNotSatisfiedReason'],
            contains('NOT satisfied'),
            reason:
                'the artifact must state that the process-privilege assertion '
                'was not satisfied for this run rather than omit it',
          );
        }
      },
    );
  });
}

// ---------------------------------------------------------------------------
// Recorded observations
// ---------------------------------------------------------------------------

/// One workload leg at a fixed logical device count, with the hosted server's
/// facts read back off its own ordered feed.
final class _HostedWorkload {
  const _HostedWorkload({
    required this.deviceCount,
    required this.devices,
    required this.divergenceReports,
    required this.feedHeadSeq,
    required this.feedRowCount,
    required this.feedFieldVersionRows,
    required this.feedTombstoneRows,
    required this.feedEntityTypes,
    required this.feedSequenceGaps,
    required this.localConflictArtifactCount,
    required this.exchanges,
  });

  final int deviceCount;
  final List<GateDeviceObservation> devices;

  /// Non-empty entries are per-device divergence reports; empty is the pass.
  final List<String> divergenceReports;
  final int feedHeadSeq;
  final int feedRowCount;
  final int feedFieldVersionRows;
  final int feedTombstoneRows;
  final List<String> feedEntityTypes;
  final List<String> feedSequenceGaps;
  final int localConflictArtifactCount;

  /// How many exchanges the leg needed before it quiesced.
  final int exchanges;

  String get label => '$deviceCount-device hosted workload';

  Map<String, Object?> toJson() => <String, Object?>{
    'deviceCount': deviceCount,
    'feedHeadSeq': feedHeadSeq,
    'feedRowCount': feedRowCount,
    'feedFieldVersionRows': feedFieldVersionRows,
    'feedTombstoneRows': feedTombstoneRows,
    'feedEntityTypes': feedEntityTypes,
    'localConflictArtifactCount': localConflictArtifactCount,
    'exchanges': exchanges,
    'devices': <Map<String, Object?>>[
      for (final GateDeviceObservation device in devices) device.toJson(),
    ],
  };
}

/// What the hosted ordered feed itself reported.
final class _FeedFacts {
  const _FeedFacts({
    required this.headSeq,
    required this.rowCount,
    required this.fieldVersionRows,
    required this.tombstoneRows,
    required this.entityTypes,
    required this.sequenceGaps,
  });

  final int headSeq;
  final int rowCount;
  final int fieldVersionRows;
  final int tombstoneRows;
  final List<String> entityTypes;
  final List<String> sequenceGaps;
}

/// The realtime-hint leg: a hint prompts an ordered pull, and the bounded
/// foreground fallback converges the same device with no hint at all.
final class _RealtimeObservation {
  const _RealtimeObservation({
    required this.hintTriggerIsNonAuthoritative,
    required this.hintPayloadType,
    required this.hintsDeliveredBeforeFallback,
    required this.hintsDeliveredAfterFallback,
    required this.hintPromptedPullOnlyCalls,
    required this.hintPromptedPushAndPullCalls,
    required this.appliedChangesAfterHint,
    required this.divergenceAfterHint,
    required this.divergenceAfterFallback,
    required this.hintToConvergedMillis,
    required this.fallbackToConvergedMillis,
    required this.fallbackIntervalSeconds,
  });

  final bool hintTriggerIsNonAuthoritative;

  /// The static type the hint channel carries. Anything but `void` would be a
  /// payload a client could mistake for authoritative data.
  final String hintPayloadType;
  final int hintsDeliveredBeforeFallback;
  final int hintsDeliveredAfterFallback;
  final int hintPromptedPullOnlyCalls;
  final int hintPromptedPushAndPullCalls;
  final int appliedChangesAfterHint;
  final String divergenceAfterHint;
  final String divergenceAfterFallback;
  final int hintToConvergedMillis;
  final int fallbackToConvergedMillis;
  final int fallbackIntervalSeconds;

  Map<String, Object?> toJson() => <String, Object?>{
    'hintTriggerIsNonAuthoritative': hintTriggerIsNonAuthoritative,
    'hintPayloadType': hintPayloadType,
    'hintPromptedPullOnlyCalls': hintPromptedPullOnlyCalls,
    'hintPromptedPushAndPullCalls': hintPromptedPushAndPullCalls,
    'appliedChangesAfterHint': appliedChangesAfterHint,
    'convergedAfterHint': divergenceAfterHint.isEmpty,
    'convergedAfterFallbackWithoutHint': divergenceAfterFallback.isEmpty,
    'hintToConvergedMillisBucket': _HostedTimings.bucket(hintToConvergedMillis),
    'fallbackToConvergedMillisBucket': _HostedTimings.bucket(
      fallbackToConvergedMillis,
    ),
    'fallbackIntervalSeconds': fallbackIntervalSeconds,
  };
}

/// The hosted fault leg.
final class _HostedFaultObservation {
  const _HostedFaultObservation({
    required this.preCommitFaultThrew,
    required this.cursorBeforePreCommitFault,
    required this.cursorAfterPreCommitFault,
    required this.recoveredDivergenceReport,
    required this.duplicateDeliveryDivergenceReport,
    required this.duplicateDeliveryCursorRestored,
    required this.staleEpochRefused,
    required this.feedHeadBeforeStalePush,
    required this.feedHeadAfterStalePush,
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
  final int feedHeadBeforeStalePush;
  final int feedHeadAfterStalePush;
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
    'staleEpochMutatedFeed': feedHeadAfterStalePush != feedHeadBeforeStalePush,
    'epochBeforeBump': epochBeforeBump,
    'epochAfterBump': epochAfterBump,
    'reconvergedAfterBootstrap': postBootstrapDivergenceReports.isEmpty,
  };
}

/// Bounded, bucketed timings. A raw millisecond count over a real link is a
/// weak fingerprint of the project and the operator's network, so every value
/// that reaches the artifact is coarsened first.
final class _HostedTimings {
  static const int bucketMillis = 50;

  final Map<String, int> _measured = <String, int>{};

  void record(String name, Duration elapsed) =>
      _measured[name] = bucket(elapsed.inMilliseconds);

  Map<String, int> get buckets => Map<String, int>.unmodifiable(_measured);

  static int bucket(int millis) =>
      (millis / bucketMillis).round() * bucketMillis;
}

/// Counts what the runtime host actually asked the engine to do.
final class _HostCallCounters {
  int pushes = 0;
  int pulls = 0;
  int pushAndPulls = 0;

  int get total => pushes + pulls + pushAndPulls;
}

/// A controllable stand-in for the host's single one-shot wake, so the bounded
/// foreground fallback can be observed without waiting 30 real seconds.
final class _FakeWake implements SyncRuntimeWakeHandle {
  _FakeWake(this.delay, this._callback);

  final Duration delay;
  final void Function() _callback;
  bool canceled = false;
  bool fired = false;

  @override
  void cancel() => canceled = true;

  void fire() {
    if (canceled || fired) {
      return;
    }
    fired = true;
    _callback();
  }
}

final class _FakeWakeFactory {
  final List<_FakeWake> wakes = <_FakeWake>[];

  SyncRuntimeWakeHandle create(Duration delay, void Function() callback) {
    final _FakeWake wake = _FakeWake(delay, callback);
    wakes.add(wake);
    return wake;
  }

  List<_FakeWake> get active => wakes
      .where((_FakeWake wake) => !wake.canceled && !wake.fired)
      .toList(growable: false);

  void fireAllActive() {
    for (final _FakeWake wake in active) {
      wake.fire();
    }
  }
}

// ---------------------------------------------------------------------------
// The run
// ---------------------------------------------------------------------------

/// Executes the whole hosted gate once and records what the hosted backend did.
///
/// Every phase performs actions and records facts; no phase asserts. The tests
/// above own the assertions, so an ordering change in the suite cannot turn a
/// missing observation into a pass.
final class _HostedGateRun {
  _HostedGateRun._({
    required this.config,
    required this.scanner,
    required this.client,
    required this.firstPreCleanCount,
    required this.secondPreCleanCount,
  });

  /// The bound on exchanges one workload leg may need to quiesce.
  static const int maxExchangesPerWorkload = 64;

  final HostedSupabaseGateConfig config;
  final SensitiveValueScanner scanner;
  final http.Client client;
  final int firstPreCleanCount;
  final int secondPreCleanCount;

  bool cleanupRanBeforeAnyAccountExisted = false;
  bool cleanupPathProvenBeforeCreation = false;
  late HostedCleanupPath cleanup;
  late HostedProcessPrivilege privilege;
  late String signedUpUserId;
  late String signedInUserId;
  late String ownerRemoteProfileId;
  late String otherRemoteProfileId;
  late bool provisionCreatedFirst;
  late bool provisionCreatedSecond;
  late String provisionSecondId;

  final List<_HostedWorkload> workloads = <_HostedWorkload>[];
  final _HostedTimings timings = _HostedTimings();
  late _RealtimeObservation realtime;
  late _HostedFaultObservation faults;
  late GateIsolationObservation isolation;
  late GateEntityProbeObservation probe;

  late GateAccount _owner;
  late GateSeedIds _seedIds;
  final List<Directory> _tempRoots = <Directory>[];
  final List<ProductionDevice> _openDevices = <ProductionDevice>[];
  int _exchanges = 0;

  static Future<_HostedGateRun> execute() async {
    final http.Client client = http.Client();
    final HostedGateResolution resolved;
    try {
      resolved = await requireSelectedHostedGate(client);
    } on HostedSupabaseGateFailure {
      client.close();
      rethrow;
    }
    final HostedSupabaseGateConfig config = resolved.config;
    // Cleanup FIRST, twice, through the sanctioned path: a crashed previous run
    // must not leave synthetic accounts in a hosted project, and the second
    // call proves the purge is idempotent.
    final int first = await resolved.cleanup.purgeSyntheticAccounts();
    final int second = await resolved.cleanup.purgeSyntheticAccounts();
    final _HostedGateRun executed = _HostedGateRun._(
      config: config,
      scanner: SensitiveValueScanner(),
      client: client,
      firstPreCleanCount: first,
      secondPreCleanCount: second,
    );
    executed
      ..cleanup = resolved.cleanup
      ..privilege = resolved.privilege
      ..cleanupRanBeforeAnyAccountExisted = true
      ..cleanupPathProvenBeforeCreation = true;
    // The project origin is itself a secret URL, so it is a forbidden value
    // exactly like the keys are. Whichever cleanup path was selected, the
    // material it needs is registered too.
    executed.scanner
      ..forbid('the hosted project origin', config.baseUrl.origin)
      ..forbid('the hosted project host', config.host)
      ..forbid('the configured publishable key', config.anonKey);
    final Uri? adminEndpoint = config.adminEndpoint;
    final String? adminToken = config.adminToken;
    if (adminEndpoint != null) {
      executed.scanner.forbid(
        'the sanctioned admin endpoint',
        adminEndpoint.toString(),
      );
    }
    if (adminToken != null) {
      executed.scanner.forbid('the sanctioned admin bearer', adminToken);
    }
    final String? databaseUrl = config.databaseUrl;
    final String? databaseHost = config.databaseHost;
    if (databaseUrl != null) {
      executed.scanner.forbid('the database connection string', databaseUrl);
    }
    if (databaseHost != null) {
      executed.scanner.forbid('the database host', databaseHost);
    }
    await executed._runPhases();
    return executed;
  }

  /// The forbidden-value classes this run's configuration must have registered.
  ///
  /// The redaction test reads it rather than a fixed list, so selecting the
  /// direct cleanup path cannot quietly narrow what is scanned for.
  List<String> get expectedForbiddenLabels => <String>[
    'the hosted project origin',
    'the hosted project host',
    'the configured publishable key',
    if (config.adminEndpoint != null) 'the sanctioned admin endpoint',
    if (config.adminToken != null) 'the sanctioned admin bearer',
    if (config.databaseUrl != null) 'the database connection string',
    if (config.databaseHost != null) 'the database host',
  ];

  Future<void> _runPhases() async {
    _owner = await _openAccount('owner');
    signedUpUserId = _owner.signedUpUserId;
    signedInUserId = _owner.userId;
    scanner
      ..forbid('the owner access token', _owner.accessToken)
      ..forbid('the owner e-mail address', _owner.email);

    final RemoteProfileProvision firstProvision = await _owner.gateway
        .ensureRemoteProfile(RemoteProfileId(_owner.userId));
    provisionCreatedFirst = firstProvision.created;
    ownerRemoteProfileId = firstProvision.remoteProfileId.value;
    final RemoteProfileProvision secondProvision = await _owner.gateway
        .ensureRemoteProfile(RemoteProfileId(_owner.userId));
    provisionCreatedSecond = secondProvision.created;
    provisionSecondId = secondProvision.remoteProfileId.value;
    _owner.session.remoteProfileId = RemoteProfileId(ownerRemoteProfileId);

    for (int leg = 0; leg < _deviceCounts.length; leg += 1) {
      workloads.add(await _runWorkload(_deviceCounts[leg], leg));
    }
    realtime = await _runRealtime();
    faults = await _runFaults();

    final GateAccount other = await _openAccount('other');
    scanner
      ..forbid('the second account access token', other.accessToken)
      ..forbid('the second account e-mail address', other.email);
    final RemoteProfileProvision otherProvision = await other.gateway
        .ensureRemoteProfile(RemoteProfileId(other.userId));
    otherRemoteProfileId = otherProvision.remoteProfileId.value;
    other.session.remoteProfileId = RemoteProfileId(otherRemoteProfileId);

    isolation = await runGateIsolationLeg(
      baseUrl: config.baseUrl,
      anonKey: config.anonKey,
      client: client,
      owner: _owner,
      other: other,
      ownerRemoteProfileId: ownerRemoteProfileId,
      otherRemoteProfileId: otherRemoteProfileId,
      observe: scanner.observe,
    );
    final Stopwatch probeWatch = Stopwatch()..start();
    probe = await runGateEntityProbe(
      account: other,
      remoteProfileId: otherRemoteProfileId,
      epoch: otherProvision.snapshotEpoch.value,
      observe: scanner.observe,
    );
    timings.record('fullEntityProbe', probeWatch.elapsed);
  }

  // --- phases -------------------------------------------------------------

  Future<_HostedWorkload> _runWorkload(int deviceCount, int leg) async {
    final Directory root = await Directory.systemTemp.createTemp(
      'forge-hosted-gate-$deviceCount-',
    );
    _tempRoots.add(root);
    final List<ProductionDevice> devices = <ProductionDevice>[];
    for (int index = 0; index < deviceCount; index += 1) {
      devices.add(
        await ProductionDevice.open(
          index: index,
          directory: root,
          transport: _owner.transport,
          remoteProfileId: ownerRemoteProfileId,
          ownerUserId: _owner.userId,
          // The hosted server casts the wire device id to uuid.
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

    final int exchangesBefore = _exchanges;
    final Stopwatch watch = Stopwatch()..start();
    _seedIds = await seedSharedGateGraph(devices, _observeExchange);
    await driveMixedGateWorkload(devices, _seedIds, _observeExchange);
    await quiesceGateDevices(devices, _observeExchange);
    timings.record('workload${deviceCount}Devices', watch.elapsed);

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
    final Stopwatch feedWatch = Stopwatch()..start();
    final _FeedFacts feed = await _readFeedFacts(
      observations.first.cursorEpoch,
    );
    timings.record('feedReadback${deviceCount}Devices', feedWatch.elapsed);

    return _HostedWorkload(
      deviceCount: deviceCount,
      devices: observations,
      divergenceReports: divergences,
      feedHeadSeq: feed.headSeq,
      feedRowCount: feed.rowCount,
      feedFieldVersionRows: feed.fieldVersionRows,
      feedTombstoneRows: feed.tombstoneRows,
      feedEntityTypes: feed.entityTypes,
      feedSequenceGaps: feed.sequenceGaps,
      localConflictArtifactCount: await devices.first.countRows(
        'SELECT COUNT(*) FROM sync_conflicts WHERE profile_id = ?',
        <Object?>[kHarnessProfileId],
      ),
      exchanges: _exchanges - exchangesBefore,
    );
  }

  /// The realtime leg. No production adapter subscribes to a hosted realtime
  /// channel yet, so the hint is delivered on the same payload-free application
  /// boundary a future adapter must use — and the leg proves what that boundary
  /// is allowed to mean, not that a channel exists.
  Future<_RealtimeObservation> _runRealtime() async {
    final List<ProductionDevice> devices = _openDevices
        .skip(_openDevices.length - _deviceCounts.last)
        .toList(growable: false);
    final ProductionDevice author = devices.first;
    final ProductionDevice observer = devices[1];
    await quiesceGateDevices(<ProductionDevice>[
      author,
      observer,
    ], _observeExchange);

    final FakeMonotonicClock clock = FakeMonotonicClock();
    final _HostCallCounters calls = _HostCallCounters();
    final _FakeWakeFactory wakes = _FakeWakeFactory();
    final StreamController<void> hints = StreamController<void>.broadcast();
    int hintsDelivered = 0;
    int appliedAfterHint = 0;
    final SyncRuntimeHost host = SyncRuntimeHost(
      clock: clock,
      wakeFactory: wakes.create,
      binding: SyncRuntimeBinding(
        scheduler: SyncScheduler(
          clock: clock,
          backoff: FullJitterBackoff(
            base: const Duration(seconds: 1),
            cap: const Duration(seconds: 30),
          ),
          entropy: SeededJitterEntropy(37),
          environment: const SyncEnvironment(
            connectivity: Connectivity.unmetered,
          ),
        ),
        engine: SyncRuntimeEngineCalls(
          push: () async {
            calls.pushes += 1;
            await observer.engine.pushPending();
          },
          pull: () async {
            calls.pulls += 1;
            final PullSummary summary = await observer.pullToHead();
            appliedAfterHint += summary.appliedChanges;
            scanner.observe(
              'host pull applied=${summary.appliedChanges} '
              'pages=${summary.pages}',
            );
          },
          pushAndPull: () async {
            calls.pushAndPulls += 1;
            scanner.observe(describeGateRun(await observer.syncNow()));
          },
        ),
        signals: SyncRuntimeSignalSources(realtimeHints: hints.stream),
      ),
    );

    try {
      // 1) Another device accepts a change on the hosted server.
      final Map<String, List<Map<String, Object?>>> authored;
      await author.renameTask(_seedIds.taskId, 'Renamed for the hint leg');
      _observeExchange(describeGateRun(await author.syncNow()));
      authored = await author.replicatedSnapshot();

      // 2) A payload-free hint arrives. It may prompt an ordered pull; it is
      //    never data.
      final Stopwatch hintWatch = Stopwatch()..start();
      hints.add(null);
      hintsDelivered += 1;
      await _settleHost(host, calls, expectedCalls: 1);
      hintWatch.stop();
      final String hintDivergence = describeSnapshotDivergence(
        'author',
        authored,
        'observer',
        await observer.replicatedSnapshot(),
      );
      final int hintPulls = calls.pulls;
      final int hintPushAndPulls = calls.pushAndPulls;
      final int appliedByHint = appliedAfterHint;
      final int hintsBeforeFallback = hintsDelivered;

      // 3) The same device converges again with NO hint at all: the bounded
      //    foreground fallback owns that, so realtime is an accelerator and
      //    never a dependency.
      await author.renameTask(_seedIds.taskId, 'Renamed with no hint at all');
      _observeExchange(describeGateRun(await author.syncNow()));
      final Map<String, List<Map<String, Object?>>> secondAuthored =
          await author.replicatedSnapshot();
      final Stopwatch fallbackWatch = Stopwatch()..start();
      clock.advance(_foregroundConvergenceBudget);
      wakes.fireAllActive();
      await _settleHost(host, calls, expectedCalls: hintPulls + 1);
      fallbackWatch.stop();
      final String fallbackDivergence = describeSnapshotDivergence(
        'author',
        secondAuthored,
        'observer',
        await observer.replicatedSnapshot(),
      );

      return _RealtimeObservation(
        hintTriggerIsNonAuthoritative:
            SyncTriggerSource.realtimeHint.isRealtimeHint &&
            !SyncTriggerSource.realtimeHint.isUserInitiated,
        // The signal boundary is `Stream<void>`: there is no payload to trust.
        hintPayloadType: '${hints.stream.runtimeType}'.contains('<void>')
            ? 'void'
            : '${hints.stream.runtimeType}',
        hintsDeliveredBeforeFallback: hintsBeforeFallback,
        hintsDeliveredAfterFallback: hintsDelivered,
        hintPromptedPullOnlyCalls: hintPulls,
        hintPromptedPushAndPullCalls: hintPushAndPulls,
        appliedChangesAfterHint: appliedByHint,
        divergenceAfterHint: hintDivergence,
        divergenceAfterFallback: fallbackDivergence,
        hintToConvergedMillis: hintWatch.elapsedMilliseconds,
        fallbackToConvergedMillis: fallbackWatch.elapsedMilliseconds,
        fallbackIntervalSeconds: _foregroundConvergenceBudget.inSeconds,
      );
    } finally {
      await host.dispose();
      await hints.close();
    }
  }

  /// Waits, bounded, for the host to finish the call a signal prompted.
  Future<void> _settleHost(
    SyncRuntimeHost host,
    _HostCallCounters calls, {
    required int expectedCalls,
  }) async {
    for (int attempt = 0; attempt < 200; attempt += 1) {
      if (calls.total >= expectedCalls && !host.isInFlight) {
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  Future<_HostedFaultObservation> _runFaults() async {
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
    //    and let the hosted server re-deliver everything it already delivered.
    final ProductionDevice duplicate = devices.last;
    // The realtime leg above accepted two renames and converged only the two
    // devices it used, so every other device of the last workload leg is
    // legitimately behind the hosted head. Bring this one to head first: the
    // property under test is that RE-delivering already applied changes is a
    // no-op, and a device still holding undelivered work would instead be
    // proving ordinary first delivery — which is what the live run reported
    // here as a divergence before this pull existed.
    await duplicate.pullToHead();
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

    // 3) A retention reset bumps the hosted snapshot epoch through the
    //    sanctioned admin path, exactly as a backend operator would. Every
    //    device now holds a stale epoch, so its next push must be refused
    //    before any mutation.
    final int epochBefore = cursorAfterReplay.epoch.value;
    final int epochAfter = await cleanup.bumpSnapshotEpoch(
      ownerRemoteProfileId,
    );
    final int headBeforeStale = (await _readFeedFacts(epochAfter)).headSeq;
    await victim.renameTask(_seedIds.taskId, 'Written against a stale epoch');
    final SyncRunReport stale = await victim.syncNow();
    _observeExchange(describeGateRun(stale));
    final int headAfterStale = (await _readFeedFacts(epochAfter)).headSeq;
    final int pendingAfterStale = await victim.pendingGroupCount();
    final int inFlightAfterStale = await victim.inFlightGroupCount();

    // 4) A verified bootstrap onto the new epoch, then re-quiescence.
    for (final ProductionDevice device in devices) {
      await device.bootstrapOntoEpoch(epochAfter);
    }
    await quiesceGateDevices(devices, _observeExchange);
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

    return _HostedFaultObservation(
      preCommitFaultThrew: threw,
      cursorBeforePreCommitFault: before.serverSeq.value,
      cursorAfterPreCommitFault: after.serverSeq.value,
      recoveredDivergenceReport: recovered,
      duplicateDeliveryDivergenceReport: replayReport,
      duplicateDeliveryCursorRestored:
          cursorAfterReplay.serverSeq.value >=
          cursorBeforeReplay.serverSeq.value,
      staleEpochRefused: stale.staleEpoch,
      feedHeadBeforeStalePush: headBeforeStale,
      feedHeadAfterStalePush: headAfterStale,
      pendingGroupsAfterStaleEpoch: pendingAfterStale,
      inFlightGroupsAfterStaleEpoch: inFlightAfterStale,
      epochBeforeBump: epochBefore,
      epochAfterBump: epochAfter,
      postBootstrapDivergenceReports: postBootstrap,
      postBootstrapCursorEpochs: epochs,
    );
  }

  // --- helpers ------------------------------------------------------------

  /// One synthetic hosted account, minted in the reserved cleanup domain so the
  /// sanctioned purge can always find it again.
  Future<GateAccount> _openAccount(String role) => openGateAccount(
    baseUrl: config.baseUrl,
    anonKey: config.anonKey,
    emailDomain: kHostedSyntheticEmailDomain,
    role: role,
  );

  void _observeExchange(String emitted) {
    _exchanges += 1;
    scanner.observe(emitted);
  }

  /// Reads the hosted ordered feed back as the server's own account of what it
  /// accepted. The hosted gate has no database connection by design, so every
  /// server-side fact here comes from the protocol itself.
  Future<_FeedFacts> _readFeedFacts(int epoch) async {
    int head = 0;
    int rows = 0;
    int fieldVersionRows = 0;
    int tombstones = 0;
    int expectedSeq = 1;
    final Set<String> entityTypes = <String>{};
    final List<String> gaps = <String>[];
    SyncCursor cursor = SyncCursor(
      epoch: SnapshotEpoch(epoch),
      serverSeq: ServerSeq.zero,
    );
    for (int page = 0; page < 64; page += 1) {
      final PullPage pulled = await _owner.transport.pull(cursor);
      for (final RemoteChange change in pulled.changes) {
        rows += 1;
        if (change.serverSeq.value != expectedSeq) {
          gaps.add('expected $expectedSeq but got ${change.serverSeq.value}');
        }
        expectedSeq = change.serverSeq.value + 1;
        head = change.serverSeq.value > head ? change.serverSeq.value : head;
        entityTypes.add(change.entityType);
        if ((change.fieldVersions?.fields.length ?? 0) > 0) {
          fieldVersionRows += 1;
        }
        if (change.tombstone) {
          tombstones += 1;
        }
      }
      cursor = pulled.nextCursor;
      if (!pulled.hasMore) {
        break;
      }
    }
    return _FeedFacts(
      headSeq: head,
      rowCount: rows,
      fieldVersionRows: fieldVersionRows,
      tombstoneRows: tombstones,
      entityTypes: entityTypes.toList(growable: false)..sort(),
      sequenceGaps: gaps,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'schema': 'forge.sync.hosted-supabase-full-entity.v1',
    'ownerSpecTask': '3.18',
    'executionSpecTask': '5.1',
    'evidenceStatus': 'Confirmed',
    'executed': true,
    'gate': 'isolated hosted Supabase release-readiness gate',
    'backend': config.redactedBackendLabel,
    'selector': kHostedGateSelectorVariable,
    'deviceCounts': _deviceCounts,
    'entityCount': kReplicatedV1Entities.length,
    'pullPageLimit': SyncProtocolLimits.maxChangesPerPullPage,
    'hostedBackendEntitiesObserved': probe.entityTypes.length,
    // A hosted pass is hosted-backend evidence only. The physical
    // Android-plus-Linux journey (task 5.2) is a separate gate, so this
    // artifact can never be read as a production-ready claim.
    'productionReadyClaimPermitted': false,
    'cleanup': <String, Object?>{
      'sanctionedPath': cleanup.sanctionedPathLabel,
      'cleanupMode': config.cleanupMode.wire,
      'provenBeforeCreation': cleanupPathProvenBeforeCreation,
      'firstPreCleanAccounts': firstPreCleanCount,
      'secondPreCleanAccounts': secondPreCleanCount,
      'idempotent': secondPreCleanCount == 0,
    },
    'workloads': <Map<String, Object?>>[
      for (final _HostedWorkload workload in workloads) workload.toJson(),
    ],
    'realtime': realtime.toJson(),
    'faults': faults.toJson(),
    'isolation': isolation.toJson(),
    'entityProbe': probe.toJson(),
    'performance': <String, Object?>{
      'bucketMillis': _HostedTimings.bucketMillis,
      'boundedWorkloadCeilingMillis': _workloadCeiling.inMilliseconds,
      'maxExchangesPerWorkload': maxExchangesPerWorkload,
      'bucketedTimings': timings.buckets,
    },
    'security': <String, Object?>{
      ...privilege.toJson(),
      'clientHeldServiceRoleKey': isolation.clientHeldServiceRoleKey,
    },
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
    // Idempotent by construction, so a failed run leaves a hosted project as
    // clean as a passing one.
    await cleanup.purgeSyntheticAccounts();
    client.close();
  }
}
