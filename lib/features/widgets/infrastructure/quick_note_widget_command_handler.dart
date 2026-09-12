/// Routes a verified quick-capture widget command to the notes append contract
/// (R-WIDGET-003, R-WIDGET-004, R-NOTE-001, R-GEN-005).
///
/// ## Where the text comes from
///
/// Not from the intent. Android widgets cannot host a text field, so capture
/// happens in a native surface (voice recognition, the clipboard, or a small
/// floating box) which stages the text in Forge's own private container and
/// hands back only an opaque one-shot key. This handler exchanges that key for
/// the text, then forgets it.
///
/// That indirection is the whole point: a `forge://widget/intent` link is carried
/// by a PendingIntent through the OS work queue, so text placed in it would leave
/// note content in logs and system structures Forge does not control. A key
/// leaks nothing, and a replayed link finds the key already consumed.
///
/// A missing key is therefore a normal outcome — a duplicate delivery, or a
/// capture the user cancelled — and is reported as a validation failure rather
/// than committing an empty note.
library;

import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/notes/application/note_quick_capture_contract.dart';
import 'package:forge/features/widgets/application/widget_bridge.dart';
import 'package:forge/features/widgets/domain/widget_intent.dart';

final class QuickNoteWidgetCommandHandler implements WidgetCommandHandler {
  const QuickNoteWidgetCommandHandler({
    required this.capture,
    required this.channel,
  });

  final NoteQuickCaptureContract capture;
  final WidgetHostChannel channel;

  @override
  bool supports(WidgetIntentAction action) =>
      action == WidgetIntentAction.appendQuickNote;

  @override
  Future<Result<CommittedCommandResult>> handle(
    VerifiedWidgetCommand command,
  ) async {
    final String? staged = await channel.takeStagedCapture(
      command.targetEntityId,
    );
    if (staged == null || staged.trim().isEmpty) {
      return const Failed<CommittedCommandResult>(
        Failure(
          kind: FailureKind.validation,
          code: 'widget_capture_not_staged',
          safeMessageKey: 'error.widget.capture_empty',
          retryable: false,
        ),
      );
    }
    return capture.appendToQuickNote(
      commandId: CommandId(command.derivedCommandId),
      profileId: ProfileId(command.profileId),
      text: staged,
    );
  }
}
