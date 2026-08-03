import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:forge/core/ui/components/action_row.dart';
import 'package:forge/core/ui/forge_heat.dart';
import 'package:forge/core/ui/forge_surfaces.dart';
import 'package:forge/core/ui/forge_tokens.dart';

/// WCAG 2.2 contrast tooling for the component review gallery (`UXR-A11Y-001`,
/// `UXR-QA-001`).
///
/// The gallery contrast check computes the **actual** contrast of the role
/// pairs the Forge Foundry components render from the built [ForgeTheme] (the
/// Material-generated `ColorScheme` plus the custom [ForgeSemanticColors]),
/// exactly as design.md requires ("compute and record the actual contrast of
/// every Material-generated role pair and component state from the built theme
/// and treat any pair below WCAG 2.2 AA as a defect"). No estimate is trusted;
/// the ratios below are measured from the real theme.

/// The minimum WCAG 2.2 AA contrast for normal-size text (4.5:1).
const double wcagAaNormalText = 4.5;

/// The minimum WCAG 2.2 AA contrast for large text and non-text UI components
/// such as focus rings, borders, and icons (3.0:1).
const double wcagAaLargeTextOrUi = 3.0;

/// The relative luminance-based WCAG contrast ratio between [a] and [b].
///
/// Uses each color's sRGB relative luminance (Flutter's
/// [Color.computeLuminance] already applies the sRGB gamma expansion the WCAG
/// formula specifies) and returns `(Llighter + 0.05) / (Ldarker + 0.05)`.
double contrastRatio(Color a, Color b) {
  final double la = a.computeLuminance();
  final double lb = b.computeLuminance();
  final double lighter = math.max(la, lb);
  final double darker = math.min(la, lb);
  return (lighter + 0.05) / (darker + 0.05);
}

/// A named foreground/background role pair with the WCAG AA threshold it must
/// meet, for reporting and assertion.
@immutable
class ContrastRolePair {
  const ContrastRolePair({
    required this.name,
    required this.foreground,
    required this.background,
    required this.minRatio,
  });

  /// A human-readable name, e.g. `onSuccessContainer / successContainer`.
  final String name;

  /// The foreground (text/icon) color.
  final Color foreground;

  /// The background the foreground is rendered on.
  final Color background;

  /// The AA threshold this pair must meet ([wcagAaNormalText] or
  /// [wcagAaLargeTextOrUi]).
  final double minRatio;

  /// The measured contrast ratio.
  double get ratio => contrastRatio(foreground, background);

  /// Whether the measured ratio meets its AA threshold.
  bool get passes => ratio >= minRatio;

  @override
  String toString() =>
      '$name: ${ratio.toStringAsFixed(2)}:1 (needs ${minRatio.toStringAsFixed(1)}:1)';
}

/// Builds every role pair the shared components render text/icons over, for the
/// given built [theme]. The pairs mirror the components' actual foreground/
/// background token usage.
List<ContrastRolePair> galleryContrastPairs(
  ThemeData theme, {
  bool highContrast = false,
}) {
  final ColorScheme c = theme.colorScheme;
  final ForgeSemanticColors s = theme.extension<ForgeSemanticColors>()!;

  ContrastRolePair text(String name, Color fg, Color bg) => ContrastRolePair(
    name: name,
    foreground: fg,
    background: bg,
    minRatio: wcagAaNormalText,
  );

  ContrastRolePair ui(String name, Color fg, Color bg) => ContrastRolePair(
    name: name,
    foreground: fg,
    background: bg,
    minRatio: wcagAaLargeTextOrUi,
  );

  return <ContrastRolePair>[
    // Core Material role pairs used as body/label text by the components.
    text('onSurface / surface', c.onSurface, c.surface),
    text('onSurfaceVariant / surface', c.onSurfaceVariant, c.surface),
    text(
      'onSurfaceVariant / surfaceContainerHighest',
      c.onSurfaceVariant,
      c.surfaceContainerHighest,
    ),
    text('onPrimary / primary', c.onPrimary, c.primary),
    text(
      'onPrimaryContainer / primaryContainer',
      c.onPrimaryContainer,
      c.primaryContainer,
    ),
    text(
      'onSecondaryContainer / secondaryContainer',
      c.onSecondaryContainer,
      c.secondaryContainer,
    ),
    text('onError / error', c.onError, c.error),
    text(
      'onErrorContainer / errorContainer',
      c.onErrorContainer,
      c.errorContainer,
    ),
    text(
      'onInverseSurface / inverseSurface',
      c.onInverseSurface,
      c.inverseSurface,
    ),
    // Custom semantic container pairs (StatusIndicator, CapabilityBanner,
    // StateView, FilterBar notices, DestructivePreview blockers).
    text(
      'onSuccessContainer / successContainer',
      s.onSuccessContainer,
      s.successContainer,
    ),
    text('onSuccess / success', s.onSuccess, s.success),
    text(
      'onWarningContainer / warningContainer',
      s.onWarningContainer,
      s.warningContainer,
    ),
    text('onWarning / warning', s.onWarning, s.warning),
    text('onInfoContainer / infoContainer', s.onInfoContainer, s.infoContainer),
    text('onInfo / info', s.onInfo, s.info),
    // Ember accent pair (motif + capture affordance).
    text('onEmber / ember', s.onEmber, s.ember),
    // Non-text UI: the focus ring and the meaningful `outline` boundary (the
    // mandatory 2 dp high-contrast component outline, `UXR-TKN-009`) must meet
    // the 3:1 non-text UI minimum (WCAG 2.2 §1.4.11). `outlineVariant` is
    // intentionally excluded: it is Material's low-contrast **decorative**
    // divider tone (used for non-essential dividers such as the Threadline/
    // Horizon lines and grouping hairlines), which §1.4.11 exempts as a purely
    // decorative graphical object.
    ui('focusRing / surface', s.focusRing, c.surface),
    ui('outline / surface', c.outline, c.surface),
    // --- Colours introduced by the ember/heat pass (`A1`, `A3`, `B6`–`B9`) ---
    // Panels are the plane most of these render on, and the metal treatment
    // lifts the top edge, so each is measured against the panel's lightest tone
    // as well as the bare canvas.
    ...?_heatPairs(theme),
    // Every colour used as a **visible boundary on a metal panel**.
    ..._panelBoundaryPairs(theme, highContrast: highContrast),
  ];
}

/// Contrast pairs for every colour drawn as a **visible boundary on a metal
/// panel** (`A3`, `NFR-A11Y-003`, WCAG 2.2 §1.4.11).
///
/// This list exists because the same mistake shipped twice: a panel border and
/// then a strength-panel row divider, both drawn in
/// [ColorScheme.outlineVariant], which measures **1.28:1** against the panel
/// base tone on the forge canvas and **1.19:1** against its lit top edge. Both
/// were structurally present in the widget tree and invisible on screen, and no
/// test caught either, because the boundary colours were never measured against
/// the surface they actually sit on.
///
/// A panel is a gradient, not a tone, so every boundary is measured against all
/// three of its tones — the lit top edge, the base, and the shaded bottom edge —
/// on both canvases and under high contrast. The strict case is the lit top edge
/// on the dark canvas and the shaded bottom edge on the light canvas, so taking
/// all three removes the guesswork.
List<ContrastRolePair> _panelBoundaryPairs(
  ThemeData theme, {
  required bool highContrast,
}) {
  final ColorScheme c = theme.colorScheme;
  final ForgeHeat? heat = theme.extension<ForgeHeat>();
  final Color panel = ForgeMetalTokens.baseOf(c);
  final Map<String, Color> planes = <String, Color>{
    'panel lit top edge': ForgeMetalTokens.topOf(panel),
    'panel base': panel,
    'panel shaded bottom edge': ForgeMetalTokens.bottomOf(panel),
  };
  // Under high contrast the panel paints flat at its base tone, so the gradient
  // planes collapse onto it.
  final Map<String, Color> backgrounds = highContrast
      ? <String, Color>{'panel (flat, high contrast)': panel}
      : planes;

  final Map<String, Color> boundaries = <String, Color>{
    // The strength panel's row divider and every future panel boundary.
    'ForgeMetalTokens.boundaryOn': ForgeMetalTokens.boundaryOn(
      c,
      highContrast: highContrast,
    ),
    // The heat-strip cell outline resolves through the same token, in both the
    // cold and the worked weight (the weight differs, the colour does not).
    'heat-strip cell outline': ForgeMetalTokens.boundaryOn(
      c,
      highContrast: highContrast,
    ),
    if (heat != null)
      // The heat-bar trough's boundary.
      'ForgeHeat.coldEdge': heat.coldEdge,
  };

  return <ContrastRolePair>[
    for (final MapEntry<String, Color> boundary in boundaries.entries)
      for (final MapEntry<String, Color> background in backgrounds.entries)
        ContrastRolePair(
          name: '${boundary.key} / ${background.key}',
          foreground: boundary.value,
          background: background.value,
          minRatio: wcagAaLargeTextOrUi,
        ),
  ];
}

/// The ember-accent and heat pairs the redesign introduced, measured against the
/// bare canvas **and** the metal panel they actually render on.
///
/// Returns null for a theme without the heat extension (a bare harness theme).
List<ContrastRolePair>? _heatPairs(ThemeData theme) {
  final ColorScheme c = theme.colorScheme;
  final ForgeSemanticColors? s = theme.extension<ForgeSemanticColors>();
  final ForgeHeat? heat = theme.extension<ForgeHeat>();
  if (s == null || heat == null) {
    return null;
  }
  final Color panel = ForgeMetalTokens.baseOf(c);
  // The lit top edge is the panel's lightest tone, i.e. the worst case on the
  // dark canvas for anything drawn over it.
  final Color panelTop = ForgeMetalTokens.topOf(panel);

  ContrastRolePair text(String name, Color fg, Color bg) => ContrastRolePair(
    name: name,
    foreground: fg,
    background: bg,
    minRatio: wcagAaNormalText,
  );
  ContrastRolePair ui(String name, Color fg, Color bg) => ContrastRolePair(
    name: name,
    foreground: fg,
    background: bg,
    minRatio: wcagAaLargeTextOrUi,
  );

  return <ContrastRolePair>[
    // `B6`/`B8`: the section-heading count and rule, and the overdue chip, all
    // render the ember accent as small text/shapes on a metal panel.
    text('ember / panel', s.ember, panel),
    text('ember / panel lit edge', s.ember, panelTop),
    text('ember / surface', s.ember, c.surface),
    // `A3`/`B7`: cold steel that must stay visible on a panel — an empty heat
    // bar's trough outline and a resting row's heat spine.
    ui('heat.coldEdge / panel lit edge', heat.coldEdge, panelTop),
    ui('heat.coldEdge / surface', heat.coldEdge, c.surface),
    // `B7`: the warm and hot spines are non-text shapes on the same panel.
    for (final RowHeat level in RowHeat.values)
      ui(
        'heat spine ${level.name} / panel lit edge',
        ForgeHeatSpine.colorFor(heat, level),
        panelTop,
      ),
    // `A1`: the hero metric is text on the bare canvas and must stay legible at
    // every reading, including the zero every day starts on.
    for (int step = 0; step <= 20; step += 1)
      text(
        'heat.readableForFraction(${(step / 20).toStringAsFixed(2)}) / surface',
        heat.readableForFraction(c, step / 20),
        c.surface,
      ),
  ];
}
