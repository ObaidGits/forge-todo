/// The compact **Quick Capture** modal bottom sheet host (`UXR-CAP-001`,
/// `UXR-CAP-002`; design.md "Quick Capture definitive interaction").
///
/// This is the surface the compact 56 dp Ember capture FAB opens. It renders
/// the unified [QuickCaptureSurface] (bottom-sheet variant) over the shared
/// [QuickCaptureController]/[QuickCaptureViewState]/[QuickCaptureIntents]
/// contract — the same presentation ownership the Today inline field and the
/// desktop dialog use (`UXR-CAP-002`) — so it commits explicit local state
/// through the command bus and only closes once a durable receipt is returned.
/// Input is retained on validation or storage failure.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/capture/quick_capture_controller.dart';
import 'package:forge/app/navigation/forge_navigation_safety.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/components/presentation_contracts.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/redesign/presentation/capture_undo_presenter.dart';
import 'package:forge/features/redesign/presentation/quick_capture_surface.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Opens the title-only Quick Capture as a compact modal bottom sheet
/// (`UXR-CAP-001`). Invoked by the compact capture FAB.
///
/// [initialTitle] optionally seeds the title field — used by the supported
/// mobile share-intent prefill path so shared text opens through the same
/// surface. It never overwrites text the user has already entered.
Future<void> showQuickCaptureBottomSheet(
  BuildContext context, {
  String? initialTitle,
}) {
  return showModalBottomSheet<void>(
    context: context,
    // The IME/keyboard inset is handled inside the surface's bottom-sheet
    // variant (it pads by `MediaQuery.viewInsetsOf`), so the sheet stays
    // scroll-controlled and the field remains visible above the keyboard.
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(ForgeDialogTokens.radius),
      ),
    ),
    builder: (BuildContext sheetContext) =>
        _QuickCaptureBottomSheet(initialTitle: initialTitle),
  );
}

class _QuickCaptureBottomSheet extends ConsumerStatefulWidget {
  const _QuickCaptureBottomSheet({this.initialTitle});

  final String? initialTitle;

  @override
  ConsumerState<_QuickCaptureBottomSheet> createState() =>
      _QuickCaptureBottomSheetState();
}

class _QuickCaptureBottomSheetState
    extends ConsumerState<_QuickCaptureBottomSheet> {
  static const QuickCaptureScope _scope = QuickCaptureScope.bottomSheet;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final QuickCaptureController controller = ref.read(
      quickCaptureControllerV2Provider(_scope),
    )..configureMessages(_sheetMessagesOf(context));
    if (widget.initialTitle case final String title) {
      controller.prefillTitle(title);
    }
  }

  void _close() {
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  /// Asks the user to Keep editing / Discard draft when a dirty capture is
  /// cancelled, reusing the shared dirty-draft confirmation (`UXR-CAP-006`).
  Future<bool> _confirmDiscard() async {
    if (!mounted) {
      return false;
    }
    return confirmDiscardDraft(context);
  }

  void _present(TaskId taskId, CommandId commandId, String name) {
    presentCaptureUndoNotice(
      ref,
      context,
      taskId: taskId,
      commandId: commandId,
      name: name,
    );
  }

  @override
  Widget build(BuildContext context) {
    final QuickCaptureController controller = ref.watch(
      quickCaptureControllerV2Provider(_scope),
    );
    final String? resolvedAreaName = ref.watch(
      quickCaptureResolvedAreaNameProvider,
    );

    return ListenableBuilder(
      listenable: controller,
      builder: (BuildContext context, _) {
        return QuickCaptureSurface(
          state: controller.state,
          intents: _BottomSheetCaptureIntents(
            controller,
            _close,
            _present,
            _confirmDiscard,
          ),
          titleController: controller.titleController,
          titleFocusNode: controller.titleFocusNode,
          labels: _sheetLabelsOf(context),
          variant: QuickCaptureVariant.bottomSheet,
          resolvedAreaName: resolvedAreaName,
        );
      },
    );
  }
}

/// Wraps the shared controller so the sheet closes on a committed submit and on
/// cancel, while all other intents delegate unchanged. This keeps the
/// [QuickCaptureSurface] presentation-generic (`UXR-CAP-002`).
class _BottomSheetCaptureIntents implements QuickCaptureIntents {
  const _BottomSheetCaptureIntents(
    this._delegate,
    this._onClose,
    this._onCommitted,
    this._confirmDiscard,
  );

  final QuickCaptureController _delegate;
  final VoidCallback _onClose;
  final void Function(TaskId taskId, CommandId commandId, String name)
  _onCommitted;
  final Future<bool> Function() _confirmDiscard;

  @override
  void titleChanged(String value, {required bool isImeComposing}) =>
      _delegate.titleChanged(value, isImeComposing: isImeComposing);

  @override
  void areaSelected(LifeAreaId areaId) => _delegate.areaSelected(areaId);

  @override
  void dueIntentSelected(DueIntent value) => _delegate.dueIntentSelected(value);

  @override
  void detailsRequested() => _delegate.detailsRequested();

  @override
  Future<CommitResult<TaskId>> submit() async {
    final CommitResult<TaskId> result = await _delegate.submit();
    if (result is CommitCommitted<TaskId>) {
      final CommandId? commandId = _delegate.state.committedCommandId;
      if (commandId != null) {
        _onCommitted(result.value, commandId, _delegate.committedTitle ?? '');
      }
      _onClose();
    }
    return result;
  }

  @override
  Future<CommitResult<TaskId>> retry() async {
    final CommitResult<TaskId> result = await _delegate.retry();
    if (result is CommitCommitted<TaskId>) {
      final CommandId? commandId = _delegate.state.committedCommandId;
      if (commandId != null) {
        _onCommitted(result.value, commandId, _delegate.committedTitle ?? '');
      }
      _onClose();
    }
    return result;
  }

  @override
  Future<CancelResult> cancelRequested() async {
    // UXR-CAP-006: an unchanged capture closes immediately; a dirty draft is
    // never silently discarded — the user must choose Keep editing / Discard.
    final CancelResult result = await _delegate.cancelRequested();
    switch (result) {
      case CancelClosed():
        _onClose();
      case CancelNeedsConfirmation():
        final bool discard = await _confirmDiscard();
        if (discard) {
          _delegate.discardDraft();
          _onClose();
        }
    }
    return result;
  }

  @override
  Future<UndoResult> undo(CommandId commandId) => _delegate.undo(commandId);

  @override
  void openCreated(TaskId taskId) => _delegate.openCreated(taskId);
}

QuickCaptureLabels _sheetLabelsOf(BuildContext context) {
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

QuickCaptureMessages _sheetMessagesOf(BuildContext context) {
  final AppLocalizations l10n = context.l10n;
  return QuickCaptureMessages(
    emptyTitle: l10n.quickCaptureEmpty,
    unavailable: l10n.quickCaptureUnavailable,
    storageFailure: l10n.errorStorage,
    unexpected: l10n.errorUnexpected,
  );
}
