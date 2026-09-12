/// Routes verified focus widget commands to the durable focus command service
/// (R-WIDGET-003, R-FOCUS-001..003, R-GEN-005).
///
/// ## Why the widget needs three actions and not a link
///
/// The Focus countdown widget used to be a label that launched the app. Starting
/// a 25-minute block therefore cost a cold start, a route change, and two taps —
/// so the widget was strictly worse than the app icon. These three actions make
/// the surface self-sufficient: start, pause/resume, stop, all committed from the
/// home screen.
///
/// ## Resolving the target
///
/// Only [WidgetIntentAction.startFocus] can be issued without an existing
/// session, and it deliberately starts a **count-up** session rather than a
/// preset: a home-screen button cannot ask which preset the user meant, and a
/// silently-chosen 25-minute timer would be a decision Forge made for them.
///
/// Pause/resume and stop act on whatever session is actually open, read at
/// execution time rather than trusted from the intent. The widget's snapshot may
/// be seconds old, and acting on a session id from a stale snapshot could end a
/// session the user already ended and restarted. The intent's target is
/// therefore treated as a hint, never as authority.
library;

import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/focus/application/focus_command_service.dart';
import 'package:forge/features/focus/application/focus_commands.dart';
import 'package:forge/features/focus/application/focus_today_contract.dart';
import 'package:forge/features/widgets/application/widget_bridge.dart';
import 'package:forge/features/widgets/domain/widget_intent.dart';

/// Session status wire values this handler branches on. Compared as strings so
/// the widgets feature does not import the focus domain's enums.
const String _statusRunning = 'running';
const String _statusPaused = 'paused';

final class FocusWidgetCommandHandler implements WidgetCommandHandler {
  const FocusWidgetCommandHandler({
    required this.commands,
    required this.today,
    required this.defaultLifeAreaId,
  });

  final FocusCommandService commands;
  final FocusTodayContract today;
  final LifeAreaId defaultLifeAreaId;

  @override
  bool supports(WidgetIntentAction action) =>
      action == WidgetIntentAction.startFocus ||
      action == WidgetIntentAction.toggleFocus ||
      action == WidgetIntentAction.stopFocus;

  @override
  Future<Result<CommittedCommandResult>> handle(
    VerifiedWidgetCommand command,
  ) async {
    final ProfileId profileId = ProfileId(command.profileId);
    final CommandId commandId = CommandId(command.derivedCommandId);

    if (command.action == WidgetIntentAction.startFocus) {
      return commands.start(
        commandId: commandId,
        profileId: profileId,
        input: StartFocusSessionInput.countUp(
          lifeAreaId: defaultLifeAreaId.value,
        ),
      );
    }

    final FocusTodaySnapshot? open = await today.activeSession(profileId);
    if (open == null) {
      // The session ended between the render and the tap. Reporting this rather
      // than inventing a target keeps the widget's next refresh honest.
      return const Failed<CommittedCommandResult>(
        Failure(
          kind: FailureKind.conflict,
          code: 'widget_focus_no_open_session',
          safeMessageKey: 'error.widget.action_stale',
          retryable: false,
        ),
      );
    }

    if (command.action == WidgetIntentAction.stopFocus) {
      return commands.end(
        commandId: commandId,
        profileId: profileId,
        input: EndFocusSessionInput(sessionId: open.sessionId),
      );
    }

    return switch (open.statusWire) {
      _statusRunning => commands.pause(
        commandId: commandId,
        profileId: profileId,
        input: PauseFocusSessionInput(sessionId: open.sessionId),
      ),
      _statusPaused => commands.resume(
        commandId: commandId,
        profileId: profileId,
        input: ResumeFocusSessionInput(sessionId: open.sessionId),
      ),
      _ => const Failed<CommittedCommandResult>(
        Failure(
          kind: FailureKind.conflict,
          code: 'widget_focus_not_togglable',
          safeMessageKey: 'error.widget.action_stale',
          retryable: false,
        ),
      ),
    };
  }
}
