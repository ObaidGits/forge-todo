// The physical Android-plus-Linux same-account sync journey (spec task 3.19;
// executed by task 5.2).
//
// Two physical application instances — one Android, one Linux desktop — sign in
// to ONE synthetic account against one isolated hosted backend and then let the
// app converge on its own. Nothing here taps "Sync now": the whole point of the
// journey is that same-account convergence happens automatically while the app
// is foregrounded (bugfix clauses 2.3, 2.4, 2.14, 3.7).
//
// ## How two devices coordinate without talking to each other
//
// They do not exchange anything out of band. Both invocations are given the same
// `FORGE_PHYSICAL_JOURNEY_RUN` id, which deterministically derives the shared
// synthetic account address and every synthetic record title
// (`physicalJourneyEmail`, `physicalJourneyTitle`). Each side then rendezvouses
// by *waiting for the other side's record to arrive through sync* — which is
// simultaneously the coordination mechanism and the thing under test.
//
// ## Why it is one file
//
// `flutter test integration_test/ -d linux` fails to attach after the first
// file, so the Linux desktop takes exactly one integration file per invocation.
// The journey is therefore a single file with a single `testWidgets`, and
// `tool/run_physical_sync_journey.sh` invokes it alone on each platform.
//
// ## What it never does
//
// It never uses real accounts, real content, or real credentials; it never
// prints an address, a key, a token, a payload, an origin, or an external path.
// Every emitted string goes through the same scanner the hosted gate uses
// (`SensitiveValueScanner`), and the emitted evidence result is the machine-
// readable artifact task 3.20's report consumes.
//
// Unselected on this host, it records an explicit **Blocked** physical evidence
// result and skips. It never infers a device result.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart' as core;
import 'package:forge/features/sync/application/account_sync_facade.dart';
import 'package:forge/features/sync/domain/sync_state.dart';
import 'package:forge/features/sync/presentation/sync_providers.dart';
import 'package:forge/features/tasks/application/task_command_service.dart';
import 'package:forge/features/tasks/application/task_commands.dart';
import 'package:forge/features/tasks/application/task_query_service.dart';
import 'package:forge/features/tasks/application/task_views.dart';
import 'package:forge/features/tasks/presentation/task_providers.dart';
import 'package:forge/main.dart' as app;
import 'package:go_router/go_router.dart';
import 'package:integration_test/integration_test.dart';

import '../../test/sync/e2e/physical_device_journey_gate.dart';
import '../../test/sync/e2e/supabase_gate_shared.dart';
import '../support/app_boot.dart';

/// The declared configuration, read from `--dart-define` values.
///
/// `String.fromEnvironment` needs a const name, so the defines are enumerated
/// here rather than looked up dynamically. `Platform.environment` is deliberately
/// NOT used: on a phone that is the device's environment, not the operator's.
Map<String, String> _declaredConfiguration() => <String, String>{
  kPhysicalJourneySelectorVariable: const String.fromEnvironment(
    'FORGE_PHYSICAL_SYNC_JOURNEY',
  ),
  kPhysicalJourneyRoleVariable: const String.fromEnvironment(
    'FORGE_PHYSICAL_JOURNEY_ROLE',
  ),
  kPhysicalJourneyRunVariable: const String.fromEnvironment(
    'FORGE_PHYSICAL_JOURNEY_RUN',
  ),
  kPhysicalJourneyIsolatedVariable: const String.fromEnvironment(
    'FORGE_PHYSICAL_JOURNEY_ISOLATED',
  ),
  kPhysicalJourneyBackendUrlVariable: const String.fromEnvironment(
    'FORGE_SUPABASE_URL',
  ),
  kPhysicalJourneyBackendKeyVariable: const String.fromEnvironment(
    'FORGE_SUPABASE_ANON_KEY',
  ),
  kPhysicalJourneyOfflineWindowVariable: const String.fromEnvironment(
    'FORGE_PHYSICAL_JOURNEY_OFFLINE_WINDOW',
  ),
};

/// How long one convergence wait may take before the leg is a failure.
///
/// Generous rather than tight: clause 2.4 promises visibility within 30 seconds
/// of a foreground fallback, and a physical phone on a real network needs room
/// around that without turning a slow network into a false defect.
const Duration _convergenceBudget = Duration(seconds: 90);

/// How long the reconnect leg holds its offline window open.
const Duration _offlineWindow = Duration(seconds: 25);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final Map<String, String> declared = _declaredConfiguration();

  if (!physicalJourneySelected(declared)) {
    group('the physical Android-plus-Linux same-account journey', () {
      testWidgets(
        'records an explicit Blocked physical evidence result instead of a '
        'silent skip, and promotes nothing',
        (WidgetTester tester) async {
          final Map<String, Object?> evidence = physicalJourneyBlockedEvidence(
            reason: PhysicalJourneyBlockedReason.selectorAbsent,
            platform: defaultTargetPlatform.name,
          );
          _emit(evidence);
          await writePhysicalJourneyEvidence(evidence);
          expect(evidence['evidenceStatus'], 'Blocked');
          expect(evidence['executed'], isFalse);
          expect(evidence['executionSpecTask'], '5.2');
          expect(evidence['productionReadyClaimPermitted'], isFalse);
          skipUnselectedPhysicalJourney();
        },
      );
    });
    return;
  }

  testWidgets(
    'one synthetic account converges automatically across two physical '
    'devices, and a different account mutates nothing',
    (WidgetTester tester) async {
      final Stopwatch total = Stopwatch()..start();
      final PhysicalJourneyConfig config;
      try {
        config = resolvePhysicalJourneyConfig(declared);
      } on PhysicalJourneyGateFailure catch (failure) {
        final Map<String, Object?> evidence = physicalJourneyBlockedEvidence(
          reason: PhysicalJourneyBlockedReason.configurationRefused,
          platform: defaultTargetPlatform.name,
          detail: failure.message,
        );
        _emit(evidence);
        await writePhysicalJourneyEvidence(evidence);
        fail('the selected physical journey cannot run: ${failure.message}');
      }

      final _Journey journey = _Journey(tester: tester, config: config);
      try {
        await journey.run();
      } finally {
        total.stop();
        final Map<String, Object?> evidence = journey.evidence(
          totalElapsedMillis: total.elapsedMilliseconds,
        );
        final List<String> leaks = physicalJourneyEvidenceLeaks(
          evidence: evidence,
          secrets: journey.forbiddenValues,
        );
        _emit(evidence);
        await writePhysicalJourneyEvidence(evidence);
        expect(
          leaks,
          isEmpty,
          reason: 'the physical evidence result leaked a protected value',
        );
        expect(
          evidence['evidenceStatus'],
          'Confirmed',
          reason:
              'the physical gate is satisfied only when every leg passed; '
              'legs: ${evidence['legs']}',
        );
      }
    },
    // A real phone, a real network, and an offline window: minutes, not seconds.
    timeout: const Timeout(Duration(minutes: 25)),
  );
}

void _emit(Map<String, Object?> evidence) =>
    debugPrint(renderPhysicalJourneyEvidenceBlock(evidence));

/// The journey, as a sequence of independently recorded legs.
///
/// Each leg is recorded rather than allowed to abort the run, so one failure
/// still produces a complete result for every other leg. The overall pass/fail
/// decision is made once, at the end, from the derived evidence status.
final class _Journey {
  _Journey({required this.tester, required this.config});

  final WidgetTester tester;
  final PhysicalJourneyConfig config;

  final List<PhysicalJourneyLegResult> _legs = <PhysicalJourneyLegResult>[];

  /// The legs whose passes are what "converged automatically" means. Nothing in
  /// this file ever calls `syncNow` or taps the manual-retry control, so a pass
  /// on each of these is a pass without "Sync now" (clauses 2.14, 3.7).
  static const Set<PhysicalJourneyLeg> _automaticLegs = <PhysicalJourneyLeg>{
    PhysicalJourneyLeg.create,
    PhysicalJourneyLeg.automaticForegroundConvergence,
    PhysicalJourneyLeg.edit,
    PhysicalJourneyLeg.delete,
    PhysicalJourneyLeg.restore,
  };

  ProviderContainer? _container;
  String? _raceWinningTitle;
  String? _osVersion;

  String get _role => config.role.wire;

  String get _peerRole => config.role.other.wire;

  /// Every value that must never appear in emitted output.
  Map<String, String> get forbiddenValues => <String, String>{
    'the synthetic account address': config.accountEmail,
    'the second synthetic account address': config.otherAccountEmail,
    'the synthetic account password': kSyntheticGatePassword,
    'the backend origin host': config.backendOrigin.host,
    'the publishable key': config.anonKey,
    for (final String slot in _titleSlots)
      'the synthetic title for $slot': _title(slot),
  };

  List<String> get _titleSlots => <String>[
    'ready-$_role',
    'ready-$_peerRole',
    'delete-$_role',
    'delete-$_peerRole',
    'race',
    'race-ready-$_peerRole',
    'offline-$_role',
  ];

  String _title(String slot) =>
      physicalJourneyTitle(runId: config.runId, slot: slot);

  Map<String, Object?> evidence({required int totalElapsedMillis}) =>
      physicalJourneyEvidence(
        platform: defaultTargetPlatform.name,
        osVersion: _osVersion ?? 'unknown',
        appBuildMode: kDebugMode ? 'debug' : 'release',
        backendLabel: config.redactedBackendLabel,
        role: config.role,
        runId: config.runId,
        legs: _legs,
        totalElapsedMillis: totalElapsedMillis,
      );

  Future<void> run() async {
    await app.main();
    final LandingSurface landed = await pumpUntilLanded(tester);
    expect(
      landed,
      isNot(LandingSurface.neither),
      reason:
          'the app reached neither Today nor onboarding, so nothing below can '
          'mean anything',
    );
    if (landed == LandingSurface.onboarding) {
      // `flutter test -d <device>` reinstalls the package every run, so every
      // physical run is a first run. Continue offline: sign-in is exercised
      // deliberately below, through the account surface, not through onboarding.
      await tester.tap(
        find.byKey(const ValueKey<String>('onboarding-continue-offline')),
      );
      await _pumpFor(const Duration(seconds: 2));
    }
    _osVersion = _readOsVersion();

    await _leg(PhysicalJourneyLeg.link, _link);
    await _leg(
      PhysicalJourneyLeg.noProfileOrMergeDecision,
      _assertNoProfileOrMergeDecision,
    );
    await _leg(PhysicalJourneyLeg.plainLanguageStatus, _assertPlainLanguage);
    await _leg(PhysicalJourneyLeg.create, _create);
    await _leg(
      PhysicalJourneyLeg.automaticForegroundConvergence,
      _awaitPeerCreate,
    );
    await _leg(PhysicalJourneyLeg.edit, _edit);
    await _leg(PhysicalJourneyLeg.delete, _delete);
    await _leg(PhysicalJourneyLeg.restore, _restore);
    await _leg(PhysicalJourneyLeg.sameFieldRace, _sameFieldRace);
    await _leg(PhysicalJourneyLeg.losingValueRecovery, _losingValueRecovery);
    await _leg(PhysicalJourneyLeg.reconnect, _reconnect);
    await _leg(PhysicalJourneyLeg.restart, _restart);
    await _leg(PhysicalJourneyLeg.noRoutineManualSync, _assertNoManualSync);
    await _leg(
      PhysicalJourneyLeg.differentAccountZeroMutation,
      _differentAccountZeroMutation,
    );
    await _leg(
      PhysicalJourneyLeg.unreadableGuardZeroMutation,
      _unreadableGuardZeroMutation,
    );
    await _leg(PhysicalJourneyLeg.accessibility, _accessibility);
  }

  /// Runs one leg, recording its outcome instead of aborting the journey.
  ///
  /// [body] returns the publishable detail for a pass, or throws
  /// [_LegBlocked] when this host genuinely cannot execute it.
  Future<void> _leg(
    PhysicalJourneyLeg leg,
    Future<String> Function() body,
  ) async {
    final Stopwatch watch = Stopwatch()..start();
    try {
      final String detail = await body();
      watch.stop();
      _legs.add(
        PhysicalJourneyLegResult.passed(
          leg,
          elapsedMillis: watch.elapsedMilliseconds,
          detail: detail,
        ),
      );
    } on _LegBlocked catch (blocked) {
      watch.stop();
      _legs.add(
        PhysicalJourneyLegResult.blocked(
          leg,
          detail: blocked.reason,
          elapsedMillis: watch.elapsedMilliseconds,
        ),
      );
    } on Object catch (error) {
      watch.stop();
      _legs.add(
        PhysicalJourneyLegResult.failed(
          leg,
          elapsedMillis: watch.elapsedMilliseconds,
          detail: _redactFailure(error),
        ),
      );
    }
  }

  // --- legs -----------------------------------------------------------------

  Future<String> _link() async {
    final AccountSyncFacade facade = _facade();
    // Sign-up first, because on a fresh run the shared account may not exist
    // yet; whichever device loses that race signs in instead. Both paths end in
    // the same account, which is the property under test.
    final Result<void> created = await facade.signUpWithPassword(
      email: config.accountEmail,
      password: kSyntheticGatePassword,
    );
    if (created is! Success<void>) {
      final Result<void> signedIn = await facade.signInWithPassword(
        email: config.accountEmail,
        password: kSyntheticGatePassword,
      );
      if (signedIn is! Success<void>) {
        throw StateError(
          'neither sign-up nor sign-in reached the shared synthetic account',
        );
      }
    }
    final bool linked = await _await(
      () async => facade.status.value.linkState.canExchange,
    );
    expect(linked, isTrue, reason: 'the device never reached a linked state');
    final LinkedAccount? account = await facade.linkedAccount();
    expect(account, isNotNull, reason: 'no durable account link was written');
    return 'linked as $_role; link state '
        '${facade.status.value.linkState.name}';
  }

  Future<String> _assertNoProfileOrMergeDecision() async {
    await _openAccountSync();
    // The exact copy clause 1.1/1.2 named. A normal same-account flow must
    // never offer either of these, and must not explain a backend concept at
    // all (clauses 2.1, 2.14).
    for (final String forbidden in const <String>[
      'Create remote profile',
      'Merge into existing profile',
      'remote profile',
      'Replace local',
      'Upload first',
    ]) {
      expect(
        find.textContaining(forbidden, findRichText: true),
        findsNothing,
        reason: 'a same-account flow offered "$forbidden"',
      );
    }
    return 'no remote-profile or generic-merge choice was offered on the '
        'account surface';
  }

  Future<String> _assertPlainLanguage() async {
    await _openAccountSync();
    final SyncStatus status = _facade().status.value;
    expect(
      status.linkState.canExchange,
      isTrue,
      reason: 'the plain-language states only apply to a linked account',
    );
    expect(
      status.convergenceState,
      isNotNull,
      reason: 'a linked account exposed none of the five plain-language states',
    );
    // Jargon and raw diagnostic codes may live in an expandable diagnostics
    // view, never in the headline status (clauses 1.14, 2.7).
    final String headline = _statusHeadline();
    for (final String jargon in const <String>[
      'Supabase',
      'RLS',
      'service_role',
      'profile_id',
      'sync.pull',
      'sync.local_store',
    ]) {
      expect(
        headline,
        isNot(contains(jargon)),
        reason: 'the headline status exposed "$jargon"',
      );
    }
    return 'headline status is plain language; convergence state '
        '${status.convergenceState!.name}';
  }

  Future<String> _create() async {
    final String id = await _createTask(_title('ready-$_role'));
    expect(id, isNotEmpty);
    await _createTask(_title('delete-$_role'));
    final bool converged = await _await(_isUpToDate);
    expect(
      converged,
      isTrue,
      reason: 'locally created work never reached a converged state',
    );
    return 'two synthetic records created and acknowledged with no manual sync';
  }

  Future<String> _awaitPeerCreate() async {
    final bool arrived = await _await(
      () async => _hasLiveTitle(_title('ready-$_peerRole')),
    );
    expect(
      arrived,
      isTrue,
      reason:
          'the peer\u2019s record never arrived automatically while this device '
          'was foregrounded',
    );
    return 'the peer\u2019s record arrived automatically while foregrounded';
  }

  Future<String> _edit() async {
    final String? id = await _idOfLiveTitle(_title('ready-$_role'));
    expect(id, isNotNull);
    final String edited = '${_title('ready-$_role')} edited';
    await _updateTitle(id!, edited);
    final bool peerEdited = await _await(
      () async => _hasLiveTitle('${_title('ready-$_peerRole')} edited'),
    );
    expect(
      peerEdited,
      isTrue,
      reason: 'the peer\u2019s edit never converged automatically',
    );
    return 'an edited scalar field converged in both directions';
  }

  Future<String> _delete() async {
    final String? id = await _idOfLiveTitle(_title('delete-$_role'));
    expect(id, isNotNull);
    final core.Result<CommittedCommandResult> deleted = await _actions()
        .softDelete(id!);
    expect(deleted, isA<core.Success<CommittedCommandResult>>());
    final bool peerDeleted = await _await(() async {
      final bool live = await _hasLiveTitle(_title('delete-$_peerRole'));
      final bool inTrash = await _hasTitle(
        _title('delete-$_peerRole'),
        TaskListView.trash,
      );
      return !live && inTrash;
    });
    expect(
      peerDeleted,
      isTrue,
      reason:
          'the peer\u2019s delete never converged as a recoverable tombstone',
    );
    return 'a delete converged and remained a recoverable tombstone';
  }

  Future<String> _restore() async {
    final String? id = await _idOfTitle(
      _title('delete-$_role'),
      TaskListView.trash,
    );
    expect(id, isNotNull, reason: 'the deleted record is not in local trash');
    final core.Result<CommittedCommandResult> restored = await _actions()
        .restore(id!);
    expect(restored, isA<core.Success<CommittedCommandResult>>());
    final bool peerRestored = await _await(
      () async => _hasLiveTitle(_title('delete-$_peerRole')),
    );
    expect(
      peerRestored,
      isTrue,
      reason: 'the peer\u2019s explicit valid restore never converged',
    );
    return 'an explicit valid restore converged without resurrecting anything '
        'else';
  }

  Future<String> _sameFieldRace() async {
    // The primary authors the contested record; the peer waits for it. Only one
    // record exists, so both devices really do write the same scalar field.
    if (config.role == PhysicalJourneyRole.primary) {
      await _createTask(_title('race'));
    }
    final bool present = await _await(
      () async => _hasLiveTitle(_title('race')),
    );
    expect(present, isTrue, reason: 'the contested record never converged');

    // Rendezvous: the peer announces readiness through sync, the primary waits
    // for that announcement, and both then write immediately. The overlap is
    // approximate by nature — a physical race cannot be scheduled — so the
    // assertion below is about the outcome, not about the timing.
    if (config.role == PhysicalJourneyRole.peer) {
      await _createTask(_title('race-ready-$_role'));
    } else {
      final bool ready = await _await(
        () async => _hasLiveTitle(_title('race-ready-$_peerRole')),
      );
      expect(ready, isTrue, reason: 'the peer never announced race readiness');
    }

    final String mine = '${_title('race')} $_role';
    final String? id = await _idOfLiveTitle(_title('race'));
    expect(id, isNotNull);
    await _updateTitle(id!, mine);

    final bool settled = await _await(_isUpToDate);
    expect(settled, isTrue, reason: 'the race never reached quiescence');
    final List<TaskSummary> live = await _list(TaskListView.inbox);
    final Iterable<TaskSummary> contested = live.where(
      (TaskSummary task) => task.id == id,
    );
    expect(contested, isNotEmpty, reason: 'the contested record disappeared');
    _raceWinningTitle = contested.first.title;
    final Set<String> candidates = <String>{
      '${_title('race')} primary',
      '${_title('race')} peer',
    };
    expect(
      candidates.contains(_raceWinningTitle),
      isTrue,
      reason:
          'the contested field settled on a value neither device wrote, which '
          'is a merge defect rather than a race outcome',
    );
    final String winner = _raceWinningTitle == mine
        ? 'this device'
        : 'the peer';
    return 'both devices wrote the same scalar field; it settled on '
        '$winner\u2019s value';
  }

  Future<String> _losingValueRecovery() async {
    final SyncStatus status = _facade().status.value;
    final bool iLost = _raceWinningTitle != '${_title('race')} $_role';
    if (!iLost) {
      // The winner's value was never at risk. The losing side is the one that
      // must retain an artifact, and it asserts that on its own evidence.
      return 'this device won the race, so the peer\u2019s artifact carries the '
          'losing value; conflict artifacts open here: '
          '${status.openConflictCount}';
    }
    expect(
      status.openConflictCount +
          status.durableFacts.openUserResolvableConflictCount,
      greaterThan(0),
      reason:
          'this device lost the race and retained no durable conflict '
          'artifact, so a meaningful value was discarded',
    );
    return 'the losing value is retained in a durable conflict artifact';
  }

  Future<String> _reconnect() async {
    if (!config.offlineWindowGranted) {
      throw _LegBlocked(
        'no runner promised to drop connectivity: pass '
        '$kPhysicalJourneyOfflineWindowVariable=1 from a runner that toggles '
        'the radio while the offline window is open. Nothing here may simulate '
        'an outage, because a simulated outage is not physical evidence.',
      );
    }
    debugPrint(
      '$kPhysicalJourneyOfflineOpenMarker ${_offlineWindow.inSeconds}',
    );
    await _pumpFor(const Duration(seconds: 5));
    await _createTask(_title('offline-$_role'));
    await _pumpFor(_offlineWindow);
    final SyncStatus offline = _facade().status.value;
    debugPrint(kPhysicalJourneyOfflineCloseMarker);
    final bool recovered = await _await(_isUpToDate);
    expect(
      recovered,
      isTrue,
      reason:
          'work queued during the outage never converged after connectivity '
          'returned',
    );
    return 'queued work converged after reconnect with no manual sync; state '
        'during the window: ${offline.convergenceState?.name ?? 'unlinked'}';
  }

  Future<String> _restart() async {
    final String survivor = _title('ready-$_peerRole');
    await tester.restartAndRestore();
    final LandingSurface landed = await pumpUntilLanded(tester);
    expect(
      landed,
      isNot(LandingSurface.neither),
      reason: 'the app did not come back up after a restart',
    );
    // The container is rebuilt by the restart, so every provider read below has
    // to go through the new element tree.
    _container = null;
    final bool survived = await _await(
      () async =>
          await _hasLiveTitle(survivor) ||
          await _hasLiveTitle('$survivor edited'),
    );
    expect(survived, isTrue, reason: 'local data did not survive the restart');
    final bool resumed = await _await(_isUpToDate);
    expect(
      resumed,
      isTrue,
      reason: 'convergence did not resume automatically after the restart',
    );
    return 'local data survived a restart and convergence resumed with no '
        'manual sync';
  }

  Future<String> _assertNoManualSync() async {
    // Nothing in this file calls `syncNow` or taps `account-sync-now`, so the
    // question is whether the automatic legs actually passed on that basis.
    final Set<PhysicalJourneyLeg> automaticPasses = <PhysicalJourneyLeg>{
      for (final PhysicalJourneyLegResult result in _legs)
        if (result.status == PhysicalJourneyLegStatus.passed &&
            _automaticLegs.contains(result.leg))
          result.leg,
    };
    expect(
      automaticPasses,
      _automaticLegs,
      reason:
          'convergence without "Sync now" is only established by the automatic '
          'legs passing; missing: '
          '${_automaticLegs.difference(automaticPasses).map((PhysicalJourneyLeg leg) => leg.wire)}',
    );
    // Clause 3.7 keeps the manual retry as a discoverable diagnostic. What must
    // not exist is a *need* for it, and a converged account offers none.
    expect(
      _facade().status.value.canRetry,
      isFalse,
      reason:
          'the account still had work a manual retry would be needed for, so '
          'automatic convergence did not finish',
    );
    return 'every automatic leg passed with no call to manual sync, and a '
        'converged account needs no retry';
  }

  Future<String> _differentAccountZeroMutation() async {
    final AccountSyncFacade facade = _facade();
    final int liveBefore = (await _list(TaskListView.inbox)).length;
    final int? successBefore = facade.status.value.lastSuccessAtUtcMicros;
    await facade.signOut();
    await _pumpFor(const Duration(seconds: 2));
    // A second synthetic account, which has never linked this device. It must
    // fail closed before any exchange (clauses 2.14, 3.5).
    final Result<void> other = await facade.signUpWithPassword(
      email: config.otherAccountEmail,
      password: kSyntheticGatePassword,
    );
    if (other is! Success<void>) {
      await facade.signInWithPassword(
        email: config.otherAccountEmail,
        password: kSyntheticGatePassword,
      );
    }
    await _pumpFor(const Duration(seconds: 10));
    final SyncStatus status = facade.status.value;
    expect(
      status.linkState.canExchange,
      isFalse,
      reason:
          'a different account was allowed to exchange data on a device linked '
          'to another account',
    );
    expect(
      (await _list(TaskListView.inbox)).length,
      liveBefore,
      reason: 'local data changed while a different account was signed in',
    );
    expect(
      status.lastSuccessAtUtcMicros,
      successBefore,
      reason: 'a different account recorded an exchange success',
    );
    return 'a different account failed closed with zero push/pull mutation and '
        'local data intact (state ${status.linkState.name})';
  }

  Future<String> _unreadableGuardZeroMutation() async {
    // The durable account guard lives in the OS secret store. Whether it can be
    // made unreadable is a property of the host, not of the app: on a desktop
    // with a locked keyring it already is, and on a phone with a working
    // keystore nothing inside the process may corrupt it — doing so would be
    // planting a defect rather than observing one.
    final AccountSyncFacade facade = _facade();
    final String? code = facade.status.value.currentErrorCode;
    if (code != 'sync.auth.account_guard_unreadable') {
      throw _LegBlocked(
        'this host can read its durable account guard, so the unreadable-guard '
        'path cannot be induced without planting a defect. It is covered '
        'hermetically by the account-guard fail-closed tests; a physical '
        'observation needs a host whose secret store is genuinely unavailable.',
      );
    }
    expect(
      facade.status.value.linkState.canExchange,
      isFalse,
      reason: 'an unreadable guard still allowed an exchange',
    );
    expect(
      (await _list(TaskListView.inbox)),
      isNotEmpty,
      reason: 'local data was lost when the guard could not be read',
    );
    return 'an unreadable guard failed closed with zero push/pull mutation and '
        'local data intact';
  }

  Future<String> _accessibility() async {
    await _openAccountSync();
    final SemanticsHandle handle = tester.ensureSemantics();
    addTearDown(handle.dispose);
    final Finder status = find.byKey(const Key('account-sync-status'));
    expect(status, findsOneWidget);
    expect(
      tester.getSemantics(status).label,
      isNotEmpty,
      reason: 'the linked status carries no semantic label',
    );

    // Keyboard reach: the surface must be traversable without a pointer.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await _pumpFor(const Duration(milliseconds: 500));
    expect(
      FocusManager.instance.primaryFocus,
      isNotNull,
      reason: 'nothing took focus from the keyboard',
    );

    // 200% text, high contrast, and reduced motion, one at a time, each pumped
    // and inspected for a layout exception.
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _pumpFor(const Duration(seconds: 1));
    expect(
      tester.takeException(),
      isNull,
      reason: 'the account surface overflowed at 200% text',
    );
    expect(status, findsOneWidget);

    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(
          highContrast: true,
          disableAnimations: true,
          reduceMotion: true,
        );
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await _pumpFor(const Duration(seconds: 1));
    expect(
      tester.takeException(),
      isNull,
      reason:
          'the account surface failed under high contrast and reduced motion',
    );
    expect(status, findsOneWidget);
    // Reduced motion removes the spinner's rotation rather than the status.
    expect(find.byKey(const Key('account-sync-spinner')), findsNothing);
    return 'semantics, keyboard reach, 200% text, high contrast, and reduced '
        'motion all hold on the linked account surface';
  }

  // --- app-facing helpers ---------------------------------------------------

  ProviderContainer _readContainer() {
    final ProviderContainer? existing = _container;
    if (existing != null) {
      return existing;
    }
    final ProviderContainer resolved = ProviderScope.containerOf(
      tester.element(find.byType(Navigator).first),
    );
    _container = resolved;
    return resolved;
  }

  AccountSyncFacade _facade() {
    final AccountSyncFacade? facade = _readContainer().read(
      supabaseSyncServiceProvider,
    );
    if (facade == null) {
      throw StateError(
        'this build has no sync wired, so no exchange could occur: pass '
        '$kPhysicalJourneyBackendUrlVariable and '
        '$kPhysicalJourneyBackendKeyVariable as dart-defines',
      );
    }
    return facade;
  }

  TaskActionsController _actions() =>
      _readContainer().read(taskActionsProvider.notifier);

  Future<String> _createTask(String title) async {
    final ProviderContainer container = _readContainer();
    final TaskCommandService? commands = container.read(
      tasksCommandServiceProvider,
    );
    final ProfileId? profile = container.read(tasksProfileProvider);
    final LifeAreaId? area = container.read(tasksDefaultAreaProvider);
    if (commands == null || profile == null || area == null) {
      throw StateError('the task command surface is not wired on this host');
    }
    final core.Result<CommittedCommandResult> result = await commands.create(
      commandId: container.read(tasksCommandIdFactoryProvider)(),
      profileId: profile,
      input: CreateTaskInput(lifeAreaId: area, title: title),
    );
    expect(result, isA<core.Success<CommittedCommandResult>>());
    final String? id = await _idOfLiveTitle(title);
    expect(id, isNotNull, reason: 'the created record is not readable locally');
    return id!;
  }

  Future<void> _updateTitle(String id, String title) async {
    final ProviderContainer container = _readContainer();
    final TaskCommandService? commands = container.read(
      tasksCommandServiceProvider,
    );
    final ProfileId? profile = container.read(tasksProfileProvider);
    if (commands == null || profile == null) {
      throw StateError('the task command surface is not wired on this host');
    }
    final core.Result<CommittedCommandResult> result = await commands.update(
      commandId: container.read(tasksCommandIdFactoryProvider)(),
      profileId: profile,
      taskId: TaskId(id),
      input: UpdateTaskInput(title: title),
    );
    expect(result, isA<core.Success<CommittedCommandResult>>());
  }

  Future<List<TaskSummary>> _list(TaskListView view) async {
    final ProviderContainer container = _readContainer();
    final TaskQueryService? query = container.read(tasksQueryServiceProvider);
    final ProfileId? profile = container.read(tasksProfileProvider);
    if (query == null || profile == null) {
      throw StateError('the task query surface is not wired on this host');
    }
    return query.list(profileId: profile, view: view);
  }

  Future<bool> _hasTitle(String title, TaskListView view) async {
    final List<TaskSummary> tasks = await _list(view);
    return tasks.any((TaskSummary task) => task.title == title);
  }

  Future<bool> _hasLiveTitle(String title) =>
      _hasTitle(title, TaskListView.inbox);

  Future<String?> _idOfTitle(String title, TaskListView view) async {
    final List<TaskSummary> tasks = await _list(view);
    for (final TaskSummary task in tasks) {
      if (task.title == title) {
        return task.id;
      }
    }
    return null;
  }

  Future<String?> _idOfLiveTitle(String title) =>
      _idOfTitle(title, TaskListView.inbox);

  Future<bool> _isUpToDate() async =>
      _facade().status.value.convergenceState == SyncConvergenceState.upToDate;

  String _statusHeadline() {
    final Finder headline = find.byKey(const Key('account-sync-status'));
    expect(headline, findsOneWidget);
    return tester.widget<Text>(headline).data ?? '';
  }

  /// Opens the account surface through the real router.
  Future<void> _openAccountSync() async {
    if (find.byKey(const Key('account-sync-status')).evaluate().isNotEmpty) {
      return;
    }
    GoRouter.of(
      tester.element(find.byType(Navigator).first),
    ).go('/account-sync');
    await _pumpFor(const Duration(seconds: 3));
  }

  /// The host OS version. Publishable and worth recording: it distinguishes an
  /// OEM Android from a stock one, which is exactly what explains a
  /// foreground-limit result rather than an app defect.
  String _readOsVersion() => Platform.operatingSystemVersion;

  /// Pumps until [predicate] holds or [budget] elapses.
  ///
  /// `pumpAndSettle` is unusable here for the reason documented on
  /// [pumpUntilLanded]: the live app always has work in flight.
  Future<bool> _await(
    Future<bool> Function() predicate, {
    Duration budget = _convergenceBudget,
    Duration step = const Duration(milliseconds: 500),
  }) async {
    final int slices = budget.inMicroseconds ~/ step.inMicroseconds;
    for (int i = 0; i < slices; i += 1) {
      if (await predicate()) {
        return true;
      }
      await tester.pump(step);
    }
    return predicate();
  }

  Future<void> _pumpFor(Duration duration) async {
    const Duration step = Duration(milliseconds: 100);
    final int slices = duration.inMicroseconds ~/ step.inMicroseconds;
    for (int i = 0; i < slices; i += 1) {
      await tester.pump(step);
    }
  }

  /// Reduces [error] to a publishable one-line detail.
  ///
  /// A raw failure message can contain a synthetic title or an address, both of
  /// which are forbidden in the artifact, so only the error's type and its first
  /// line survive, with every forbidden value removed.
  String _redactFailure(Object error) {
    String line = '$error'.split('\n').first;
    for (final MapEntry<String, String> entry in forbiddenValues.entries) {
      line = line.replaceAll(entry.value, '<${entry.key}>');
    }
    return '${error.runtimeType}: $line';
  }
}

/// Thrown by a leg this host genuinely cannot execute. Recorded as **blocked**,
/// never as a pass and never as a silent omission.
final class _LegBlocked implements Exception {
  const _LegBlocked(this.reason);

  final String reason;

  @override
  String toString() => '_LegBlocked($reason)';
}
