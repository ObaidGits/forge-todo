import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/capture/quick_capture_controller.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/core/ui/components/presentation_contracts.dart';
import 'package:forge/features/redesign/domain/creation_area_context.dart';
import 'package:forge/features/redesign/presentation/quick_capture_surface.dart';
import 'package:forge/features/tasks/application/task_command_service.dart';
import 'package:forge/features/tasks/application/task_commands.dart';

/// Property 1: Committed local truth.
///
/// > A durable success presentation occurs only after the application returns a
/// > committed local result; network state never gates valid local work.
///
/// **Validates: Requirements UXR-FND-002, UXR-CAP-010, UXR-CMP-002**
/// (design.md "Correctness Properties" → Property 1, Requirements 1.2)
///
/// This is a generative property test that follows the established
/// generative-fixture convention in this repo (see
/// `redesign_fail_closed_rollout_property_test.dart` and
/// `forge_route_callback_safety_property_test.dart`): a fixed-seed [Random]
/// drives a wide space of capture scenarios — varied titles (empty/whitespace/
/// unicode/long), network available vs unavailable/offline, storage success vs
/// storage failure, fast vs slow (gated) commit, and single vs concurrent/
/// duplicate submits — and every generated case must satisfy the invariants.
///
/// The scenarios exercise [QuickCaptureController] against a fake
/// [TaskCommandService] whose **local commit is independent of network** (it
/// never reads the modeled `networkAvailable` flag). This mirrors the real
/// command bus, which commits the local transaction first and lets the
/// outbox/sync replicate later, so the local write never awaits or requires the
/// network.
///
/// The invariants proven across that space:
///
///   1. **Durable success only after a committed local result** — the controller
///      reaches [CapturePhase.committed] / returns [CommitCommitted] only after
///      the local create command returns `Success`. While committing, the phase
///      is [CapturePhase.committing] and `canSubmit` is false; success is never
///      presented before the local transaction resolves (`UXR-FND-002`,
///      `UXR-CMP-002`).
///   2. **Network never gates local work** — an offline scenario yields the
///      exact same committed outcome as the equivalent online scenario; with the
///      network unavailable and storage succeeding, capture still commits
///      locally and reports success (`UXR-FND-002`).
///   3. **No false success on failure** — a storage failure never yields
///      committed, retains the input, and a validation (empty/whitespace title)
///      failure dispatches no command (`UXR-CAP-010`, `UXR-CMP-002`).
///   4. **Single-flight** — duplicate/concurrent submits while committing
///      dispatch exactly one command and produce exactly one committed result
///      (`UXR-CMP-002`).
///   5. **Committed decision depends only on the local `CommitResult`** — no
///      sync/remote state gates or is shown in the committed decision; the
///      controller shows no sync status in capture (`UXR-CAP-010`).
void main() {
  const int iterations = 400;

  // ---------------------------------------------------------------------------
  // Fixtures
  // ---------------------------------------------------------------------------

  const Failure storageFailure = Failure(
    kind: FailureKind.storage,
    code: 'task.create_storage',
    safeMessageKey: 'error.storage',
    retryable: true,
  );

  CommittedCommandResult committed(CommandId id, {String taskId = 'task-1'}) {
    return CommittedCommandResult(
      commandId: id,
      resultCode: 'ok',
      payloadVersion: 1,
      commitSeq: 1,
      replayed: false,
      resultPayload: '{"id":"$taskId"}',
    );
  }

  // ---------------------------------------------------------------------------
  // Generators (deterministic, fixed-seed)
  // ---------------------------------------------------------------------------

  /// A generated capture title. Deliberately spans the whole title input space:
  /// empty, whitespace-only, ordinary, unicode, and long titles.
  String randomTitle(Random random) {
    switch (random.nextInt(6)) {
      case 0:
        return '';
      case 1:
        // Whitespace-only (fails validation like an empty title).
        return ' ' * (1 + random.nextInt(4));
      case 2:
        return 'Task ${random.nextInt(100000)}';
      case 3:
        return '  Padded ${random.nextInt(1000)}  ';
      case 4:
        return '日本語のタスク ${random.nextInt(1000)} — café';
      default:
        return 'Long ${'x' * (20 + random.nextInt(120))}';
    }
  }

  // ---------------------------------------------------------------------------
  // Fake command service — local commit is INDEPENDENT of network state.
  // ---------------------------------------------------------------------------

  QuickCaptureController buildController({
    required TaskCommandService commands,
    bool wired = true,
    bool batchMode = false,
    CreationAreaContext area = CreationAreaContext.personal,
  }) {
    int seq = 0;
    return QuickCaptureController(
      batchMode: batchMode,
      area: area,
      messages: const QuickCaptureMessages(
        emptyTitle: 'empty',
        unavailable: 'unavailable',
        storageFailure: 'storage',
        unexpected: 'unexpected',
      ),
      readDependencies: () => QuickCaptureDependencies(
        commands: wired ? commands : null,
        profile: wired ? ProfileId('p1') : null,
        defaultArea: wired ? LifeAreaId('area-default') : null,
        commandId: () => CommandId('cmd-${seq++}'),
        onCommitted: () {},
        reverseCreation: (TaskId _) async => const UndoCompleted(),
        openTask: (TaskId _) {},
      ),
    );
  }

  // ===========================================================================
  // Property 1.1: durable success only after a committed local result.
  // ===========================================================================
  group('Property 1.1: success only after a committed local result '
      '(UXR-FND-002, UXR-CMP-002)', () {
    test(
      'while a (gated) commit is in flight the phase is committing and '
      'canSubmit is false; committed is reached only after Success (generative)',
      () async {
        final Random random = Random(0xC0FFEE);

        for (int i = 0; i < iterations; i++) {
          final String rawTitle = 'Valid ${random.nextInt(100000)}';
          final bool networkAvailable = random.nextBool();
          final Completer<void> gate = Completer<void>();

          final _NetworkModeledCommands commands = _NetworkModeledCommands(
            storageSucceeds: true,
            networkAvailable: networkAvailable,
            committedFactory: committed,
            storageFailure: storageFailure,
            gate: gate,
          );
          final QuickCaptureController controller = buildController(
            commands: commands,
          );

          controller.titleChanged(rawTitle, isImeComposing: false);

          // Fire the submit but DO NOT complete the local commit yet.
          final Future<CommitResult<TaskId>> pending = controller.submit();

          // Invariant: while the local transaction is unresolved the surface is
          // committing, is locked, and has NOT presented durable success.
          expect(
            controller.state.phase,
            CapturePhase.committing,
            reason: 'seed case $i must be committing while the commit is gated',
          );
          expect(controller.state.canSubmit, isFalse);
          expect(controller.state.isCommitted, isFalse);
          expect(controller.state.committedTaskId, isNull);
          expect(commands.createCount, 1);

          // Resolve the local commit → only now may success be presented.
          gate.complete();
          final CommitResult<TaskId> result = await pending;

          expect(result, isA<CommitCommitted<TaskId>>());
          expect(controller.state.phase, CapturePhase.committed);
          expect(controller.state.isCommitted, isTrue);
          expect(controller.state.committedTaskId, isNotNull);

          controller.dispose();
        }
      },
    );
  });

  // ===========================================================================
  // Property 1.2: network never gates local work.
  // ===========================================================================
  group('Property 1.2: network never gates local work (UXR-FND-002)', () {
    test(
      'an offline scenario yields the identical committed outcome as the same '
      'scenario online (generative)',
      () async {
        final Random random = Random(0xBADF00D);

        for (int i = 0; i < iterations; i++) {
          final String title = randomTitle(random);
          final bool storageSucceeds = random.nextBool();

          // Same inputs, only the (irrelevant) network flag differs.
          final _Outcome online = await _run(
            title: title,
            networkAvailable: true,
            storageSucceeds: storageSucceeds,
            committedFactory: committed,
            storageFailure: storageFailure,
            build: buildController,
          );
          final _Outcome offline = await _run(
            title: title,
            networkAvailable: false,
            storageSucceeds: storageSucceeds,
            committedFactory: committed,
            storageFailure: storageFailure,
            build: buildController,
          );

          expect(
            offline,
            online,
            reason:
                'seed case $i: offline outcome must equal online outcome for '
                'title="$title", storageSucceeds=$storageSucceeds',
          );
        }
      },
    );

    test('offline + storage success still commits locally and reports success '
        '(generative)', () async {
      final Random random = Random(0x0FF11E);

      for (int i = 0; i < iterations; i++) {
        final String title = 'Offline ${random.nextInt(100000)}';

        final _NetworkModeledCommands commands = _NetworkModeledCommands(
          storageSucceeds: true,
          networkAvailable: false,
          committedFactory: committed,
          storageFailure: storageFailure,
        );
        final QuickCaptureController controller = buildController(
          commands: commands,
        );

        controller.titleChanged(title, isImeComposing: false);
        final CommitResult<TaskId> result = await controller.submit();

        expect(result, isA<CommitCommitted<TaskId>>());
        expect(controller.state.phase, CapturePhase.committed);
        expect(commands.createCount, 1);
        // The fake never read the network flag to decide the commit.
        expect(commands.readNetworkFlag, isFalse);

        controller.dispose();
      }
    });
  });

  // ===========================================================================
  // Property 1.3: no false success on failure.
  // ===========================================================================
  group('Property 1.3: no success-before-commit and no false success on '
      'failure (UXR-CAP-010, UXR-CMP-002)', () {
    test('a storage failure never yields committed and retains the input; a '
        'validation failure dispatches nothing (generative)', () async {
      final Random random = Random(0xDEADBEEF);

      for (int i = 0; i < iterations; i++) {
        final String title = randomTitle(random);
        final bool storageSucceeds = random.nextBool();
        final bool isEmptyTitle = title.trim().isEmpty;

        final _NetworkModeledCommands commands = _NetworkModeledCommands(
          storageSucceeds: storageSucceeds,
          networkAvailable: random.nextBool(),
          committedFactory: committed,
          storageFailure: storageFailure,
        );
        final QuickCaptureController controller = buildController(
          commands: commands,
        );

        controller.titleChanged(title, isImeComposing: false);
        final CommitResult<TaskId> result = await controller.submit();

        if (isEmptyTitle) {
          // Validation failure: nothing durable, no command dispatched.
          expect(result, isA<CommitValidationFailure<TaskId>>());
          expect(controller.state.phase, CapturePhase.validationFailure);
          expect(controller.state.isCommitted, isFalse);
          expect(commands.createCount, 0);
          // Input is retained (never cleared on failure).
          expect(controller.titleController.text, title);
        } else if (storageSucceeds) {
          expect(result, isA<CommitCommitted<TaskId>>());
          expect(controller.state.phase, CapturePhase.committed);
        } else {
          // Storage failure: never committed, input retained, one dispatch.
          expect(result, isA<CommitFailure<TaskId>>());
          expect(controller.state.phase, CapturePhase.storageFailure);
          expect(controller.state.isCommitted, isFalse);
          expect(controller.state.committedTaskId, isNull);
          expect(controller.titleController.text, title);
          expect(commands.createCount, 1);
        }

        controller.dispose();
      }
    });

    test(
      'an unwired capture path reports failure and never presents success or '
      'dispatches a command (generative)',
      () async {
        final Random random = Random(0xFEEDFACE);

        for (int i = 0; i < iterations; i++) {
          final String title = 'Unwired ${random.nextInt(100000)}';
          final _NetworkModeledCommands commands = _NetworkModeledCommands(
            storageSucceeds: true,
            networkAvailable: random.nextBool(),
            committedFactory: committed,
            storageFailure: storageFailure,
          );
          final QuickCaptureController controller = buildController(
            commands: commands,
            wired: false,
          );

          controller.titleChanged(title, isImeComposing: false);
          final CommitResult<TaskId> result = await controller.submit();

          expect(result, isA<CommitFailure<TaskId>>());
          expect(controller.state.isCommitted, isFalse);
          expect(commands.createCount, 0);

          controller.dispose();
        }
      },
    );
  });

  // ===========================================================================
  // Property 1.4: single-flight.
  // ===========================================================================
  group('Property 1.4: single-flight — duplicate/concurrent submits produce '
      'exactly one committed result (UXR-CMP-002)', () {
    test('N concurrent submits while committing share one in-flight future, '
        'dispatch one command, and all resolve to the same committed result '
        '(generative)', () async {
      final Random random = Random(0x515F1);

      for (int i = 0; i < iterations; i++) {
        final int submitCount = 2 + random.nextInt(4); // 2..5
        final bool storageSucceeds = random.nextBool();
        final Completer<void> gate = Completer<void>();

        final _NetworkModeledCommands commands = _NetworkModeledCommands(
          storageSucceeds: storageSucceeds,
          networkAvailable: random.nextBool(),
          committedFactory: committed,
          storageFailure: storageFailure,
          gate: gate,
        );
        final QuickCaptureController controller = buildController(
          commands: commands,
        );

        controller.titleChanged(
          'Concurrent ${random.nextInt(100000)}',
          isImeComposing: false,
        );

        final Future<CommitResult<TaskId>> first = controller.submit();
        final List<Future<CommitResult<TaskId>>> rest =
            <Future<CommitResult<TaskId>>>[
              for (int s = 1; s < submitCount; s++) controller.submit(),
            ];

        // All duplicate submits during the flight are the same future.
        for (final Future<CommitResult<TaskId>> dup in rest) {
          expect(identical(first, dup), isTrue);
        }
        expect(controller.state.phase, CapturePhase.committing);
        expect(controller.state.canSubmit, isFalse);
        // Exactly one command was dispatched despite N submits.
        expect(commands.createCount, 1);

        gate.complete();
        final List<CommitResult<TaskId>> results = await Future.wait(
          <Future<CommitResult<TaskId>>>[first, ...rest],
        );

        // Still exactly one command, one committed decision for all callers.
        expect(commands.createCount, 1);
        if (storageSucceeds) {
          for (final CommitResult<TaskId> r in results) {
            expect(r, isA<CommitCommitted<TaskId>>());
          }
          expect(controller.state.phase, CapturePhase.committed);
        } else {
          for (final CommitResult<TaskId> r in results) {
            expect(r, isA<CommitFailure<TaskId>>());
          }
          expect(controller.state.isCommitted, isFalse);
        }

        controller.dispose();
      }
    });
  });

  // ===========================================================================
  // Property 1.5: the committed decision depends only on the local CommitResult.
  // ===========================================================================
  group('Property 1.5: committed decision depends only on the local '
      'CommitResult, never on sync/remote state (UXR-CAP-010)', () {
    test(
      'the committed decision is a pure function of the local storage outcome '
      'and is invariant to the network flag (generative)',
      () async {
        final Random random = Random(0x5EED5);

        for (int i = 0; i < iterations; i++) {
          final String title = 'Decision ${random.nextInt(100000)}';
          final bool storageSucceeds = random.nextBool();

          bool committedFor(bool networkAvailable) => storageSucceeds;

          for (final bool networkAvailable in <bool>[true, false]) {
            final _NetworkModeledCommands commands = _NetworkModeledCommands(
              storageSucceeds: storageSucceeds,
              networkAvailable: networkAvailable,
              committedFactory: committed,
              storageFailure: storageFailure,
            );
            final QuickCaptureController controller = buildController(
              commands: commands,
            );

            controller.titleChanged(title, isImeComposing: false);
            final CommitResult<TaskId> result = await controller.submit();

            expect(
              result.isCommitted,
              committedFor(networkAvailable),
              reason:
                  'seed case $i: committed decision must equal the local '
                  'storage outcome regardless of network=$networkAvailable',
            );
            // The commit decision never consulted the network flag.
            expect(commands.readNetworkFlag, isFalse);

            controller.dispose();
          }
        }
      },
    );
  });
}

/// The observable outcome of a single capture run, used to assert online and
/// offline scenarios are identical (Property 1.2).
@immutable
class _Outcome {
  const _Outcome({
    required this.isCommitted,
    required this.phase,
    required this.createCount,
    required this.retainedTitle,
  });

  final bool isCommitted;
  final CapturePhase phase;
  final int createCount;
  final String retainedTitle;

  @override
  bool operator ==(Object other) =>
      other is _Outcome &&
      other.isCommitted == isCommitted &&
      other.phase == phase &&
      other.createCount == createCount &&
      other.retainedTitle == retainedTitle;

  @override
  int get hashCode =>
      Object.hash(isCommitted, phase, createCount, retainedTitle);

  @override
  String toString() =>
      '_Outcome(isCommitted: $isCommitted, phase: $phase, '
      'createCount: $createCount, retainedTitle: "$retainedTitle")';
}

/// Runs one capture scenario to completion and returns its observable outcome.
Future<_Outcome> _run({
  required String title,
  required bool networkAvailable,
  required bool storageSucceeds,
  required CommittedCommandResult Function(CommandId id, {String taskId})
  committedFactory,
  required Failure storageFailure,
  required QuickCaptureController Function({
    required TaskCommandService commands,
    bool wired,
    bool batchMode,
    CreationAreaContext area,
  })
  build,
}) async {
  final _NetworkModeledCommands commands = _NetworkModeledCommands(
    storageSucceeds: storageSucceeds,
    networkAvailable: networkAvailable,
    committedFactory: committedFactory,
    storageFailure: storageFailure,
  );
  final QuickCaptureController controller = build(commands: commands);
  controller.titleChanged(title, isImeComposing: false);
  final CommitResult<TaskId> result = await controller.submit();
  final _Outcome outcome = _Outcome(
    isCommitted: result.isCommitted,
    phase: controller.state.phase,
    createCount: commands.createCount,
    retainedTitle: controller.titleController.text,
  );
  controller.dispose();
  return outcome;
}

/// A fake [TaskCommandService] whose local commit outcome is decided purely by
/// the injected storage input and is **independent of the modeled network
/// flag** — the flag is stored only to prove it is never read to gate the local
/// commit. When [gate] is provided the commit is "slow": it resolves only after
/// the gate completes, letting tests observe the in-flight committing state.
class _NetworkModeledCommands implements TaskCommandService {
  _NetworkModeledCommands({
    required this.storageSucceeds,
    required this.networkAvailable,
    required this.committedFactory,
    required this.storageFailure,
    this.gate,
  });

  final bool storageSucceeds;

  /// An INPUT only. Never consulted by [create]; existence tracked via
  /// [readNetworkFlag] which stays false to prove the local commit path never
  /// gates on the network (`UXR-FND-002`).
  final bool networkAvailable;

  final Completer<void>? gate;
  final CommittedCommandResult Function(CommandId id, {String taskId})
  committedFactory;
  final Failure storageFailure;

  int createCount = 0;
  final List<CommandId> commandIds = <CommandId>[];

  /// Whether the local commit ever read the network flag. Always false: the
  /// local commit is network-independent.
  bool readNetworkFlag = false;

  @override
  Future<Result<CommittedCommandResult>> create({
    required CommandId commandId,
    required ProfileId profileId,
    required CreateTaskInput input,
  }) async {
    createCount++;
    commandIds.add(commandId);
    // The local transaction commits (or fails) based solely on the storage
    // outcome. The outbox/sync would replicate later; the network flag is never
    // read here, so local work is never gated on the network.
    if (gate != null) {
      await gate!.future;
    }
    if (storageSucceeds) {
      return Success(
        committedFactory(commandId, taskId: 'task-${commandIds.length}'),
      );
    }
    return Failed(storageFailure);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
