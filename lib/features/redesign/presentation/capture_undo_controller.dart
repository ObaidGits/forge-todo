/// The Quick Capture success-feedback orchestrator (`UXR-CAP-007`,
/// `UXR-CAP-008`, `UXR-CAP-009`, `UXR-SAFE-001`; design.md "Quick Capture
/// success feedback").
///
/// After a committed capture the app shows exactly one transient [UndoNotice]
/// ("Task created", **Undo** first / **Open** second) with 8 seconds of
/// *active* visibility. This controller owns that transient notice's lifecycle:
///  * an 8 s countdown that **pauses** while the notice or an action has
///    keyboard focus, pointer hover, switch focus, or assistive-technology
///    focus, and resumes on exit (`UXR-CAP-007`);
///  * **atomic first-action-wins** — the first Undo/Open/shortcut activation
///    wins and disables the other (`UXR-SAFE-001`, `UXR-CMP-002`);
///  * `Ctrl+Z`/`Cmd+Z` routes to the same [requestUndo] path (`UXR-CAP-007`);
///  * **coalescing** — during rapid batch entry a newer success replaces the
///    prior transient notice (pointing at the latest creation) rather than
///    stacking, while every committed task stays reversible through the
///    persistent **Undo creation** entries below (`UXR-CAP-007`, `UXR-CAP-008`).
///
/// When the timed notice dismisses (or is coalesced), a persistent **Undo
/// creation** entry remains reachable in the created task's overflow and Recent
/// Activity for the rest of the session, or until a later command changes /
/// deletes that task; it names the task and invokes the *same* canonical
/// superseding command, so reversal never depends on reaching the timed notice
/// (`UXR-CAP-008`).
///
/// The controller is presentation-state only: it never touches storage/network
/// directly. Reversal is delegated to the injected [reverseCreation] (the
/// canonical soft-delete/superseding command), and task navigation to the
/// host-registered [navigateToTask]. Because reversal is delegated rather than
/// bound to a per-surface controller, undo keeps working after the originating
/// dialog/sheet has closed and its controller has been disposed.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/components/undo_notice.dart';
import 'package:forge/features/redesign/domain/capture_timing_constants.dart';
import 'package:forge/features/redesign/presentation/quick_capture_surface.dart';

export 'package:forge/features/redesign/domain/capture_timing_constants.dart'
    show kCaptureUndoActiveVisibility;

/// The already-localized text an active capture [UndoNotice] renders
/// (`UXR-CAP-007`, `UXR-CAP-009`). Supplied by the widget layer because the
/// controller has no [BuildContext].
@immutable
final class CaptureUndoLabels {
  const CaptureUndoLabels({
    required this.summary,
    required this.undoLabel,
    required this.openLabel,
    this.shortcutHint,
    required this.undoneAnnouncement,
    required this.failureMessage,
  });

  /// The success summary, e.g. "Task created".
  final String summary;

  /// The Undo action label (first/primary).
  final String undoLabel;

  /// The Open action label (optional second action).
  final String openLabel;

  /// The accessible shortcut hint announced with the notice, e.g.
  /// "Press Control or Command + Z to undo".
  /// The already-localized keyboard hint, or null when the device has no
  /// physical keyboard.
  ///
  /// Nullable because this string is folded into the notice's accessible
  /// description: announcing "press Control or Command + Z" on a touch-only
  /// device tells the user to use keys that are not there.
  final String? shortcutHint;

  /// The polite announcement made after a successful undo.
  final String undoneAnnouncement;

  /// The actionable-error message shown when undo fails.
  final String failureMessage;
}

/// A persistent, session-scoped **Undo creation** entry (`UXR-CAP-008`).
///
/// One entry exists per committed capture. It names the task and carries the
/// opaque ids needed to invoke the same canonical superseding command that the
/// transient notice used, so reversal survives the notice timing out.
@immutable
final class PersistentUndoEntry {
  const PersistentUndoEntry({
    required this.taskId,
    required this.commandId,
    required this.name,
    required this.sequence,
  });

  /// The created task's opaque id.
  final TaskId taskId;

  /// The command id the creation committed under.
  final CommandId commandId;

  /// The already-localized/display task title used to name the action.
  final String name;

  /// A monotonically increasing sequence so the newest capture sorts first.
  final int sequence;
}

/// Reverses the creation of [taskId] via the canonical superseding command
/// (a soft-delete of the just-created task). Idempotent and first-action-wins;
/// returns the typed [UndoResult].
typedef ReverseCreation = Future<UndoResult> Function(TaskId taskId);

/// Signature of the factory that builds the countdown ticker. Injected so tests
/// can drive the timeout deterministically via [CaptureUndoController.debugTick]
/// instead of wall-clock time.
typedef CaptureUndoTimerFactory =
    Timer Function(Duration interval, void Function(Timer timer) onTick);

/// The app-scoped orchestrator for capture success feedback. It is a
/// [ChangeNotifier]; the host rebuilds via a [ListenableBuilder] and reads
/// [noticeState] / [entries].
final class CaptureUndoController extends ChangeNotifier {
  CaptureUndoController({
    required this.reverseCreation,
    Duration activeVisibility = kCaptureUndoActiveVisibility,
    Duration tickInterval = kCaptureUndoTickInterval,
    CaptureUndoTimerFactory? timerFactory,
  }) : _activeVisibility = activeVisibility,
       _tickInterval = tickInterval,
       _timerFactory = timerFactory ?? Timer.periodic;
  // ignore_for_file: prefer_initializing_formals

  /// Reverses a creation through the canonical superseding command.
  final ReverseCreation reverseCreation;

  final Duration _activeVisibility;
  final Duration _tickInterval;
  final CaptureUndoTimerFactory _timerFactory;

  /// The host-registered navigation used by **Open** and by
  /// [QuickCaptureController.openCreated]. Set once the widget layer (which has
  /// a [BuildContext]/router) mounts; never invoked while null.
  void Function(TaskId taskId)? navigateToTask;

  // ---- transient notice state ---------------------------------------------
  bool _active = false;
  UndoNoticePhase _phase = UndoNoticePhase.visible;
  TaskId? _taskId;
  CaptureUndoLabels? _labels;
  bool _actionTaken = false;
  Duration _remaining = Duration.zero;
  int _pauseDepth = 0;
  Timer? _timer;
  bool _disposed = false;

  // ---- persistent Undo-creation registry (`UXR-CAP-008`) ------------------
  final List<PersistentUndoEntry> _entries = <PersistentUndoEntry>[];
  int _sequence = 0;

  // ---- pending polite announcement ("Task creation undone") ---------------
  String? _pendingAnnouncement;

  /// The immutable state the shared [UndoNotice] renders, or null when no
  /// transient notice is visible.
  UndoNoticeState? get noticeState {
    final CaptureUndoLabels? labels = _labels;
    if (!_active || labels == null) {
      return null;
    }
    return UndoNoticeState(
      phase: _phase,
      actionSummary: labels.summary,
      undoLabel: labels.undoLabel,
      openLabel: labels.openLabel,
      shortcutHint: labels.shortcutHint,
      progress: _phase == UndoNoticePhase.visible ? _remainingFraction : null,
      errorMessage: _phase == UndoNoticePhase.failed
          ? labels.failureMessage
          : null,
    );
  }

  /// Whether a transient notice is currently visible.
  bool get hasActiveNotice => _active;

  /// Whether the active notice's timer is currently paused.
  bool get isPaused => _pauseDepth > 0;

  /// The remaining active-visibility fraction in `0..1` (1 = full).
  double get _remainingFraction {
    if (_activeVisibility.inMicroseconds <= 0) {
      return 0;
    }
    final double f =
        _remaining.inMicroseconds / _activeVisibility.inMicroseconds;
    return f.clamp(0.0, 1.0);
  }

  /// The persistent Undo-creation entries, newest first (`UXR-CAP-008`).
  List<PersistentUndoEntry> get entries {
    final List<PersistentUndoEntry> copy = List<PersistentUndoEntry>.of(
      _entries,
    );
    copy.sort(
      (PersistentUndoEntry a, PersistentUndoEntry b) =>
          b.sequence.compareTo(a.sequence),
    );
    return List<PersistentUndoEntry>.unmodifiable(copy);
  }

  /// Whether the created task still has a reachable persistent Undo entry.
  bool hasEntry(TaskId taskId) =>
      _entries.any((PersistentUndoEntry e) => e.taskId == taskId);

  /// Shows (or coalesces into) the single transient notice for a committed
  /// capture and records/refreshes its persistent Undo-creation entry.
  ///
  /// A new call replaces any prior *transient* notice (pointing at the latest
  /// creation) rather than stacking — the prior creation stays reversible via
  /// its persistent entry (`UXR-CAP-007`, `UXR-CAP-008`).
  void show({
    required TaskId taskId,
    required CommandId commandId,
    required String name,
    required CaptureUndoLabels labels,
  }) {
    if (_disposed) {
      return;
    }
    _registerEntry(taskId, commandId, name);
    _cancelTimer();
    _active = true;
    _phase = UndoNoticePhase.visible;
    _taskId = taskId;
    _labels = labels;
    _actionTaken = false;
    _pauseDepth = 0;
    _remaining = _activeVisibility;
    _startTimer();
    notifyListeners();
  }

  /// Pauses the active-visibility countdown (keyboard/hover/switch/AT focus on
  /// the notice or an action, `UXR-CAP-007`). Balanced by [resumeTimer].
  void pauseTimer() {
    if (!_active) {
      return;
    }
    _pauseDepth++;
  }

  /// Resumes the countdown when the last pause source exits (`UXR-CAP-007`).
  void resumeTimer() {
    if (_pauseDepth > 0) {
      _pauseDepth--;
    }
  }

  /// Activates **Undo**: reverses the creation through the canonical
  /// superseding command. First-action-wins — ignored once Open has won or an
  /// undo is already in flight, but a *failed* undo may be retried
  /// (`UXR-SAFE-001`, `UXR-CAP-009`).
  Future<UndoResult> requestUndo() async {
    if (!_active || _taskId == null) {
      return const UndoUnavailable();
    }
    // First-action-wins: block re-entry unless we are retrying a failed undo.
    if (_actionTaken && _phase != UndoNoticePhase.failed) {
      return const UndoUnavailable();
    }
    final TaskId taskId = _taskId!;
    _actionTaken = true;
    _phase = UndoNoticePhase.acting;
    _cancelTimer();
    notifyListeners();

    final UndoResult result = await reverseCreation(taskId);
    if (_disposed) {
      return result;
    }
    if (result is UndoCompleted) {
      _removeEntry(taskId);
      _pendingAnnouncement = _labels?.undoneAnnouncement;
      _clearNotice();
    } else {
      // Retained task: the notice/action becomes an actionable error and no new
      // control is focused; Undo may be retried (`UXR-CAP-009`).
      _phase = UndoNoticePhase.failed;
      notifyListeners();
    }
    return result;
  }

  /// Activates **Open**: navigates to the committed task. First-action-wins —
  /// ignored once Undo has won or is in flight (`UXR-SAFE-001`, `UXR-CAP-009`).
  void requestOpen() {
    if (!_active || _actionTaken || _taskId == null) {
      return;
    }
    _actionTaken = true;
    final TaskId taskId = _taskId!;
    _clearNotice();
    navigateToTask?.call(taskId);
  }

  /// Reverses a specific persistent entry (from the created task's overflow or
  /// Recent Activity) using the same canonical superseding command
  /// (`UXR-CAP-008`).
  Future<UndoResult> undoEntry(TaskId taskId) async {
    final UndoResult result = await reverseCreation(taskId);
    if (_disposed) {
      return result;
    }
    if (result is UndoCompleted) {
      _removeEntry(taskId);
      _pendingAnnouncement = _labels?.undoneAnnouncement;
      if (_taskId == taskId) {
        _clearNotice();
      } else {
        notifyListeners();
      }
    }
    return result;
  }

  /// Drops the persistent entry for [taskId] because a later command changed or
  /// deleted that task, so its creation is no longer the reversible state
  /// (`UXR-CAP-008`).
  void invalidateEntry(TaskId taskId) {
    if (_removeEntry(taskId)) {
      if (_taskId == taskId && _active) {
        _clearNotice();
      } else {
        notifyListeners();
      }
    }
  }

  /// Returns and clears any pending polite announcement (e.g. "Task creation
  /// undone") so the host announces it exactly once (`UXR-CAP-009`).
  String? consumeAnnouncement() {
    final String? pending = _pendingAnnouncement;
    _pendingAnnouncement = null;
    return pending;
  }

  /// Dismisses the transient notice without reversing anything (used by the
  /// timeout and by explicit dismissal). Persistent entries are retained.
  void dismiss() {
    if (_active) {
      _clearNotice();
    }
  }

  /// Advances the countdown by [delta] for deterministic tests. Mirrors exactly
  /// what the periodic ticker does per tick.
  @visibleForTesting
  void debugTick(Duration delta) => _handleTick(delta);

  // ---- internals ----------------------------------------------------------

  void _startTimer() {
    _timer = _timerFactory(_tickInterval, (_) => _handleTick(_tickInterval));
  }

  void _cancelTimer() {
    _timer?.cancel();
    _timer = null;
  }

  void _handleTick(Duration delta) {
    if (!_active ||
        _disposed ||
        isPaused ||
        _phase != UndoNoticePhase.visible) {
      return;
    }
    _remaining -= delta;
    if (_remaining <= Duration.zero) {
      _remaining = Duration.zero;
      // Timeout dismisses only the transient notice; the persistent Undo
      // creation entry stays reachable (`UXR-CAP-008`).
      _clearNotice();
      return;
    }
    notifyListeners();
  }

  void _clearNotice() {
    _cancelTimer();
    _active = false;
    _phase = UndoNoticePhase.visible;
    _taskId = null;
    _pauseDepth = 0;
    _remaining = Duration.zero;
    notifyListeners();
  }

  void _registerEntry(TaskId taskId, CommandId commandId, String name) {
    _entries.removeWhere((PersistentUndoEntry e) => e.taskId == taskId);
    _entries.add(
      PersistentUndoEntry(
        taskId: taskId,
        commandId: commandId,
        name: name,
        sequence: _sequence++,
      ),
    );
  }

  bool _removeEntry(TaskId taskId) {
    final int before = _entries.length;
    _entries.removeWhere((PersistentUndoEntry e) => e.taskId == taskId);
    return _entries.length != before;
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelTimer();
    super.dispose();
  }
}
