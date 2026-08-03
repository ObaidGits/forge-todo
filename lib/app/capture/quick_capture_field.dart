import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/capture/quick_capture_controller.dart';
import 'package:forge/app/navigation/forge_navigation_safety.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/redesign/presentation/capture_undo_presenter.dart';
import 'package:forge/features/redesign/presentation/quick_capture_surface.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// The pinned title-only quick capture at the top of Today (R-HOME-003,
/// R-TASK-001, NFR-USAB-001; `UXR-CAP-002`).
///
/// It renders the unified [QuickCaptureSurface] (inline Today variant) over the
/// shared [QuickCaptureController]/[QuickCaptureViewState]/[QuickCaptureIntents]
/// contract, replacing the field's former private text controller / focus node
/// / failure listener / error map (`BASE-005`). Behavior is preserved: title-
/// only capture works offline (R-GEN-001), input is retained on validation or
/// storage failure, committed feedback appears only once the command bus
/// returns a durable receipt (R-GEN-005), and a commit clears + refocuses for
/// rapid batch entry (`UXR-CAP-007`).
final class QuickCaptureField extends ConsumerStatefulWidget {
  const QuickCaptureField({super.key});

  @override
  ConsumerState<QuickCaptureField> createState() => _QuickCaptureFieldState();
}

class _QuickCaptureFieldState extends ConsumerState<QuickCaptureField> {
  static const QuickCaptureScope _scope = QuickCaptureScope.inlineToday;

  // Tracks the last committed task a notice was shown for so batch entry shows
  // exactly one transient notice per commit (coalescing, `UXR-CAP-007`).
  TaskId? _lastNoticeTaskId;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Push the already-localized messages into the controller now that the
    // localizations are available (the controller has no BuildContext).
    ref
        .read(quickCaptureControllerV2Provider(_scope))
        .configureMessages(_messagesOf(context));
  }

  @override
  Widget build(BuildContext context) {
    final QuickCaptureController controller = ref.watch(
      quickCaptureControllerV2Provider(_scope),
    );
    final String? resolvedAreaName = ref.watch(
      quickCaptureResolvedAreaNameProvider,
    );
    final AppLocalizations l10n = context.l10n;

    return ListenableBuilder(
      listenable: controller,
      builder: (BuildContext context, _) {
        final QuickCaptureViewState state = controller.state;
        _maybePresentNotice(controller, state);
        // UXR-CAP-006: the inline Today capture has no cancel button, but a
        // dirty draft is still never silently discarded — a back/pop gesture
        // while the title holds unsaved text is guarded with Keep editing /
        // Discard, and only an explicit Discard clears the transient draft.
        final bool isDirty =
            state.title.trim().isNotEmpty && !state.isCommitting;
        return ForgeDirtyDraftGuard(
          isDirty: isDirty,
          onDiscard: controller.discardDraft,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              QuickCaptureSurface(
                state: state,
                intents: controller,
                titleController: controller.titleController,
                titleFocusNode: controller.titleFocusNode,
                labels: _labelsOf(context),
                variant: QuickCaptureVariant.inlineToday,
                // The inline Today capture is a persistent part of the page,
                // not a transient surface, so it must not seize focus when the
                // route opens: focus goes to the Today heading first
                // (`UXR-A11Y-003`, `UXR-SCR-001` (a)). UXR-CAP-004's
                // focus-on-transition applies to the dialog/sheet variants. The
                // controller still refocuses the field after each commit for
                // rapid batch entry (`UXR-CAP-007`).
                autofocus: false,
                resolvedAreaName: resolvedAreaName,
              ),
              if (state.isCommitted)
                Padding(
                  padding: const EdgeInsets.only(top: ForgeSpacing.xs),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.check_circle,
                        size: 18,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      const SizedBox(width: ForgeSpacing.xxs),
                      Text(
                        l10n.quickCaptureAdded,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  /// Presents the transient Undo notice once per committed capture. It never
  /// moves focus (the controller keeps focus on the inline field for batch
  /// entry, so focus stays at origin, `UXR-CAP-007`).
  void _maybePresentNotice(
    QuickCaptureController controller,
    QuickCaptureViewState state,
  ) {
    final TaskId? taskId = state.committedTaskId;
    final CommandId? commandId = state.committedCommandId;
    if (!state.isCommitted || taskId == null || commandId == null) {
      return;
    }
    if (taskId == _lastNoticeTaskId) {
      return;
    }
    _lastNoticeTaskId = taskId;
    final String name = controller.committedTitle ?? '';
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        presentCaptureUndoNotice(
          ref,
          context,
          taskId: taskId,
          commandId: commandId,
          name: name,
        );
      }
    });
  }
}

/// Builds the already-localized surface labels from the current localizations.
QuickCaptureLabels _labelsOf(BuildContext context) {
  final AppLocalizations l10n = context.l10n;
  return QuickCaptureLabels(
    title: l10n.actionQuickCapture,
    fieldLabel: l10n.quickCaptureLabel,
    fieldHint: l10n.quickCaptureHint,
    submitLabel: l10n.quickCaptureSubmit,
    cancelLabel: l10n.dialogCancel,
    retryLabel: l10n.actionRetry,
  );
}

/// Builds the already-localized controller messages.
QuickCaptureMessages _messagesOf(BuildContext context) {
  final AppLocalizations l10n = context.l10n;
  return QuickCaptureMessages(
    emptyTitle: l10n.quickCaptureEmpty,
    unavailable: l10n.quickCaptureUnavailable,
    storageFailure: l10n.errorStorage,
    unexpected: l10n.errorUnexpected,
  );
}
