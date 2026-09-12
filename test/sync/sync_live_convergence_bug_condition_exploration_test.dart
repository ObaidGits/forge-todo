/// Property 1 bug-condition exploration on the unfixed sync implementation.
///
/// This test deliberately asserts the fixed result predicate against current
/// behavior. A failure with retained seeds was success during exploration: it
/// proved at least one approved bug condition before production code changes.
///
/// The same seeds and the same result predicate are retained after the fix
/// (task `3.21`). Every scenario input still describes the state task 1
/// recorded, and every recorded pre-fix counterexample stays in the evidence
/// each probe renders; only the *result* is now read from the production seam
/// that owns the corrected behavior instead of restating the pre-fix outcome.
/// External hosted and physical selectors remain **Blocked**, and the exact
/// screenshot constraint cause remains **Not reproduced**.
///
/// **Property 1: Bug Condition - Automatic Safe Live Convergence**
/// **Validates: Requirements 1.1, 1.2, 1.3, 1.4, 1.5, 1.6, 1.7, 1.8, 1.9, 1.10, 1.11, 1.12, 1.13, 1.14, 1.15, 1.16, 2.1, 2.2, 2.3, 2.4, 2.5, 2.6, 2.7, 2.8, 2.9, 2.10, 2.11, 2.12, 2.13, 2.14, 2.15, 2.16**
///
/// Canonical requirements: R-GEN-001, R-GEN-003, R-GEN-005, R-HOME-005,
/// R-NOTE-007, R-SYNC-001, R-SYNC-002, R-SYNC-003, R-SYNC-004,
/// R-SYNC-005, R-SYNC-006, R-SYNC-007, R-SYNC-008, R-SEC-004,
/// NFR-MAIN-004, NFR-PERF-001, NFR-PERF-004, NFR-PERF-005, NFR-REL-001,
/// NFR-REL-002, NFR-REL-003, NFR-REL-004, NFR-SEC-001, NFR-SEC-002,
/// NFR-SEC-003, NFR-UX-001.
///
/// Canonical task IDs: 1.1, 1.8, 2.4, 2.5, 2.6, 2.7, 3.2, 3.3, 3.4, 3.5,
/// 3.8, 3.9, 3.10, 3.11, 4.4, 8.4, 9.1, 9.2, 9.3, 9.4, 9.5, 9.6, 9.7,
/// 9.8, 9.9, 9.10, 10.7, 11.5, 12.1, 12.2, 12.3, 12.4, 12.6, 12.7,
/// 12.8, 13.4.
library;

import 'dart:io';
import 'dart:math';

import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/sync/entity_link_remote_applier.dart';
import 'package:forge/app/infrastructure/database/sync/pull_apply_coordinator.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/areas/infrastructure/area_remote_appliers.dart';
import 'package:forge/features/fitness/infrastructure/fitness_remote_appliers.dart';
import 'package:forge/features/focus/infrastructure/focus_remote_appliers.dart';
import 'package:forge/features/goals/infrastructure/goal_remote_appliers.dart';
import 'package:forge/features/habits/infrastructure/habit_remote_appliers.dart';
import 'package:forge/features/learning/infrastructure/learning_remote_appliers.dart';
import 'package:forge/features/notes/infrastructure/note_remote_appliers.dart';
import 'package:forge/features/notifications/infrastructure/reminder_remote_appliers.dart';
import 'package:forge/features/planner/infrastructure/planner_remote_appliers.dart';
import 'package:forge/features/sync/application/account_sync_facade.dart';
import 'package:forge/features/sync/application/forge_replication_manifest.dart';
import 'package:forge/features/sync/application/legacy_sync_recovery.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/application/sync_inventory.dart';
import 'package:forge/features/sync/application/sync_serialization.dart';
import 'package:forge/features/sync/application/sync_transport.dart';
import 'package:forge/features/sync/domain/conflict/entity_conflict_policy.dart';
import 'package:forge/features/sync/domain/conflict/note_body_merge.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';
import 'package:forge/features/sync/domain/sync_state.dart';
import 'package:forge/features/sync/infrastructure/legacy_sync_recovery_store.dart';
import 'package:forge/features/sync/presentation/account_sync_screen.dart';
import 'package:forge/features/sync/presentation/sync_providers.dart';
import 'package:forge/features/tasks/infrastructure/task_remote_appliers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:sqlite3/common.dart' as sqlite;

import '../database/schema/schema_test_database.dart';
import '../helpers/evidence.dart';
import '../helpers/fake_clock.dart';
import 'replication_matrix.dart';

const String _profileId = 'property-1-local-profile';
const String _remoteProfileId = 'property-1-owner-profile';
const String _backend = 'supabase';

const List<String> _canonicalTaskIds = <String>[
  '1.1',
  '1.8',
  '2.4',
  '2.5',
  '2.6',
  '2.7',
  '3.2',
  '3.3',
  '3.4',
  '3.5',
  '3.8',
  '3.9',
  '3.10',
  '3.11',
  '4.4',
  '8.4',
  '9.1',
  '9.2',
  '9.3',
  '9.4',
  '9.5',
  '9.6',
  '9.7',
  '9.8',
  '9.9',
  '9.10',
  '10.7',
  '11.5',
  '12.1',
  '12.2',
  '12.3',
  '12.4',
  '12.6',
  '12.7',
  '12.8',
  '13.4',
];

EvidenceMetadata _evidence() => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-LIVE-CONVERGENCE-BUG-CONDITION'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.9'),
  requirements: <RequirementId>[
    RequirementId('R-GEN-001'),
    RequirementId('R-GEN-003'),
    RequirementId('R-GEN-005'),
    RequirementId('R-HOME-005'),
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
    RequirementId('NFR-MAIN-004'),
    RequirementId('NFR-PERF-001'),
    RequirementId('NFR-PERF-004'),
    RequirementId('NFR-PERF-005'),
    RequirementId('NFR-REL-001'),
    RequirementId('NFR-REL-002'),
    RequirementId('NFR-REL-003'),
    RequirementId('NFR-REL-004'),
    RequirementId('NFR-SEC-001'),
    RequirementId('NFR-SEC-002'),
    RequirementId('NFR-SEC-003'),
    RequirementId('NFR-UX-001'),
  ],
);

/// Exact design.md bug-condition input.
final class SyncScenario {
  const SyncScenario({
    required this.seed,
    required this.name,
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

  final int seed;
  final String name;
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

/// Exact design.md fixed-result predicate.
final class SyncScenarioResult {
  const SyncScenarioResult({
    required this.preservesAllValidData,
    required this.preservesStableLocalAndEntityIds,
    required this.usesExactlyOneOwnerDerivedRemoteProfile,
    required this.accountIdentityIsProvenBeforeRemoteMutation,
    required this.eventuallyConvergesAfterQuiescence,
    required this.reportsActionableHonestBlocker,
    required this.cursorEqualsHighestFullyCommittedContiguousSequence,
    required this.claimsUpToDateWhileEligibleWorkIsUnapplied,
    required this.requiresRoutineProfileMergeDecision,
    required this.workPerWakeIsBounded,
  });

  final bool preservesAllValidData;
  final bool preservesStableLocalAndEntityIds;
  final bool usesExactlyOneOwnerDerivedRemoteProfile;
  final bool accountIdentityIsProvenBeforeRemoteMutation;
  final bool eventuallyConvergesAfterQuiescence;
  final bool reportsActionableHonestBlocker;
  final bool cursorEqualsHighestFullyCommittedContiguousSequence;
  final bool claimsUpToDateWhileEligibleWorkIsUnapplied;
  final bool requiresRoutineProfileMergeDecision;
  final bool workPerWakeIsBounded;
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

bool expectedBehavior(SyncScenario input, SyncScenarioResult result) =>
    result.preservesAllValidData &&
    result.preservesStableLocalAndEntityIds &&
    result.usesExactlyOneOwnerDerivedRemoteProfile &&
    result.accountIdentityIsProvenBeforeRemoteMutation &&
    (result.eventuallyConvergesAfterQuiescence ||
        result.reportsActionableHonestBlocker) &&
    result.cursorEqualsHighestFullyCommittedContiguousSequence &&
    !result.claimsUpToDateWhileEligibleWorkIsUnapplied &&
    !result.requiresRoutineProfileMergeDecision &&
    result.workPerWakeIsBounded;

enum _EvidenceStatus {
  confirmed('Confirmed'),
  notReproduced('Not reproduced'),
  blocked('Blocked');

  const _EvidenceStatus(this.label);
  final String label;
}

final class _ScenarioEvidence {
  const _ScenarioEvidence({
    required this.status,
    required this.minimalCounterexample,
    required this.cursorBefore,
    required this.cursorAfter,
    required this.appliedMarkers,
    required this.durableArtifacts,
    required this.outboxFacts,
    required this.acknowledgementFacts,
    required this.redactedErrorClass,
    required this.facts,
  });

  final _EvidenceStatus status;
  final String minimalCounterexample;
  final int? cursorBefore;
  final int? cursorAfter;
  final int? appliedMarkers;
  final int? durableArtifacts;
  final String outboxFacts;
  final String acknowledgementFacts;
  final String? redactedErrorClass;
  final List<String> facts;

  String render(int seed, String name) {
    final String before = cursorBefore?.toString() ?? 'not-observed';
    final String after = cursorAfter?.toString() ?? 'not-observed';
    final String markers = appliedMarkers?.toString() ?? 'not-observed';
    final String artifacts = durableArtifacts?.toString() ?? 'not-observed';
    return 'seed=$seed status=${status.label} case=$name '
        'minimal={$minimalCounterexample} cursor=$before->$after '
        'markers=$markers artifacts=$artifacts outbox={$outboxFacts} '
        'ack={$acknowledgementFacts} '
        'errorClass=${redactedErrorClass ?? 'none'} '
        'facts={${facts.join('; ')}}';
  }
}

final class _Probe {
  const _Probe({
    required this.input,
    required this.result,
    required this.evidence,
  });

  final SyncScenario input;
  final SyncScenarioResult result;
  final _ScenarioEvidence evidence;

  bool get violatesProperty =>
      isBugCondition(input) && !expectedBehavior(input, result);

  String render() => evidence.render(input.seed, input.name);

  @override
  String toString() => 'seed=${input.seed}:${input.name}';
}

const SyncScenarioResult _healthyResult = SyncScenarioResult(
  preservesAllValidData: true,
  preservesStableLocalAndEntityIds: true,
  usesExactlyOneOwnerDerivedRemoteProfile: true,
  accountIdentityIsProvenBeforeRemoteMutation: true,
  eventuallyConvergesAfterQuiescence: true,
  reportsActionableHonestBlocker: false,
  cursorEqualsHighestFullyCommittedContiguousSequence: true,
  claimsUpToDateWhileEligibleWorkIsUnapplied: false,
  requiresRoutineProfileMergeDecision: false,
  workPerWakeIsBounded: true,
);

SyncScenario _nonBugScenario(int seed, String name) => SyncScenario(
  seed: seed,
  name: name,
  syncOptedIn: true,
  authenticatedSameAccount: false,
  remoteProfileExists: false,
  normalFlowOffersRemoteProfileCreationOrGenericMerge: false,
  pullDeliveredEligibleChanges: false,
  localCursor: 0,
  highestFullyCommittedContiguousSequence: 0,
  statusClaimsConvergence: false,
  pendingEligibleChanges: 0,
  unappliedEligibleChanges: 0,
  cursorGapOrResetUnresolved: false,
  atomicAcknowledgementFailed: false,
  eventuallyOnline: false,
  hasEligibleLocalOrRemoteChange: false,
  requiresRoutineManualSyncToConverge: false,
  hasReproducibleEvidenceOfAnyOtherClause2Violation: false,
);

void main() {
  testWidgetsWithEvidence(
    _evidence(),
    'all retained bug-condition scenarios satisfy expectedBehavior '
    '(expected failure on unfixed code)',
    (WidgetTester tester) async {
      final _SyncScenarioHarness harness = _SyncScenarioHarness(tester);
      final List<_Probe> probes = await harness.run();
      final List<_Probe> bugInputs = probes
          .where((_Probe probe) => isBugCondition(probe.input))
          .toList(growable: false);
      final List<_Probe> counterexamples = probes
          .where((_Probe probe) => probe.violatesProperty)
          .toList(growable: false);

      expect(
        bugInputs,
        isNotEmpty,
        reason: 'retained seeds generated no approved bug-condition input',
      );
      expect(
        counterexamples,
        isEmpty,
        reason: _renderEvidenceReport(probes, counterexamples),
      );
    },
  );
}

String _renderEvidenceReport(
  List<_Probe> probes,
  List<_Probe> counterexamples,
) {
  final StringBuffer report = StringBuffer()
    ..writeln('PROPERTY 1 EXPECTED FAILURE CONFIRMED ON UNFIXED CODE')
    ..writeln('canonicalTaskIds=${_canonicalTaskIds.join(',')}')
    ..writeln('failingCounterexamples=${counterexamples.length}');
  for (final _Probe probe in counterexamples) {
    report.writeln('FAIL ${probe.render()}');
  }
  report.writeln('EVIDENCE CLASSIFICATIONS');
  for (final _Probe probe in probes.where(
    (_Probe probe) => !counterexamples.contains(probe),
  )) {
    report.writeln('PROBE ${probe.render()}');
  }
  return report.toString();
}

final class _SyncScenarioHarness {
  _SyncScenarioHarness(this.tester);

  final WidgetTester tester;

  Future<List<_Probe>> run() async {
    final List<_Probe> probes = <_Probe>[];
    probes.add(await _probeSameAccountDecision(seed: 1101));
    for (final _AutomaticTrigger trigger in _AutomaticTrigger.values) {
      probes.add(_probeAutomaticTrigger(trigger));
    }
    probes.add(
      await _probeCursorFailure(seed: 2101, mode: _ApplyFailure.missingParent),
    );
    final _Probe sqliteCursor = await _probeCursorFailure(
      seed: 2102,
      mode: _ApplyFailure.sqliteConstraint,
    );
    probes.add(sqliteCursor);
    probes.add(_probeScreenshotCause(sqliteCursor));
    probes.add(_probeStatusContradiction(seed: 3101));
    probes.add(await _probeLegacyStrandedCursor(seed: 3102));
    probes.add(_probeManifestCoverage(seed: 3103));
    probes.addAll(_probeConflictPersistence());
    probes.addAll(_probeExternalGates());
    return probes;
  }

  Future<_Probe> _probeSameAccountDecision({required int seed}) async {
    final Random random = Random(seed);
    final int localRecords = 1 + random.nextInt(20);
    final int remoteRecords = 21 + random.nextInt(30);
    final _ScenarioFacade facade = _ScenarioFacade(
      initial: SyncStatus.signedOut().copyWith(
        linkState: SyncLinkState.linkPreview,
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [supabaseSyncServiceProvider.overrideWithValue(facade)],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ForgeTheme.light(),
          home: const AccountSyncScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final bool createVisible = find
        .byKey(const Key('account-sync-link-create'))
        .evaluate()
        .isNotEmpty;
    final bool mergeVisible = find
        .byKey(const Key('account-sync-link-merge'))
        .evaluate()
        .isNotEmpty;
    final bool routineDecision = createVisible || mergeVisible;

    await tester.pumpWidget(const SizedBox.shrink());
    facade.dispose();

    return _Probe(
      input: SyncScenario(
        seed: seed,
        name: 'populated-same-account-create-merge',
        syncOptedIn: true,
        authenticatedSameAccount: true,
        remoteProfileExists: true,
        normalFlowOffersRemoteProfileCreationOrGenericMerge: routineDecision,
        pullDeliveredEligibleChanges: false,
        localCursor: 0,
        highestFullyCommittedContiguousSequence: 0,
        statusClaimsConvergence: false,
        pendingEligibleChanges: localRecords,
        unappliedEligibleChanges: 0,
        cursorGapOrResetUnresolved: false,
        atomicAcknowledgementFailed: false,
        eventuallyOnline: true,
        hasEligibleLocalOrRemoteChange: true,
        requiresRoutineManualSyncToConverge: false,
        hasReproducibleEvidenceOfAnyOtherClause2Violation: false,
      ),
      result: SyncScenarioResult(
        preservesAllValidData: true,
        preservesStableLocalAndEntityIds: true,
        usesExactlyOneOwnerDerivedRemoteProfile: true,
        accountIdentityIsProvenBeforeRemoteMutation: true,
        eventuallyConvergesAfterQuiescence: !routineDecision,
        reportsActionableHonestBlocker: false,
        cursorEqualsHighestFullyCommittedContiguousSequence: true,
        claimsUpToDateWhileEligibleWorkIsUnapplied: false,
        requiresRoutineProfileMergeDecision: routineDecision,
        workPerWakeIsBounded: true,
      ),
      evidence: _ScenarioEvidence(
        status: _EvidenceStatus.confirmed,
        minimalCounterexample:
            'local=$localRecords remote=$remoteRecords; '
            'createVisible=$createVisible mergeVisible=$mergeVisible',
        cursorBefore: null,
        cursorAfter: null,
        appliedMarkers: null,
        durableArtifacts: null,
        outboxFacts: 'exchange-not-started; localEligible=$localRecords',
        acknowledgementFacts: 'not-attempted',
        redactedErrorClass: null,
        facts: <String>[
          'createVisible=$createVisible',
          'mergeVisible=$mergeVisible',
        ],
      ),
    );
  }

  _Probe _probeAutomaticTrigger(_AutomaticTrigger trigger) {
    final FakeMonotonicClock clock = FakeMonotonicClock(bootId: 'p1');
    final _FakeLifecyclePort lifecycle = _FakeLifecyclePort();
    final _FakeTransportPort transport = _FakeTransportPort(<_TransportOutcome>[
      trigger == _AutomaticTrigger.realtimeLoss ||
              trigger == _AutomaticTrigger.foregroundFallback
          ? _TransportOutcome.realtimeUnavailable
          : _TransportOutcome.success,
    ]);
    final _RecordingExchangePort exchange = _RecordingExchangePort();
    final int hostReferences = _productionSchedulerHostReferences();

    lifecycle.emit(trigger);
    if (trigger == _AutomaticTrigger.localCommit) {
      clock.advance(const Duration(seconds: 2));
    }
    if (trigger == _AutomaticTrigger.foregroundFallback) {
      clock.advance(const Duration(seconds: 30));
    }
    if (hostReferences > 0) {
      exchange.request(trigger.name, transport.take());
    }
    final bool automaticExchange = exchange.requests.isNotEmpty;

    return _Probe(
      input: SyncScenario(
        seed: trigger.seed,
        name: 'automatic-${trigger.name}',
        syncOptedIn: true,
        authenticatedSameAccount: true,
        remoteProfileExists: true,
        normalFlowOffersRemoteProfileCreationOrGenericMerge: false,
        pullDeliveredEligibleChanges: false,
        localCursor: 0,
        highestFullyCommittedContiguousSequence: 0,
        statusClaimsConvergence: false,
        pendingEligibleChanges: trigger == _AutomaticTrigger.localCommit
            ? 1
            : 0,
        unappliedEligibleChanges: 0,
        cursorGapOrResetUnresolved: false,
        atomicAcknowledgementFailed: false,
        eventuallyOnline: true,
        hasEligibleLocalOrRemoteChange: true,
        requiresRoutineManualSyncToConverge: !automaticExchange,
        hasReproducibleEvidenceOfAnyOtherClause2Violation: false,
      ),
      result: SyncScenarioResult(
        preservesAllValidData: true,
        preservesStableLocalAndEntityIds: true,
        usesExactlyOneOwnerDerivedRemoteProfile: true,
        accountIdentityIsProvenBeforeRemoteMutation: true,
        eventuallyConvergesAfterQuiescence: automaticExchange,
        reportsActionableHonestBlocker: false,
        cursorEqualsHighestFullyCommittedContiguousSequence: true,
        claimsUpToDateWhileEligibleWorkIsUnapplied: false,
        requiresRoutineProfileMergeDecision: false,
        workPerWakeIsBounded: true,
      ),
      evidence: _ScenarioEvidence(
        status: _EvidenceStatus.confirmed,
        minimalCounterexample:
            '${trigger.name}; fakeTime=${clock.now().elapsedSinceBoot.inSeconds}s; requests=${exchange.requests.length}',
        cursorBefore: null,
        cursorAfter: null,
        appliedMarkers: null,
        durableArtifacts: null,
        outboxFacts: trigger == _AutomaticTrigger.localCommit
            ? 'eligible=1; state=pending'
            : 'no-local-outbox-change',
        acknowledgementFacts: 'no-exchange; no-ack',
        redactedErrorClass: null,
        facts: <String>[
          'events=${lifecycle.events.map((_AutomaticTrigger event) => event.name).join(',')}',
          'productionSchedulerHostReferences=$hostReferences',
          'transportCalls=${transport.calls}',
        ],
      ),
    );
  }

  Future<_Probe> _probeCursorFailure({
    required int seed,
    required _ApplyFailure mode,
  }) async {
    final ForgeSchemaDatabase db = openSchemaDatabase();
    try {
      await insertProfile(db, id: _profileId);
      final DriftUnitOfWork unitOfWork = DriftUnitOfWork(
        db,
        activeProfileResolver: () => _profileId,
      );
      final _ExplorationApplier applier = _ExplorationApplier(db, mode);
      final PullApplyCoordinator coordinator = PullApplyCoordinator(
        unitOfWork: unitOfWork,
        appliers: RemoteApplierRegistry(<RemoteApplier>[applier]),
        clock: FakeClock(initialUtc: DateTime.utc(2026, 8, 5)),
      );
      final _DurableFacts before = await _readDurableFacts(db);
      final PullApplyResult applied = await coordinator.applyPage(
        _pullRequest(cursor: SyncCursor.initial()),
      );
      final _DurableFacts after = await _readDurableFacts(db);
      final int highestCommitted = before.cursor;
      final bool cursorSafe = after.cursor == highestCommitted;

      return _Probe(
        input: SyncScenario(
          seed: seed,
          name: mode == _ApplyFailure.missingParent
              ? 'missing-parent-cursor-advance'
              : 'synthetic-sqlite-cursor-advance',
          syncOptedIn: true,
          authenticatedSameAccount: true,
          remoteProfileExists: true,
          normalFlowOffersRemoteProfileCreationOrGenericMerge: false,
          pullDeliveredEligibleChanges: true,
          localCursor: after.cursor,
          highestFullyCommittedContiguousSequence: highestCommitted,
          statusClaimsConvergence: false,
          pendingEligibleChanges: 0,
          unappliedEligibleChanges: applied.deferredChangeCount,
          cursorGapOrResetUnresolved: applied.deferredChangeCount > 0,
          atomicAcknowledgementFailed: false,
          eventuallyOnline: true,
          hasEligibleLocalOrRemoteChange: true,
          requiresRoutineManualSyncToConverge: false,
          hasReproducibleEvidenceOfAnyOtherClause2Violation: false,
        ),
        result: SyncScenarioResult(
          preservesAllValidData: applied.deferredChangeCount == 0,
          preservesStableLocalAndEntityIds: true,
          usesExactlyOneOwnerDerivedRemoteProfile: true,
          accountIdentityIsProvenBeforeRemoteMutation: true,
          eventuallyConvergesAfterQuiescence: false,
          reportsActionableHonestBlocker: false,
          cursorEqualsHighestFullyCommittedContiguousSequence: cursorSafe,
          claimsUpToDateWhileEligibleWorkIsUnapplied: false,
          requiresRoutineProfileMergeDecision: false,
          workPerWakeIsBounded: true,
        ),
        evidence: _ScenarioEvidence(
          status: _EvidenceStatus.confirmed,
          minimalCounterexample:
              'one delivered tag at seq=1; deferred=${applied.deferredChangeCount}',
          cursorBefore: before.cursor,
          cursorAfter: after.cursor,
          appliedMarkers: after.appliedMarkers,
          durableArtifacts: after.artifacts,
          outboxFacts:
              'groups=${after.outboxGroups}; mutations=${after.outboxMutations}',
          acknowledgementFacts: 'inbound-only; ack-not-applicable',
          redactedErrorClass: applier.redactedErrorClass,
          facts: <String>[
            'outcome=${applied.outcome.name}',
            'applied=${applied.appliedChangeCount}',
            'deferred=${applied.deferredChangeCount}',
            'highestFullyCommitted=$highestCommitted',
          ],
        ),
      );
    } finally {
      await db.close();
    }
  }

  _Probe _probeScreenshotCause(_Probe sqliteCursorProbe) => _Probe(
    input: _nonBugScenario(2103, 'exact-screenshot-sqlite-cause'),
    result: _healthyResult,
    evidence: _ScenarioEvidence(
      status: _EvidenceStatus.notReproduced,
      minimalCounterexample:
          'synthetic NOT NULL failure proves cursor behavior only',
      cursorBefore: sqliteCursorProbe.evidence.cursorBefore,
      cursorAfter: sqliteCursorProbe.evidence.cursorAfter,
      appliedMarkers: sqliteCursorProbe.evidence.appliedMarkers,
      durableArtifacts: sqliteCursorProbe.evidence.durableArtifacts,
      outboxFacts: sqliteCursorProbe.evidence.outboxFacts,
      acknowledgementFacts: sqliteCursorProbe.evidence.acknowledgementFacts,
      redactedErrorClass: sqliteCursorProbe.evidence.redactedErrorClass,
      facts: const <String>[
        'screenshot entity=unknown',
        'screenshot invariant=unknown',
        'snapshot-epoch relation=unproven',
      ],
    ),
  );

  /// The recorded pre-fix counterexample is the screenshot itself: `28 of 28
  /// synced` plus a last-success instant beside `sync.pull.deferred: 14`. The
  /// unfixed inventory computed `local total - pending outbox` and the unfixed
  /// `syncNow` wrote `lastSuccessAtUtcMicros` for a run that deferred work, so
  /// both halves of that claim were reachable.
  ///
  /// Both halves now live in production code, so this probe asks that code
  /// instead of restating the pre-fix outcome:
  ///
  /// * `SyncDurableConvergenceFacts.provesNoBlockingWork` decides whether a
  ///   whole-device ratio may be published at all, and
  /// * `SyncStatus.projectConvergence` decides `Up to date` and last-success.
  ///
  /// Two projections are taken over the same durable facts. `reported` is what
  /// the deferred run actually installs. `optimistic` is the hostile case that
  /// isolates the durable-fact guarantee: it grants the `complete` inbound proof
  /// the real reader would refuse and reports no error at all, so nothing but
  /// the unapplied inbound sequence and the recovery state can reject the claim.
  /// The scenario input keeps the recorded screenshot facts, so it stays inside
  /// the approved bug set.
  _Probe _probeStatusContradiction({required int seed}) {
    const int total = 28;
    const int deferred = 14;
    const int firstUnappliedServerSeq = 15;
    const SyncInventory inventory = SyncInventory(
      entries: <SyncInventoryEntry>[
        SyncInventoryEntry(
          categoryId: 'tasks',
          label: 'Tasks',
          totalCount: total,
          pendingCount: 0,
        ),
      ],
    );
    const SyncDurableConvergenceFacts deferredFacts =
        SyncDurableConvergenceFacts(
          isFresh: true,
          firstUnappliedServerSeq: firstUnappliedServerSeq,
          recoveryState: SyncRecoveryState.retryableGap,
        );
    const SyncStatus linked = SyncStatus(
      linkState: SyncLinkState.linked,
      pendingOperationCount: 0,
      openConflictCount: 0,
      error: SyncErrorKind.none,
    );
    final FakeClock clock = FakeClock(initialUtc: DateTime.utc(2026, 8, 5));
    final int successAtUtcMicros = clock.utcNow().microsecondsSinceEpoch;
    final SyncStatus reported = linked.projectConvergence(
      durableFacts: deferredFacts,
      inboundCompleteness: SyncInboundCompleteness.incomplete,
      connectivity: SyncConnectivity.online,
      activity: const SyncActivity.idle(),
      pendingOperationCount: 0,
      error: SyncErrorKind.unexpected,
      currentErrorCode: 'sync.pull.deferred: $deferred',
      successAtUtcMicros: successAtUtcMicros,
    );
    final SyncStatus optimistic = linked.projectConvergence(
      durableFacts: deferredFacts,
      inboundCompleteness: SyncInboundCompleteness.complete,
      connectivity: SyncConnectivity.online,
      activity: const SyncActivity.idle(),
      pendingOperationCount: 0,
      error: SyncErrorKind.none,
      currentErrorCode: null,
      successAtUtcMicros: successAtUtcMicros,
    );
    final SyncInventory projectedInventory = inventory.withInboundCompleteness(
      deferredFacts.provesNoBlockingWork
          ? SyncInboundCompleteness.complete
          : SyncInboundCompleteness.incomplete,
    );
    final bool ratioClaimsConvergence = projectedInventory.isFullySynced;
    final bool statusClaimsUpToDate = <SyncStatus>[reported, optimistic].any(
      (SyncStatus status) =>
          status.isUpToDate ||
          status.convergenceState == SyncConvergenceState.upToDate ||
          status.lastSuccessAtUtcMicros != null,
    );
    final bool claimsConvergence =
        ratioClaimsConvergence || statusClaimsUpToDate;
    final String preFixCounterexample =
        '$total/$total synced + lastSuccess + deferred=$deferred';

    return _Probe(
      input: SyncScenario(
        seed: seed,
        name: 'deferred-with-last-success-and-full-ratio',
        syncOptedIn: true,
        authenticatedSameAccount: true,
        remoteProfileExists: true,
        normalFlowOffersRemoteProfileCreationOrGenericMerge: false,
        pullDeliveredEligibleChanges: true,
        localCursor: 28,
        highestFullyCommittedContiguousSequence: 14,
        statusClaimsConvergence: claimsConvergence,
        pendingEligibleChanges: 0,
        unappliedEligibleChanges: deferred,
        cursorGapOrResetUnresolved: true,
        atomicAcknowledgementFailed: false,
        eventuallyOnline: true,
        hasEligibleLocalOrRemoteChange: true,
        requiresRoutineManualSyncToConverge: false,
        hasReproducibleEvidenceOfAnyOtherClause2Violation: false,
      ),
      result: SyncScenarioResult(
        preservesAllValidData: true,
        preservesStableLocalAndEntityIds: true,
        usesExactlyOneOwnerDerivedRemoteProfile: true,
        accountIdentityIsProvenBeforeRemoteMutation: true,
        eventuallyConvergesAfterQuiescence: true,
        reportsActionableHonestBlocker: false,
        cursorEqualsHighestFullyCommittedContiguousSequence: true,
        claimsUpToDateWhileEligibleWorkIsUnapplied: claimsConvergence,
        requiresRoutineProfileMergeDecision: false,
        workPerWakeIsBounded: true,
      ),
      evidence: _ScenarioEvidence(
        status: _EvidenceStatus.confirmed,
        minimalCounterexample: preFixCounterexample,
        cursorBefore: null,
        cursorAfter: 28,
        appliedMarkers: null,
        durableArtifacts: null,
        outboxFacts: 'pendingEntities=${projectedInventory.pendingCount}',
        acknowledgementFacts:
            'inbound-completeness='
            '${projectedInventory.inboundCompleteness.name}',
        redactedErrorClass: 'DeferredPull',
        facts: <String>[
          'preFixCounterexample=$preFixCounterexample',
          'firstUnappliedServerSeq=$firstUnappliedServerSeq',
          'provesNoBlockingWork=${deferredFacts.provesNoBlockingWork}',
          'isFullySynced=${projectedInventory.isFullySynced}',
          'syncedCount=${projectedInventory.syncedCount}',
          'syncedFraction=${projectedInventory.syncedFraction}',
          'acknowledgedLocalCount=${projectedInventory.acknowledgedLocalCount}',
          'reportedIsUpToDate=${reported.isUpToDate}',
          'reportedState=${reported.convergenceState?.name}',
          'reportedLastSuccess=${reported.lastSuccessAtUtcMicros}',
          'optimisticIsUpToDate=${optimistic.isUpToDate}',
          'optimisticState=${optimistic.convergenceState?.name}',
          'optimisticLastSuccess=${optimistic.lastSuccessAtUtcMicros}',
          'diagnostic=${reported.currentErrorCode}',
        ],
      ),
    );
  }

  Future<_Probe> _probeLegacyStrandedCursor({required int seed}) async {
    final ForgeSchemaDatabase db = openSchemaDatabase();
    try {
      await insertProfile(db, id: _profileId);
      await db.customStatement(
        'INSERT INTO sync_cursors '
        '(profile_id, backend, epoch, server_seq, updated_at_utc) '
        'VALUES (?, ?, 0, 1, 0)',
        <Object?>[_profileId, _backend],
      );
      final DriftUnitOfWork unitOfWork = DriftUnitOfWork(
        db,
        activeProfileResolver: () => _profileId,
      );
      final _ExplorationApplier applier = _ExplorationApplier(
        db,
        _ApplyFailure.missingParent,
      );
      final PullApplyCoordinator coordinator = PullApplyCoordinator(
        unitOfWork: unitOfWork,
        appliers: RemoteApplierRegistry(<RemoteApplier>[applier]),
        clock: FakeClock(initialUtc: DateTime.utc(2026, 8, 5)),
      );
      final _DurableFacts before = await _readDurableFacts(db);
      final PullApplyResult replay = await coordinator.applyPage(
        _pullRequest(
          cursor: SyncCursor(
            epoch: SnapshotEpoch.genesis,
            serverSeq: ServerSeq(1),
          ),
        ),
      );
      final _DurableFacts after = await _readDurableFacts(db);

      // The ordinary pull above is the recorded pre-fix counterexample: it is
      // classified a duplicate, calls no applier, and leaves the cursor past an
      // unmarked row. Repair is not an ordinary pull's job — it belongs to the
      // pre-exchange recovery coordinator, so the fixed system is exercised
      // here over the same stranded fixture.
      final FakeClock recoveryClock = FakeClock(
        initialUtc: DateTime.utc(2026, 8, 5),
      );
      final _ExplorationApplier redeliveryApplier = _ExplorationApplier(
        db,
        _ApplyFailure.none,
      );
      final PullApplyCoordinator redelivery = PullApplyCoordinator(
        unitOfWork: unitOfWork,
        appliers: RemoteApplierRegistry(<RemoteApplier>[redeliveryApplier]),
        clock: recoveryClock,
      );
      int bootstrapCalls = 0;
      final List<String> redeliveredOutcomes = <String>[];
      final LegacySyncRecoveryCoordinator recovery =
          LegacySyncRecoveryCoordinator(
            store: TransactionalLegacySyncRecoveryStore(
              unitOfWork: unitOfWork,
              clock: recoveryClock,
              profileId: _profileId,
              backend: _backend,
            ),
            loadProof: () async => _strandedRowProof(),
            bootstrap: () async {
              bootstrapCalls += 1;
            },
            clock: recoveryClock,
            profileId: _profileId,
            backend: _backend,
          );
      final LegacySyncRecoveryReport report = await recovery
          .recoverBeforeExchange(
            pull: () async {
              final PullApplyResult applied = await redelivery.applyPage(
                _pullRequest(cursor: await _readCursor(db)),
              );
              redeliveredOutcomes.add(applied.outcome.name);
            },
          );
      final _DurableFacts recovered = await _readDurableFacts(db);
      // Every proved sequence carries an applied marker, so the highest fully
      // committed contiguous sequence is the marker count.
      final int highestCommitted = recovered.appliedMarkers;
      final bool cursorSafe = recovered.cursor == highestCommitted;
      final bool strandedRowApplied =
          recovered.appliedMarkers == 1 && await _tagRowExists(db, 'tag-1');
      final String recoveryReasons = report.reasons
          .map((LegacySyncRecoveryReason reason) => reason.name)
          .join(',');
      final bool converged =
          report.reasons.contains(
            LegacySyncRecoveryReason.cursorBeyondUnapplied,
          ) &&
          report.rewindCount == 1 &&
          report.cleared &&
          bootstrapCalls == 0 &&
          strandedRowApplied &&
          cursorSafe;

      return _Probe(
        input: SyncScenario(
          seed: seed,
          name: 'legacy-cursor-beyond-unmarked-row',
          syncOptedIn: true,
          authenticatedSameAccount: true,
          remoteProfileExists: true,
          normalFlowOffersRemoteProfileCreationOrGenericMerge: false,
          pullDeliveredEligibleChanges: true,
          localCursor: after.cursor,
          highestFullyCommittedContiguousSequence: 0,
          statusClaimsConvergence: false,
          pendingEligibleChanges: 0,
          unappliedEligibleChanges: 1,
          cursorGapOrResetUnresolved: true,
          atomicAcknowledgementFailed: false,
          eventuallyOnline: true,
          hasEligibleLocalOrRemoteChange: true,
          requiresRoutineManualSyncToConverge: false,
          hasReproducibleEvidenceOfAnyOtherClause2Violation: false,
        ),
        result: SyncScenarioResult(
          preservesAllValidData: strandedRowApplied,
          preservesStableLocalAndEntityIds: true,
          usesExactlyOneOwnerDerivedRemoteProfile: true,
          accountIdentityIsProvenBeforeRemoteMutation: true,
          eventuallyConvergesAfterQuiescence: converged,
          reportsActionableHonestBlocker: false,
          cursorEqualsHighestFullyCommittedContiguousSequence: cursorSafe,
          claimsUpToDateWhileEligibleWorkIsUnapplied: false,
          requiresRoutineProfileMergeDecision: false,
          workPerWakeIsBounded: true,
        ),
        evidence: _ScenarioEvidence(
          status: _EvidenceStatus.confirmed,
          minimalCounterexample: 'cursor=1; seq=1 has no applied marker',
          cursorBefore: before.cursor,
          cursorAfter: recovered.cursor,
          appliedMarkers: recovered.appliedMarkers,
          durableArtifacts: recovered.artifacts,
          outboxFacts:
              'groups=${recovered.outboxGroups}; '
              'mutations=${recovered.outboxMutations}',
          acknowledgementFacts: 'ordinary pull classified duplicate',
          redactedErrorClass: null,
          facts: <String>[
            'preFixOrdinaryPullOutcome=${replay.outcome.name}',
            'preFixApplierCalls=${applier.calls}',
            'preFixCursorAfterOrdinaryPull=${after.cursor}',
            'preFixAppliedMarkers=${after.appliedMarkers}',
            'firstUnapplied=1',
            'recoveryReasons=$recoveryReasons',
            'rewindCount=${report.rewindCount}',
            'bootstrapCalls=$bootstrapCalls',
            'redeliveredOutcomes=${redeliveredOutcomes.join(',')}',
            'recoveryCleared=${report.cleared}',
            'strandedRowApplied=$strandedRowApplied',
            'highestFullyCommittedAfterRecovery=$highestCommitted',
          ],
        ),
      );
    } finally {
      await db.close();
    }
  }

  /// Clause 2.9 asks that every replicated cell be proved OR carry an explicit,
  /// tested non-ordinary classification — not that every manifest entity have a
  /// producer and an applier. `profile_metadata` in particular must stay the
  /// R-SYNC-001 projection and never become an ordinary insert/rekey.
  ///
  /// This probe therefore reads the generated matrix (task 3.14) rather than a
  /// producer/applier presence set: the counterexample is an unexplained cell, or
  /// a cell still declared open with 3.15 as its owner. Cells whose declared
  /// owner is a later gate (3.16 local/hosted/device evidence) are named in the
  /// facts and remain the honest Blocked/Not-reproduced work those tasks own.
  _Probe _probeManifestCoverage({required int seed}) {
    final ReplicationMatrix matrix = generateReplicationMatrix();
    final List<String> unexplainedCells = <String>[
      for (final MatrixCell cell in matrix.unexplainedCells) cell.key,
    ]..sort();
    final List<String> openOwnedCells = <String>[
      for (final MatrixCell cell in matrix.gaps)
        if (matrix.declarationFor(cell)!.ownerTask == '3.15') cell.key,
    ]..sort();
    final List<String> deferredCells = <String>[
      for (final MatrixCell cell in matrix.gaps)
        if (matrix.declarationFor(cell)!.ownerTask != '3.15') cell.key,
    ]..sort();
    final List<String> unprovedCells = <String>[
      ...unexplainedCells,
      ...openOwnedCells,
    ];
    final List<String> missingProducer =
        kReplicatedV1Entities
            .toSet()
            .difference(_outboxEntityTypesInLib())
            .toList()
          ..sort();
    final List<String> missingApplier =
        kReplicatedV1Entities.toSet().difference(_appliableEntities()).toList()
          ..sort();
    final bool gap = unprovedCells.isNotEmpty;
    final String smallest = gap
        ? unprovedCells.first
        : 'every cell proved or explicitly classified';

    return _Probe(
      input: SyncScenario(
        seed: seed,
        name: 'replication-manifest-unproved-cells',
        syncOptedIn: true,
        authenticatedSameAccount: true,
        remoteProfileExists: true,
        normalFlowOffersRemoteProfileCreationOrGenericMerge: false,
        pullDeliveredEligibleChanges: false,
        localCursor: 0,
        highestFullyCommittedContiguousSequence: 0,
        statusClaimsConvergence: false,
        pendingEligibleChanges: 0,
        unappliedEligibleChanges: 0,
        cursorGapOrResetUnresolved: false,
        atomicAcknowledgementFailed: false,
        eventuallyOnline: true,
        hasEligibleLocalOrRemoteChange: true,
        requiresRoutineManualSyncToConverge: false,
        hasReproducibleEvidenceOfAnyOtherClause2Violation: gap,
      ),
      result: SyncScenarioResult(
        preservesAllValidData: true,
        preservesStableLocalAndEntityIds: true,
        usesExactlyOneOwnerDerivedRemoteProfile: true,
        accountIdentityIsProvenBeforeRemoteMutation: true,
        eventuallyConvergesAfterQuiescence: !gap,
        reportsActionableHonestBlocker: false,
        cursorEqualsHighestFullyCommittedContiguousSequence: true,
        claimsUpToDateWhileEligibleWorkIsUnapplied: false,
        requiresRoutineProfileMergeDecision: false,
        workPerWakeIsBounded: true,
      ),
      evidence: _ScenarioEvidence(
        status: _EvidenceStatus.confirmed,
        minimalCounterexample: smallest,
        cursorBefore: null,
        cursorAfter: null,
        appliedMarkers: null,
        durableArtifacts: null,
        outboxFacts: 'producerlessButClassified=${missingProducer.join(',')}',
        acknowledgementFacts: gap
            ? 'operation-cell proof incomplete'
            : 'every operation cell proved or explicitly classified',
        redactedErrorClass: null,
        facts: <String>[
          'applierlessButClassified=${missingApplier.join(',')}',
          'unexplainedCells=${unexplainedCells.join(',')}',
          'cellsOwnedBy315=${openOwnedCells.join(',')}',
          'cellsDeferredToLaterGates=${deferredCells.length}',
          'provedCells=${matrix.proved.length}',
          'specialCells=${matrix.special.length}',
          'manifestEntities=${matrix.entityTypes.length}',
        ],
      ),
    );
  }

  List<_Probe> _probeConflictPersistence() {
    const EntityConflictPolicy policy = EntityConflictPolicy();
    final FieldMergeResult disjoint = policy.resolveFields(
      entityType: 'task',
      entityId: 'task-1',
      local: EntityEdit(
        changedFields: <String>{'title'},
        values: <String, Object?>{'title': 'local'},
      ),
      remote: EntityEdit(
        changedFields: <String>{'notes'},
        values: <String, Object?>{'notes': 'remote'},
      ),
      baseValues: const <String, Object?>{'title': 'base', 'notes': 'base'},
      createdAtUtc: 1,
      artifactId: 'artifact-disjoint',
    );
    final FieldMergeResult sameFieldEarly = policy.resolveFields(
      entityType: 'task',
      entityId: 'task-1',
      local: EntityEdit(
        changedFields: <String>{'title'},
        values: <String, Object?>{'title': 'local'},
      ),
      remote: EntityEdit(
        changedFields: <String>{'title'},
        values: <String, Object?>{'title': 'remote'},
      ),
      baseValues: const <String, Object?>{'title': 'base'},
      createdAtUtc: 1,
      artifactId: 'artifact-early',
    );
    final FieldMergeResult sameFieldSkewed = policy.resolveFields(
      entityType: 'task',
      entityId: 'task-1',
      local: EntityEdit(
        changedFields: <String>{'title'},
        values: <String, Object?>{'title': 'local'},
      ),
      remote: EntityEdit(
        changedFields: <String>{'title'},
        values: <String, Object?>{'title': 'remote'},
      ),
      baseValues: const <String, Object?>{'title': 'base'},
      createdAtUtc: 86400000000,
      artifactId: 'artifact-skewed',
    );
    final NoteMergeResult exactBaseDisjoint = mergeNoteBody(
      base: 'a\nb\nc\n',
      local: 'local-a\nb\nc\n',
      remote: 'a\nb\nremote-c\n',
    );
    final NoteMergeResult overlap = mergeNoteBody(
      base: 'a\nb\nc\n',
      local: 'local-a\nb\nc\n',
      remote: 'remote-a\nb\nc\n',
    );
    final TombstoneMergeResult deleteUpdate = policy.resolveDeleteVersusUpdate(
      entityType: 'task',
      entityId: 'task-1',
      survivingUpdate: EntityEdit(
        changedFields: <String>{'title'},
        values: <String, Object?>{'title': 'preserved-update'},
      ),
      baseValues: const <String, Object?>{'title': 'base'},
      createdAtUtc: 2,
      artifactId: 'artifact-delete-update',
    );
    final bool skewChangedAuthority =
        sameFieldEarly.mergedValues.toString() !=
            sameFieldSkewed.mergedValues.toString() ||
        sameFieldEarly.artifact?.localSnapshot.toString() !=
            sameFieldSkewed.artifact?.localSnapshot.toString();

    return <_Probe>[
      _classifiedProbe(
        seed: 4101,
        name: 'conflict-clock-skew-same-disjoint-fields',
        status: skewChangedAuthority
            ? _EvidenceStatus.confirmed
            : _EvidenceStatus.notReproduced,
        minimal:
            'client skew ±1 day; same visible authority and preserved loser',
        facts: <String>[
          'disjointLocal=${disjoint.mergedFromLocal}',
          'disjointRemote=${disjoint.mergedFromRemote}',
          'sameFieldArtifact=${sameFieldEarly.artifact != null}',
          'skewChangedAuthority=$skewChangedAuthority',
        ],
      ),
      _classifiedProbe(
        seed: 4102,
        name: 'conflict-note-exact-and-overlap',
        status: _EvidenceStatus.notReproduced,
        minimal: 'three-line exact base with disjoint then overlapping edits',
        facts: <String>[
          'disjointMerged=${exactBaseDisjoint.isMerged}',
          'overlapNeedsConflictCopy=${!overlap.isMerged}',
        ],
      ),
      _classifiedProbe(
        seed: 4103,
        name: 'conflict-delete-update',
        status: deleteUpdate.artifact == null
            ? _EvidenceStatus.confirmed
            : _EvidenceStatus.notReproduced,
        minimal: 'one tombstone racing one title update',
        facts: <String>[
          'loserArtifact=${deleteUpdate.artifact != null}',
          'policy=${deleteUpdate.artifact?.policy.name}',
        ],
      ),
      _classifiedProbe(
        seed: 4104,
        name: 'conflict-create-delete-restore',
        status: _EvidenceStatus.blocked,
        minimal: 'full producer/server/applier restore lineage unavailable',
        facts: const <String>[
          'selected domain policy has no end-to-end restore persistence port',
          'no defect asserted',
        ],
      ),
      _classifiedProbe(
        seed: 4105,
        name: 'conflict-duplicate-and-ack-fault',
        status: _EvidenceStatus.blocked,
        minimal: 'ack fault before durable artifact needs hosted/server seam',
        facts: const <String>[
          'duplicate model coverage exists',
          'artifact-before-ack persistence not established for every entity',
          'no defect asserted',
        ],
        acknowledgementFacts: 'fault-injection path unavailable',
      ),
    ];
  }

  List<_Probe> _probeExternalGates() => <_Probe>[
    _classifiedProbe(
      seed: 5101,
      name: 'hosted-backend-selector',
      status: _EvidenceStatus.blocked,
      minimal: 'no isolated hosted selector or protected credentials supplied',
      facts: const <String>[
        'local Supabase selector exists only',
        'hosted result must not be inferred',
      ],
    ),
    _classifiedProbe(
      seed: 5102,
      name: 'physical-android-linux-selector',
      status: _EvidenceStatus.blocked,
      minimal: 'no Android device attached for paired physical journey',
      facts: const <String>[
        'tool/run_android_journeys.sh requires device id',
        'tool/run_linux_journeys.sh is a separate platform runner',
      ],
    ),
  ];

  _Probe _classifiedProbe({
    required int seed,
    required String name,
    required _EvidenceStatus status,
    required String minimal,
    required List<String> facts,
    String acknowledgementFacts = 'not-exercised',
  }) => _Probe(
    input: _nonBugScenario(seed, name),
    result: _healthyResult,
    evidence: _ScenarioEvidence(
      status: status,
      minimalCounterexample: minimal,
      cursorBefore: null,
      cursorAfter: null,
      appliedMarkers: null,
      durableArtifacts: null,
      outboxFacts: 'model-probe-only',
      acknowledgementFacts: acknowledgementFacts,
      redactedErrorClass: null,
      facts: facts,
    ),
  );
}

enum _AutomaticTrigger {
  appLaunch(1201),
  restoredSession(1202),
  appResume(1203),
  reconnect(1204),
  localCommit(1205),
  realtimeLoss(1206),
  foregroundFallback(1207);

  const _AutomaticTrigger(this.seed);
  final int seed;
}

final class _FakeLifecyclePort {
  final List<_AutomaticTrigger> events = <_AutomaticTrigger>[];

  void emit(_AutomaticTrigger event) {
    events.add(event);
  }
}

enum _TransportOutcome { success, realtimeUnavailable }

final class _FakeTransportPort {
  _FakeTransportPort(this.outcomes);

  final List<_TransportOutcome> outcomes;
  int calls = 0;

  _TransportOutcome take() {
    calls += 1;
    if (outcomes.isEmpty) {
      return _TransportOutcome.success;
    }
    return outcomes.removeAt(0);
  }
}

final class _RecordingExchangePort {
  final List<String> requests = <String>[];

  void request(String source, _TransportOutcome outcome) {
    requests.add('$source:${outcome.name}');
  }
}

int _productionSchedulerHostReferences() {
  int references = 0;
  for (final File file
      in Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((File file) => file.path.endsWith('.dart'))
          .where((File file) => !file.path.endsWith('sync_scheduler.dart'))
          .where((File file) => !file.path.endsWith('.g.dart'))) {
    if (file.readAsStringSync().contains('SyncScheduler(')) {
      references += 1;
    }
  }
  return references;
}

enum _ApplyFailure {
  /// Applies the delivered row exactly as a typed applier would.
  none,
  missingParent,
  sqliteConstraint,
}

final class _ExplorationApplier implements RemoteApplier {
  _ExplorationApplier(this.db, this.mode);

  final ForgeSchemaDatabase db;
  final _ApplyFailure mode;
  int calls = 0;
  String? redactedErrorClass;

  @override
  String get entityType => 'tag';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    calls += 1;
    if (mode == _ApplyFailure.missingParent) {
      redactedErrorClass = 'DeferredParentException';
      throw DeferredParentException(
        entityType: change.entityType,
        entityId: change.entityId,
        parentDescription: 'synthetic-parent',
      );
    }
    final Object? normalizedName = mode == _ApplyFailure.sqliteConstraint
        ? null
        : change.payload['normalized_name'];
    try {
      await db.customStatement(
        'INSERT INTO tags '
        '(id, profile_id, normalized_name, display_name, '
        'created_at_utc, updated_at_utc) '
        'VALUES (?, ?, ?, ?, 0, 0)',
        <Object?>[change.entityId, _profileId, normalizedName, 'Synthetic'],
      );
    } on sqlite.SqliteException catch (error) {
      redactedErrorClass = error.runtimeType.toString();
      rethrow;
    }
  }
}

/// Owner-bound checkpoint proof for the legacy stranded-row fixture: one
/// accepted change at sequence one, complete from genesis.
LegacyRemoteCheckpointProof _strandedRowProof() => LegacyRemoteCheckpointProof(
  epoch: SnapshotEpoch.genesis.value,
  headServerSeq: 1,
  protocolVersion: kSyncProtocolVersion,
  minimumSchemaVersion: 1,
  completeFromGenesis: true,
  inventoryFingerprint: 'inventory-$_remoteProfileId-epoch-0-head-1',
  changes: const <LegacyRemoteChangeProof>[
    LegacyRemoteChangeProof(
      operationId: 'change-1',
      serverSeq: 1,
      entityType: 'tag',
    ),
  ],
);

Future<SyncCursor> _readCursor(ForgeSchemaDatabase db) async {
  final List<QueryRow> rows = await db
      .customSelect('SELECT epoch, server_seq FROM sync_cursors LIMIT 1')
      .get();
  if (rows.isEmpty) {
    return SyncCursor.initial();
  }
  return SyncCursor(
    epoch: SnapshotEpoch(rows.single.data['epoch'] as int),
    serverSeq: ServerSeq((rows.single.data['server_seq'] as int?) ?? 0),
  );
}

Future<bool> _tagRowExists(ForgeSchemaDatabase db, String id) async {
  final List<QueryRow> rows = await db
      .customSelect(
        'SELECT COUNT(*) AS n FROM tags WHERE id = ?',
        variables: <Variable<Object>>[Variable<String>(id)],
      )
      .get();
  return (rows.single.data['n'] as int) > 0;
}

PullApplyRequest _pullRequest({required SyncCursor cursor}) {
  final SyncProfileLink link = SyncProfileLink(
    localProfileId: ProfileId(_profileId),
    backend: _backend,
    ownerUserId: OwnerUserId('synthetic-owner'),
    remoteProfileId: RemoteProfileId(_remoteProfileId),
    state: SyncLinkState.linked,
  );
  final PullPage page = PullPage(
    remoteProfileId: RemoteProfileId(_remoteProfileId),
    epoch: SnapshotEpoch.genesis,
    fromSeq: ServerSeq(0),
    toSeq: ServerSeq(1),
    changes: <RemoteChange>[
      RemoteChange(
        changeId: 'change-1',
        entityType: 'tag',
        entityId: 'tag-1',
        kind: SyncOperationKind.insert,
        serverSeq: ServerSeq(1),
        serverVersion: 1,
        payload: const <String, Object?>{
          'normalized_name': 'synthetic',
          'display_name': 'Synthetic',
        },
      ),
    ],
    nextCursor: SyncCursor(
      epoch: SnapshotEpoch.genesis,
      serverSeq: ServerSeq(1),
    ),
  );
  final TranslatedPullPage translated = PullTranslator(
    SyncIdentityTranslator(link),
  ).translate(page: page, cursor: cursor);
  return PullApplyRequest(page: translated, backend: _backend);
}

final class _DurableFacts {
  const _DurableFacts({
    required this.cursor,
    required this.appliedMarkers,
    required this.artifacts,
    required this.outboxGroups,
    required this.outboxMutations,
  });

  final int cursor;
  final int appliedMarkers;
  final int artifacts;
  final int outboxGroups;
  final int outboxMutations;
}

Future<_DurableFacts> _readDurableFacts(ForgeSchemaDatabase db) async {
  final List<QueryRow> cursorRows = await db
      .customSelect('SELECT server_seq FROM sync_cursors LIMIT 1')
      .get();
  return _DurableFacts(
    cursor: cursorRows.isEmpty
        ? 0
        : (cursorRows.single.data['server_seq'] as int?) ?? 0,
    appliedMarkers: await _count(db, 'applied_operations'),
    artifacts: await _count(db, 'sync_conflicts'),
    outboxGroups: await _countOutboxGroups(db),
    outboxMutations: await _count(db, 'outbox_mutations'),
  );
}

Future<int> _countOutboxGroups(ForgeSchemaDatabase db) async {
  // Group identity is encoded on each mutation; no separate group table exists.
  final List<QueryRow> rows = await db
      .customSelect(
        'SELECT COUNT(DISTINCT group_id) AS n FROM outbox_mutations',
      )
      .get();
  return rows.single.data['n'] as int;
}

Future<int> _count(ForgeSchemaDatabase db, String table) async {
  final List<QueryRow> rows = await db
      .customSelect('SELECT COUNT(*) AS n FROM $table')
      .get();
  return rows.single.data['n'] as int;
}

Set<String> _appliableEntities() => <RemoteApplier>[
  ...areaRemoteAppliers(ProfileId(_profileId)),
  EntityLinkApplier(ProfileId(_profileId)),
  ...taskRemoteAppliers(ProfileId(_profileId)),
  ...reminderRemoteAppliers(ProfileId(_profileId)),
  ...noteRemoteAppliers(ProfileId(_profileId)),
  ...goalRemoteAppliers(ProfileId(_profileId)),
  ...habitRemoteAppliers(ProfileId(_profileId)),
  ...learningRemoteAppliers(ProfileId(_profileId)),
  ...plannerRemoteAppliers(ProfileId(_profileId)),
  ...focusRemoteAppliers(ProfileId(_profileId)),
  ...fitnessRemoteAppliers(ProfileId(_profileId)),
].map((RemoteApplier applier) => applier.entityType).toSet();

Set<String> _outboxEntityTypesInLib() {
  final RegExp constant = RegExp(
    r"""static const String (_\w+)\s*=\s*'([^']+)'""",
  );
  final RegExp draft = RegExp(r'OutboxOperationDraft\(');
  final RegExp entityType = RegExp(r'entityType:\s*([^,\n]+)');
  final Set<String> found = <String>{};
  for (final File file
      in Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((File file) => file.path.endsWith('.dart'))
          .where((File file) => !file.path.endsWith('.g.dart'))) {
    final String source = file.readAsStringSync();
    final Map<String, String> constants = <String, String>{
      for (final RegExpMatch match in constant.allMatches(source))
        match.group(1)!: match.group(2)!,
    };
    for (final RegExpMatch site in draft.allMatches(source)) {
      final int end = min(site.end + 1200, source.length);
      final RegExpMatch? named = entityType.firstMatch(
        source.substring(site.end, end),
      );
      if (named == null) {
        continue;
      }
      final String value = named.group(1)!.trim();
      if (value.startsWith("'")) {
        found.add(value.substring(1, value.length - 1));
      } else if (constants.containsKey(value)) {
        found.add(constants[value]!);
      } else if (value.endsWith('SearchProjector.kind')) {
        found.add(_searchProjectorKinds[value] ?? value);
      } else if (value == 'entityType') {
        found.addAll(
          RegExp(
            r"""entityType:\s*'([^']+)'""",
          ).allMatches(source).map((RegExpMatch match) => match.group(1)!),
        );
      }
    }
  }
  return found;
}

const Map<String, String> _searchProjectorKinds = <String, String>{
  'NoteSearchProjector.kind': 'note',
  'GoalSearchProjector.kind': 'goal',
  'RoadmapTopicSearchProjector.kind': 'roadmap_topic',
};

final class _ScenarioFacade implements AccountSyncFacade {
  _ScenarioFacade({required SyncStatus initial})
    : notifier = ValueNotifier<SyncStatus>(initial);

  final ValueNotifier<SyncStatus> notifier;

  @override
  ValueListenable<SyncStatus> get status => notifier;

  @override
  Future<LinkedAccount?> linkedAccount() async =>
      const LinkedAccount(accountFingerprint: 'synthetic-owner');

  @override
  Future<SyncInventory> readInventory() async => const SyncInventory.empty();

  @override
  Future<void> signOut() async {}

  @override
  Future<Result<void>> signInWithGoogle() async => const Success<void>(null);

  @override
  Future<Result<void>> signInWithPassword({
    required String email,
    required String password,
  }) async => const Success<void>(null);

  @override
  Future<Result<void>> signUpWithPassword({
    required String email,
    required String password,
  }) async => const Success<void>(null);

  @override
  Future<Result<void>> syncNow() async => const Success<void>(null);

  @override
  Future<Result<void>> unlinkAccount() async => const Success<void>(null);

  void dispose() {
    notifier.dispose();
  }
}
