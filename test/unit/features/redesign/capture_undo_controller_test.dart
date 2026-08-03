import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/components/undo_notice.dart';
import 'package:forge/features/redesign/presentation/capture_undo_controller.dart';
import 'package:forge/features/redesign/presentation/quick_capture_surface.dart';

/// Unit tests for the capture success-feedback orchestrator: the 8 s active
/// visibility with a pausable timer, atomic first-action-wins, coalescing, and
/// the persistent Undo-creation registry (`UXR-CAP-007`, `UXR-CAP-008`,
/// `UXR-CAP-009`, `UXR-SAFE-001`).
///
/// **Validates: Requirements UXR-CAP-007, UXR-CAP-008, UXR-CAP-009,
/// UXR-SAFE-001**
const CaptureUndoLabels _labels = CaptureUndoLabels(
  summary: 'Task created',
  undoLabel: 'Undo',
  openLabel: 'Open',
  shortcutHint: 'Press Control or Command + Z to undo',
  undoneAnnouncement: 'Task creation undone',
  failureMessage: 'Could not undo. The task was kept.',
);

/// A controller whose timer never fires on its own; tests drive time via
/// [CaptureUndoController.debugTick] for determinism.
CaptureUndoController _controller({
  ReverseCreation? reverseCreation,
  Duration activeVisibility = const Duration(seconds: 8),
}) {
  return CaptureUndoController(
    activeVisibility: activeVisibility,
    reverseCreation:
        reverseCreation ?? (TaskId _) async => const UndoCompleted(),
    timerFactory: (Duration _, void Function(Timer) _) =>
        Timer(const Duration(days: 1), () {}),
  );
}

void _show(CaptureUndoController c, {String task = 'task-1'}) {
  c.show(
    taskId: TaskId(task),
    commandId: CommandId('cmd-$task'),
    name: 'Buy milk',
    labels: _labels,
  );
}

void main() {
  group('notice appears with correct content (UXR-CAP-007)', () {
    test('show exposes a visible notice with Undo first and Open second', () {
      final CaptureUndoController c = _controller();
      addTearDown(c.dispose);

      expect(c.noticeState, isNull);
      _show(c);

      final UndoNoticeState? state = c.noticeState;
      expect(state, isNotNull);
      expect(state!.phase, UndoNoticePhase.visible);
      expect(state.actionSummary, 'Task created');
      expect(state.undoLabel, 'Undo');
      expect(state.openLabel, 'Open');
      expect(state.hasOpen, isTrue);
      expect(state.shortcutHint, contains('Z'));
    });
  });

  group('8 s active visibility with a pausable timer (UXR-CAP-007)', () {
    test('the notice dismisses after the active-visibility window elapses', () {
      final CaptureUndoController c = _controller(
        activeVisibility: const Duration(seconds: 8),
      );
      addTearDown(c.dispose);
      _show(c);

      c.debugTick(const Duration(seconds: 7));
      expect(c.hasActiveNotice, isTrue);

      c.debugTick(const Duration(seconds: 1));
      expect(c.hasActiveNotice, isFalse);
      expect(c.noticeState, isNull);
    });

    test(
      'a paused timer does not dismiss the notice, and resume continues',
      () {
        final CaptureUndoController c = _controller(
          activeVisibility: const Duration(seconds: 8),
        );
        addTearDown(c.dispose);
        _show(c);

        c.pauseTimer();
        // Even well past the window, a paused timer holds the notice.
        c.debugTick(const Duration(seconds: 20));
        expect(c.hasActiveNotice, isTrue);

        c.resumeTimer();
        c.debugTick(const Duration(seconds: 8));
        expect(c.hasActiveNotice, isFalse);
      },
    );

    test('nested pause sources require matching resumes before resuming', () {
      final CaptureUndoController c = _controller();
      addTearDown(c.dispose);
      _show(c);

      c
        ..pauseTimer() // hover
        ..pauseTimer(); // focus
      c.resumeTimer(); // hover exit; still paused by focus
      c.debugTick(const Duration(seconds: 20));
      expect(c.hasActiveNotice, isTrue);

      c.resumeTimer(); // focus exit; now running
      c.debugTick(const Duration(seconds: 8));
      expect(c.hasActiveNotice, isFalse);
    });
  });

  group('atomic first-action-wins (UXR-SAFE-001)', () {
    test('Undo wins: a later Open is ignored', () async {
      int reversed = 0;
      final CaptureUndoController c = _controller(
        reverseCreation: (TaskId _) async {
          reversed++;
          return const UndoCompleted();
        },
      );
      addTearDown(c.dispose);
      TaskId? opened;
      c.navigateToTask = (TaskId id) => opened = id;
      _show(c);

      final Future<UndoResult> undo = c.requestUndo();
      c.requestOpen(); // must be ignored (undo already won)
      await undo;

      expect(reversed, 1);
      expect(opened, isNull);
    });

    test('Open wins: a later Undo is ignored', () async {
      int reversed = 0;
      final CaptureUndoController c = _controller(
        reverseCreation: (TaskId _) async {
          reversed++;
          return const UndoCompleted();
        },
      );
      addTearDown(c.dispose);
      TaskId? opened;
      c.navigateToTask = (TaskId id) => opened = id;
      _show(c);

      c.requestOpen();
      final UndoResult late = await c.requestUndo();

      expect(opened, TaskId('task-1'));
      expect(reversed, 0);
      expect(late, isA<UndoUnavailable>());
    });

    test(
      'the shortcut path routes through the same first-action-wins undo',
      () async {
        int reversed = 0;
        final CaptureUndoController c = _controller(
          reverseCreation: (TaskId _) async {
            reversed++;
            return const UndoCompleted();
          },
        );
        addTearDown(c.dispose);
        _show(c);

        await c.requestUndo(); // e.g. Ctrl+Z
        await c.requestUndo(); // ignored (already won)

        expect(reversed, 1);
      },
    );
  });

  group('undo transitions (UXR-CAP-009)', () {
    test(
      'a successful undo dismisses the notice and queues the announcement',
      () async {
        final CaptureUndoController c = _controller(
          reverseCreation: (TaskId _) async => const UndoCompleted(),
        );
        addTearDown(c.dispose);
        _show(c);

        await c.requestUndo();

        expect(c.hasActiveNotice, isFalse);
        expect(c.consumeAnnouncement(), 'Task creation undone');
        // Announcement is consumed once.
        expect(c.consumeAnnouncement(), isNull);
        // Reversed task no longer has a persistent entry.
        expect(c.hasEntry(TaskId('task-1')), isFalse);
      },
    );

    test(
      'a failed undo becomes an actionable error and is retryable',
      () async {
        int attempts = 0;
        final CaptureUndoController c = _controller(
          reverseCreation: (TaskId _) async {
            attempts++;
            return attempts == 1
                ? const UndoFailed('x')
                : const UndoCompleted();
          },
        );
        addTearDown(c.dispose);
        _show(c);

        final UndoResult first = await c.requestUndo();
        expect(first, isA<UndoFailed>());
        expect(c.hasActiveNotice, isTrue);
        expect(c.noticeState!.phase, UndoNoticePhase.failed);
        expect(c.noticeState!.errorMessage, isNotNull);
        // The task is retained until a retry succeeds.
        expect(c.hasEntry(TaskId('task-1')), isTrue);

        final UndoResult retry = await c.requestUndo();
        expect(retry, isA<UndoCompleted>());
        expect(c.hasActiveNotice, isFalse);
      },
    );
  });

  group('coalescing + persistent Undo creation (UXR-CAP-007, UXR-CAP-008)', () {
    test(
      'a newer success replaces the transient notice but keeps prior entries',
      () {
        final CaptureUndoController c = _controller();
        addTearDown(c.dispose);

        _show(c, task: 'task-1');
        _show(c, task: 'task-2');

        // Only one transient notice exists; it points at the latest creation.
        expect(c.hasActiveNotice, isTrue);
        // Both remain reversible via persistent entries (newest first).
        expect(
          c.entries.map((PersistentUndoEntry e) => e.taskId).toList(),
          <TaskId>[TaskId('task-2'), TaskId('task-1')],
        );
      },
    );

    test('the persistent entry survives the transient notice timing out', () {
      final CaptureUndoController c = _controller();
      addTearDown(c.dispose);
      _show(c, task: 'task-9');

      c.debugTick(const Duration(seconds: 8));
      expect(c.hasActiveNotice, isFalse);
      // Reversibility remains reachable after the timed notice dismisses.
      expect(c.hasEntry(TaskId('task-9')), isTrue);
    });

    test(
      'undoing a persistent entry reverses it and drops it from the list',
      () async {
        final List<TaskId> reversed = <TaskId>[];
        final CaptureUndoController c = _controller(
          reverseCreation: (TaskId id) async {
            reversed.add(id);
            return const UndoCompleted();
          },
        );
        addTearDown(c.dispose);
        _show(c, task: 'task-1');
        _show(c, task: 'task-2');
        c.debugTick(const Duration(seconds: 8)); // dismiss transient

        final UndoResult result = await c.undoEntry(TaskId('task-1'));

        expect(result, isA<UndoCompleted>());
        expect(reversed, <TaskId>[TaskId('task-1')]);
        expect(c.hasEntry(TaskId('task-1')), isFalse);
        expect(c.hasEntry(TaskId('task-2')), isTrue);
      },
    );

    test('invalidating an entry (a later command) removes reversibility', () {
      final CaptureUndoController c = _controller();
      addTearDown(c.dispose);
      _show(c, task: 'task-1');
      c.debugTick(const Duration(seconds: 8));

      c.invalidateEntry(TaskId('task-1'));

      expect(c.hasEntry(TaskId('task-1')), isFalse);
    });
  });
}
