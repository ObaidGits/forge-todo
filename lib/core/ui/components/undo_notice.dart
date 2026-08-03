/// The shared `UndoNotice` component (`UXR-CMP-001`, `UXR-CMP-003`,
/// `UXR-CMP-004`, `UXR-SAFE-001`, `UXR-SAFE-004`).
///
/// `UndoNotice` is the reversible-first feedback surface: after a recoverable
/// action it summarizes what happened and offers **Undo** first and an optional
/// **Open** second, with an optional timeout/progress hint. It is
/// presentation-only: it receives an immutable [UndoNoticeState] and emits typed
/// [UndoNoticeIntents], and it never touches database tables, network adapters,
/// secure storage, or platform plugins (`UXR-CMP-001`).
///
/// Behavior contract:
///  * Undo is first/primary and Open is second; both are ≥48 dp targets
///    (`UXR-TKN-008`).
///  * Focus stays at the origin — the notice never autofocuses or steals focus.
///  * The available shortcut (e.g. `Ctrl+Z`) is announced in the notice's
///    accessible description (`UXR-SAFE-001`).
///  * The notice makes a **single polite** announcement on appearance; because
///    an Undo consequence is always recoverable it is never assertive
///    (`UXR-SAFE-004`, `UXR-A11Y-005`).
///  * The `visible`, `acting`, and `failed` phases are each rendered with text
///    plus a semantic icon plus the rounded shape, never color alone
///    (`UXR-CMP-004`).
///  * A `UndoNotice` is only appropriate for a **reversible** consequence; a
///    Snackbar host SHALL be used only for such consequences (`UXR-SAFE-001`).
library;

import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_tokens.dart';

/// The phases of an [UndoNotice] (`UXR-CMP-004`).
enum UndoNoticePhase {
  /// The notice is visible and its actions are enabled.
  visible,

  /// An action (Undo or Open) is in flight; actions are disabled.
  acting,

  /// The Undo attempt failed; the notice becomes an actionable error.
  failed,
}

/// Immutable view state for an [UndoNotice] (`UXR-CMP-001`).
@immutable
final class UndoNoticeState {
  const UndoNoticeState({
    required this.phase,
    required this.actionSummary,
    required this.undoLabel,
    this.openLabel,
    this.shortcutHint,
    this.progress,
    this.errorMessage,
  });

  /// The current phase.
  final UndoNoticePhase phase;

  /// The already-localized summary of what happened (e.g. "Task created").
  final String actionSummary;

  /// The already-localized Undo action label (first/primary action).
  final String undoLabel;

  /// The already-localized Open action label (optional second action).
  final String? openLabel;

  /// The already-localized shortcut hint announced with the notice (e.g.
  /// "Press Control+Z to undo"). Included in the accessible description only.
  final String? shortcutHint;

  /// Optional remaining-timeout progress in the range 0..1. When present a
  /// determinate progress hint is shown; when the timer is paused the same
  /// value is simply held (the controller owns the timer).
  final double? progress;

  /// The already-localized error message shown in [UndoNoticePhase.failed].
  final String? errorMessage;

  /// Whether an Open action is offered.
  bool get hasOpen => openLabel != null && openLabel!.isNotEmpty;

  /// Whether the actions are currently enabled.
  bool get actionsEnabled => phase == UndoNoticePhase.visible;
}

/// Typed intents an [UndoNotice] emits (`UXR-CMP-001`).
abstract interface class UndoNoticeIntents {
  /// The user activated Undo (or retried a failed Undo).
  void undoRequested();

  /// The user activated Open.
  void openRequested();
}

/// The shared undo notice. See the library doc comment for the contract.
final class UndoNotice extends StatelessWidget {
  const UndoNotice({required this.state, required this.intents, super.key});

  /// The immutable state to render.
  final UndoNoticeState state;

  /// Sink for typed intents.
  final UndoNoticeIntents intents;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final bool highContrast = MediaQuery.highContrastOf(context);
    final bool failed = state.phase == UndoNoticePhase.failed;

    final Color background = failed
        ? colors.errorContainer
        : colors.inverseSurface;
    final Color foreground = failed
        ? colors.onErrorContainer
        : colors.onInverseSurface;
    final IconData icon = failed
        ? Icons.error_outline
        : Icons.check_circle_outline;

    final String message =
        failed && state.errorMessage != null && state.errorMessage!.isNotEmpty
        ? state.errorMessage!
        : state.actionSummary;

    // The accessible description carries the summary and the shortcut hint so
    // assistive tech announces the reversibility path once (`UXR-SAFE-001`).
    final String announcement = state.shortcutHint != null
        ? '$message. ${state.shortcutHint}'
        : message;

    final ForgeHighContrastOutline? outline = highContrast
        ? ForgeHighContrastOutline.of(colors)
        : null;

    final Widget notice = DecoratedBox(
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(ForgeNoticeTokens.radius),
        border: outline == null
            ? null
            : Border.all(color: outline.color, width: outline.width),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minHeight: ForgeNoticeTokens.minHeight,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            vertical: ForgeNoticeTokens.verticalPadding,
            horizontal: ForgeNoticeTokens.horizontalPadding,
          ),
          child: Row(
            children: <Widget>[
              if (state.phase == UndoNoticePhase.acting)
                SizedBox(
                  width: ForgeSpacing.md,
                  height: ForgeSpacing.md,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    value: state.progress,
                    color: foreground,
                  ),
                )
              else
                ExcludeSemantics(child: Icon(icon, color: foreground)),
              const SizedBox(width: ForgeSpacing.sm),
              Expanded(
                // A single polite announcement carrying the summary and the
                // shortcut hint; the raw Text is excluded so it is not read
                // twice (`UXR-SAFE-001`, `UXR-A11Y-005`). Focus is never moved
                // here, so it stays at the origin.
                child: Semantics(
                  liveRegion: true,
                  label: announcement,
                  child: ExcludeSemantics(
                    child: Text(
                      message,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: foreground,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: ForgeSpacing.sm),
              // Undo is first/primary; Open is second (`UXR-TKN-008`).
              _NoticeAction(
                label: state.undoLabel,
                foreground: foreground,
                emphasized: true,
                onPressed: state.actionsEnabled || failed
                    ? intents.undoRequested
                    : null,
              ),
              if (state.hasOpen) ...<Widget>[
                const SizedBox(width: ForgeSpacing.xs),
                _NoticeAction(
                  label: state.openLabel!,
                  foreground: foreground,
                  emphasized: false,
                  onPressed: state.actionsEnabled
                      ? intents.openRequested
                      : null,
                ),
              ],
            ],
          ),
        ),
      ),
    );

    return notice;
  }
}

class _NoticeAction extends StatelessWidget {
  const _NoticeAction({
    required this.label,
    required this.foreground,
    required this.emphasized,
    required this.onPressed,
  });

  final String label;
  final Color foreground;
  final bool emphasized;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final Size minSize = const Size(
      ForgeNoticeTokens.actionMinSize,
      ForgeNoticeTokens.actionMinSize,
    );
    if (emphasized) {
      return TextButton(
        onPressed: onPressed,
        style: TextButton.styleFrom(
          foregroundColor: foreground,
          minimumSize: minSize,
          textStyle: Theme.of(context).textTheme.labelLarge,
        ),
        child: Text(label),
      );
    }
    return TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        foregroundColor: foreground,
        minimumSize: minSize,
      ),
      child: Text(label),
    );
  }
}
