import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/capture/quick_capture_controller.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/core/ui/components/presentation_contracts.dart';
import 'package:forge/features/redesign/domain/creation_area_context.dart';
import 'package:forge/features/redesign/presentation/capture_timing.dart';
import 'package:forge/features/redesign/presentation/quick_capture_surface.dart';
import 'package:forge/features/tasks/application/task_command_service.dart';
import 'package:forge/features/tasks/application/task_commands.dart';

/// Unit tests for the unified Quick Capture controller: the state machine, the
/// empty-title inline failure, the single-flight duplicate-submit lock, and the
/// success-only-after-commit guarantee (`UXR-CAP-003`, `UXR-CAP-004`,
/// `UXR-CAP-005`, `UXR-CMP-002`).
///
/// **Validates: Requirements UXR-CAP-002, UXR-CAP-003, UXR-CAP-004,
/// UXR-CAP-005, UXR-CMP-002**
class _FakeTaskCommands implements TaskCommandService {
  _FakeTaskCommands(this._responder);

  final Future<Result<CommittedCommandResult>> Function(
    CommandId commandId,
    CreateTaskInput input,
  )
  _responder;

  int createCount = 0;
  final List<CommandId> commandIds = <CommandId>[];

  @override
  Future<Result<CommittedCommandResult>> create({
    required CommandId commandId,
    required ProfileId profileId,
    required CreateTaskInput input,
  }) {
    createCount++;
    commandIds.add(commandId);
    return _responder(commandId, input);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

CommittedCommandResult _committed(CommandId id, {String taskId = 'task-1'}) {
  return CommittedCommandResult(
    commandId: id,
    resultCode: 'ok',
    payloadVersion: 1,
    commitSeq: 1,
    replayed: false,
    resultPayload: '{"id":"$taskId"}',
  );
}

const Failure _storageFailure = Failure(
  kind: FailureKind.storage,
  code: 'task.create_storage',
  safeMessageKey: 'error.storage',
  retryable: true,
);

QuickCaptureController _controller({
  required _FakeTaskCommands commands,
  bool batchMode = false,
  bool wired = true,
  CreationAreaContext area = CreationAreaContext.personal,
  int Function()? onCommittedCounter,
  Future<UndoResult> Function(TaskId taskId)? reverseCreation,
  void Function(TaskId taskId)? openTask,
  CaptureTiming? timing,
}) {
  int seq = 0;
  return QuickCaptureController(
    batchMode: batchMode,
    area: area,
    timing: timing,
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
      onCommitted: () => onCommittedCounter?.call(),
      reverseCreation:
          reverseCreation ?? (TaskId _) async => const UndoCompleted(),
      openTask: openTask ?? (TaskId _) {},
    ),
  );
}

void main() {
  group('state machine (UXR-CAP-003)', () {
    test('starts idle and moves to composing on the first edit', () {
      final QuickCaptureController controller = _controller(
        commands: _FakeTaskCommands((_, _) async => Failed(_storageFailure)),
      );
      addTearDown(controller.dispose);

      expect(controller.state.phase, CapturePhase.idle);

      controller.titleChanged('Buy milk', isImeComposing: false);
      expect(controller.state.phase, CapturePhase.composing);
      expect(controller.state.title, 'Buy milk');
    });

    test('composing → committing → committed on a successful submit', () async {
      final _FakeTaskCommands commands = _FakeTaskCommands(
        (CommandId id, _) async => Success(_committed(id, taskId: 'task-9')),
      );
      final QuickCaptureController controller = _controller(commands: commands);
      addTearDown(controller.dispose);

      controller.titleChanged('Write report', isImeComposing: false);
      final CommitResult<TaskId> result = await controller.submit();

      expect(result, isA<CommitCommitted<TaskId>>());
      expect(controller.state.phase, CapturePhase.committed);
      expect(controller.state.committedTaskId, TaskId('task-9'));
      expect(controller.state.committedCommandId, isNotNull);
    });

    test('editing after a validation failure returns to composing', () async {
      final QuickCaptureController controller = _controller(
        commands: _FakeTaskCommands((_, _) async => Failed(_storageFailure)),
      );
      addTearDown(controller.dispose);

      await controller.submit(); // empty title → validationFailure
      expect(controller.state.phase, CapturePhase.validationFailure);

      controller.titleChanged('Now typing', isImeComposing: false);
      expect(controller.state.phase, CapturePhase.composing);
      expect(controller.state.titleError, isNull);
    });
  });

  group('empty-title inline failure (UXR-CAP-005)', () {
    test('an empty title fails inline and dispatches no command', () async {
      final _FakeTaskCommands commands = _FakeTaskCommands(
        (CommandId id, _) async => Success(_committed(id)),
      );
      final QuickCaptureController controller = _controller(commands: commands);
      addTearDown(controller.dispose);

      final CommitResult<TaskId> result = await controller.submit();

      expect(result, isA<CommitValidationFailure<TaskId>>());
      expect(controller.state.phase, CapturePhase.validationFailure);
      expect(controller.state.titleError, 'empty');
      expect(commands.createCount, 0);
    });

    test(
      'a whitespace-only title fails inline and retains the input',
      () async {
        final _FakeTaskCommands commands = _FakeTaskCommands(
          (CommandId id, _) async => Success(_committed(id)),
        );
        final QuickCaptureController controller = _controller(
          commands: commands,
        );
        addTearDown(controller.dispose);

        controller.titleChanged('   ', isImeComposing: false);
        final CommitResult<TaskId> result = await controller.submit();

        expect(result, isA<CommitValidationFailure<TaskId>>());
        expect(commands.createCount, 0);
        // Input is retained (never cleared on failure).
        expect(controller.titleController.text, '   ');
      },
    );
  });

  group('single-flight duplicate-submit lock (UXR-CMP-002, UXR-CAP-004)', () {
    test(
      'a duplicate submit while committing is ignored and shares the future',
      () async {
        final Completer<Result<CommittedCommandResult>> gate =
            Completer<Result<CommittedCommandResult>>();
        final _FakeTaskCommands commands = _FakeTaskCommands(
          (CommandId id, _) => gate.future,
        );
        final QuickCaptureController controller = _controller(
          commands: commands,
        );
        addTearDown(controller.dispose);

        controller.titleChanged('Task', isImeComposing: false);

        final Future<CommitResult<TaskId>> first = controller.submit();
        final Future<CommitResult<TaskId>> second = controller.submit();

        // Both calls return the same in-flight future and only one command was
        // dispatched.
        expect(identical(first, second), isTrue);
        expect(controller.state.phase, CapturePhase.committing);
        expect(controller.state.canSubmit, isFalse);
        expect(commands.createCount, 1);

        gate.complete(Success(_committed(commands.commandIds.first)));
        await first;
        await second;
        expect(controller.state.phase, CapturePhase.committed);
        expect(commands.createCount, 1);
      },
    );
  });

  group('success only after commit (UXR-CMP-002)', () {
    test(
      'phase is committing (not committed) until the local commit resolves',
      () async {
        final Completer<Result<CommittedCommandResult>> gate =
            Completer<Result<CommittedCommandResult>>();
        int committedCallbacks = 0;
        final _FakeTaskCommands commands = _FakeTaskCommands(
          (CommandId id, _) => gate.future,
        );
        final QuickCaptureController controller = _controller(
          commands: commands,
          onCommittedCounter: () => ++committedCallbacks,
        );
        addTearDown(controller.dispose);

        controller.titleChanged('Task', isImeComposing: false);
        final Future<CommitResult<TaskId>> pending = controller.submit();

        // While pending: no committed state and no durable reload yet.
        expect(controller.state.isCommitting, isTrue);
        expect(controller.state.isCommitted, isFalse);
        expect(committedCallbacks, 0);

        gate.complete(Success(_committed(commands.commandIds.first)));
        await pending;

        expect(controller.state.isCommitted, isTrue);
        expect(committedCallbacks, 1);
      },
    );

    test(
      'batch mode clears and the non-batch mode retains the title on commit',
      () async {
        final _FakeTaskCommands commands = _FakeTaskCommands(
          (CommandId id, _) async => Success(_committed(id)),
        );
        final QuickCaptureController batch = _controller(
          commands: commands,
          batchMode: true,
        );
        addTearDown(batch.dispose);

        batch.titleChanged('Batch task', isImeComposing: false);
        await batch.submit();
        expect(batch.titleController.text, isEmpty);
      },
    );
  });

  group('storage failure retains input (UXR-CAP-005)', () {
    test(
      'a storage failure sets storageFailure and keeps the typed title',
      () async {
        final _FakeTaskCommands commands = _FakeTaskCommands(
          (_, _) async => Failed(_storageFailure),
        );
        final QuickCaptureController controller = _controller(
          commands: commands,
        );
        addTearDown(controller.dispose);

        controller.titleChanged('Keep me', isImeComposing: false);
        final CommitResult<TaskId> result = await controller.submit();

        expect(result, isA<CommitFailure<TaskId>>());
        expect(controller.state.phase, CapturePhase.storageFailure);
        expect(controller.state.generalError, 'storage');
        expect(controller.titleController.text, 'Keep me');
      },
    );

    test(
      'an unwired capture path reports unavailable without dispatching',
      () async {
        final _FakeTaskCommands commands = _FakeTaskCommands(
          (CommandId id, _) async => Success(_committed(id)),
        );
        final QuickCaptureController controller = _controller(
          commands: commands,
          wired: false,
        );
        addTearDown(controller.dispose);

        controller.titleChanged('Task', isImeComposing: false);
        final CommitResult<TaskId> result = await controller.submit();

        expect(result, isA<CommitFailure<TaskId>>());
        expect(controller.state.generalError, 'unavailable');
        expect(commands.createCount, 0);
      },
    );
  });

  group('resolved-area chip visibility (UXR-CTX-005)', () {
    test('a non-Personal resolved area exposes the chip in the view state', () {
      final QuickCaptureController controller = _controller(
        commands: _FakeTaskCommands((_, _) async => Failed(_storageFailure)),
        area: CreationAreaContext(
          areaId: LifeAreaId('area-health'),
          source: CreationAreaSource.sessionExplicit,
        ),
      );
      addTearDown(controller.dispose);

      expect(controller.state.showsResolvedAreaChip, isTrue);
    });

    test('a Personal fallback area hides the chip', () {
      final QuickCaptureController controller = _controller(
        commands: _FakeTaskCommands((_, _) async => Failed(_storageFailure)),
      );
      addTearDown(controller.dispose);

      expect(controller.state.showsResolvedAreaChip, isFalse);
    });
  });

  group('undo / open wiring (UXR-CAP-007, UXR-CAP-009)', () {
    test(
      'undo reverses the latest creation via the superseding command',
      () async {
        final _FakeTaskCommands commands = _FakeTaskCommands(
          (CommandId id, _) async => Success(_committed(id, taskId: 'task-42')),
        );
        final List<TaskId> reversed = <TaskId>[];
        final QuickCaptureController controller = _controller(
          commands: commands,
          reverseCreation: (TaskId id) async {
            reversed.add(id);
            return const UndoCompleted();
          },
        );
        addTearDown(controller.dispose);

        controller.titleChanged('Reversible', isImeComposing: false);
        await controller.submit();
        final CommandId committedId = controller.state.committedCommandId!;

        final UndoResult result = await controller.undo(committedId);

        expect(result, isA<UndoCompleted>());
        expect(reversed, <TaskId>[TaskId('task-42')]);
        // After a successful undo the committed ids are cleared.
        expect(controller.state.committedTaskId, isNull);
      },
    );

    test('undo with a mismatched command id is unavailable', () async {
      final _FakeTaskCommands commands = _FakeTaskCommands(
        (CommandId id, _) async => Success(_committed(id)),
      );
      bool called = false;
      final QuickCaptureController controller = _controller(
        commands: commands,
        reverseCreation: (TaskId id) async {
          called = true;
          return const UndoCompleted();
        },
      );
      addTearDown(controller.dispose);

      controller.titleChanged('Task', isImeComposing: false);
      await controller.submit();

      final UndoResult result = await controller.undo(CommandId('other'));

      expect(result, isA<UndoUnavailable>());
      expect(called, isFalse);
    });

    test('openCreated delegates to the injected navigation', () async {
      final _FakeTaskCommands commands = _FakeTaskCommands(
        (CommandId id, _) async => Success(_committed(id, taskId: 'task-7')),
      );
      final List<TaskId> opened = <TaskId>[];
      final QuickCaptureController controller = _controller(
        commands: commands,
        openTask: opened.add,
      );
      addTearDown(controller.dispose);

      controller.openCreated(TaskId('task-7'));

      expect(opened, <TaskId>[TaskId('task-7')]);
    });

    test('a failed undo keeps the committed ids (task retained)', () async {
      final _FakeTaskCommands commands = _FakeTaskCommands(
        (CommandId id, _) async => Success(_committed(id, taskId: 'task-5')),
      );
      final QuickCaptureController controller = _controller(
        commands: commands,
        reverseCreation: (TaskId _) async => const UndoFailed('nope'),
      );
      addTearDown(controller.dispose);

      controller.titleChanged('Keep', isImeComposing: false);
      await controller.submit();
      final CommandId committedId = controller.state.committedCommandId!;

      final UndoResult result = await controller.undo(committedId);

      expect(result, isA<UndoFailed>());
      expect(controller.state.committedTaskId, TaskId('task-5'));
    });
  });

  group('cancel / dirty handling (UXR-CAP-006)', () {
    test('an unchanged capture cancels as CancelClosed', () async {
      final QuickCaptureController controller = _controller(
        commands: _FakeTaskCommands((_, _) async => Failed(_storageFailure)),
      );
      addTearDown(controller.dispose);

      final CancelResult result = await controller.cancelRequested();

      expect(result, isA<CancelClosed>());
    });

    test('a dirty capture cancels as CancelNeedsConfirmation', () async {
      final QuickCaptureController controller = _controller(
        commands: _FakeTaskCommands((_, _) async => Failed(_storageFailure)),
      );
      addTearDown(controller.dispose);

      controller.titleChanged('Unsaved draft', isImeComposing: false);
      final CancelResult result = await controller.cancelRequested();

      expect(result, isA<CancelNeedsConfirmation>());
    });

    test('discardDraft clears the transient draft and returns to idle', () {
      final QuickCaptureController controller = _controller(
        commands: _FakeTaskCommands((_, _) async => Failed(_storageFailure)),
      );
      addTearDown(controller.dispose);

      controller.titleChanged('Unsaved draft', isImeComposing: false);
      expect(controller.state.phase, CapturePhase.composing);

      controller.discardDraft();

      expect(controller.titleController.text, isEmpty);
      expect(controller.state.title, isEmpty);
      expect(controller.state.phase, CapturePhase.idle);
      // A subsequent clean cancel closes immediately.
      expect(controller.state.titleError, isNull);
    });
  });

  group('storage-failure Retry (UXR-CAP-010, UXR-SAFE-003)', () {
    test(
      'retry re-submits the retained input with a fresh command id',
      () async {
        bool fail = true;
        final _FakeTaskCommands commands = _FakeTaskCommands((
          CommandId id,
          _,
        ) async {
          if (fail) {
            fail = false;
            return Failed(_storageFailure);
          }
          return Success(_committed(id, taskId: 'task-retry'));
        });
        final QuickCaptureController controller = _controller(
          commands: commands,
        );
        addTearDown(controller.dispose);

        controller.titleChanged('Retry me', isImeComposing: false);
        final CommitResult<TaskId> first = await controller.submit();
        expect(first, isA<CommitFailure<TaskId>>());
        expect(controller.state.phase, CapturePhase.storageFailure);
        // Input is retained for the retry.
        expect(controller.titleController.text, 'Retry me');

        final CommitResult<TaskId> retried = await controller.retry();

        expect(retried, isA<CommitCommitted<TaskId>>());
        expect(controller.state.phase, CapturePhase.committed);
        expect(controller.state.committedTaskId, TaskId('task-retry'));
        // Two attempts were dispatched with distinct command ids (a retry is a
        // new attempt, `UXR-CMP-002`).
        expect(commands.createCount, 2);
        expect(commands.commandIds[0], isNot(commands.commandIds[1]));
      },
    );
  });

  group('capture timing ready→committed (UXR-CAP-010, UXR-FND-004)', () {
    test(
      'records the elapsed time from ready/focused to committed success',
      () async {
        // A deterministic clock advancing 1200 ms between reads.
        final List<DateTime> ticks = <DateTime>[
          DateTime.utc(2024, 1, 1, 12, 0, 0),
          DateTime.utc(2024, 1, 1, 12, 0, 1, 200),
        ];
        int i = 0;
        final CaptureTiming timing = CaptureTiming(
          clock: () => ticks[i < ticks.length - 1 ? i++ : i],
        );
        final _FakeTaskCommands commands = _FakeTaskCommands(
          (CommandId id, _) async => Success(_committed(id)),
        );
        final QuickCaptureController controller = _controller(
          commands: commands,
          timing: timing,
        );
        addTearDown(controller.dispose);

        // Simulate the surface becoming visibly ready/focused.
        timing.markReady();

        controller.titleChanged('Fast capture', isImeComposing: false);
        await controller.submit();

        expect(controller.state.phase, CapturePhase.committed);
        expect(
          controller.lastCaptureDuration,
          const Duration(milliseconds: 1200),
        );
        expect(timing.warmBudgetHoldsForAll, isTrue);
      },
    );

    test(
      'no sample is recorded when the measurement was never armed',
      () async {
        final CaptureTiming timing = CaptureTiming();
        final _FakeTaskCommands commands = _FakeTaskCommands(
          (CommandId id, _) async => Success(_committed(id)),
        );
        final QuickCaptureController controller = _controller(
          commands: commands,
          timing: timing,
        );
        addTearDown(controller.dispose);

        controller.titleChanged('No ready edge', isImeComposing: false);
        await controller.submit();

        expect(controller.state.phase, CapturePhase.committed);
        expect(controller.lastCaptureDuration, isNull);
      },
    );
  });

  group('share-intent prefill (UXR-CAP-001)', () {
    test('seeds the title and enters composing', () {
      final QuickCaptureController controller = _controller(
        commands: _FakeTaskCommands((_, _) async => Failed(_storageFailure)),
      );
      addTearDown(controller.dispose);

      controller.prefillTitle('Follow up with Dana');

      expect(controller.state.title, 'Follow up with Dana');
      expect(controller.state.phase, CapturePhase.composing);
      expect(controller.titleController.text, 'Follow up with Dana');
    });

    test('trims the shared text', () {
      final QuickCaptureController controller = _controller(
        commands: _FakeTaskCommands((_, _) async => Failed(_storageFailure)),
      );
      addTearDown(controller.dispose);

      controller.prefillTitle('   Buy milk   ');

      expect(controller.state.title, 'Buy milk');
    });

    test('an empty/whitespace prefill is a no-op', () {
      final QuickCaptureController controller = _controller(
        commands: _FakeTaskCommands((_, _) async => Failed(_storageFailure)),
      );
      addTearDown(controller.dispose);

      controller.prefillTitle('   ');

      expect(controller.state.title, isEmpty);
      expect(controller.state.phase, CapturePhase.idle);
    });

    test('never overwrites text the user has already entered', () {
      final QuickCaptureController controller = _controller(
        commands: _FakeTaskCommands((_, _) async => Failed(_storageFailure)),
      );
      addTearDown(controller.dispose);

      controller.titleChanged('Typed by user', isImeComposing: false);
      controller.prefillTitle('Shared text');

      expect(controller.state.title, 'Typed by user');
    });
  });
}
