import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_heat.dart';
import 'package:forge/core/ui/forge_surfaces.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/forge_typography.dart';

/// An empty state with **intent** (`E3`; ux-design §6, §1 "calm, not empty").
///
/// An empty surface in Forge is an *unlit forge*: cold steel with one banked
/// coal, waiting to be lit. So the state never just reports absence — it says
/// what this surface is for and names the one action that starts the work.
///
/// The anatomy, top to bottom:
///
///  * the **mark** — a small cold-steel block with a dim ember. It is a mark,
///    not an illustration, so it never dominates the message;
///  * an optional **[eyebrow]** micro-label naming the surface;
///  * the **[title]** — a short line in the forge voice;
///  * the **[body]** — one sentence on what this surface is for;
///  * an optional single primary **[action]**.
///
/// Accessibility:
///
///  * Eyebrow, title, and body are merged so assistive technology announces the
///    state as one coherent message, while the title stays a heading for
///    screen-reader/keyboard navigation (`NFR-A11Y-001`). The eyebrow is
///    announced in its natural case, never as the shouted display form.
///  * The mark and any [icon] are decorative and hidden from assistive
///    technology, because the text carries the meaning and colour is never the
///    sole signal (`NFR-A11Y-003`).
///  * **High contrast** drops the mark's gradient and sheen and the dim ember,
///    leaving a flat fill with the mandatory 2 dp [ColorScheme.outline]
///    (`UXR-TKN-009`).
///  * **Reduced motion** needs no special case: the state is entirely static —
///    nothing here animates, pulses, or glows (`UXR-TKN-007`).
///  * Every line is real, wrapping text; at 200% text scale it reflows and is
///    never squeezed by a [FittedBox].
///
/// The [eyebrow] and [action] parameters are additive: existing call sites that
/// pass only [title]/[body]/[icon]/[compact] keep working unchanged.
final class ForgeEmptyState extends StatelessWidget {
  const ForgeEmptyState({
    required this.title,
    required this.body,
    this.eyebrow,
    this.icon,
    this.action,
    this.compact = false,
    super.key,
  });

  /// Short heading describing the empty state, in the forge voice: direct,
  /// second-person, imperative. No exclamation marks, no praise.
  final String title;

  /// One sentence explaining what this surface is *for* and what to do next.
  final String body;

  /// Optional micro-label eyebrow naming the surface (e.g. "Tasks"). Rendered
  /// uppercase for the blueprint voice; announced in its natural case.
  final String? eyebrow;

  /// Optional decorative glyph struck into the mark, hidden from assistive
  /// technology.
  final IconData? icon;

  /// Optional single primary action.
  final Widget? action;

  /// When true, uses a tighter inline layout suitable for a collapsed section
  /// rather than a full-screen centered state.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final CrossAxisAlignment crossAxis = compact
        ? CrossAxisAlignment.start
        : CrossAxisAlignment.center;
    final TextAlign textAlign = compact ? TextAlign.start : TextAlign.center;

    final Widget message = MergeSemantics(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: crossAxis,
        children: <Widget>[
          if (eyebrow case final String label) ...<Widget>[
            // The shouted form is display only; assistive technology reads the
            // natural case so it is never spelled out letter by letter.
            Semantics(
              label: label,
              child: ExcludeSemantics(
                child: Text(
                  ForgeTypography.microLabelText(label),
                  style: ForgeTypography.microLabel(
                    theme.textTheme,
                  ).copyWith(color: theme.colorScheme.onSurfaceVariant),
                  textAlign: textAlign,
                ),
              ),
            ),
            const SizedBox(height: ForgeSpacing.xxs),
          ],
          Semantics(
            header: true,
            child: Text(
              title,
              style: theme.textTheme.titleMedium,
              textAlign: textAlign,
            ),
          ),
          const SizedBox(height: ForgeSpacing.xs),
          Text(
            body,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
            textAlign: textAlign,
          ),
        ],
      ),
    );

    final Widget content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: crossAxis,
      children: <Widget>[
        _ForgeUnlitMark(icon: icon, compact: compact),
        const SizedBox(height: ForgeSpacing.md),
        message,
        if (action != null) ...<Widget>[
          const SizedBox(height: ForgeSpacing.lg),
          action!,
        ],
      ],
    );

    if (compact) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: ForgeSpacing.xl),
        child: content,
      );
    }
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(ForgeSpacing.lg),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: ForgeEmptyStateTokens.maxWidth,
          ),
          child: content,
        ),
      ),
    );
  }
}

/// Token registry for the empty-state mark (`E3`, `UXR-TKN-008`).
///
/// Every dimension aliases an existing primitive; the only raw values are the
/// content width (unchanged from the previous layout) and the ember's dim
/// opacity, which is the definition of "banked, not lit".
abstract final class ForgeEmptyStateTokens {
  /// Content max width for the centered layout.
  static const double maxWidth = 560;

  /// Mark side — aliases the 48 dp spacing step (and the touch-target floor),
  /// so the mark never grows into an illustration.
  static const double markSize = ForgeSpacing.xxl;

  /// Mark side in the compact inline layout — aliases the 32 dp step.
  static const double compactMarkSize = ForgeSpacing.xl;

  /// Corner radius — aliases the control radius, keeping the mark a block.
  static const double markRadius = ForgeRadii.control;

  /// Glyph size inside the mark — aliases the 24 dp step.
  static const double glyphSize = ForgeSpacing.lg;

  /// Glyph size inside the compact mark — aliases the 16 dp step.
  static const double compactGlyphSize = ForgeSpacing.md;

  /// Diameter of the banked ember — aliases the 8 dp step.
  static const double emberSize = ForgeSpacing.xs;

  /// Opacity of the banked ember. Deliberately dim: the coal is alive but the
  /// forge is not lit yet, and the ember is decorative, never a signal.
  static const double emberOpacity = 0.35;

  /// The mark's surface: a cold-steel block with the metal sheen and a 1 dp
  /// cold-end heat edge. Under high contrast the gradient and sheen are dropped
  /// for a flat fill with the mandatory 2 dp outline (`UXR-TKN-009`).
  static ForgeMetalDecoration decoration(
    ColorScheme colors,
    ForgeHeat heat, {
    required bool highContrast,
  }) {
    final Color base = ForgeMetalTokens.baseOf(colors);
    const BorderRadius shape = BorderRadius.all(Radius.circular(markRadius));
    if (highContrast) {
      final ForgeHighContrastOutline outline = ForgeHighContrastOutline.of(
        colors,
      );
      return ForgeMetalDecoration(
        top: base,
        bottom: base,
        borderRadius: shape,
        outline: outline.color,
        outlineWidth: outline.width,
      );
    }
    return ForgeMetalDecoration(
      top: ForgeMetalTokens.topOf(base),
      bottom: ForgeMetalTokens.bottomOf(base),
      borderRadius: shape,
      highlight: ForgeMetalTokens.highlightOf(base),
      outline: heat.cold,
      outlineWidth: ForgeBorders.normal,
    );
  }
}

/// The unlit-forge mark: cold steel holding one banked ember (`E3`).
///
/// Entirely static and entirely decorative — it adds no semantics and no hit
/// area, so reduced motion and screen readers are unaffected.
final class _ForgeUnlitMark extends StatelessWidget {
  const _ForgeUnlitMark({required this.icon, required this.compact});

  final IconData? icon;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ForgeHeat heat = ForgeHeat.of(context);
    final bool highContrast = MediaQuery.highContrastOf(context);
    final double side = compact
        ? ForgeEmptyStateTokens.compactMarkSize
        : ForgeEmptyStateTokens.markSize;

    return ExcludeSemantics(
      child: SizedBox(
        width: side,
        height: side,
        child: DecoratedBox(
          decoration: ForgeEmptyStateTokens.decoration(
            theme.colorScheme,
            heat,
            highContrast: highContrast,
          ),
          child: Center(
            child: icon == null
                ? _bankedEmber(heat, highContrast: highContrast)
                : Icon(
                    icon,
                    size: compact
                        ? ForgeEmptyStateTokens.compactGlyphSize
                        : ForgeEmptyStateTokens.glyphSize,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
          ),
        ),
      ),
    );
  }

  /// The single dim coal at the cold end of the ramp. Under high contrast the
  /// dim tint carries nothing deterministic, so it is dropped and the mark's
  /// outline speaks for itself.
  Widget _bankedEmber(ForgeHeat heat, {required bool highContrast}) {
    if (highContrast) {
      return const SizedBox.shrink();
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: heat.warming.withValues(
          alpha: ForgeEmptyStateTokens.emberOpacity,
        ),
      ),
      child: const SizedBox.square(dimension: ForgeEmptyStateTokens.emberSize),
    );
  }
}
