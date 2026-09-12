/// Component tokens for the Forge Foundry design system (`UXR-TKN-008`,
/// `UXR-TKN-009`).
///
/// Every value here is a **typed alias** over a primitive ([ForgeSpacing],
/// [ForgeRadii], [ForgeSizes], [ForgeElevation], [ForgeBorders],
/// [ForgeStateOverlays], [ForgeScrim]) or a semantic role (Material
/// [ColorScheme] / [ForgeSemanticColors]). Where a primitive exists it is
/// reused rather than re-hardcoded; the only literals introduced are the
/// genuinely component-specific dimensions that have no primitive (the 80 dp
/// bottom bar / compact rail, the 216 dp extended rail, the 56 dp FAB, and the
/// 56 dp input row).
///
/// Color resolution is exposed through pure functions that take the ambient
/// [ColorScheme]/[ForgeSemanticColors] plus an explicit `highContrast` flag so
/// high-contrast behavior is deterministic and unit-testable without a
/// [BuildContext] (`UXR-TKN-009`). Callers obtain `highContrast` from
/// `MediaQuery.highContrastOf(context)` — the same signal the themes are built
/// from.
library;

import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_tokens.dart';

/// The high-contrast outline every custom-hued and capture surface must render
/// (`UXR-TKN-009`): [ColorScheme.outline] at [ForgeBorders.focus] (2 dp).
@immutable
class ForgeHighContrastOutline {
  const ForgeHighContrastOutline({required this.color, required this.width});

  /// The outline color — always [ColorScheme.outline] in high contrast.
  final Color color;

  /// The outline width — always [ForgeBorders.focus] (2 dp).
  final double width;

  static ForgeHighContrastOutline of(ColorScheme colors) =>
      ForgeHighContrastOutline(
        color: colors.outline,
        width: ForgeBorders.focus,
      );
}

/// Navigation component tokens (`UXR-TKN-008`).
///
/// Compact bottom bar and compact rail are 80 dp with 48 dp targets; the
/// extended rail is 216 dp; the selection indicator uses the card radius
/// (12 dp). Unselected content is `onSurfaceVariant` over `surface`; selected
/// content is `onSecondaryContainer` over `secondaryContainer`. The focus ring
/// is `primary` at 2 dp with a 2 dp offset.
abstract final class ForgeNavigationTokens {
  /// Compact bottom navigation bar minimum height (component-specific; no
  /// primitive). Grows but never shrinks below this for two-line labels.
  static const double compactBarMinHeight = 80;

  /// Compact / medium / expanded navigation rail width (component-specific).
  static const double railWidth = 80;

  /// Large extended navigation rail width (component-specific).
  static const double extendedRailWidth = 216;

  /// Minimum navigation target size — aliases the 48 dp touch target.
  static const double targetSize = ForgeSizes.minimumInteractiveDimension;

  /// Selection indicator corner radius — aliases the card radius (12 dp).
  static const double indicatorRadius = ForgeRadii.card;

  /// Focus-visible outer-ring width — aliases the focus border (2 dp).
  static const double focusRingWidth = ForgeBorders.focus;

  /// Focus-visible outer-ring offset — 2 dp, aliased to the focus border width.
  static const double focusRingOffset = ForgeBorders.focus;

  /// Foreground color for the unselected destination content.
  static Color unselectedForeground(ColorScheme colors) =>
      colors.onSurfaceVariant;

  /// Container color behind an unselected destination.
  static Color unselectedContainer(ColorScheme colors) => colors.surface;

  /// Foreground color for the selected destination content and indicator.
  static Color selectedForeground(ColorScheme colors) =>
      colors.onSecondaryContainer;

  /// Selection indicator container color.
  static Color selectedContainer(ColorScheme colors) =>
      colors.secondaryContainer;

  /// Focus-ring color: `primary` normally, `onSurface` in high contrast
  /// (aligns with [ForgeSemanticColors.focusRing]).
  static Color focusRing(ColorScheme colors, {required bool highContrast}) =>
      highContrast ? colors.onSurface : colors.primary;

  // --- Navigation depth (`E5`) -------------------------------------------

  /// The navigation chrome's own plane: one tonal step off the canvas
  /// (`surfaceContainerLow`) so the rail/bar reads as a surface the content
  /// sits *in front of*, instead of dissolving into the background.
  static Color chromeBackground(ColorScheme colors) =>
      colors.surfaceContainerLow;

  /// Fill opacity of the ember selection indicator. Low enough that the
  /// selected foreground keeps ≥4.5:1 against the blended indicator on both
  /// canvases, high enough to read as heat.
  static const double emberIndicatorOpacity = 0.18;

  /// Opacity applied to the *icon* of an unselected destination so it sits
  /// clearly recessed behind the selected one. Labels keep the full
  /// `onSurfaceVariant` role; the muted icon stays far above the 3:1
  /// non-text minimum.
  static const double unselectedIconOpacity = 0.88;

  // --- Selected-destination edge marker (`E5`) ----------------------------

  /// Width of the leading edge marker struck beside the selected rail
  /// destination — aliases the 2 dp focus border, the same weight as the section
  /// heading's ember rule so the two read as one language.
  static const double selectedEdgeWidth = ForgeBorders.focus;

  /// Height of that marker — aliases 24 dp spacing, so it spans the glyph
  /// without reaching the label.
  static const double selectedEdgeHeight = ForgeSpacing.lg;

  /// Marker corner radius — half its width, so it reads as a struck capsule.
  static const double selectedEdgeRadius = selectedEdgeWidth / 2;

  /// Distance from the glyph's leading edge to the marker — aliases 12 dp
  /// spacing, which places the marker between the rail edge and the indicator
  /// pill on the 80 dp rail.
  static const double selectedEdgeGap = ForgeSpacing.sm;

  /// Resolves the full navigation palette for a theme (`E5`, `UXR-TKN-009`).
  ///
  /// Normal themes: an ember indicator with an ember (dark) / `primary` (light)
  /// selected foreground, a recessed `onSurfaceVariant` unselected pair, and the
  /// selection glow enabled. On the light canvas the accent is `primary` because
  /// the ember role is a mid-tone orange that would not hold 4.5:1 against a
  /// light surface.
  ///
  /// High contrast: the deterministic Material pair
  /// (`secondaryContainer/onSecondaryContainer`) with a mandatory 2 dp outline
  /// on the indicator, and **no glow**.
  ///
  /// [semantic] may be null for harnesses that build a theme without the Forge
  /// extensions; the accent then falls back to `primary`.
  static ForgeNavigationColors resolve(
    ColorScheme colors,
    ForgeSemanticColors? semantic, {
    required bool highContrast,
  }) {
    if (highContrast) {
      final ForgeHighContrastOutline hc = ForgeHighContrastOutline.of(colors);
      return ForgeNavigationColors(
        background: colors.surface,
        indicator: selectedContainer(colors),
        selectedForeground: selectedForeground(colors),
        unselectedForeground: unselectedForeground(colors),
        unselectedIcon: unselectedForeground(colors),
        glow: false,
        outline: hc,
        // No ember in high contrast: the marker becomes the mandatory outline
        // tone, which is deterministic and holds against `surface`
        // (`UXR-TKN-009`).
        edgeMarker: hc.color,
      );
    }
    final Color ember = semantic?.ember ?? colors.primary;
    final Color accent = colors.brightness == Brightness.dark
        ? ember
        : colors.primary;
    return ForgeNavigationColors(
      background: chromeBackground(colors),
      indicator: ember.withValues(alpha: emberIndicatorOpacity),
      selectedForeground: accent,
      unselectedForeground: unselectedForeground(colors),
      unselectedIcon: unselectedForeground(
        colors,
      ).withValues(alpha: unselectedIconOpacity),
      glow: true,
      // The active section gets a struck ember edge as well as the indicator
      // pill. It is a 2 dp capsule — a **non-dominant** accent, so the
      // one-dominant-ember-per-viewport budget is untouched (`UXR-MTF-003`) —
      // and selection is still carried by the indicator, the filled glyph, the
      // foreground colour, and the platform selected state, so the marker is
      // never the only signal (`NFR-A11Y-003`).
      edgeMarker: accent,
    );
  }
}

/// The resolved navigation palette for a theme (`E5`).
@immutable
class ForgeNavigationColors {
  const ForgeNavigationColors({
    required this.background,
    required this.indicator,
    required this.selectedForeground,
    required this.unselectedForeground,
    required this.unselectedIcon,
    required this.glow,
    this.outline,
    this.edgeMarker,
  });

  /// Rail / bar container color.
  final Color background;

  /// Selection-indicator fill.
  final Color indicator;

  /// Selected icon + label color.
  final Color selectedForeground;

  /// Unselected label color.
  final Color unselectedForeground;

  /// Unselected icon color (the muted variant of [unselectedForeground]).
  final Color unselectedIcon;

  /// Whether the selected destination casts an ember glow. Always false in high
  /// contrast.
  final bool glow;

  /// Mandatory indicator outline in high contrast; `null` otherwise.
  final ForgeHighContrastOutline? outline;

  /// Colour of the leading edge marker struck beside the selected rail
  /// destination — the ember/`primary` accent normally, the mandatory outline
  /// tone in high contrast. `null` suppresses the marker entirely.
  final Color? edgeMarker;

  /// The indicator shape, including the high-contrast outline when present.
  OutlinedBorder get indicatorShape => RoundedRectangleBorder(
    borderRadius: const BorderRadius.all(
      Radius.circular(ForgeNavigationTokens.indicatorRadius),
    ),
    side: outline == null
        ? BorderSide.none
        : BorderSide(color: outline!.color, width: outline!.width),
  );
}

/// The resolved color/geometry of the capture affordance in a given theme.
@immutable
class ForgeCaptureColors {
  const ForgeCaptureColors({
    required this.background,
    required this.foreground,
    this.outline,
  });

  /// Container fill — `ember` normally, `primary` in high contrast.
  final Color background;

  /// Content color — `onEmber` normally, `onPrimary` in high contrast.
  final Color foreground;

  /// Mandatory 2 dp outline in high contrast; `null` otherwise (`UXR-TKN-009`).
  final ForgeHighContrastOutline? outline;
}

/// Capture / FAB component tokens (`UXR-TKN-008`, `UXR-TKN-009`).
///
/// A 56×56 surface with the prominent (16 dp) radius at elevation level 3.
/// Normal appearance is `ember/onEmber` with 8% hover and 12% pressed overlays
/// and standard disabled roles. High contrast switches to `primary/onPrimary`
/// with a mandatory 2 dp `outline` border.
abstract final class ForgeCaptureTokens {
  /// FAB width/height (component-specific; no primitive).
  static const double size = 56;

  /// Corner radius — aliases the prominent panel radius (16 dp).
  static const double radius = ForgeRadii.prominent;

  /// Resting elevation — aliases level 3.
  static const double elevation = ForgeElevation.level3;

  /// Hover state-overlay opacity — aliases the 8% hover overlay.
  static const double hoverOverlay = ForgeStateOverlays.hover;

  /// Pressed state-overlay opacity — aliases the 12% pressed overlay.
  static const double pressedOverlay = ForgeStateOverlays.pressed;

  /// Disabled foreground opacity — aliases the 38% disabled foreground.
  static const double disabledForegroundOpacity =
      ForgeStateOverlays.disabledForeground;

  /// Disabled container opacity — aliases the 12% disabled container.
  static const double disabledContainerOpacity =
      ForgeStateOverlays.disabledContainer;

  /// Resolves the capture background/foreground/outline deterministically.
  ///
  /// Normal: `ember/onEmber` (from [ForgeSemanticColors]) and no outline. High
  /// contrast: `primary/onPrimary` (from [ColorScheme]) with the mandatory 2 dp
  /// `outline` border (`UXR-TKN-009`).
  static ForgeCaptureColors colors(
    ColorScheme colors,
    ForgeSemanticColors semantic, {
    required bool highContrast,
  }) {
    if (highContrast) {
      return ForgeCaptureColors(
        background: colors.primary,
        foreground: colors.onPrimary,
        outline: ForgeHighContrastOutline.of(colors),
      );
    }
    return ForgeCaptureColors(
      background: semantic.ember,
      foreground: semantic.onEmber,
    );
  }
}

/// Section-heading component tokens (`UXR-TKN-008`, `UXR-CMP-003`, `B6`).
///
/// A heading has to *look* like a heading. The shared `Section` used
/// `titleMedium` at its default weight and colour, which on the forge canvas
/// reads at exactly the same visual weight as body prose — a stack of sections
/// became one flat wall of grey text. The heading now gets real presence: a
/// heavier weight, and a short ember rule struck before the title with the item
/// count picked out in the same accent.
///
/// The accent is a **non-dominant** Ember use, so it never touches the
/// one-dominant-Ember-per-viewport budget (`UXR-MTF-003`,
/// [ForgeMotifTokens.emberMaxDominantPerViewport]), and it collapses to
/// `onSurface` under high contrast like every other custom hue
/// (`UXR-TKN-009`). Colour is never the only carrier: the rule is a filled
/// shape and the count is text (`NFR-A11Y-003`).
abstract final class ForgeSectionTokens {
  /// Heading weight — bold, so a heading outranks the body text under it.
  static const FontWeight titleWeight = FontWeight.w700;

  /// Width of the ember rule struck before the title — aliases the 2 dp focus
  /// border.
  static const double ruleWidth = ForgeBorders.focus;

  /// Unscaled height of that rule — aliases the 16 dp spacing step. Callers
  /// multiply it by the ambient text scale so the rule tracks the title at 200%
  /// instead of shrinking into a dot (`UXR-TKN-005`).
  static const double ruleHeight = ForgeSpacing.md;

  /// Rule corner radius — half its width, so it reads as a struck capsule.
  static const double ruleRadius = ruleWidth / 2;

  /// Gap between the rule and the title — aliases 8 dp spacing.
  static const double ruleGap = ForgeSpacing.xs;

  /// The heading accent: the ember role normally, `onSurface` in high contrast.
  ///
  /// [semantic] may be null for a harness that builds a theme without the Forge
  /// extensions; the accent then falls back to `primary`, the same tolerance
  /// [ForgeNavigationTokens.resolve] already offers.
  static Color accent(
    ColorScheme colors,
    ForgeSemanticColors? semantic, {
    required bool highContrast,
  }) => highContrast ? colors.onSurface : (semantic?.ember ?? colors.primary);
}

/// Vertical **rhythm** tokens for the home surface (`UXR-TKN-008`, `C11`).
///
/// Home stacks a hero, an instrument cluster, the Anvil, a capture field and up
/// to eight sections. Every one of those gaps used to be 16 dp or 24 dp, so the
/// screen read as one evenly-spaced list: nothing grouped, because nothing was
/// closer to anything else. Uniform spacing is why a designed screen looks
/// generated.
///
/// The fix is a *ratio*, not a set of numbers. Related things sit closer than
/// unrelated things, and the four steps below are deliberately far enough apart
/// that the grouping is legible without being measured:
///
/// ```text
/// heroZoneGap  48  ┄┄┄┄  the hero owns the top of the screen
/// zoneGap      32  ┄┄    between unrelated zones (cluster / Anvil / capture)
/// sectionGap   16  ┄     inside the section list — one rhythm, tighter
/// clusterGap    8  ╷     inside the instrument cluster — one object
/// ```
///
/// So `heroZoneGap == 1.5 × zoneGap`, `zoneGap == 2 × sectionGap == 4 ×
/// clusterGap`. The absolute values matter far less than those multiples: the
/// strength panel and the heat strip are 8 dp apart and therefore read as one
/// instrument, while the 32 dp on either side of them says the cluster has
/// ended. Every value aliases an existing [ForgeSpacing] step, so the rhythm
/// stays on the spacing scale.
abstract final class ForgeHomeRhythmTokens {
  /// Air beneath the hero block — aliases 48 dp, the largest step on the
  /// screen. The hero is the surface's identity and its own zone; giving it the
  /// most room is what stops it reading as the first row of a list.
  static const double heroZoneGap = ForgeSpacing.xxl;

  /// Gap between two unrelated zones — aliases 32 dp. Used between the
  /// instrument cluster, the Anvil, the capture field, and the section list:
  /// each is a separate beat and none of them belongs to its neighbour.
  static const double zoneGap = ForgeSpacing.xl;

  /// Gap between consecutive sections in the section list — aliases 16 dp.
  /// The list is a rhythm of its own and is deliberately tighter than
  /// [zoneGap], so eight sections read as one list rather than eight zones.
  static const double sectionGap = ForgeSpacing.md;

  /// Gap *inside* the instrument cluster — aliases 8 dp, the tightest step
  /// here. The strength panel and the heat strip are two readings of the same
  /// thing, so they sit almost touching and read as one instrument face.
  static const double clusterGap = ForgeSpacing.xs;
}

/// Hero-metric component tokens (`UXR-TKN-008`, `UXR-FND-007`, `C12`).
///
/// The hero metric is a **ratio**, and it is built as three separate elements —
/// numerator, separator, denominator — rather than one localized sentence with
/// a number in the middle. That is the whole point: each element can be styled
/// independently (the numerator takes the readable heat ramp, the denominator
/// takes the non-dominant ember accent) with no string surgery, so nothing
/// breaks when the surrounding label is translated. The label that names what
/// the metric counts is a separate micro-label carrying no numbers at all.
abstract final class ForgeHeroMetricTokens {
  /// The ratio separator drawn between the numerator and the denominator.
  ///
  /// It is a token rather than a localized string because it is mathematical
  /// notation, not prose — the same choice `homeDimensionReading` ("{done} /
  /// {total}") already makes for the strength panel's readings.
  static const String separatorGlyph = '/';

  /// Type size of the numerator — the hero numeral's own default size.
  static const double numeratorSize = 56;

  /// Type size of the separator and the denominator — half the numerator, so
  /// the denominator reads as the context for the number rather than as a
  /// second headline competing with it. It is still a hero numeral, and it is
  /// never hidden: the denominator is what stops the numerator being read as an
  /// opaque score (`UXR-FND-007`).
  static const double denominatorSize = numeratorSize / 2;

  /// Gap between the numerator, the separator and the denominator — aliases
  /// 8 dp. Small enough that the three read as one metric.
  static const double elementGap = ForgeSpacing.xs;

  /// Gap between the ratio and the micro-label naming it — aliases 4 dp: the
  /// label belongs to the number directly above it.
  static const double labelGap = ForgeSpacing.xxs;

  /// The denominator's colour: the **ember** accent normally, collapsing to
  /// `onSurface` under high contrast like every other custom hue
  /// (`UXR-TKN-009`).
  ///
  /// This is a small text element, so it is a **non-dominant** ember use and
  /// leaves the one-dominant-ember-per-viewport budget untouched
  /// (`UXR-MTF-003`). Measured against the canvas it sits on: 7.27:1 (dark),
  /// 4.81:1 (light), 18.57:1 / 20.01:1 under the two high-contrast polarities —
  /// all clear of the 4.5:1 AA floor for normal text, and it is rendered at
  /// [denominatorSize], far above the large-text threshold.
  ///
  /// Colour is never the only signal here: the denominator is a *number* next
  /// to a separator glyph, and the whole metric carries one localized
  /// accessible sentence (`NFR-A11Y-003`).
  ///
  /// [semantic] may be null for a harness that builds a theme without the Forge
  /// extensions; the accent then falls back to `primary`, the same tolerance
  /// [ForgeSectionTokens.accent] offers.
  static Color denominator(
    ColorScheme colors,
    ForgeSemanticColors? semantic, {
    required bool highContrast,
  }) => ForgeSectionTokens.accent(colors, semantic, highContrast: highContrast);

  /// The separator's colour — the quiet variant foreground, so the glyph joins
  /// the two numbers without competing with either. Measured against the
  /// canvas: 8.83:1 (dark), 8.92:1 (light).
  static Color separator(ColorScheme colors) => colors.onSurfaceVariant;
}

/// Action row component tokens (`UXR-TKN-008`).
///
/// Minimum 48 dp height with 12 dp horizontal padding and 12 dp inter-element
/// gap at the control (8 dp) radius. The resting row is transparent so it shows
/// the surface it sits on; hover, pressed and selected are restrained ember
/// washes resolved by [ForgeActionRowTokens.stateColors], and selected adds a
/// 1 dp ember edge. Overdue is conveyed with a semantic icon **and** label,
/// never color alone.
abstract final class ForgeActionRowTokens {
  /// Minimum row height — aliases the 48 dp touch target.
  static const double minHeight = ForgeSizes.minimumInteractiveDimension;

  /// Horizontal padding — aliases 12 dp spacing.
  static const double horizontalPadding = ForgeSpacing.sm;

  /// Inter-element gap — aliases 12 dp spacing.
  static const double gap = ForgeSpacing.sm;

  /// Corner radius — aliases the control radius (8 dp).
  static const double radius = ForgeRadii.control;

  /// Overdue state always pairs a warning icon with a text label — color is
  /// never the sole carrier (`UXR-TKN-003`, `UXR-TKN-008`).
  static const bool overdueRequiresIconAndLabel = true;

  /// Width of the leading **heat spine** — aliases 4 dp spacing. The spine is
  /// the row's urgency read at a glance; it is always accompanied by a text
  /// label so heat never carries meaning alone (`UXR-TKN-003`).
  static const double spineWidth = ForgeSpacing.xxs;

  /// Heat-spine corner radius — half the spine width, so the spine reads as a
  /// rounded capsule rather than a hard bar.
  static const double spineRadius = spineWidth / 2;

  /// Scale applied to the leading completion checkbox so striking a task is
  /// the largest, easiest target in the row. The 48 dp hit box is unchanged.
  static const double completionControlScale = 1.2;

  /// The heat spine is never the sole carrier of urgency — a row that shows a
  /// warm/hot spine also shows an icon + text label (`UXR-CMP-004`).
  static const bool spineRequiresLabel = true;

  /// Ember wash opacity under a hovered row — aliases the 8% hover overlay.
  static const double emberHoverOpacity = ForgeStateOverlays.hover;

  /// Ember wash opacity under a pressed row — aliases the 12% pressed overlay.
  static const double emberPressedOpacity = ForgeStateOverlays.pressed;

  /// Ember wash opacity under a selected row — aliases the 16% dragged overlay,
  /// the strongest state overlay in the registry, so selection outranks the
  /// transient pointer states.
  static const double emberSelectedOpacity = ForgeStateOverlays.dragged;

  /// Default (unselected) row container color.
  ///
  /// Transparent, not `surface`: a row is drawn *inside* whatever it sits on,
  /// and an opaque `surface` fill punched a flat hole through the metal panel
  /// Today's task sections use (`A4`, `B8`).
  static Color defaultContainer(ColorScheme colors) => Colors.transparent;

  /// Overdue foreground/icon color — the **ember** accent normally, collapsing
  /// to `onSurface` in high contrast via [ForgeSemanticColors] (`UXR-TKN-009`).
  ///
  /// Overdue is the one row state that has actually earned heat, and ember is
  /// the app's word for heat. It was `warning` amber, which said "caution" in a
  /// palette that already reserves amber for sync trouble. The chip still pairs
  /// a semantic icon **and** a text label, so nothing is carried by colour
  /// (`UXR-CMP-004`, `NFR-A11Y-003`). This is a non-dominant accent
  /// (`UXR-MTF-003`).
  static Color overdueForeground(ForgeSemanticColors semantic) =>
      semantic.ember;

  /// Resolves the row's container/foreground/edge for its interaction state.
  ///
  /// Hover, pressed and selected are ember washes over whatever the row sits
  /// on — restrained (8/12/16%), never an ember *fill* (`UXR-MTF-003`). Selected
  /// additionally carries a 1 dp ember edge, so selection is a shape change too
  /// and survives for a user who cannot separate the wash from the surface
  /// (`NFR-A11Y-003`).
  ///
  /// High contrast renders no ember at all: selection falls back to the
  /// deterministic Material `secondaryContainer/onSecondaryContainer` pair plus
  /// the mandatory 2 dp outline, and the pointer states paint nothing
  /// (`UXR-TKN-009`).
  static ForgeRowStateColors stateColors(
    ColorScheme colors,
    ForgeSemanticColors semantic, {
    required bool highContrast,
    bool hovered = false,
    bool pressed = false,
    bool selected = false,
  }) {
    if (highContrast) {
      final ForgeHighContrastOutline hc = ForgeHighContrastOutline.of(colors);
      return ForgeRowStateColors(
        container: selected
            ? colors.secondaryContainer
            : defaultContainer(colors),
        foreground: selected ? colors.onSecondaryContainer : colors.onSurface,
        edgeColor: selected ? hc.color : null,
        edgeWidth: hc.width,
      );
    }
    final double alpha = pressed
        ? emberPressedOpacity
        : selected
        ? emberSelectedOpacity
        : hovered
        ? emberHoverOpacity
        : 0;
    return ForgeRowStateColors(
      container: alpha == 0
          ? defaultContainer(colors)
          : semantic.ember.withValues(alpha: alpha),
      foreground: colors.onSurface,
      edgeColor: selected ? semantic.ember : null,
    );
  }
}

/// The resolved container/foreground/edge of an action row in one interaction
/// state (`B8`).
@immutable
class ForgeRowStateColors {
  const ForgeRowStateColors({
    required this.container,
    required this.foreground,
    this.edgeColor,
    this.edgeWidth = ForgeBorders.normal,
  });

  /// The row's container fill. Transparent in the resting state so the row shows
  /// the surface it sits on.
  final Color container;

  /// The row's title/content color.
  final Color foreground;

  /// The border color drawn around a selected row — ember normally, the
  /// mandatory `outline` in high contrast. Null when the row is not selected.
  final Color? edgeColor;

  /// The selected border width — 1 dp normally, 2 dp in high contrast.
  final double edgeWidth;
}

/// Forge **gauge** tokens — the thick-arc heat gauge that replaces the thin
/// Material ring wherever a single metric is shown (`UXR-TKN-008`,
/// `UXR-FND-007`).
///
/// A forge reads temperature, so a metric reads as a heated arc: a thick
/// [strokeWidth] band on a cold track with the value typeset in the middle as a
/// tabular numeral. The arc is decorative — the value, its numerator/
/// denominator and its no-data behavior are always available as text
/// (`UXR-FND-007`).
abstract final class ForgeGaugeTokens {
  /// Gauge outer diameter (component-specific; no primitive).
  static const double diameter = 72;

  /// Arc stroke thickness — aliases 12 dp spacing, i.e. a *thick* band rather
  /// than the 4 dp Material hairline.
  static const double strokeWidth = ForgeSpacing.sm;

  /// Font size for the centered tabular numeral. Passed to
  /// `ForgeTypography.heroMetric` so the metric keeps the hero numeral voice at
  /// gauge scale.
  static const double centerMetricSize = 18;

  /// The minimum swept fraction drawn for a non-zero value, so a barely-started
  /// metric still shows a visible ember instead of nothing.
  static const double minimumVisibleSweep = 0.02;

  /// The glyph shown in the middle of an empty/cold gauge. A metric with no
  /// data never fabricates `0%` (`UXR-FND-007`).
  static const String emptyGlyph = '—';
}

/// Heat-streak-strip component tokens (`UXR-TKN-008`, `NFR-A11Y-003`).
///
/// The strip is one small cell per day of a trailing window, coloured through
/// the heat ramp. Colour is never the only signal: a cell also encodes its level
/// as the **filled area** of the cell, so the strip still differentiates under
/// high contrast (where the ramp collapses to a single foreground) and for
/// colour-blind users. Cold days are drawn as an outline with no fill at all,
/// which is visually distinct from a low-but-nonzero day's small fill.
abstract final class ForgeHeatStripTokens {
  /// One day cell's side length (component-specific; no primitive).
  ///
  /// 16 dp, up from 12 dp. At 12 dp with a 1 dp outline and a 4 dp gap the strip
  /// rendered as a faint dotted line rather than an instrument face — more air
  /// than steel. 16 dp cells with a [cellGap] hairline read as a continuous
  /// record while a 30-day window still fits a medium pane (30 × 16 + 29 × 2 =
  /// 538 dp) and still [Wrap]s onto further runs on anything narrower.
  static const double cellSize = 16;

  /// Gap between cells and between wrapped runs (component-specific; no
  /// primitive — the smallest spacing step, 4 dp, is a third of a cell and broke
  /// the strip into dots).
  static const double cellGap = 2;

  /// Cell corner radius (component-specific; no primitive) — a forged billet,
  /// not a circle.
  static const double cellRadius = 2;

  /// Outline width of a cold (zero-activity) cell — aliases the 1 dp border.
  static const double coldOutlineWidth = ForgeBorders.normal;

  /// Outline width of a cell with activity — aliases the 2 dp border, so a
  /// worked day reads as heavier steel even without colour.
  static const double activeOutlineWidth = ForgeBorders.focus;

  /// The fill fraction of the smallest non-zero day, so a single forged unit
  /// still shows a visible sliver rather than reading as cold.
  static const double minimumFill = 0.3;

  /// The remaining fill fraction distributed across the heat range, so the
  /// busiest day fills the cell completely (`minimumFill + fillRange == 1`).
  static const double fillRange = 0.7;

  /// The filled fraction of a cell for a normalized [fraction] (`0..1`) of the
  /// window's own maximum. Zero activity is an explicit empty cell.
  static double fillFor(double fraction, {required bool hasActivity}) {
    if (!hasActivity) {
      return 0;
    }
    return minimumFill + fillRange * fraction.clamp(0.0, 1.0);
  }
}

/// Heat-**bar** trough tokens — the labelled bar on the strength panel
/// (`UXR-TKN-008`, `A3`).
///
/// The trough is a bounded channel with a heated fill inside it. Its boundary is
/// what makes an empty or unavailable dimension still read as a measured row
/// instead of a blank gap, so the boundary geometry is a token, not an
/// improvisation: the stroke is drawn *outside* the clip that shapes the fill
/// (see [innerRadius]), because a stroke laid exactly on a clip boundary of the
/// same radius is antialiased away and renders as nothing.
abstract final class ForgeHeatBarTokens {
  /// Height of the fill channel inside the boundary — aliases 12 dp spacing.
  static const double innerHeight = ForgeSpacing.sm;

  /// Boundary stroke width — aliases the 1 dp normal border.
  static const double boundaryWidth = ForgeBorders.normal;

  /// Outer corner radius of the trough — aliases the control radius (8 dp).
  static const double radius = ForgeRadii.control;

  /// Corner radius of the *clip* that shapes the fill: the outer radius less the
  /// boundary width, so the clip sits strictly inside the stroke and can never
  /// eat it.
  static const double innerRadius = radius - boundaryWidth;
}

/// Input component tokens (`UXR-TKN-008`).
///
/// A 56 dp minimum height with 16 dp horizontal padding at the control (8 dp)
/// radius. The default border is `outline` at 1 dp; focus is `primary` at 2 dp;
/// error is `error` at 2 dp with a mandatory icon and text. Disabled uses the
/// 38%/12% overlays. Helper/error text sits 4 dp below the field.
abstract final class ForgeInputTokens {
  /// Minimum field height (component-specific; no primitive).
  static const double minHeight = 56;

  /// Horizontal padding — aliases 16 dp spacing.
  static const double horizontalPadding = ForgeSpacing.md;

  /// Corner radius — aliases the control radius (8 dp).
  static const double radius = ForgeRadii.control;

  /// Resting border width — aliases the 1 dp normal border.
  static const double borderWidth = ForgeBorders.normal;

  /// Focus / error border width — aliases the 2 dp focus border.
  static const double focusBorderWidth = ForgeBorders.focus;

  /// Gap between the field and its helper/error text — aliases 4 dp spacing.
  static const double helperGap = ForgeSpacing.xxs;

  /// Disabled foreground opacity — aliases the 38% disabled foreground.
  static const double disabledForegroundOpacity =
      ForgeStateOverlays.disabledForeground;

  /// Disabled container opacity — aliases the 12% disabled container.
  static const double disabledContainerOpacity =
      ForgeStateOverlays.disabledContainer;

  /// Error is conveyed with an icon and text, never color alone
  /// (`UXR-TKN-008`).
  static const bool errorRequiresIconAndText = true;

  /// Resting border color.
  static Color borderColor(ColorScheme colors) => colors.outline;

  /// Focus border color.
  static Color focusBorderColor(ColorScheme colors) => colors.primary;

  /// Error border / message color.
  static Color errorColor(ColorScheme colors) => colors.error;
}

/// Dialog and sheet component tokens (`UXR-TKN-008`).
///
/// Forms are capped at 720 dp width, padded 16 dp compact / 24 dp expanded
/// with a 16 dp gap, at the card (12 dp) radius and elevation level 3 over a
/// 32% scrim. Compact sheets add the safe-area bottom inset.
abstract final class ForgeDialogTokens {
  /// Maximum form width — aliases the 720 dp form width.
  static const double maxFormWidth = ForgeSizes.formMaxWidth;

  /// Compact padding — aliases 16 dp spacing.
  static const double compactPadding = ForgeSpacing.md;

  /// Expanded padding — aliases 24 dp spacing.
  static const double expandedPadding = ForgeSpacing.lg;

  /// Inter-element gap — aliases 16 dp spacing.
  static const double gap = ForgeSpacing.md;

  /// Corner radius — aliases the card radius (12 dp).
  static const double radius = ForgeRadii.card;

  /// Elevation — aliases level 3.
  static const double elevation = ForgeElevation.level3;

  /// Scrim opacity — aliases the 32% scrim.
  static const double scrimOpacity = ForgeScrim.opacity;

  /// Compact sheets honor the safe-area bottom inset (`UXR-TKN-008`).
  static const bool compactSheetUsesSafeAreaBottomInset = true;

  /// Fixed viewport height for a dialog's scrollable candidate list.
  ///
  /// A picker's result list is given a stable height so the dialog does not
  /// resize as results arrive — a box that grows and shrinks under the cursor
  /// makes the list hard to aim at. Roughly five 48 dp rows plus separation.
  static const double pickerListHeight = 240;

  /// Scrim color: [ColorScheme.scrim] pre-multiplied by the 32% opacity —
  /// equal to [ForgeSemanticColors.scrim].
  static Color scrim(ColorScheme colors) =>
      colors.scrim.withValues(alpha: scrimOpacity);
}

/// Pane divider component tokens (`UXR-TKN-008`).
///
/// A 1 dp visible `outlineVariant` line inside a 12 dp hit/focus target. The
/// focus line is 2 dp `primary` (or `onSurface` in high contrast). Keyboard
/// resizing steps by ±16 dp.
abstract final class ForgePaneDividerTokens {
  /// Visible line width — aliases the 1 dp normal border.
  static const double lineWidth = ForgeBorders.normal;

  /// Hit / focus target width — aliases 12 dp spacing.
  static const double hitWidth = ForgeSpacing.sm;

  /// Focus line width — aliases the 2 dp focus border.
  static const double focusLineWidth = ForgeBorders.focus;

  /// Keyboard resize step — aliases 16 dp spacing.
  static const double keyboardStep = ForgeSpacing.md;

  /// Visible divider line color.
  static Color lineColor(ColorScheme colors) => colors.outlineVariant;

  /// Focus line color: `primary` normally, `onSurface` in high contrast.
  static Color focusLineColor(
    ColorScheme colors, {
    required bool highContrast,
  }) => highContrast ? colors.onSurface : colors.primary;
}

/// Pane-size component tokens (`UXR-SHL-005`, design.md "Pane constants").
///
/// These are the constraint constants a `PaneHost` uses to decide when a
/// secondary/inspector pane may appear and how far a divider may travel. Where
/// a primitive already carries the value it is aliased (the 80/216 dp rails
/// come from [ForgeNavigationTokens]; the 16/24/32 dp outer padding comes from
/// [ForgeSpacing]); the remaining values are genuinely pane-specific dimensions
/// with no primitive (the 216/240/288 context sidebar, the 480 dp main minimum,
/// and the 288/320/400 inspector), matching the "component-specific dimensions
/// that have no primitive" carve-out documented on [ForgeNavigationTokens].
abstract final class ForgePaneTokens {
  /// Compact navigation rail width — aliases [ForgeNavigationTokens.railWidth]
  /// (80 dp).
  static const double railCompact = ForgeNavigationTokens.railWidth;

  /// Extended navigation rail width — aliases
  /// [ForgeNavigationTokens.extendedRailWidth] (216 dp).
  static const double railExtended = ForgeNavigationTokens.extendedRailWidth;

  /// Context sidebar minimum width (pane-specific).
  static const double contextSidebarMin = 216;

  /// Context sidebar default width (pane-specific).
  static const double contextSidebarDefault = 240;

  /// Context sidebar maximum width (pane-specific).
  static const double contextSidebarMax = 288;

  /// Main operational content minimum width (pane-specific).
  static const double mainMin = 480;

  /// Inspector minimum width (pane-specific).
  static const double inspectorMin = 288;

  /// Inspector default width (pane-specific).
  static const double inspectorDefault = 320;

  /// Inspector maximum width (pane-specific).
  static const double inspectorMax = 400;

  /// Page outer padding on compact — aliases [ForgeSpacing.md] (16 dp).
  static const double outerPaddingCompact = ForgeSpacing.md;

  /// Page outer padding on medium — aliases [ForgeSpacing.lg] (24 dp).
  static const double outerPaddingMedium = ForgeSpacing.lg;

  /// Page outer padding on large — aliases [ForgeSpacing.xl] (32 dp).
  static const double outerPaddingLarge = ForgeSpacing.xl;
}

/// Status / Undo notice component tokens (`UXR-TKN-008`).
///
/// Minimum 48 dp height, 12 dp vertical / 16 dp horizontal padding, control
/// (8 dp) radius, elevation level 2. Text plus a semantic icon are mandatory;
/// every action is at least 48 dp; Undo is first/primary and Open is second.
abstract final class ForgeNoticeTokens {
  /// Minimum notice height — aliases the 48 dp touch target.
  static const double minHeight = ForgeSizes.minimumInteractiveDimension;

  /// Vertical padding — aliases 12 dp spacing.
  static const double verticalPadding = ForgeSpacing.sm;

  /// Horizontal padding — aliases 16 dp spacing.
  static const double horizontalPadding = ForgeSpacing.md;

  /// Corner radius — aliases the control radius (8 dp).
  static const double radius = ForgeRadii.control;

  /// Elevation — aliases level 2.
  static const double elevation = ForgeElevation.level2;

  /// Minimum action target — aliases the 48 dp touch target.
  static const double actionMinSize = ForgeSizes.minimumInteractiveDimension;

  /// Text and a semantic icon are both mandatory (`UXR-TKN-008`).
  static const bool requiresTextAndIcon = true;

  /// Action order: Undo is first/primary, Open is second (`UXR-TKN-008`).
  static const List<String> actionOrder = <String>['undo', 'open'];
}

/// Which selection/feedback state a surface is rendering.
enum ForgeInteractionState {
  /// The resting, unselected state.
  none,

  /// A selected item — container + foreground + shape.
  selected,

  /// A focus-visible item — a 2 dp outer ring is added.
  focused,

  /// An error item — error color pair plus a mandatory icon and text.
  error,
}

/// The resolved visual of a selected/focus/error state.
@immutable
class ForgeStateColors {
  const ForgeStateColors({
    this.container,
    this.foreground,
    this.ringColor,
    this.ringWidth,
    this.requiresIconAndText = false,
  });

  /// Container fill for the state, when the state paints a container.
  final Color? container;

  /// Foreground/content color for the state.
  final Color? foreground;

  /// Focus-ring color, present only for [ForgeInteractionState.focused].
  final Color? ringColor;

  /// Focus-ring width (2 dp), present only for the focused state.
  final double? ringWidth;

  /// Whether the state mandates an accompanying icon and text so color is
  /// never the sole carrier of meaning (`UXR-TKN-008`).
  final bool requiresIconAndText;
}

/// Selected / focus / error state tokens (`UXR-TKN-008`, `UXR-TKN-009`).
///
/// Selected uses a container + foreground + shape; focus adds a 2 dp outer
/// ring; error uses `error/onError` (or `errorContainer/onErrorContainer`) with
/// a mandatory icon and text. No state relies on color alone.
abstract final class ForgeStateTokens {
  /// Focus-ring width — aliases the 2 dp focus border.
  static const double focusRingWidth = ForgeBorders.focus;

  /// Selected shape radius — aliases the control radius (8 dp).
  static const double selectedRadius = ForgeRadii.control;

  /// Resolves the selected pair (`secondaryContainer/onSecondaryContainer`).
  static ForgeStateColors selected(ColorScheme colors) => ForgeStateColors(
    container: colors.secondaryContainer,
    foreground: colors.onSecondaryContainer,
  );

  /// Resolves the focus ring: `primary` normally, `onSurface` in high contrast.
  static ForgeStateColors focused(
    ColorScheme colors, {
    required bool highContrast,
  }) => ForgeStateColors(
    ringColor: highContrast ? colors.onSurface : colors.primary,
    ringWidth: focusRingWidth,
  );

  /// Resolves the error visual. When [emphasized] the container pair
  /// (`errorContainer/onErrorContainer`) is used; otherwise the base pair
  /// (`error/onError`). An icon and text are always required (`UXR-TKN-008`).
  static ForgeStateColors error(
    ColorScheme colors, {
    bool emphasized = false,
  }) => ForgeStateColors(
    container: emphasized ? colors.errorContainer : colors.error,
    foreground: emphasized ? colors.onErrorContainer : colors.onError,
    requiresIconAndText: true,
  );
}
