/// The shared `StatusIndicator` component (`UXR-CMP-001`, `UXR-CMP-003`,
/// `UXR-CMP-004`, `UXR-FBK-001`).
///
/// `StatusIndicator` is the quiet, always-honest save/sync status chip. It
/// reports local-saved, pending, sync-error, conflict, and unavailable states
/// with a concise label, an optional detail action, and an optional count/time.
/// It is presentation-only: it receives an immutable [StatusIndicatorViewState]
/// and emits typed [StatusIndicatorIntents], and it never touches database
/// tables, network adapters, secure storage, or platform plugins
/// (`UXR-CMP-001`).
///
/// Every state pairs text with a semantic icon and a shape (the rounded chip),
/// so meaning is never color-only (`UXR-CMP-004`, `UXR-FND-001`); high contrast
/// collapses custom hues and adds the mandatory 2 dp `outline` border.
///
/// Routine save/sync churn SHALL NOT enter a live region (`UXR-FBK-001`,
/// `UXR-A11Y-005`): the local-saved, pending, and unavailable states are
/// announced silently, while only the non-routine sync-error and conflict
/// states use a single polite announcement.
library;

import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_tokens.dart';

/// The mutually-exclusive save/sync states a [StatusIndicator] can present.
enum StatusKind {
  /// The change is committed to the local database (the source of truth).
  localSaved,

  /// A local change is queued/pending remote sync.
  pending,

  /// A remote sync attempt failed; local work remains safe.
  syncError,

  /// A sync conflict needs resolution; no copy has been overwritten.
  conflict,

  /// A capability the status depends on is unavailable.
  unavailable,
}

/// Immutable view state for a [StatusIndicator] (`UXR-CMP-001`).
///
/// Display strings — including any humanized [timeLabel] — are prepared by the
/// controller/route layer, keeping the component free of formatting/locale and
/// side effects.
@immutable
final class StatusIndicatorViewState {
  const StatusIndicatorViewState({
    required this.kind,
    required this.label,
    this.detailActionLabel,
    this.count,
    this.timeLabel,
  });

  /// Which save/sync state is being presented.
  final StatusKind kind;

  /// The concise, already-localized status label (e.g. "Saved", "Sync error").
  final String label;

  /// Optional label for the detail action (e.g. "Details", "Resolve").
  final String? detailActionLabel;

  /// Optional count (e.g. pending changes or conflicts).
  final int? count;

  /// Optional already-humanized time (e.g. "2 min ago"); the controller owns
  /// locale/timezone formatting.
  final String? timeLabel;

  /// Whether a detail action is offered.
  bool get hasDetailAction =>
      detailActionLabel != null && detailActionLabel!.isNotEmpty;

  /// Whether this state is routine and therefore never announced live
  /// (`UXR-FBK-001`). Only sync error and conflict break the silence.
  bool get isRoutine =>
      kind != StatusKind.syncError && kind != StatusKind.conflict;
}

/// Typed intents a [StatusIndicator] emits (`UXR-CMP-001`).
abstract interface class StatusIndicatorIntents {
  /// The user asked to see the detail for [kind].
  void detailsRequested(StatusKind kind);

  /// The user asked to retry the operation behind [kind] (e.g. a failed sync).
  void retryRequested(StatusKind kind);
}

/// The shared status chip. See the library doc comment for the contract.
final class StatusIndicator extends StatelessWidget {
  const StatusIndicator({
    required this.state,
    required this.intents,
    super.key,
  });

  /// The immutable state to render.
  final StatusIndicatorViewState state;

  /// Sink for typed intents.
  final StatusIndicatorIntents intents;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool highContrast = MediaQuery.highContrastOf(context);
    final _StatusVisual visual = _visualFor(context, state.kind);

    final String countSuffix = state.count != null ? ' (${state.count})' : '';
    final String timeSuffix = state.timeLabel != null
        ? ' · ${state.timeLabel}'
        : '';
    final String text = '${state.label}$countSuffix$timeSuffix';

    final ForgeHighContrastOutline? outline = highContrast
        ? ForgeHighContrastOutline.of(theme.colorScheme)
        : null;

    final Widget chip = DecoratedBox(
      decoration: BoxDecoration(
        color: visual.background,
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
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              // Text carries the meaning, so the icon is decorative to avoid a
              // duplicated announcement (`UXR-A11Y-005`).
              ExcludeSemantics(
                child: Icon(visual.icon, size: 20, color: visual.foreground),
              ),
              const SizedBox(width: ForgeSpacing.xs),
              Flexible(
                child: Text(
                  text,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: visual.foreground,
                  ),
                ),
              ),
              if (state.hasDetailAction) ...<Widget>[
                const SizedBox(width: ForgeSpacing.xs),
                _DetailAction(
                  label: state.detailActionLabel!,
                  foreground: visual.foreground,
                  onPressed: () => _onDetail(),
                ),
              ],
            ],
          ),
        ),
      ),
    );

    // Only non-routine states announce, and they use a single polite live
    // region (`UXR-FBK-001`, `UXR-A11Y-005`). The visible text provides the
    // announced content; the detail action stays independently actionable.
    return Semantics(
      container: true,
      liveRegion: !state.isRoutine,
      child: chip,
    );
  }

  void _onDetail() {
    // Retry belongs to the recoverable failure states; other states surface a
    // detail view.
    if (state.kind == StatusKind.syncError) {
      intents.retryRequested(state.kind);
    } else {
      intents.detailsRequested(state.kind);
    }
  }

  _StatusVisual _visualFor(BuildContext context, StatusKind kind) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final ForgeSemanticColors semantic = Theme.of(
      context,
    ).extension<ForgeSemanticColors>()!;
    return switch (kind) {
      StatusKind.localSaved => _StatusVisual(
        icon: Icons.check_circle_outline,
        foreground: semantic.onSuccessContainer,
        background: semantic.successContainer,
      ),
      StatusKind.pending => _StatusVisual(
        icon: Icons.sync_outlined,
        foreground: semantic.onInfoContainer,
        background: semantic.infoContainer,
      ),
      StatusKind.syncError => _StatusVisual(
        icon: Icons.sync_problem_outlined,
        foreground: colors.onErrorContainer,
        background: colors.errorContainer,
      ),
      StatusKind.conflict => _StatusVisual(
        icon: Icons.merge_type_outlined,
        foreground: semantic.onWarningContainer,
        background: semantic.warningContainer,
      ),
      StatusKind.unavailable => _StatusVisual(
        icon: Icons.cloud_off_outlined,
        foreground: colors.onSurfaceVariant,
        background: colors.surfaceContainerHighest,
      ),
    };
  }
}

@immutable
class _StatusVisual {
  const _StatusVisual({
    required this.icon,
    required this.foreground,
    required this.background,
  });
  final IconData icon;
  final Color foreground;
  final Color background;
}

class _DetailAction extends StatelessWidget {
  const _DetailAction({
    required this.label,
    required this.foreground,
    required this.onPressed,
  });

  final String label;
  final Color foreground;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        foregroundColor: foreground,
        minimumSize: const Size(
          ForgeNoticeTokens.actionMinSize,
          ForgeNoticeTokens.actionMinSize,
        ),
      ),
      child: Text(label),
    );
  }
}
