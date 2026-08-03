import 'package:flutter/material.dart';

/// Forge Foundry typography tokens (`UXR-TKN-005`).
///
/// The redesign is a **two-family** system:
///
/// * **Display family (bundled).** Forge ships one industrial/condensed
///   display typeface — [displayFamily], see `assets/fonts/oswald/` — and
///   applies it to the `display*`, `headlineLarge/Medium/Small`, and
///   `titleLarge` roles plus [heroMetric]. These roles carry the brand voice:
///   struck metal, not soft UI text. Every display role also declares a
///   `fontFamilyFallback` seeded from the platform family the base role
///   resolved to, so headings still render if the asset is ever missing.
/// * **Platform family (not bundled).** `titleMedium`, `titleSmall`, `body*`,
///   and `label*` — body copy, labels, and UI chrome — keep the inherited
///   platform `fontFamily`/`fontFamilyFallback` untouched. Those overrides set
///   only `fontSize`, `height`, `fontWeight`, and `letterSpacing`, so reading
///   text and fallbacks stay platform-managed.
///
/// Timers and tables use tabular (monospaced) figures where the platform font
/// supports the feature; [tabularFigures] / [asTabular] expose the opt-in with
/// a graceful monospaced-digit fallback (the feature is a no-op on fonts that
/// do not implement it, which is the desired fallback behavior).
///
/// Core labels wrap/reflow at 200% text scale and never rely on `FittedBox`
/// to conceal overflow; this file only defines the styles — surfaces enforce
/// wrapping by letting text soft-wrap instead of scaling it down.
abstract final class ForgeTypography {
  /// The bundled **display/heading family only** (Oswald, SIL OFL 1.1, see
  /// `assets/licenses/NOTICE.txt`).
  ///
  /// Applied to `display*`, `headlineLarge/Medium/Small`, `titleLarge`, and
  /// [heroMetric]. It is deliberately NOT used for `titleMedium`/`titleSmall`,
  /// `body*`, or `label*`: a condensed face is the wrong tool for sustained
  /// reading and for the platform's own UI chrome conventions.
  static const String displayFamily = 'Oswald';

  /// Last-resort fallback family for display roles, used only when the base
  /// role resolved no family at all, so [_displayFallback] is never empty and
  /// headings always have somewhere to fall back to.
  static const String _lastResortFamily = 'Roboto';

  /// The fallback chain for a display role: the platform family [base] had
  /// resolved to, followed by that role's own fallbacks — or
  /// [_lastResortFamily] when [base] carried neither. Always non-empty, so a
  /// missing display asset degrades to readable text rather than notdef boxes.
  static List<String> _displayFallback(TextStyle base) {
    final List<String> families = <String>[
      if (base.fontFamily != null && base.fontFamily != displayFamily)
        base.fontFamily!,
      ...?base.fontFamilyFallback,
    ];
    return List<String>.unmodifiable(
      families.isEmpty ? const <String>[_lastResortFamily] : families,
    );
  }

  /// The single canonical role table from `design.md`.
  ///
  /// Each entry is `size / height` in logical pixels, a `FontWeight`, and the
  /// letter-spacing (tracking) in logical pixels. `height` is stored as the
  /// Flutter multiple (`lineHeight / fontSize`).
  // Forge headings are heavier and tighter than Material's defaults: struck
  // metal, not soft UI text. Weight w800 plus [displayFamily] carries the
  // condensed/industrial read.
  //
  // Tracking re-tune (B1): the earlier values (-1.2 .. -0.2) existed to fake a
  // condensed look out of a wide system face, by pulling wide glyphs together.
  // Oswald is *already* condensed — its sidebearings are tight and its default
  // optical size runs small — so keeping that much negative tracking collides
  // stems and closes counters at display sizes. Sizes/line-heights are
  // unchanged; tracking is relaxed to roughly a third of the old values,
  // keeping the same "tighter as it gets bigger" gradient (larger sizes still
  // take more negative tracking, because tracking reads proportionally looser
  // as type grows).
  static const _Role _display = _Role(
    size: 44,
    lineHeight: 48,
    weight: FontWeight.w800,
    tracking: -0.5,
  );
  static const _Role _headlineLarge = _Role(
    size: 36,
    lineHeight: 40,
    weight: FontWeight.w800,
    tracking: -0.4,
  );
  static const _Role _headlineMedium = _Role(
    size: 30,
    lineHeight: 36,
    weight: FontWeight.w800,
    tracking: -0.3,
  );
  static const _Role _headlineSmall = _Role(
    size: 24,
    lineHeight: 30,
    weight: FontWeight.w700,
    tracking: -0.2,
  );
  static const _Role _titleLarge = _Role(
    size: 22,
    lineHeight: 28,
    weight: FontWeight.w700,
    tracking: -0.1,
  );
  static const _Role _titleMedium = _Role(
    size: 16,
    lineHeight: 24,
    weight: FontWeight.w600,
    tracking: 0.1,
  );
  static const _Role _titleSmall = _Role(
    size: 14,
    lineHeight: 20,
    weight: FontWeight.w600,
    tracking: 0.1,
  );
  static const _Role _bodyLarge = _Role(
    size: 16,
    lineHeight: 24,
    weight: FontWeight.w400,
    tracking: 0.2,
  );
  static const _Role _bodyMedium = _Role(
    size: 14,
    lineHeight: 20,
    weight: FontWeight.w400,
    tracking: 0.2,
  );
  static const _Role _bodySmall = _Role(
    size: 12,
    lineHeight: 16,
    weight: FontWeight.w400,
    tracking: 0.3,
  );
  static const _Role _labelLarge = _Role(
    size: 14,
    lineHeight: 20,
    weight: FontWeight.w600,
    tracking: 0.1,
  );
  // Micro-labels are the blueprint/industrial voice: small, bold, and widely
  // letter-spaced. Callers pair them with [microLabel] to uppercase the text.
  static const _Role _labelMedium = _Role(
    size: 12,
    lineHeight: 16,
    weight: FontWeight.w700,
    tracking: 1.1,
  );
  static const _Role _labelSmall = _Role(
    size: 11,
    lineHeight: 16,
    weight: FontWeight.w700,
    tracking: 1.4,
  );

  /// Font features that request tabular (monospaced) figures. Applied to
  /// timers and tabular numeric content; a graceful no-op on fonts without the
  /// feature (the platform then falls back to its default digits).
  static const List<FontFeature> tabularFigures = <FontFeature>[
    FontFeature.tabularFigures(),
  ];

  /// Returns [style] with tabular/monospaced figures enabled, preserving any
  /// existing font features. Use for timers and numeric tables (`UXR-TKN-005`).
  static TextStyle asTabular(TextStyle style) => style.copyWith(
    fontFeatures: <FontFeature>[...?style.fontFeatures, ...tabularFigures],
  );

  /// A **hero metric** style: the large, heavy, tabular numeral used for the
  /// numbers that matter (streak, focus minutes, completion). Metrics are the
  /// proof of work, so they are typeset with weight rather than buried in body
  /// text.
  ///
  /// [size] defaults to 56; pass a smaller value for secondary metrics. Always
  /// paired with a visible label — the number never stands alone.
  ///
  /// Typeset in [displayFamily]: metrics are display, not body. Tracking is
  /// -0.5 for the same reason as the heading roles — the condensed face needs
  /// far less negative tracking than the old -1.5, and tabular digits are all
  /// advance-width equal, so over-tightening only crowds them.
  static TextStyle heroMetric(TextTheme theme, {double size = 56}) {
    final TextStyle base = theme.displayLarge ?? const TextStyle();
    return asTabular(
      base.copyWith(
        fontFamily: displayFamily,
        fontFamilyFallback: _displayFallback(base),
        fontSize: size,
        height: 1,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.5,
      ),
    );
  }

  /// The **micro-label** style: small, bold, widely tracked. Use with
  /// [microLabelText] so the rendered string is uppercased for the blueprint
  /// voice while the underlying semantic label stays natural for screen
  /// readers.
  static TextStyle microLabel(TextTheme theme) =>
      theme.labelSmall ?? const TextStyle();

  /// Uppercases [value] for micro-label display. Kept as a helper (rather than
  /// a `TextTransform`) so callers can pass the original string to `Semantics`
  /// and avoid screen readers spelling out the shouted form.
  static String microLabelText(String value) => value.toUpperCase();

  /// Applies the Forge role overrides on top of [base] (the platform system
  /// text theme), preserving inherited color.
  ///
  /// Display/headline/`titleLarge` roles are re-familied to [displayFamily]
  /// with a platform-seeded fallback chain; every other role keeps the
  /// inherited family and fallbacks untouched.
  static TextTheme apply(TextTheme base) => base.copyWith(
    displayLarge: _display.applyTo(base.displayLarge, display: true),
    displayMedium: _display.applyTo(base.displayMedium, display: true),
    displaySmall: _display.applyTo(base.displaySmall, display: true),
    headlineLarge: _headlineLarge.applyTo(base.headlineLarge, display: true),
    headlineMedium: _headlineMedium.applyTo(base.headlineMedium, display: true),
    headlineSmall: _headlineSmall.applyTo(base.headlineSmall, display: true),
    titleLarge: _titleLarge.applyTo(base.titleLarge, display: true),
    titleMedium: _titleMedium.applyTo(base.titleMedium),
    titleSmall: _titleSmall.applyTo(base.titleSmall),
    bodyLarge: _bodyLarge.applyTo(base.bodyLarge),
    bodyMedium: _bodyMedium.applyTo(base.bodyMedium),
    bodySmall: _bodySmall.applyTo(base.bodySmall),
    labelLarge: _labelLarge.applyTo(base.labelLarge),
    labelMedium: _labelMedium.applyTo(base.labelMedium),
    labelSmall: _labelSmall.applyTo(base.labelSmall),
  );
}

/// A single typography role definition. Immutable and const-constructible so
/// the whole registry is compile-time data.
@immutable
final class _Role {
  const _Role({
    required this.size,
    required this.lineHeight,
    required this.weight,
    required this.tracking,
  });

  final double size;
  final double lineHeight;
  final FontWeight weight;
  final double tracking;

  /// The Flutter `height` multiple for this role (`lineHeight / fontSize`).
  double get heightMultiple => lineHeight / size;

  /// Overrides the metric fields on [base], preserving color and decoration.
  ///
  /// When [display] is true the role is re-familied to
  /// [ForgeTypography.displayFamily] with a platform-seeded, never-empty
  /// `fontFamilyFallback`; otherwise the inherited family and fallbacks are
  /// left exactly as the platform resolved them.
  TextStyle applyTo(TextStyle? base, {bool display = false}) {
    final TextStyle resolved = base ?? const TextStyle();
    return resolved.copyWith(
      fontSize: size,
      height: heightMultiple,
      fontWeight: weight,
      letterSpacing: tracking,
      fontFamily: display ? ForgeTypography.displayFamily : null,
      fontFamilyFallback: display
          ? ForgeTypography._displayFallback(resolved)
          : null,
    );
  }
}
