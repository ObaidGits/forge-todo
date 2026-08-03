/// The shared `StateView` component (`UXR-CMP-001`, `UXR-CMP-003`,
/// `UXR-CMP-004`, `UXR-STA-002`, `UXR-STA-003`).
///
/// `StateView` renders the calm, honest "no primary content" states a route
/// shows when it has nothing populated to display: empty, loading,
/// permission/capability, offline, error, and no-data (charts/metrics). It is a
/// **presentation-only** component: it receives an immutable [StateViewState]
/// and emits typed [StateViewIntents]. It never touches database tables,
/// network adapters, secure storage, or platform plugins, and it owns no
/// controllers or externally-shared focus nodes (`UXR-CMP-001`).
///
/// Every state pairs explicit text with a semantic icon and a shape (the
/// rounded state surface), so meaning is never carried by color alone
/// (`UXR-CMP-004`, `UXR-FND-001`). Under high contrast the state surface uses
/// `surface`/`onSurface` with a 2 dp `outline` border via the component tokens.
///
/// Skeleton/loading placeholders appear **only when no local projection is
/// available** ([StateViewState.hasLocalProjection] is `false`); when cached
/// local content exists the loading state is a quiet, non-replacing indicator
/// so cached content is never wiped out by an empty screen (`UXR-STA-002`,
/// `UXR-STA-003`). On appearance focus moves to the primary action when one
/// exists, otherwise to the heading (`UXR-STA-003`).
library;

import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_tokens.dart';

/// The mutually-exclusive states a [StateView] can present (`UXR-STA-003`).
enum StateViewKind {
  /// The route has no records yet and the user can create the first one.
  empty,

  /// The route is loading; a skeleton appears only when there is no local
  /// projection to keep visible (`UXR-STA-002`).
  loading,

  /// A required platform permission is denied or not yet granted.
  permission,

  /// The device is offline or a sync attempt failed and there is no cached
  /// projection to show.
  offline,

  /// A command failed and there is no content to fall back to.
  error,

  /// A metric/analytics surface has no data to compute from.
  noData,
}

/// Immutable view state for a [StateView] (`UXR-CMP-001`).
///
/// All display strings are already localized by the controller/route layer and
/// passed in, so the component performs no string assembly or lookups
/// (`UXR-LOC-002` is satisfied outside the reusable component).
@immutable
final class StateViewState {
  const StateViewState({
    required this.kind,
    required this.title,
    required this.explanation,
    this.detail,
    this.primaryActionLabel,
    this.secondaryActionLabel,
    this.hasLocalProjection = false,
  });

  /// Which state is being presented.
  final StateViewKind kind;

  /// Short heading describing the state (rendered as a semantic header).
  final String title;

  /// One sentence explaining the state and, where relevant, what to do next.
  final String explanation;

  /// Optional supplementary detail (e.g. a diagnostic summary or reason).
  final String? detail;

  /// Optional primary action label. When present the action receives focus on
  /// appearance (`UXR-STA-003`).
  final String? primaryActionLabel;

  /// Optional secondary action label.
  final String? secondaryActionLabel;

  /// Whether the route already has a local projection to keep visible. When
  /// `true`, the loading state is a quiet non-replacing indicator instead of a
  /// full skeleton, so cached content is never replaced (`UXR-STA-002`).
  final bool hasLocalProjection;

  /// Whether this state offers a primary action.
  bool get hasPrimaryAction =>
      primaryActionLabel != null && primaryActionLabel!.isNotEmpty;

  /// Whether this state offers a secondary action.
  bool get hasSecondaryAction =>
      secondaryActionLabel != null && secondaryActionLabel!.isNotEmpty;
}

/// Typed intents a [StateView] emits (`UXR-CMP-001`). The route/controller
/// layer implements these and owns all side effects.
abstract interface class StateViewIntents {
  /// The user invoked the primary action.
  void primaryActionInvoked();

  /// The user invoked the secondary action.
  void secondaryActionInvoked();
}

/// The shared state component. See the library doc comment for the contract.
final class StateView extends StatelessWidget {
  const StateView({
    required this.state,
    required this.intents,
    this.autofocus = true,
    super.key,
  });

  /// The immutable state to render.
  final StateViewState state;

  /// Sink for typed intents.
  final StateViewIntents intents;

  /// Whether to move focus to the primary action (or heading) on appearance.
  /// Defaults to `true`; galleries rendering many states at once disable it to
  /// avoid competing focus requests.
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    if (state.kind == StateViewKind.loading) {
      return _LoadingState(
        title: state.title,
        explanation: state.explanation,
        showSkeleton: !state.hasLocalProjection,
      );
    }

    final ThemeData theme = Theme.of(context);
    final bool highContrast = MediaQuery.highContrastOf(context);
    final _StateVisual visual = _visualFor(context, state.kind);

    final Widget heading = Semantics(
      header: true,
      child: Text(
        state.title,
        style: theme.textTheme.titleMedium,
        textAlign: TextAlign.center,
      ),
    );

    final List<Widget> actions = <Widget>[
      if (state.hasPrimaryAction)
        FilledButton(
          autofocus: autofocus,
          onPressed: intents.primaryActionInvoked,
          child: Text(state.primaryActionLabel!),
        ),
      if (state.hasSecondaryAction)
        OutlinedButton(
          onPressed: intents.secondaryActionInvoked,
          child: Text(state.secondaryActionLabel!),
        ),
    ];

    final Widget content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        _StateSurface(
          foreground: visual.foreground,
          background: visual.background,
          highContrast: highContrast,
          child: Icon(visual.icon, color: visual.foreground),
        ),
        const SizedBox(height: ForgeSpacing.md),
        // Merge heading + explanation so assistive tech reads one message while
        // the title remains a navigable header.
        MergeSemantics(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              _MaybeFocus(
                autofocus: autofocus && !state.hasPrimaryAction,
                child: heading,
              ),
              const SizedBox(height: ForgeSpacing.xs),
              Text(
                state.explanation,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                textAlign: TextAlign.center,
              ),
              if (state.detail != null && state.detail!.isNotEmpty) ...<Widget>[
                const SizedBox(height: ForgeSpacing.xs),
                Text(
                  state.detail!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  textAlign: TextAlign.center,
                ),
              ],
            ],
          ),
        ),
        if (actions.isNotEmpty) ...<Widget>[
          const SizedBox(height: ForgeSpacing.lg),
          Wrap(
            spacing: ForgeSpacing.sm,
            runSpacing: ForgeSpacing.sm,
            alignment: WrapAlignment.center,
            children: actions,
          ),
        ],
      ],
    );

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(ForgeSpacing.lg),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: content,
        ),
      ),
    );
  }

  _StateVisual _visualFor(BuildContext context, StateViewKind kind) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final ForgeSemanticColors semantic = Theme.of(
      context,
    ).extension<ForgeSemanticColors>()!;
    return switch (kind) {
      StateViewKind.loading => throw StateError('loading handled separately'),
      StateViewKind.empty => _StateVisual(
        icon: Icons.inbox_outlined,
        foreground: colors.onSurfaceVariant,
        background: colors.surfaceContainerHighest,
      ),
      StateViewKind.permission => _StateVisual(
        icon: Icons.lock_outline,
        foreground: semantic.onWarningContainer,
        background: semantic.warningContainer,
      ),
      StateViewKind.offline => _StateVisual(
        icon: Icons.cloud_off_outlined,
        foreground: semantic.onInfoContainer,
        background: semantic.infoContainer,
      ),
      StateViewKind.error => _StateVisual(
        icon: Icons.error_outline,
        foreground: colors.onErrorContainer,
        background: colors.errorContainer,
      ),
      StateViewKind.noData => _StateVisual(
        icon: Icons.insights_outlined,
        foreground: colors.onSurfaceVariant,
        background: colors.surfaceContainerHighest,
      ),
    };
  }
}

@immutable
class _StateVisual {
  const _StateVisual({
    required this.icon,
    required this.foreground,
    required this.background,
  });
  final IconData icon;
  final Color foreground;
  final Color background;
}

/// The rounded "shape" cue behind the state glyph. Adds the mandatory 2 dp
/// `outline` border in high contrast (`UXR-TKN-009`, `UXR-CMP-004`).
class _StateSurface extends StatelessWidget {
  const _StateSurface({
    required this.child,
    required this.foreground,
    required this.background,
    required this.highContrast,
  });

  final Widget child;
  final Color foreground;
  final Color background;
  final bool highContrast;

  @override
  Widget build(BuildContext context) {
    final ForgeHighContrastOutline? outline = highContrast
        ? ForgeHighContrastOutline.of(Theme.of(context).colorScheme)
        : null;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: background,
        shape: BoxShape.circle,
        border: outline == null
            ? null
            : Border.all(color: outline.color, width: outline.width),
      ),
      child: Padding(
        padding: const EdgeInsets.all(ForgeSpacing.md),
        child: IconTheme.merge(
          data: IconThemeData(color: foreground),
          child: ExcludeSemantics(child: child),
        ),
      ),
    );
  }
}

/// The loading state. Renders a layout-shaped skeleton only when there is no
/// local projection; otherwise a quiet, non-replacing progress indicator
/// (`UXR-STA-002`, `UXR-STA-003`).
class _LoadingState extends StatelessWidget {
  const _LoadingState({
    required this.title,
    required this.explanation,
    required this.showSkeleton,
  });

  final String title;
  final String explanation;
  final bool showSkeleton;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    if (!showSkeleton) {
      // Cached content is present elsewhere; do not replace it. Announce a
      // quiet loading status without a full-screen skeleton.
      return Semantics(
        liveRegion: true,
        label: title,
        child: Padding(
          padding: const EdgeInsets.all(ForgeSpacing.md),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const SizedBox(
                width: ForgeSpacing.md,
                height: ForgeSpacing.md,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: ForgeSpacing.sm),
              Text(title, style: theme.textTheme.bodyMedium),
            ],
          ),
        ),
      );
    }

    return Semantics(
      label: title,
      child: Padding(
        padding: const EdgeInsets.all(ForgeSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            for (int i = 0; i < 5; i++) ...<Widget>[
              _SkeletonBar(widthFactor: i.isEven ? 1 : 0.7),
              const SizedBox(height: ForgeSpacing.sm),
            ],
          ],
        ),
      ),
    );
  }
}

/// A single static (reduced-motion safe) skeleton placeholder bar. No shimmer
/// or looping animation is used (`UXR-TKN-007`).
class _SkeletonBar extends StatelessWidget {
  const _SkeletonBar({required this.widthFactor});

  final double widthFactor;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.centerLeft,
      child: FractionallySizedBox(
        widthFactor: widthFactor,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: colors.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(ForgeRadii.control),
          ),
          child: const SizedBox(height: ForgeSpacing.md),
        ),
      ),
    );
  }
}

/// Focuses [child] on first build when [autofocus] is set, without owning an
/// externally-shared focus node (an internal node is created by [Focus]).
class _MaybeFocus extends StatelessWidget {
  const _MaybeFocus({required this.autofocus, required this.child});

  final bool autofocus;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!autofocus) {
      return child;
    }
    return Focus(autofocus: true, child: child);
  }
}
