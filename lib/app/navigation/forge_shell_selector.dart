import 'package:flutter/material.dart';
import 'package:forge/app/navigation/forge_shell_class.dart';
import 'package:forge/core/ui/forge_tokens.dart';

/// The immutable accessibility/crowding inputs to the deterministic
/// shell-class selection algorithm (`UXR-SHL-002`, design.md "Adaptive shell
/// algorithm").
///
/// These four inputs are *independent*: platform bold text, OS
/// magnification/high contrast, and localized-label overflow each force an
/// earlier collapse on their own and SHALL NOT substitute for text scaling
/// (`UXR-SHL-002`). Bundling them in one immutable value keeps the selection
/// deterministic — identical inputs always produce the same result regardless
/// of the active route (`UXR-SHL-001`).
@immutable
final class ForgeShellCrowding {
  const ForgeShellCrowding({
    this.textScale = 1.0,
    this.platformBoldText = false,
    this.highContrast = false,
    this.labelOverflow = false,
  });

  /// Builds the crowding inputs from the ambient [MediaQueryData].
  ///
  /// [labelOverflow] is supplied separately because it depends on the localized
  /// primary navigation labels and their one-wrap geometry (measured by the
  /// navigation surfaces in task 4.2), not on the media query. It defaults to
  /// `false` so the shell never collapses on overflow it has not measured.
  factory ForgeShellCrowding.fromMediaQuery(
    MediaQueryData media, {
    bool labelOverflow = false,
  }) {
    return ForgeShellCrowding(
      textScale: media.textScaler.scale(1),
      platformBoldText: media.boldText,
      highContrast: media.highContrast,
      labelOverflow: labelOverflow,
    );
  }

  /// The linear text scale factor (1.0 == 100%). The `> 1.3` threshold that
  /// triggers collapse is intentionally stricter than the pre-redesign shell's
  /// `>= 2` so labels never truncate (`UXR-SHL-002`).
  final double textScale;

  /// Whether the platform "bold text" accessibility setting is active.
  final bool platformBoldText;

  /// Whether the platform high-contrast accessibility setting is active.
  final bool highContrast;

  /// Whether any localized primary label, at 40% expansion and current text
  /// metrics, exceeds its one-wrap navigation geometry.
  final bool labelOverflow;

  /// True when any independent crowding input is present (`UXR-SHL-002`):
  ///
  /// ```text
  /// crowded = textScale > 1.3 || platformBoldText || highContrast || labelOverflow
  /// ```
  bool get isCrowded =>
      textScale > 1.3 || platformBoldText || highContrast || labelOverflow;

  @override
  bool operator ==(Object other) =>
      other is ForgeShellCrowding &&
      other.textScale == textScale &&
      other.platformBoldText == platformBoldText &&
      other.highContrast == highContrast &&
      other.labelOverflow == labelOverflow;

  @override
  int get hashCode =>
      Object.hash(textScale, platformBoldText, highContrast, labelOverflow);
}

/// The deterministic, route-invariant shell-class selection algorithm
/// (`UXR-SHL-001`, `UXR-SHL-002`, `UXR-SHL-010`; design.md "Adaptive shell
/// algorithm").
///
/// This closes the `BASE-001` gap: the pre-redesign shell had only three
/// classes (compact/medium/large) and collapsed only at `textScale >= 2`. The
/// algorithm below is a pure function of the *available width in logical
/// pixels after safe areas and hinges* and the [ForgeShellCrowding] inputs, so
/// the same inputs always resolve to the same class no matter which route is
/// active:
///
/// ```text
/// base   = compact(<600) | medium(600–839) | expanded(840–1199) | large(≥1200)
/// layout = crowded ? oneClassEarlier(base) : base
/// oneClassEarlier: large→expanded, expanded→medium, medium→compact, compact→compact
/// ```
///
/// Tablets are handled entirely through these width classes (`UXR-SHL-010`):
/// small-tablet portrait resolves to `medium`, large-tablet portrait to
/// `expanded`, and landscape/large tablets to `expanded`/`large`. Split-view
/// and multitasking use the *measured* pane width, so a narrowed third
/// collapses gracefully to `compact`/`medium` and never clips.
abstract final class ForgeShellSelector {
  /// The uncrowded base shell class from the available width (logical pixels
  /// after safe areas/hinges), per the design breakpoints (`UXR-SHL-001`):
  /// `compact < 600`, `medium 600–839`, `expanded 840–1199`, `large ≥ 1200`.
  static ForgeShellClass baseClassFor(double availableWidth) {
    if (availableWidth < ForgeBreakpoints.compact) {
      return ForgeShellClass.compact; // < 600
    }
    if (availableWidth < ForgeBreakpoints.expanded) {
      return ForgeShellClass.medium; // 600–839
    }
    if (availableWidth < ForgeBreakpoints.large) {
      return ForgeShellClass.expanded; // 840–1199
    }
    return ForgeShellClass.large; // ≥ 1200
  }

  /// Collapses [base] exactly one class earlier (`UXR-SHL-002`):
  /// `large→expanded`, `expanded→medium`, `medium→compact`, and
  /// `compact→compact` (compact is the floor).
  static ForgeShellClass oneClassEarlier(ForgeShellClass base) =>
      switch (base) {
        ForgeShellClass.large => ForgeShellClass.expanded,
        ForgeShellClass.expanded => ForgeShellClass.medium,
        ForgeShellClass.medium => ForgeShellClass.compact,
        ForgeShellClass.compact => ForgeShellClass.compact,
      };

  /// Selects the deterministic shell class from the available width and the
  /// crowding inputs. Identical inputs always return the same class regardless
  /// of route (`UXR-SHL-001`); any crowding input collapses one class earlier
  /// (`UXR-SHL-002`).
  static ForgeShellClass select({
    required double availableWidth,
    ForgeShellCrowding crowding = const ForgeShellCrowding(),
  }) {
    final ForgeShellClass base = baseClassFor(availableWidth);
    return crowding.isCrowded ? oneClassEarlier(base) : base;
  }
}
