/// The shared `Section` component (`UXR-CMP-001`, `UXR-CMP-003`,
/// `UXR-CMP-004`, `UXR-CMP-005`).
///
/// `Section` groups related content under a semantic heading with an optional
/// count, an optional heading action, and optional collapse. It is
/// presentation-only: it receives an immutable [SectionViewState] and emits
/// typed [SectionIntents], and it never touches database tables, network
/// adapters, secure storage, or platform plugins (`UXR-CMP-001`).
///
/// Behavior contract (design "Shared component contracts" table):
///  * States normal, empty, collapsed, and error are all supported; each pairs
///    text with an icon and the section shape, never color alone
///    (`UXR-CMP-004`).
///  * The heading is exposed with a semantic header role inside a labelled
///    region. It enters the focus order **only when it is actionable** — i.e.
///    when the section is collapsible or exposes a heading action; a purely
///    decorative heading is not focusable.
///  * The heading *looks* like a heading (`B6`): bold weight, a short ember rule
///    struck before the title (replaced by the collapse chevron when the section
///    is collapsible), and the count in the ember accent. The accent is a
///    non-dominant Ember use, so the one-dominant-per-viewport budget is
///    untouched (`UXR-MTF-003`), and it collapses to `onSurface` under high
///    contrast (`UXR-TKN-009`). See [ForgeSectionTokens].
///  * No card/elevation is *required*; a section is a heading plus a region.
///    A surface can nonetheless **opt in** to a metal panel via
///    [SectionViewState.surface] when a screen stacks so many sections that the
///    bare canvas stops separating them. The default stays flat, so no existing
///    call site changes.
library;

import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_surfaces.dart';
import 'package:forge/core/ui/forge_tokens.dart';

/// The mutually-exclusive states a [Section] can present.
enum SectionKind {
  /// The section has content to show.
  normal,

  /// The section has no content yet.
  empty,

  /// The section is collapsed and its content is hidden.
  collapsed,

  /// The section failed to load its content.
  error,
}

/// How a [Section] draws its own region.
///
/// Opt-in only: [flat] is the default and is the historical behaviour — a
/// heading plus a region on the bare canvas, no container at all.
enum SectionSurface {
  /// No container. The section is a heading plus a region (the default).
  flat,

  /// The section is drawn on a metal panel (`A4`): a near-threshold vertical
  /// gradient plus a 1 dp lit top edge, collapsing to a flat fill with a 2 dp
  /// outline under high contrast.
  ///
  /// This consumes **one** Layered Clarity tonal level, so the section's
  /// [Section.child] must stay flat: no card, no second metal surface inside
  /// (`UXR-MTF-004`).
  panel,
}

/// Immutable view state for a [Section] (`UXR-CMP-001`).
@immutable
final class SectionViewState {
  const SectionViewState({
    required this.title,
    this.kind = SectionKind.normal,
    this.count,
    this.actionLabel,
    this.collapsible = false,
    this.emptyLabel,
    this.errorLabel,
    this.retryLabel = 'Retry',
    this.surface = SectionSurface.flat,
  });

  /// The already-localized section heading.
  final String title;

  /// Which state is being presented.
  final SectionKind kind;

  /// Optional item count shown beside the heading.
  final int? count;

  /// Optional already-localized heading action label (e.g. "Show all").
  final String? actionLabel;

  /// Whether the section can be collapsed/expanded.
  final bool collapsible;

  /// Already-localized empty message (used when [kind] is
  /// [SectionKind.empty]).
  final String? emptyLabel;

  /// Already-localized error message (used when [kind] is
  /// [SectionKind.error]).
  final String? errorLabel;

  /// Already-localized retry-action label shown in the error state.
  final String retryLabel;

  /// How the section draws its region. Defaults to [SectionSurface.flat].
  final SectionSurface surface;

  /// Whether the section is drawn on a metal panel.
  bool get isPanel => surface == SectionSurface.panel;

  /// Whether the section exposes a heading action.
  bool get hasAction => actionLabel != null && actionLabel!.isNotEmpty;

  /// Whether the heading is actionable and therefore focusable.
  bool get headingIsActionable => collapsible || hasAction;

  /// Whether content is currently visible.
  bool get showsContent => kind == SectionKind.normal;
}

/// Typed intents a [Section] emits (`UXR-CMP-001`).
abstract interface class SectionIntents {
  /// The user invoked the heading action.
  void actionInvoked();

  /// The user toggled the section's collapsed state.
  void collapseToggled();

  /// The user asked to retry loading the section (error state).
  void retryRequested();
}

/// The shared section. See the library doc comment for the contract.
final class Section extends StatelessWidget {
  const Section({
    required this.state,
    required this.intents,
    this.child,
    super.key,
  });

  /// The immutable state to render.
  final SectionViewState state;

  /// Sink for typed intents.
  final SectionIntents intents;

  /// The section content, shown only in the normal state.
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;

    // The heading enters the focus order only when actionable.
    final Widget heading;
    if (state.collapsible) {
      heading = _CollapseHeader(
        title: state.title,
        count: state.count,
        collapsed: state.kind == SectionKind.collapsed,
        onToggle: intents.collapseToggled,
      );
    } else {
      heading = Semantics(
        header: true,
        child: _SectionHeading(title: state.title, count: state.count),
      );
    }

    final Widget headingRow = Row(
      children: <Widget>[
        Expanded(child: heading),
        if (state.hasAction)
          TextButton(
            onPressed: intents.actionInvoked,
            style: TextButton.styleFrom(
              minimumSize: const Size(
                ForgeSizes.minimumInteractiveDimension,
                ForgeSizes.minimumInteractiveDimension,
              ),
            ),
            child: Text(state.actionLabel!),
          ),
      ],
    );

    final Widget? content = switch (state.kind) {
      SectionKind.normal => child,
      SectionKind.collapsed => null,
      SectionKind.empty => _SectionMessage(
        icon: Icons.inbox_outlined,
        message: state.emptyLabel ?? 'Nothing here yet',
        foreground: colors.onSurfaceVariant,
      ),
      SectionKind.error => _SectionMessage(
        icon: Icons.error_outline,
        message: state.errorLabel ?? 'Could not load this section',
        foreground: colors.onErrorContainer,
        background: colors.errorContainer,
        onRetry: intents.retryRequested,
        retryLabel: state.retryLabel,
      ),
    };

    final Widget region = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        headingRow,
        if (content != null) ...<Widget>[
          const SizedBox(height: ForgeSpacing.xs),
          content,
        ],
      ],
    );

    // A section is a labelled region; no card/elevation is required. A caller
    // may opt into the metal panel when the canvas alone stops separating a long
    // stack of sections. The transparency-only Material keeps a tappable row's
    // ink splashing above the panel fill rather than under it.
    return Semantics(
      container: true,
      label: state.title,
      child: state.isPanel
          ? ForgeMetalSurface(
              padding: const EdgeInsets.all(ForgeSpacing.md),
              child: Material(type: MaterialType.transparency, child: region),
            )
          : region,
    );
  }
}

/// The heading label: a short ember rule struck before a bold title, with the
/// item count picked out in the same accent (`B6`).
///
/// The whole label is one [Text] so `find.text('Today (3)')` — and every screen
/// reader — still sees a single string; only the count's colour differs. The
/// rule is a decorative filled shape, so the heading never depends on colour
/// alone (`NFR-A11Y-003`), and it collapses to `onSurface` under high contrast
/// with the rest of the custom hues (`UXR-TKN-009`).
class _SectionHeading extends StatelessWidget {
  const _SectionHeading({required this.title, this.count, this.leading});

  final String title;
  final int? count;

  /// An optional leading widget (the collapse chevron) shown instead of the
  /// ember rule, so a collapsible heading does not carry two leading marks.
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final Color accent = ForgeSectionTokens.accent(
      colors,
      theme.extension<ForgeSemanticColors>(),
      highContrast: MediaQuery.highContrastOf(context),
    );
    final TextStyle style = (theme.textTheme.titleMedium ?? const TextStyle())
        .copyWith(
          fontWeight: ForgeSectionTokens.titleWeight,
          color: colors.onSurface,
        );

    return Row(
      children: <Widget>[
        if (leading != null) ...<Widget>[
          leading!,
          const SizedBox(width: ForgeSectionTokens.ruleGap),
        ] else ...<Widget>[
          ExcludeSemantics(
            child: SizedBox(
              width: ForgeSectionTokens.ruleWidth,
              // The rule tracks the title at 200% text scale rather than
              // shrinking into a dot (`UXR-TKN-005`).
              height: MediaQuery.textScalerOf(
                context,
              ).scale(ForgeSectionTokens.ruleHeight),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: accent,
                  borderRadius: BorderRadius.circular(
                    ForgeSectionTokens.ruleRadius,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: ForgeSectionTokens.ruleGap),
        ],
        Expanded(
          child: Text.rich(
            TextSpan(
              children: <InlineSpan>[
                TextSpan(text: title),
                if (count != null)
                  TextSpan(
                    text: ' ($count)',
                    style: TextStyle(color: accent),
                  ),
              ],
            ),
            style: style,
          ),
        ),
      ],
    );
  }
}

/// A focusable, keyboard-activatable heading that toggles collapse.
class _CollapseHeader extends StatelessWidget {
  const _CollapseHeader({
    required this.title,
    required this.collapsed,
    required this.onToggle,
    this.count,
  });

  final String title;
  final int? count;
  final bool collapsed;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color accent = ForgeSectionTokens.accent(
      theme.colorScheme,
      theme.extension<ForgeSemanticColors>(),
      highContrast: MediaQuery.highContrastOf(context),
    );
    return Semantics(
      header: true,
      button: true,
      expanded: !collapsed,
      child: InkWell(
        onTap: onToggle,
        borderRadius: BorderRadius.circular(ForgeRadii.control),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: ForgeSizes.minimumInteractiveDimension,
          ),
          child: _SectionHeading(
            title: title,
            count: count,
            leading: ExcludeSemantics(
              child: Icon(
                collapsed ? Icons.chevron_right : Icons.expand_more,
                color: accent,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The empty/error message body: icon + text + shape, never color alone
/// (`UXR-CMP-004`).
class _SectionMessage extends StatelessWidget {
  const _SectionMessage({
    required this.icon,
    required this.message,
    required this.foreground,
    this.background,
    this.onRetry,
    this.retryLabel = 'Retry',
  });

  final IconData icon;
  final String message;
  final Color foreground;
  final Color? background;
  final String retryLabel;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(ForgeRadii.control),
      ),
      child: Padding(
        padding: const EdgeInsets.all(ForgeSpacing.md),
        child: Row(
          children: <Widget>[
            ExcludeSemantics(child: Icon(icon, color: foreground)),
            const SizedBox(width: ForgeSpacing.sm),
            Expanded(
              child: Text(
                message,
                style: theme.textTheme.bodyMedium?.copyWith(color: foreground),
              ),
            ),
            if (onRetry != null)
              TextButton(
                onPressed: onRetry,
                style: TextButton.styleFrom(
                  foregroundColor: foreground,
                  minimumSize: const Size(
                    ForgeSizes.minimumInteractiveDimension,
                    ForgeSizes.minimumInteractiveDimension,
                  ),
                ),
                child: Text(retryLabel),
              ),
          ],
        ),
      ),
    );
  }
}
