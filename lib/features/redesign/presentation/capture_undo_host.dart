/// The snackbar-like host that presents the transient capture [UndoNotice] and
/// wires its cross-cutting behaviors (`UXR-CAP-007`, `UXR-CAP-009`,
/// `UXR-SAFE-001`; design.md "Quick Capture success feedback").
///
/// It wraps the app content and:
///  * renders the single transient notice from [CaptureUndoController] near the
///    bottom **without stealing focus** (focus stays at the invoking field/FAB);
///  * pauses the active-visibility countdown while the notice or an action has
///    pointer hover, keyboard/switch focus, or assistive-technology focus, and
///    resumes on exit (`UXR-CAP-007`);
///  * routes `Ctrl+Z` / `Cmd+Z` to Undo **only while a notice is active**, so a
///    normal text-editing undo is unaffected otherwise (`UXR-CAP-007`);
///  * makes the "Task creation undone" announcement exactly once (`UXR-CAP-009`);
///  * registers task navigation so **Open** (and
///    [QuickCaptureController.openCreated]) resolve to the task detail route.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/capture/capture_undo_providers.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/components/undo_notice.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/features/redesign/presentation/capture_undo_controller.dart';
import 'package:go_router/go_router.dart';

/// Signature for navigating to a task's detail route. Injected so tests can
/// observe navigation without a full router.
typedef CaptureOpenTask = void Function(TaskId taskId);

/// Wraps [child] with the capture Undo notice overlay and shortcut handling.
///
/// It resolves the app-scoped [CaptureUndoController] from the enclosing
/// [ProviderScope]. When no scope is present (e.g. a bare widget test that
/// mounts the shell without Riverpod) the host degrades to rendering [child]
/// unchanged, so it never forces a `ProviderScope` on hosts that do not use
/// capture.
final class CaptureUndoHost extends StatefulWidget {
  const CaptureUndoHost({required this.child, this.onOpenTask, super.key});

  /// The app content the host overlays.
  final Widget child;

  /// Optional navigation override. When null the host navigates via GoRouter to
  /// `/tasks/:id`.
  final CaptureOpenTask? onOpenTask;

  @override
  State<CaptureUndoHost> createState() => _CaptureUndoHostState();
}

class _CaptureUndoHostState extends State<CaptureUndoHost> {
  CaptureUndoController? _controller;

  bool _atPaused = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _controller ??= _resolveController()
      ?..navigateToTask = _openTask
      ..addListener(_onControllerChanged);
    final CaptureUndoController? controller = _controller;
    if (controller != null) {
      _syncAssistiveTechnologyPause(MediaQuery.accessibleNavigationOf(context));
    }
  }

  CaptureUndoController? _resolveController() {
    try {
      return ProviderScope.containerOf(
        context,
        listen: false,
      ).read(captureUndoControllerProvider);
    } on StateError {
      // No ProviderScope in this tree; capture feedback is inert here.
      return null;
    }
  }

  @override
  void dispose() {
    _controller?.removeListener(_onControllerChanged);
    super.dispose();
  }

  void _openTask(TaskId taskId) {
    if (widget.onOpenTask != null) {
      widget.onOpenTask!(taskId);
      return;
    }
    // Navigate to the opaque task-detail route; the detail heading takes focus
    // on arrival (`UXR-CAP-009`).
    if (mounted) {
      GoRouter.of(context).go('/tasks/${taskId.value}');
    }
  }

  void _onControllerChanged() {
    final String? announcement = _controller?.consumeAnnouncement();
    if (announcement != null && announcement.isNotEmpty) {
      // A single polite announcement; recoverable, never assertive
      // (`UXR-SAFE-004`, `UXR-A11Y-005`).
      unawaited(
        // ignore: deprecated_member_use
        SemanticsService.announce(announcement, TextDirection.ltr),
      );
    }
  }

  /// Pauses/resumes the timer when assistive technology is (de)activated so the
  /// notice does not time out while a screen reader is in use (`UXR-CAP-007`).
  void _syncAssistiveTechnologyPause(bool atActive) {
    if (atActive == _atPaused) {
      return;
    }
    _atPaused = atActive;
    if (atActive) {
      _controller?.pauseTimer();
    } else {
      _controller?.resumeTimer();
    }
  }

  @override
  Widget build(BuildContext context) {
    final CaptureUndoController? controller = _controller;
    if (controller == null) {
      return widget.child;
    }

    return _CaptureUndoShortcuts(
      controller: controller,
      child: Stack(
        children: <Widget>[
          widget.child,
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: SafeArea(
              child: ListenableBuilder(
                listenable: controller,
                builder: (BuildContext context, _) {
                  final UndoNoticeState? state = controller.noticeState;
                  if (state == null) {
                    return const SizedBox.shrink();
                  }
                  return _CaptureNoticeSlot(
                    state: state,
                    controller: controller,
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Positions the notice with the shell's standard inset, and wires the
/// hover/focus timer pause. It never autofocuses, so focus stays at origin.
class _CaptureNoticeSlot extends StatelessWidget {
  const _CaptureNoticeSlot({required this.state, required this.controller});

  final UndoNoticeState state;
  final CaptureUndoController controller;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(ForgeSpacing.md),
      child: Align(
        alignment: Alignment.bottomCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: MouseRegion(
            onEnter: (_) => controller.pauseTimer(),
            onExit: (_) => controller.resumeTimer(),
            child: Focus(
              // Reports keyboard/switch/AT focus entering the notice subtree
              // without ever grabbing focus itself (focus stays at origin).
              canRequestFocus: false,
              onFocusChange: (bool hasFocus) {
                if (hasFocus) {
                  controller.pauseTimer();
                } else {
                  controller.resumeTimer();
                }
              },
              child: Material(
                type: MaterialType.transparency,
                child: UndoNotice(
                  state: state,
                  intents: _CaptureNoticeIntents(controller),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Routes `Ctrl+Z` / `Cmd+Z` to Undo, but only while a notice is active; when
/// inactive the action is disabled so the event propagates to the default
/// text-editing undo (`UXR-CAP-007`).
class _CaptureUndoShortcuts extends StatelessWidget {
  const _CaptureUndoShortcuts({required this.controller, required this.child});

  final CaptureUndoController controller;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Shortcuts(
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.keyZ, control: true):
            _CaptureUndoShortcutIntent(),
        SingleActivator(LogicalKeyboardKey.keyZ, meta: true):
            _CaptureUndoShortcutIntent(),
      },
      child: Actions(
        actions: <Type, Action<Intent>>{
          _CaptureUndoShortcutIntent: _CaptureUndoShortcutAction(controller),
        },
        child: child,
      ),
    );
  }
}

class _CaptureUndoShortcutIntent extends Intent {
  const _CaptureUndoShortcutIntent();
}

class _CaptureUndoShortcutAction extends Action<_CaptureUndoShortcutIntent> {
  _CaptureUndoShortcutAction(this._controller);

  final CaptureUndoController _controller;

  @override
  bool isEnabled(_CaptureUndoShortcutIntent intent) =>
      _controller.hasActiveNotice;

  @override
  bool consumesKey(_CaptureUndoShortcutIntent intent) =>
      _controller.hasActiveNotice;

  @override
  Object? invoke(_CaptureUndoShortcutIntent intent) {
    if (_controller.hasActiveNotice) {
      unawaited(_controller.requestUndo());
    }
    return null;
  }
}

class _CaptureNoticeIntents implements UndoNoticeIntents {
  const _CaptureNoticeIntents(this._controller);

  final CaptureUndoController _controller;

  @override
  void undoRequested() => unawaited(_controller.requestUndo());

  @override
  void openRequested() => _controller.requestOpen();
}
