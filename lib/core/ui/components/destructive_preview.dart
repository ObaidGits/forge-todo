/// The shared `DestructivePreview` component (`UXR-CMP-001`, `UXR-CMP-003`,
/// `UXR-CMP-004`, `UXR-CMP-005`, `UXR-SAFE-002`).
///
/// `DestructivePreview` gates an irreversible or high-impact action (permanent
/// purge, replace restore, remote deletion, account/data wipe) behind an
/// explicit preview: it names the affected counts, the consequences, any
/// blocking reasons, whether Undo exists, and requires typed/named
/// confirmation. It is presentation-only: it receives an immutable
/// [DestructivePreviewState] and emits typed [DestructivePreviewIntents], and it
/// never touches database tables, network adapters, secure storage, or platform
/// plugins (`UXR-CMP-001`).
///
/// Behavior contract (`UXR-SAFE-002`, design "Shared component contracts"):
///  * States loading count, ready, blocked, committing, and failed follow the
///    pattern `requested → count/preflight → blocked|preview → confirm →
///    committing → committed/report → failure with unchanged live state`.
///  * Cancel is the **initial focus** and the default keyboard action (Escape);
///    it is always safe.
///  * Confirm is disabled until confirmation is satisfied and there are no
///    blockers; blocking reasons are stated explicitly.
///  * Every state pairs text with an icon and shape, never color alone
///    (`UXR-CMP-004`); a modal host is used only for irreversible/high-impact
///    actions.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_tokens.dart';

/// The mutually-exclusive states a [DestructivePreview] can present.
enum DestructivePreviewKind {
  /// Counting/preflighting the affected records.
  loadingCount,

  /// The preview is ready; confirmation may proceed if unblocked.
  ready,

  /// The action is blocked by explicit reasons and cannot proceed.
  blocked,

  /// The confirmed action is committing.
  committing,

  /// The action failed; the live state is unchanged.
  failed,
}

/// How the action must be confirmed.
enum ConfirmationMode {
  /// A simple confirm press is enough.
  simple,

  /// The user must type a required phrase.
  typedPhrase,

  /// The user must type the affected item's name.
  namedItem,
}

/// A named affected count shown in the preview.
@immutable
final class AffectedCount {
  const AffectedCount({required this.label, required this.count});

  /// The already-localized label (e.g. "Tasks").
  final String label;

  /// The affected count.
  final int count;
}

/// Immutable view state for a [DestructivePreview] (`UXR-CMP-001`).
@immutable
final class DestructivePreviewState {
  const DestructivePreviewState({
    required this.actionLabel,
    required this.kind,
    this.title,
    this.affectedCounts = const <AffectedCount>[],
    this.consequences = const <String>[],
    this.blockers = const <String>[],
    this.undoAvailable = false,
    this.backupImplication,
    this.confirmationMode = ConfirmationMode.simple,
    this.requiredConfirmationText,
    this.confirmationInput = '',
    this.confirmLabel,
    this.cancelLabel,
    this.errorMessage,
    this.undoAvailableLabel = 'This action can be undone.',
    this.noUndoLabel = 'This cannot be undone.',
    this.countingLabel = 'Counting affected items…',
    this.affectedItemsLabel = 'Affected items',
    this.blockedLabel = 'Blocked',
    this.namedConfirmationTemplate = 'Type the name to confirm: {value}',
    this.phraseConfirmationTemplate = 'Type "{value}" to confirm',
  });

  /// The already-localized destructive action label (e.g. "Delete permanently").
  final String actionLabel;

  /// Which state is being presented.
  final DestructivePreviewKind kind;

  /// Optional already-localized dialog title.
  final String? title;

  /// The named affected counts.
  final List<AffectedCount> affectedCounts;

  /// Already-localized consequence statements.
  final List<String> consequences;

  /// Already-localized explicit blocking reasons (pending/conflict, etc.).
  final List<String> blockers;

  /// Whether Undo exists after the action (usually false for irreversible).
  final bool undoAvailable;

  /// Already-localized backup/retention implication.
  final String? backupImplication;

  /// How the action must be confirmed.
  final ConfirmationMode confirmationMode;

  /// The exact phrase/name required when confirmation is typed/named.
  final String? requiredConfirmationText;

  /// The current confirmation text entered by the user.
  final String confirmationInput;

  /// Already-localized confirm-button label; a default is used when null.
  final String? confirmLabel;

  /// Already-localized cancel-button label; a default is used when null.
  final String? cancelLabel;

  /// Already-localized failure message for the failed state.
  final String? errorMessage;

  /// Already-localized statement shown when the action is reversible.
  final String undoAvailableLabel;

  /// Already-localized statement shown when the action is irreversible.
  final String noUndoLabel;

  /// Already-localized label shown while counting affected records.
  final String countingLabel;

  /// Already-localized accessible label for the affected-counts region.
  final String affectedItemsLabel;

  /// Already-localized heading for the blocking-reasons notice.
  final String blockedLabel;

  /// Already-localized named-confirmation prompt template; `{value}` is
  /// replaced with the required name.
  final String namedConfirmationTemplate;

  /// Already-localized phrase-confirmation prompt template; `{value}` is
  /// replaced with the required phrase.
  final String phraseConfirmationTemplate;

  /// Whether the typed/named confirmation is satisfied.
  bool get confirmationSatisfied {
    switch (confirmationMode) {
      case ConfirmationMode.simple:
        return true;
      case ConfirmationMode.typedPhrase:
      case ConfirmationMode.namedItem:
        final String required = requiredConfirmationText ?? '';
        return required.isNotEmpty && confirmationInput.trim() == required;
    }
  }

  /// Whether confirm may proceed: not blocked, not busy, and confirmed.
  bool get canConfirm =>
      kind == DestructivePreviewKind.ready && confirmationSatisfied;
}

/// Typed intents a [DestructivePreview] emits (`UXR-CMP-001`).
abstract interface class DestructivePreviewIntents {
  /// The user cancelled (always safe; initial focus + Escape).
  void cancelRequested();

  /// The user confirmed the destructive action.
  void confirmRequested();

  /// The confirmation text changed.
  void confirmationTextChanged(String value);
}

/// The shared destructive preview. See the library doc comment for the
/// contract. Modal hosting (e.g. `showDialog`) is the caller's responsibility
/// and is used only for irreversible/high-impact actions.
final class DestructivePreview extends StatelessWidget {
  const DestructivePreview({
    required this.state,
    required this.intents,
    super.key,
  });

  /// The immutable state to render.
  final DestructivePreviewState state;

  /// Sink for typed intents.
  final DestructivePreviewIntents intents;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final bool blocked = state.kind == DestructivePreviewKind.blocked;
    final bool committing = state.kind == DestructivePreviewKind.committing;
    final bool failed = state.kind == DestructivePreviewKind.failed;
    final bool loading = state.kind == DestructivePreviewKind.loadingCount;

    final String cancelLabel = state.cancelLabel ?? 'Cancel';
    final String confirmLabel = state.confirmLabel ?? state.actionLabel;

    final Widget cancelButton = _CancelButton(
      label: cancelLabel,
      autofocus: true,
      onPressed: intents.cancelRequested,
    );

    final Widget confirmButton = FilledButton(
      onPressed: state.canConfirm ? intents.confirmRequested : null,
      style: FilledButton.styleFrom(
        backgroundColor: colors.error,
        foregroundColor: colors.onError,
        minimumSize: const Size(
          ForgeSizes.minimumInteractiveDimension,
          ForgeSizes.minimumInteractiveDimension,
        ),
      ),
      child: committing
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Text(confirmLabel),
    );

    final List<Widget> body = <Widget>[
      // Whether Undo exists is stated up front (`UXR-SAFE-002`).
      _Consequence(
        icon: state.undoAvailable ? Icons.undo : Icons.report_gmailerrorred,
        text: state.undoAvailable
            ? state.undoAvailableLabel
            : state.noUndoLabel,
        foreground: state.undoAvailable
            ? colors.onSurfaceVariant
            : colors.error,
      ),
      if (loading)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: ForgeSpacing.sm),
          child: Row(
            children: <Widget>[
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: ForgeSpacing.sm),
              Text(state.countingLabel),
            ],
          ),
        )
      else ...<Widget>[
        if (state.affectedCounts.isNotEmpty) ...<Widget>[
          const SizedBox(height: ForgeSpacing.sm),
          _AffectedCounts(
            counts: state.affectedCounts,
            label: state.affectedItemsLabel,
          ),
        ],
        for (final String consequence in state.consequences)
          _Consequence(
            icon: Icons.chevron_right,
            text: consequence,
            foreground: colors.onSurface,
          ),
        if (state.backupImplication != null &&
            state.backupImplication!.isNotEmpty)
          _Consequence(
            icon: Icons.backup_outlined,
            text: state.backupImplication!,
            foreground: colors.onSurfaceVariant,
          ),
      ],
      // Blocking reasons are always explicit (`UXR-SAFE-002`).
      if (blocked && state.blockers.isNotEmpty) ...<Widget>[
        const SizedBox(height: ForgeSpacing.sm),
        _Blockers(blockers: state.blockers, heading: state.blockedLabel),
      ],
      // Typed/named confirmation.
      if (!loading &&
          !blocked &&
          state.confirmationMode != ConfirmationMode.simple) ...<Widget>[
        const SizedBox(height: ForgeSpacing.sm),
        _ConfirmationField(
          mode: state.confirmationMode,
          required: state.requiredConfirmationText ?? '',
          value: state.confirmationInput,
          enabled: state.kind == DestructivePreviewKind.ready,
          onChanged: intents.confirmationTextChanged,
          namedTemplate: state.namedConfirmationTemplate,
          phraseTemplate: state.phraseConfirmationTemplate,
        ),
      ],
      if (failed && state.errorMessage != null) ...<Widget>[
        const SizedBox(height: ForgeSpacing.sm),
        _Consequence(
          icon: Icons.error_outline,
          text: state.errorMessage!,
          foreground: colors.error,
        ),
      ],
    ];

    // Escape triggers the safe cancel (default keyboard action).
    return FocusableActionDetector(
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
      },
      actions: <Type, Action<Intent>>{
        DismissIntent: CallbackAction<DismissIntent>(
          onInvoke: (_) {
            intents.cancelRequested();
            return null;
          },
        ),
      },
      child: Semantics(
        container: true,
        label: state.title ?? state.actionLabel,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: ForgeDialogTokens.maxFormWidth,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Row(
                children: <Widget>[
                  ExcludeSemantics(
                    child: Icon(
                      Icons.warning_amber_outlined,
                      color: colors.error,
                    ),
                  ),
                  const SizedBox(width: ForgeSpacing.sm),
                  Expanded(
                    child: Text(
                      state.title ?? state.actionLabel,
                      style: theme.textTheme.titleLarge,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: ForgeSpacing.sm),
              ...body,
              const SizedBox(height: ForgeSpacing.lg),
              // Cancel is first in reading order and receives initial focus.
              // A Wrap (not a Row) lets the actions reflow onto a second line
              // at large text scales / long localized labels so neither button
              // is clipped (`UXR-A11Y-001` 200% text, `UXR-CMP-004`).
              Wrap(
                alignment: WrapAlignment.end,
                spacing: ForgeSpacing.sm,
                runSpacing: ForgeSpacing.sm,
                children: <Widget>[cancelButton, confirmButton],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CancelButton extends StatelessWidget {
  const _CancelButton({
    required this.label,
    required this.autofocus,
    required this.onPressed,
  });

  final String label;
  final bool autofocus;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton(
      autofocus: autofocus,
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(
          ForgeSizes.minimumInteractiveDimension,
          ForgeSizes.minimumInteractiveDimension,
        ),
      ),
      child: Text(label),
    );
  }
}

class _AffectedCounts extends StatelessWidget {
  const _AffectedCounts({required this.counts, required this.label});

  final List<AffectedCount> counts;
  final String label;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Semantics(
      container: true,
      label: label,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (final AffectedCount c in counts)
            Padding(
              padding: const EdgeInsets.only(bottom: ForgeSpacing.xxs),
              child: Row(
                children: <Widget>[
                  const ExcludeSemantics(
                    child: Icon(Icons.delete_sweep_outlined, size: 18),
                  ),
                  const SizedBox(width: ForgeSpacing.xs),
                  Text(
                    '${c.label}: ${c.count}',
                    style: theme.textTheme.bodyMedium,
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _Blockers extends StatelessWidget {
  const _Blockers({required this.blockers, required this.heading});

  final List<String> blockers;
  final String heading;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ForgeSemanticColors semantic = theme
        .extension<ForgeSemanticColors>()!;
    final bool highContrast = MediaQuery.highContrastOf(context);
    final Color foreground = highContrast
        ? theme.colorScheme.onSurface
        : semantic.onWarningContainer;
    final ForgeHighContrastOutline? outline = highContrast
        ? ForgeHighContrastOutline.of(theme.colorScheme)
        : null;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: semantic.warningContainer,
        borderRadius: BorderRadius.circular(ForgeNoticeTokens.radius),
        border: outline == null
            ? null
            : Border.all(color: outline.color, width: outline.width),
      ),
      child: Padding(
        padding: const EdgeInsets.all(ForgeSpacing.sm),
        child: Semantics(
          liveRegion: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Row(
                children: <Widget>[
                  ExcludeSemantics(
                    child: Icon(
                      Icons.pause_circle_outline,
                      color: foreground,
                      size: 18,
                    ),
                  ),
                  const SizedBox(width: ForgeSpacing.xs),
                  Text(
                    heading,
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: foreground,
                    ),
                  ),
                ],
              ),
              for (final String blocker in blockers)
                Padding(
                  padding: const EdgeInsets.only(top: ForgeSpacing.xxs),
                  child: Text(
                    blocker,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: foreground,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ConfirmationField extends StatelessWidget {
  const _ConfirmationField({
    required this.mode,
    required this.required,
    required this.value,
    required this.enabled,
    required this.onChanged,
    required this.namedTemplate,
    required this.phraseTemplate,
  });

  final ConfirmationMode mode;
  final String required;
  final String value;
  final bool enabled;
  final ValueChanged<String> onChanged;
  final String namedTemplate;
  final String phraseTemplate;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final String prompt = mode == ConfirmationMode.namedItem
        ? namedTemplate.replaceAll('{value}', required)
        : phraseTemplate.replaceAll('{value}', required);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(prompt, style: theme.textTheme.bodySmall),
        const SizedBox(height: ForgeInputTokens.helperGap),
        TextField(
          enabled: enabled,
          onChanged: onChanged,
          decoration: const InputDecoration(
            border: OutlineInputBorder(),
            isDense: true,
          ),
        ),
      ],
    );
  }
}

class _Consequence extends StatelessWidget {
  const _Consequence({
    required this.icon,
    required this.text,
    required this.foreground,
  });

  final IconData icon;
  final String text;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: ForgeSpacing.xxs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          ExcludeSemantics(child: Icon(icon, size: 18, color: foreground)),
          const SizedBox(width: ForgeSpacing.xs),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodyMedium?.copyWith(color: foreground),
            ),
          ),
        ],
      ),
    );
  }
}
