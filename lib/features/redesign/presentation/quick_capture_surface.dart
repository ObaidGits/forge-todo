/// The unified **Quick Capture** presentation contract and surface
/// (`UXR-CAP-002`, `UXR-CAP-003`, `UXR-CAP-004`, `UXR-CAP-005`, `UXR-CMP-002`;
/// design.md "Typed presentation interface" + "Shared component contracts").
///
/// Before this contract the Today pinned field and the global capture dialog
/// each owned a *separate* [TextEditingController]/[FocusNode]/failure
/// listener/error map over one shared command provider — duplicated
/// presentation ownership that could drift (`BASE-005`). This file replaces
/// that with one immutable [QuickCaptureViewState] and one typed
/// [QuickCaptureIntents] contract shared by every capture presentation
/// (dialog, bottom sheet, and the inline Today variant), satisfying the
/// "presentation ownership SHALL NOT be duplicated across surfaces" rule
/// (`UXR-CAP-002`).
///
/// The [QuickCaptureSurface] widget is **presentation-only**: it receives the
/// immutable view state and emits typed intents, and it never touches database
/// tables, network adapters, secure storage, or platform plugins
/// (`UXR-CMP-001`, design Property 8). The route/controller layer
/// ([QuickCaptureController]) owns and disposes the single title
/// [TextEditingController]/[FocusNode], maps application state to
/// [QuickCaptureViewState], serializes duplicate submits, and implements the
/// intents. This surface *receives* those controllers (it does not own them),
/// which is the standard Flutter pattern and keeps ownership single-sourced.
///
/// It consumes Forge Foundry tokens only (no raw color / spacing / radius /
/// duration literals, `UXR-TKN-001`) and never relies on color alone: every
/// state carries an explicit label, and errors surface as text.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/components/presentation_contracts.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/icons/forge_icon.dart';
import 'package:forge/core/ui/icons/forge_icon_token.dart';
import 'package:forge/features/redesign/domain/creation_area_context.dart';
import 'package:forge/features/redesign/presentation/resolved_area_chip.dart';

/// The mutually-exclusive phases of the Quick Capture state machine
/// (`UXR-CAP-003`; design.md "State machine").
///
/// The design's lifecycle `closed → editing → committing → committed` with the
/// `editing → validationFailure → editing` and `editing → storageFailure →
/// editing` branches maps to these values. [idle] is the "closed"/calm phase a
/// freshly-opened surface starts in; [composing] is the design's "editing"
/// phase (the user has interacted / is composing a title). The undo/open
/// transitions (`committed → undoing → undone`, `committed → openingCreated →
/// opened`) are owned by the success-feedback work (task 5.4) and are not
/// rendered by this surface.
enum CapturePhase {
  /// The surface is open and calm; the title is empty and untouched.
  idle,

  /// The user is editing/composing the title (the design's "editing" state).
  composing,

  /// A submit is in flight; the local transaction has not yet resolved. Submit
  /// is locked so a duplicate submit is ignored (`UXR-CMP-002`, `UXR-CAP-004`).
  committing,

  /// The local transaction committed durably; a task id is available.
  committed,

  /// The last submit failed validation (e.g. an empty title). No command was
  /// dispatched for the empty-title case (`UXR-CAP-004`, `UXR-CAP-005`).
  validationFailure,

  /// The last submit failed at storage; all input is retained (`UXR-CAP-005`).
  storageFailure,
}

/// The capture fields that can carry an inline error message (`UXR-CAP-005`).
enum CaptureField {
  /// The task title field.
  title,

  /// The resolved creation area.
  area,

  /// The due-date field.
  due,

  /// A general, non-field-specific failure (e.g. storage unavailable).
  general,
}

/// Which presentation the shared surface renders (design "dialog desktop,
/// bottom sheet compact, inline Today variant"; `UXR-CAP-002`).
enum QuickCaptureVariant {
  /// The desktop/medium+ modal dialog.
  dialog,

  /// The compact modal bottom sheet.
  bottomSheet,

  /// The inline Today field (single primary capture affordance on Today).
  inlineToday,
}

/// The typed outcome of [QuickCaptureIntents.cancelRequested] (`UXR-CAP-006`).
///
/// Full dirty-cancel handling (Keep editing / Discard draft) is delivered by
/// task 5.5; this sealed shape lets a surface distinguish an immediate close
/// (nothing to lose) from a request that needs confirmation.
@immutable
sealed class CancelResult {
  const CancelResult();
}

/// The surface closed immediately because there was nothing dirty to lose.
@immutable
final class CancelClosed extends CancelResult {
  const CancelClosed();
}

/// The draft is dirty; the caller SHALL confirm (Keep editing / Discard draft)
/// before discarding (`UXR-CAP-006`).
@immutable
final class CancelNeedsConfirmation extends CancelResult {
  const CancelNeedsConfirmation();
}

/// The typed outcome of [QuickCaptureIntents.undo] (`UXR-CAP-007`).
///
/// The Undo notice/flow itself is delivered by task 5.4; this shape completes
/// the contract so the interface is stable.
@immutable
sealed class UndoResult {
  const UndoResult();
}

/// The creation was reversed by the canonical superseding command.
@immutable
final class UndoCompleted extends UndoResult {
  const UndoCompleted();
}

/// The Undo attempt failed; the task is retained.
@immutable
final class UndoFailed extends UndoResult {
  const UndoFailed(this.message);

  /// The already-localized failure message.
  final String message;
}

/// Undo is no longer available (a later command changed/deleted the task).
@immutable
final class UndoUnavailable extends UndoResult {
  const UndoUnavailable();
}

/// The single immutable view state shared by every Quick Capture presentation
/// (`UXR-CAP-002`; design's `QuickCaptureViewState`).
///
/// All display error strings in [errors] are already localized by the
/// controller/route layer; the surface performs no string assembly.
@immutable
final class QuickCaptureViewState {
  const QuickCaptureViewState({
    required this.title,
    required this.isImeComposing,
    required this.area,
    required this.due,
    required this.phase,
    required this.errors,
    required this.canSubmit,
    this.committedTaskId,
    this.committedCommandId,
  });

  /// A calm, empty starting state resolving to the Personal fallback area.
  const QuickCaptureViewState.initial()
    : title = '',
      isImeComposing = false,
      area = CreationAreaContext.personal,
      due = const NoDueIntent(),
      phase = CapturePhase.idle,
      errors = const <CaptureField, String>{},
      canSubmit = false,
      committedTaskId = null,
      committedCommandId = null;

  /// The current title text.
  final String title;

  /// Whether the platform IME is mid-composition. Enter SHALL NOT submit while
  /// this is true (`UXR-CAP-004`).
  final bool isImeComposing;

  /// The resolved creation area a committed task inherits (`UXR-CAP-005`,
  /// `UXR-CTX-005`).
  final CreationAreaContext area;

  /// The mutually-exclusive due intent (unset unless invoked from an explicit
  /// date context, `UXR-CAP-005`).
  final DueIntent due;

  /// The current state-machine phase (`UXR-CAP-003`).
  final CapturePhase phase;

  /// Already-localized inline error messages keyed by field (`UXR-CAP-005`).
  final Map<CaptureField, String> errors;

  /// Whether the surface may dispatch a submit right now. False while
  /// committing (the single-flight lock, `UXR-CMP-002`).
  final bool canSubmit;

  /// The committed task id, present only in [CapturePhase.committed].
  final TaskId? committedTaskId;

  /// The command id the commit used, present only in [CapturePhase.committed].
  final CommandId? committedCommandId;

  /// Whether a submit is currently in flight (the duplicate-submit lock is
  /// engaged, `UXR-CMP-002`).
  bool get isCommitting => phase == CapturePhase.committing;

  /// Whether the last transaction committed durably.
  bool get isCommitted => phase == CapturePhase.committed;

  /// The inline title error, if any.
  String? get titleError => errors[CaptureField.title];

  /// A general (non-field) error, if any.
  String? get generalError => errors[CaptureField.general];

  /// Whether the resolved area should be shown as an editable chip: a
  /// non-Personal resolved area (`UXR-CTX-005`).
  bool get showsResolvedAreaChip => area.hasResolvedArea;

  QuickCaptureViewState copyWith({
    String? title,
    bool? isImeComposing,
    CreationAreaContext? area,
    DueIntent? due,
    CapturePhase? phase,
    Map<CaptureField, String>? errors,
    bool? canSubmit,
    TaskId? committedTaskId,
    CommandId? committedCommandId,
  }) {
    return QuickCaptureViewState(
      title: title ?? this.title,
      isImeComposing: isImeComposing ?? this.isImeComposing,
      area: area ?? this.area,
      due: due ?? this.due,
      phase: phase ?? this.phase,
      errors: errors ?? this.errors,
      canSubmit: canSubmit ?? this.canSubmit,
      committedTaskId: committedTaskId ?? this.committedTaskId,
      committedCommandId: committedCommandId ?? this.committedCommandId,
    );
  }
}

/// The single typed intents contract every capture presentation emits
/// (`UXR-CAP-002`; design's `QuickCaptureIntents`).
///
/// The controller/route layer implements these and owns all side effects.
abstract interface class QuickCaptureIntents {
  /// The title text changed; [isImeComposing] reports whether the platform IME
  /// is mid-composition so Enter submission can be gated (`UXR-CAP-004`).
  void titleChanged(String value, {required bool isImeComposing});

  /// The user explicitly selected a creation area (`UXR-CTX-005`).
  void areaSelected(LifeAreaId areaId);

  /// The user chose a due intent.
  void dueIntentSelected(DueIntent value);

  /// The user asked to expand the "Add details" region (`UXR-CAP-005`).
  void detailsRequested();

  /// Submits the capture. Single-flight: a duplicate call while a submit is in
  /// flight is ignored and the in-flight future is returned. Resolves only
  /// after the local transaction commits or fails (`UXR-CMP-002`,
  /// `UXR-CAP-004`).
  Future<CommitResult<TaskId>> submit();

  /// Re-submits the retained input after a storage failure (`UXR-CAP-010`,
  /// `UXR-SAFE-003`). A retry is a *new* attempt: it retains all input, uses a
  /// fresh command id, and honors the same single-flight lock as [submit].
  Future<CommitResult<TaskId>> retry();

  /// Requests cancel; the result reports whether the surface closed or needs a
  /// dirty-discard confirmation (`UXR-CAP-006`).
  Future<CancelResult> cancelRequested();

  /// Reverses the creation identified by [commandId] (`UXR-CAP-007`; the notice
  /// is task 5.4).
  Future<UndoResult> undo(CommandId commandId);

  /// Opens the committed task (`UXR-CAP-007`; the flow is task 5.4).
  void openCreated(TaskId taskId);
}

/// The already-localized labels the surface renders (`UXR-LOC-002` is satisfied
/// outside the reusable component; design "already localized").
@immutable
final class QuickCaptureLabels {
  const QuickCaptureLabels({
    required this.title,
    required this.fieldLabel,
    required this.fieldHint,
    required this.submitLabel,
    required this.cancelLabel,
    required this.retryLabel,
    this.editAreaSemanticLabel,
  });

  /// The surface heading, e.g. "Quick Capture".
  final String title;

  /// The title field's persistent label.
  final String fieldLabel;

  /// The title field's hint/placeholder.
  final String fieldHint;

  /// The Create/submit action label.
  final String submitLabel;

  /// The Cancel action label.
  final String cancelLabel;

  /// The Retry action label shown on a storage failure (`UXR-CAP-010`).
  final String retryLabel;

  /// Optional accessible label for the resolved-area chip's edit affordance.
  final String? editAreaSemanticLabel;
}

/// The unified Quick Capture surface. See the library doc comment for the
/// contract. Renders the [variant] presentation over one shared view
/// state/intents pair.
final class QuickCaptureSurface extends StatefulWidget {
  const QuickCaptureSurface({
    required this.state,
    required this.intents,
    required this.titleController,
    required this.titleFocusNode,
    required this.labels,
    required this.variant,
    this.resolvedAreaName,
    this.autofocus = true,
    super.key,
  });

  /// The immutable view state to render.
  final QuickCaptureViewState state;

  /// Sink for typed intents.
  final QuickCaptureIntents intents;

  /// The controller-owned title controller (received, never owned here).
  final TextEditingController titleController;

  /// The controller-owned title focus node (received, never owned here).
  final FocusNode titleFocusNode;

  /// The already-localized labels.
  final QuickCaptureLabels labels;

  /// Which presentation to render.
  final QuickCaptureVariant variant;

  /// The already-localized resolved-area display name, shown in the editable
  /// chip when the area is non-Personal (`UXR-CTX-005`). When null the chip is
  /// not shown even if [QuickCaptureViewState.showsResolvedAreaChip] is true.
  final String? resolvedAreaName;

  /// Whether to move focus to the title on appearance (`UXR-CAP-004`). Disabled
  /// by galleries/tests that render many surfaces at once.
  final bool autofocus;

  @override
  State<QuickCaptureSurface> createState() => _QuickCaptureSurfaceState();
}

class _QuickCaptureSurfaceState extends State<QuickCaptureSurface> {
  @override
  void initState() {
    super.initState();
    // UXR-CAP-004: the title receives focus after the surface transition
    // completes. We do not own the focus node; we only request focus on it.
    if (widget.autofocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          widget.titleFocusNode.requestFocus();
        }
      });
    }
  }

  bool get _canSubmitNow =>
      widget.state.canSubmit && !widget.state.isCommitting;

  void _handleChanged(String value) {
    // Derive IME composition state from the controller's live value so Enter
    // submission can be gated while composing (`UXR-CAP-004`).
    widget.intents.titleChanged(
      value,
      isImeComposing: widget.titleController.value.composing.isValid,
    );
  }

  Future<void> _submit() async {
    if (!_canSubmitNow) {
      return;
    }
    await widget.intents.submit();
  }

  /// Intercepts Enter so it submits only when IME composition is complete and
  /// Shift is not held; `Shift+Enter` never submits (`UXR-CAP-004`).
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    final bool isEnter =
        event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;
    if (!isEnter) {
      return KeyEventResult.ignored;
    }
    final bool shiftHeld = HardwareKeyboard.instance.isShiftPressed;
    if (shiftHeld) {
      // Shift+Enter never submits; consume it so the field's onSubmitted does
      // not fire (`UXR-CAP-004`).
      return KeyEventResult.handled;
    }
    if (widget.state.isImeComposing) {
      // Enter is confirming an IME composition, not submitting. Let the IME /
      // field handle it (do not consume) so composition can complete.
      return KeyEventResult.ignored;
    }
    unawaited(_submit());
    return KeyEventResult.handled;
  }

  Widget _buildField(BuildContext context) {
    return Focus(
      onKeyEvent: _onKey,
      // The child TextField owns editing; we only observe Enter.
      skipTraversal: true,
      canRequestFocus: false,
      child: TextField(
        controller: widget.titleController,
        focusNode: widget.titleFocusNode,
        textInputAction: TextInputAction.done,
        onChanged: _handleChanged,
        // onSubmitted still fires for platforms/paths where the raw key is not
        // observed; it is gated the same way.
        onSubmitted: (_) {
          if (!widget.state.isImeComposing) {
            unawaited(_submit());
          }
        },
        decoration: InputDecoration(
          labelText: widget.labels.fieldLabel,
          hintText: widget.labels.fieldHint,
          errorText: widget.state.titleError,
          prefixIcon: const ForgeIcon.decorative(ForgeIconToken.capture),
        ),
      ),
    );
  }

  Widget _buildAreaChip(BuildContext context) {
    // UXR-CTX-005: show the editable resolved-area chip before commit when the
    // resolved area is not Personal.
    if (!widget.state.showsResolvedAreaChip ||
        widget.resolvedAreaName == null) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: ForgeSpacing.xs),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: ResolvedAreaChip(
          state: ResolvedAreaChipViewState(areaName: widget.resolvedAreaName!),
          intents: _AreaChipIntents(widget.intents),
          semanticLabel: widget.labels.editAreaSemanticLabel,
        ),
      ),
    );
  }

  Widget _buildSubmitButton(BuildContext context) {
    final bool committing = widget.state.isCommitting;
    return SizedBox(
      height: ForgeSizes.minimumInteractiveDimension,
      child: FilledButton(
        onPressed: committing ? null : _submit,
        child: committing
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Text(widget.labels.submitLabel),
      ),
    );
  }

  Widget? _buildGeneralError(BuildContext context) {
    final String? message = widget.state.generalError;
    if (message == null || message.isEmpty) {
      return null;
    }
    final ThemeData theme = Theme.of(context);
    // UXR-CAP-010 / UXR-SAFE-003: a storage failure retains all input and
    // offers Retry. The failure is reported as text (never color alone) and the
    // Retry action re-submits the retained input. Sync status is never shown
    // inside capture (this surface renders no StatusIndicator in any phase).
    final bool offerRetry = widget.state.phase == CapturePhase.storageFailure;
    return Padding(
      padding: const EdgeInsets.only(top: ForgeSpacing.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              ExcludeSemantics(
                child: Icon(
                  Icons.error_outline,
                  size: 18,
                  color: theme.colorScheme.error,
                ),
              ),
              const SizedBox(width: ForgeSpacing.xxs),
              Expanded(
                child: Text(
                  message,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ),
            ],
          ),
          if (offerRetry)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(
                onPressed: widget.state.isCommitting
                    ? null
                    : () => unawaited(widget.intents.retry()),
                child: Text(widget.labels.retryLabel),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return switch (widget.variant) {
      QuickCaptureVariant.dialog => _buildDialog(context),
      QuickCaptureVariant.bottomSheet => _buildBottomSheet(context),
      QuickCaptureVariant.inlineToday => _buildInline(context),
    };
  }

  /// Desktop / medium+ modal dialog variant.
  Widget _buildDialog(BuildContext context) {
    final Widget? generalError = _buildGeneralError(context);
    return AlertDialog(
      title: Semantics(header: true, child: Text(widget.labels.title)),
      content: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: ForgeDialogTokens.maxFormWidth,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _buildField(context),
            _buildAreaChip(context),
            ?generalError,
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: widget.state.isCommitting
              ? null
              : () => unawaited(widget.intents.cancelRequested()),
          child: Text(widget.labels.cancelLabel),
        ),
        _buildSubmitButton(context),
      ],
    );
  }

  /// Compact modal bottom-sheet variant.
  Widget _buildBottomSheet(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Widget? generalError = _buildGeneralError(context);
    return SafeArea(
      // UXR-TKN-008: compact sheets honor the safe-area bottom inset.
      top: false,
      child: Padding(
        padding: EdgeInsets.only(
          left: ForgeDialogTokens.compactPadding,
          right: ForgeDialogTokens.compactPadding,
          top: ForgeDialogTokens.compactPadding,
          bottom:
              ForgeDialogTokens.compactPadding +
              MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Semantics(
              header: true,
              child: Text(
                widget.labels.title,
                style: theme.textTheme.titleMedium,
              ),
            ),
            const SizedBox(height: ForgeSpacing.sm),
            _buildField(context),
            _buildAreaChip(context),
            ?generalError,
            const SizedBox(height: ForgeSpacing.md),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: <Widget>[
                TextButton(
                  onPressed: widget.state.isCommitting
                      ? null
                      : () => unawaited(widget.intents.cancelRequested()),
                  child: Text(widget.labels.cancelLabel),
                ),
                const SizedBox(width: ForgeSpacing.xs),
                _buildSubmitButton(context),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// Inline Today variant: the single primary capture affordance on Today. It
  /// stays put for batch entry (the controller clears + refocuses on commit).
  Widget _buildInline(BuildContext context) {
    final Widget? generalError = _buildGeneralError(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(child: _buildField(context)),
            const SizedBox(width: ForgeSpacing.xs),
            Padding(
              padding: const EdgeInsets.only(top: ForgeSpacing.xxs),
              child: _buildSubmitButton(context),
            ),
          ],
        ),
        _buildAreaChip(context),
        ?generalError,
      ],
    );
  }
}

/// Adapts the resolved-area chip's edit intent onto [QuickCaptureIntents].
///
/// The chip only signals "the user wants to change the area"; choosing the new
/// area (a picker) belongs to the area-selection flow, which then calls
/// [QuickCaptureIntents.areaSelected]. Here we surface the request via
/// [QuickCaptureIntents.detailsRequested] so the controller/host can open the
/// area control without this surface owning a picker.
class _AreaChipIntents implements ResolvedAreaChipIntents {
  const _AreaChipIntents(this._intents);

  final QuickCaptureIntents _intents;

  @override
  void editRequested() => _intents.detailsRequested();
}
