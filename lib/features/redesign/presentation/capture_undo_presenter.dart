/// Presents the transient capture [UndoNotice] after a committed capture
/// (`UXR-CAP-007`).
///
/// Capture hosts (the Today inline field, the dialog, and the bottom sheet)
/// call [presentCaptureUndoNotice] on a durable commit. It reads the already-
/// localized notice strings from the [BuildContext] and hands them, plus the
/// committed task's opaque ids and name, to the app-scoped
/// [CaptureUndoController], which owns the single transient notice, its 8 s
/// countdown, and the persistent Undo-creation entry.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/capture/capture_undo_providers.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/forge_keyboard_capability.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/redesign/presentation/capture_undo_controller.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Shows (or coalesces into) the single transient capture success notice.
void presentCaptureUndoNotice(
  WidgetRef ref,
  BuildContext context, {
  required TaskId taskId,
  required CommandId commandId,
  required String name,
}) {
  final AppLocalizations l10n = context.l10n;
  ref
      .read(captureUndoControllerProvider)
      .show(
        taskId: taskId,
        commandId: commandId,
        name: name.trim().isEmpty ? l10n.captureCreatedSummary : name.trim(),
        labels: CaptureUndoLabels(
          summary: l10n.captureCreatedSummary,
          undoLabel: l10n.actionUndo,
          openLabel: l10n.captureOpenAction,
          // Only mention the keyboard chord when there is a keyboard to press it
          // on. This string is part of the notice's accessible description, so on
          // a phone a screen reader was instructing the user to press
          // Control/Command + Z — keys the device does not have. The Undo button
          // itself is always present and is the real affordance.
          shortcutHint: ForgeKeyboardCapability.of(context)
              ? l10n.captureUndoShortcutHint
              : null,
          undoneAnnouncement: l10n.captureUndoneAnnouncement,
          failureMessage: l10n.captureUndoFailed,
        ),
      );
}
