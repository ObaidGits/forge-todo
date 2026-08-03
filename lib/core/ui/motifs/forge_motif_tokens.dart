/// Tokenized primitives for the four Forge brand motifs (`UXR-MTF-001`,
/// `UXR-MTF-002`, `UXR-MTF-003`, `UXR-MTF-004`, `UXR-MTF-005`).
///
/// Every dimension here is a **typed alias** over an existing primitive
/// ([ForgeBorders], [ForgeSpacing], [ForgeRadii]) so the motifs never introduce
/// raw design literals (`UXR-TKN-001`). Color and stroke resolution is exposed
/// through pure functions that take the ambient [ColorScheme] plus explicit
/// `isCurrent`/`highContrast` flags so the high-contrast behavior is
/// deterministic and unit-testable without a [BuildContext] (`UXR-MTF-005`).
///
/// In high contrast, Threadline and Horizon strokes collapse to
/// [ColorScheme.onSurface] at [ForgeBorders.focus] (2 dp) regardless of their
/// normal color/width (`UXR-MTF-005`). Reduced motion removes motif movement:
/// [movementDuration] resolves to [Duration.zero] whenever the platform
/// reduce-motion setting is on, so a motif's current marker snaps to its new
/// position instead of animating.
library;

import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_motion.dart';
import 'package:forge/core/ui/forge_tokens.dart';

/// A resolved motif stroke: the [color] and [width] to paint a Threadline or
/// Horizon line/marker with, after applying the high-contrast policy.
@immutable
class ForgeMotifStroke {
  const ForgeMotifStroke({required this.color, required this.width});

  /// The stroke color — `outlineVariant`/`primary` normally, `onSurface` in
  /// high contrast (`UXR-MTF-005`).
  final Color color;

  /// The stroke width in logical pixels — the motif's normal width normally,
  /// [ForgeBorders.focus] (2 dp) in high contrast (`UXR-MTF-005`).
  final double width;

  @override
  bool operator ==(Object other) =>
      other is ForgeMotifStroke && other.color == color && other.width == width;

  @override
  int get hashCode => Object.hash(color, width);
}

/// Shared token registry for the four brand motifs.
abstract final class ForgeMotifTokens {
  // --- Threadline geometry (`UXR-MTF-001`) -------------------------------

  /// Threadline connecting-line width — aliases the 2 dp focus border.
  static const double threadlineLineWidth = ForgeBorders.focus;

  /// Threadline node diameter — aliases the 8 dp spacing step.
  static const double threadlineNodeSize = ForgeSpacing.xs;

  /// Threadline node-to-content gap — aliases the 16 dp spacing step.
  static const double threadlineNodeContentGap = ForgeSpacing.md;

  // --- Horizon geometry (`UXR-MTF-002`) ----------------------------------

  /// Horizon full-content line width — aliases the 1 dp normal border.
  static const double horizonLineWidth = ForgeBorders.normal;

  /// Horizon current-marker width — aliases the 2 dp focus border.
  static const double horizonMarkerWidth = ForgeBorders.focus;

  /// Vertical band height reserved for the Horizon line + marker — aliases the
  /// 16 dp spacing step so the 2 dp marker is comfortably tappable/visible.
  static const double horizonBandHeight = ForgeSpacing.md;

  // --- Layered Clarity geometry (`UXR-MTF-004`) --------------------------

  /// Layered Clarity group radius — aliases the card radius (12 dp).
  static const double layeredRadius = ForgeRadii.card;

  /// Layered Clarity inner spacing applied before any border — aliases the
  /// 16 dp spacing step.
  static const double layeredSpacing = ForgeSpacing.md;

  /// Layered Clarity border width — aliases the 1 dp normal border.
  static const double layeredBorderWidth = ForgeBorders.normal;

  /// The maximum number of nested tonal levels Layered Clarity permits
  /// (`UXR-MTF-004`): at most two.
  static const int layeredMaxNesting = 2;

  /// The maximum number of dominant Ember elements per viewport
  /// (`UXR-MTF-003`): at most one.
  static const int emberMaxDominantPerViewport = 1;

  /// High-contrast stroke width shared by Threadline/Horizon — aliases the
  /// 2 dp focus border (`UXR-MTF-005`).
  static const double highContrastStrokeWidth = ForgeBorders.focus;

  // --- Stroke resolvers --------------------------------------------------

  /// Resolves the Threadline connecting-line stroke.
  ///
  /// Normal: `outlineVariant` at 2 dp. High contrast: `onSurface` at 2 dp
  /// (`UXR-MTF-001`, `UXR-MTF-005`).
  static ForgeMotifStroke threadlineLineStroke(
    ColorScheme colors, {
    required bool highContrast,
  }) => ForgeMotifStroke(
    color: highContrast ? colors.onSurface : colors.outlineVariant,
    width: highContrast ? highContrastStrokeWidth : threadlineLineWidth,
  );

  /// Resolves the Threadline node color.
  ///
  /// Normal: `outlineVariant`, or `primary` for the current item. High
  /// contrast: `onSurface` (`UXR-MTF-001`, `UXR-MTF-005`).
  static Color threadlineNodeColor(
    ColorScheme colors, {
    required bool isCurrent,
    required bool highContrast,
  }) {
    if (highContrast) {
      return colors.onSurface;
    }
    return isCurrent ? colors.primary : colors.outlineVariant;
  }

  /// Resolves the Horizon full-content line stroke.
  ///
  /// Normal: `outlineVariant` at 1 dp. High contrast: `onSurface` at 2 dp
  /// (`UXR-MTF-002`, `UXR-MTF-005`).
  static ForgeMotifStroke horizonLineStroke(
    ColorScheme colors, {
    required bool highContrast,
  }) => ForgeMotifStroke(
    color: highContrast ? colors.onSurface : colors.outlineVariant,
    width: highContrast ? highContrastStrokeWidth : horizonLineWidth,
  );

  /// Resolves the Horizon current-marker stroke.
  ///
  /// Normal: `primary` at 2 dp. High contrast: `onSurface` at 2 dp
  /// (`UXR-MTF-002`, `UXR-MTF-005`).
  static ForgeMotifStroke horizonMarkerStroke(
    ColorScheme colors, {
    required bool highContrast,
  }) => ForgeMotifStroke(
    color: highContrast ? colors.onSurface : colors.primary,
    width: highContrast ? highContrastStrokeWidth : horizonMarkerWidth,
  );

  /// Resolves the Ember accent foreground for a dominant Ember element.
  ///
  /// Reads from [ForgeSemanticColors] so it inherits the deterministic
  /// high-contrast collapse to `onSurface` (`UXR-MTF-003`, `UXR-TKN-009`).
  static Color emberColor(ForgeSemanticColors semantic) => semantic.ember;

  /// Resolves the content color rendered on top of [emberColor].
  static Color emberForeground(ForgeSemanticColors semantic) =>
      semantic.onEmber;

  /// Resolves the tonal surface color for a Layered Clarity nesting [level].
  ///
  /// Level 1 uses `surfaceContainerLow`; level 2 uses `surfaceContainerHigh`.
  /// Only two levels are permitted (`UXR-MTF-004`).
  static Color layeredSurface(ColorScheme colors, {required int level}) {
    assert(
      level >= 1 && level <= layeredMaxNesting,
      'Layered Clarity supports at most $layeredMaxNesting nested tonal '
      'levels (UXR-MTF-004); got level $level.',
    );
    return level >= 2
        ? colors.surfaceContainerHigh
        : colors.surfaceContainerLow;
  }

  /// The border color drawn after the surface step + spacing (`UXR-MTF-004`).
  static Color layeredBorderColor(ColorScheme colors) => colors.outlineVariant;

  // --- Motion ------------------------------------------------------------

  /// The duration for motif *movement* (a Threadline node re-color or a Horizon
  /// marker repositioning).
  ///
  /// Reduced motion removes motif movement entirely (`UXR-MTF-005`): this
  /// resolves to [Duration.zero] whenever the platform reduce-motion setting is
  /// on, so the marker snaps to its target instead of animating. Otherwise it
  /// uses the `content` motion token duration.
  static Duration movementDuration(BuildContext context) =>
      ForgeMotion.reduceMotion(context)
      ? Duration.zero
      : ForgeDurations.content;
}
