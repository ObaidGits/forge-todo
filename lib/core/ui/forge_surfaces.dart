/// Forge **metal surfaces** — cards and panels that read as worked metal
/// instead of flat paint (`A4`).
///
/// A forge works metal, so Forge's containers are lit like metal: a
/// barely-there vertical gradient (a touch lighter at the top, a touch darker
/// at the bottom) plus a 1 dp highlight along the top edge, as if a light
/// source sat above the surface. The effect is deliberately near-threshold —
/// a 2–4% lightness delta — so it reads as material, never as decoration.
///
/// Under high contrast the effect is switched **off** entirely: the surface
/// paints flat at its base color with the mandatory 2 dp
/// [ColorScheme.outline] border, so high-contrast rendering stays
/// deterministic (`UXR-TKN-009`).
///
/// Literals live here because `lib/core/ui` is the token registry — the one
/// place raw design values are allowed (`UXR-TKN-001`).
///
/// ## Usage
///
/// ```dart
/// ForgeMetalSurface(
///   padding: const EdgeInsets.all(ForgeSpacing.md),
///   child: Text('Worked steel'),
/// )
/// ```
///
/// Anywhere a [Decoration] is accepted, use the decoration directly:
///
/// ```dart
/// DecoratedBox(
///   decoration: ForgeMetalDecoration.resolve(
///     Theme.of(context).colorScheme,
///     highContrast: MediaQuery.highContrastOf(context),
///   ),
///   child: child,
/// )
/// ```
///
/// A plain [Card] stays the flat fallback and is tonally aligned with the metal
/// surface: `ForgeTheme.cardTheme` uses [ForgeMetalTokens.baseOf] as its color
/// and [ForgeMetalTokens.cardShape] as its shape, which is the *mid tone* the
/// gradient is built around. So a `Card` and a [ForgeMetalSurface] sit on the
/// same tonal plane, and a card opts into the sheen by wrapping its content:
///
/// ```dart
/// Card(
///   clipBehavior: Clip.antiAlias,
///   child: ForgeMetalSurface(child: content),
/// )
/// ```
library;

import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_tokens.dart';

/// Token registry for the metal-surface treatment (`A4`).
///
/// Every dimension aliases an existing primitive ([ForgeRadii],
/// [ForgeBorders]); the only raw values are the lightness deltas, which have no
/// primitive and are the definition of the effect.
///
/// ## `outlineVariant` is not a boundary on a metal panel
///
/// Material's [ColorScheme.outlineVariant] is a *decorative* divider tone
/// tuned against the bare canvas. On the forge canvas it is `#262C35`, and a
/// metal panel's base tone is `#14171D`: that pair measures **1.28:1**, and
/// against the panel's lit top edge (`#1A1E26`) only **1.19:1**. Both are far
/// below the 3:1 WCAG 2.2 non-text minimum, so anything drawn in
/// `outlineVariant` *on a panel* is invisible. This has cost two shipped
/// regressions — a panel border and then a row divider — so it is now a rule:
/// **never use `outlineVariant` for a boundary drawn on a metal panel.** Use
/// [boundaryOn], which computes a value guaranteed to clear the minimum against
/// every tone of the panel gradient.
abstract final class ForgeMetalTokens {
  /// Lightness added at the top edge — 3%, inside the 2–4% budget.
  static const double topLift = 0.03;

  /// Lightness removed at the bottom edge — 2%, inside the 2–4% budget.
  static const double bottomSink = 0.02;

  /// Lightness lift of the 1 dp top highlight edge. Larger than the gradient
  /// delta because it is a single hairline, not a field.
  static const double highlightLift = 0.12;

  /// Opacity of the top highlight edge, so the hairline reads as a sheen
  /// rather than a drawn border.
  static const double highlightOpacity = 0.6;

  /// Highlight / gradient edge width — aliases the 1 dp normal border.
  static const double edgeWidth = ForgeBorders.normal;

  /// Default surface radius — aliases the card radius (12 dp).
  static const double radius = ForgeRadii.card;

  /// The shape a metal card is cut to, shared with `ForgeTheme.cardTheme`.
  static const RoundedRectangleBorder cardShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(radius)),
  );

  /// The base (mid) tone a metal surface is built around: one tonal step above
  /// the canvas. This is also `ForgeTheme.cardTheme`'s color, so flat cards and
  /// metal surfaces share a plane.
  static Color baseOf(ColorScheme colors) => colors.surfaceContainerLow;

  /// The top-edge color of the gradient — [base] lifted by [topLift].
  static Color topOf(Color base) => shift(base, topLift);

  /// The bottom-edge color of the gradient — [base] dropped by [bottomSink].
  static Color bottomOf(Color base) => shift(base, -bottomSink);

  /// The 1 dp top highlight color — [base] lifted by [highlightLift] at
  /// [highlightOpacity].
  static Color highlightOf(Color base) =>
      shift(base, highlightLift).withValues(alpha: highlightOpacity);

  /// Shifts [base]'s HSL lightness by [delta], clamped to the legal range.
  /// Working in HSL keeps the delta perceptually even on both the dark canvas
  /// and the light theme, and never changes hue or saturation.
  static Color shift(Color base, double delta) {
    final HSLColor hsl = HSLColor.fromColor(base);
    return hsl.withLightness((hsl.lightness + delta).clamp(0.0, 1.0)).toColor();
  }

  // --- Boundaries drawn on a metal panel ---------------------------------

  /// The minimum contrast a **visible boundary** on a metal panel must clear:
  /// the WCAG 2.2 §1.4.11 non-text minimum, 3:1.
  static const double boundaryMinContrast = 3;

  /// Resolution step used when blending a boundary tone out of the panel.
  /// 1% of the way toward [ColorScheme.onSurface] per step, so the resolved
  /// value is the *quietest* tone that still clears
  /// [boundaryMinContrast] — a boundary should be visible, not loud.
  static const double boundaryBlendStep = 0.01;

  /// A boundary/divider colour **guaranteed visible on a metal panel**.
  ///
  /// A metal panel is not one tone: it is a gradient from [topOf] (the lit top
  /// edge, the *lightest* part and therefore the strict case on the dark canvas)
  /// through [baseOf] to [bottomOf] (the strict case on the light canvas). A
  /// boundary drawn across it has to clear [boundaryMinContrast] against **all
  /// three**, which is why no fixed Material role works: [ColorScheme.outline]
  /// only reaches 2.78:1 against the dark canvas's lit edge, and
  /// [ColorScheme.outlineVariant] reaches 1.28:1 against the panel base —
  /// invisible. See the class doc: `outlineVariant` is **not** a valid boundary
  /// on a metal panel.
  ///
  /// So the value is *computed*: the panel tone is blended toward
  /// [ColorScheme.onSurface] in [boundaryBlendStep] increments until the worst
  /// of the three ratios clears [boundaryMinContrast]. Blending toward the
  /// theme's own foreground keeps the result neutral and theme-derived (a raw
  /// HSL lightness shift on the light canvas keeps the surface's saturation and
  /// turns the divider orange), and searching from the panel outward means the
  /// result is the quietest tone that is still legible.
  ///
  /// Under [highContrast] the panel paints flat and the whole theme is
  /// deterministic, so the boundary is [ColorScheme.outline] — measured 13.15:1
  /// (dark) and 11.63:1 (light) against the flat panel (`UXR-TKN-009`).
  ///
  /// [base] selects a different tonal step for a nested panel, exactly as
  /// [ForgeMetalSurface.base] does; the guarantee holds for whatever base is
  /// passed.
  static Color boundaryOn(
    ColorScheme colors, {
    Color? base,
    bool highContrast = false,
  }) {
    if (highContrast) {
      return colors.outline;
    }
    final Color surface = base ?? baseOf(colors);
    final int key = Object.hash(surface, colors.onSurface);
    return _boundaryCache[key] ??= _resolveBoundary(surface, colors.onSurface);
  }

  /// Blends [panel] toward [foreground] until the result clears
  /// [boundaryMinContrast] against the panel's lit edge, base tone, and shaded
  /// bottom edge alike.
  static Color _resolveBoundary(Color panel, Color foreground) {
    final List<Color> tones = <Color>[topOf(panel), panel, bottomOf(panel)];
    Color candidate = foreground;
    for (double t = 0; t <= 1; t += boundaryBlendStep) {
      candidate = Color.lerp(panel, foreground, t) ?? foreground;
      if (_worstContrast(candidate, tones) >= boundaryMinContrast) {
        return candidate;
      }
    }
    // Unreachable for any real theme: `onSurface` itself always clears the
    // minimum against its own surface. Returning it keeps the contract.
    return candidate;
  }

  /// The lowest WCAG contrast ratio between [color] and any of [backgrounds].
  static double _worstContrast(Color color, List<Color> backgrounds) {
    double worst = double.infinity;
    for (final Color background in backgrounds) {
      final double ratio = _contrastRatio(color, background);
      if (ratio < worst) {
        worst = ratio;
      }
    }
    return worst;
  }

  /// The WCAG 2.2 relative-luminance contrast ratio between [a] and [b].
  static double _contrastRatio(Color a, Color b) {
    final double la = a.computeLuminance();
    final double lb = b.computeLuminance();
    final double lighter = la > lb ? la : lb;
    final double darker = la > lb ? lb : la;
    return (lighter + 0.05) / (darker + 0.05);
  }

  /// Resolved boundary tones, keyed by panel tone + foreground. The search is
  /// cheap but runs on every rebuild of every divider, so the answer is kept.
  static final Map<int, Color> _boundaryCache = <int, Color>{};
}

/// The metal-surface [Decoration]: a vertical [top]→[bottom] gradient, an
/// optional 1 dp [highlight] along the top edge, and an optional [outline]
/// (present only in high contrast).
///
/// Resolve it with [ForgeMetalDecoration.resolve] rather than constructing the
/// colors by hand, so the high-contrast collapse happens in exactly one place.
@immutable
final class ForgeMetalDecoration extends Decoration {
  const ForgeMetalDecoration({
    required this.top,
    required this.bottom,
    required this.borderRadius,
    this.highlight,
    this.outline,
    this.outlineWidth = ForgeBorders.normal,
  });

  /// Resolves the treatment for [colors].
  ///
  /// Normal themes get the gradient + top highlight. High contrast gets a flat
  /// [base] fill plus the mandatory 2 dp [ColorScheme.outline] border and no
  /// highlight, so nothing about the surface is theme-derived guesswork
  /// (`UXR-TKN-009`).
  factory ForgeMetalDecoration.resolve(
    ColorScheme colors, {
    required bool highContrast,
    Color? base,
    double radius = ForgeMetalTokens.radius,
  }) {
    final Color surface = base ?? ForgeMetalTokens.baseOf(colors);
    final BorderRadius shape = BorderRadius.all(Radius.circular(radius));
    if (highContrast) {
      final ForgeHighContrastOutline hc = ForgeHighContrastOutline.of(colors);
      return ForgeMetalDecoration(
        top: surface,
        bottom: surface,
        borderRadius: shape,
        outline: hc.color,
        outlineWidth: hc.width,
      );
    }
    return ForgeMetalDecoration(
      top: ForgeMetalTokens.topOf(surface),
      bottom: ForgeMetalTokens.bottomOf(surface),
      borderRadius: shape,
      highlight: ForgeMetalTokens.highlightOf(surface),
    );
  }

  /// The top-edge fill color.
  final Color top;

  /// The bottom-edge fill color. Equal to [top] when the surface is flat.
  final Color bottom;

  /// The corner radius the fill, highlight, and outline are cut to.
  final BorderRadius borderRadius;

  /// The 1 dp top highlight color, or `null` when the highlight is off (high
  /// contrast).
  final Color? highlight;

  /// The outline color, or `null` when no outline is drawn.
  final Color? outline;

  /// The outline width — 2 dp in high contrast (see [ForgeBorders.focus]).
  final double outlineWidth;

  /// Whether the surface paints as a single flat tone (no gradient).
  bool get isFlat => top == bottom;

  /// The vertical gradient, top lighter → bottom darker.
  LinearGradient get gradient => LinearGradient(
    colors: <Color>[top, bottom],
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
  );

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _ForgeMetalPainter(this);

  @override
  EdgeInsetsGeometry get padding => EdgeInsets.zero;

  @override
  bool get isComplex => false;

  @override
  Path getClipPath(Rect rect, TextDirection textDirection) =>
      Path()..addRRect(borderRadius.toRRect(rect));

  @override
  bool hitTest(Size size, Offset position, {TextDirection? textDirection}) =>
      borderRadius.toRRect(Offset.zero & size).contains(position);

  @override
  ForgeMetalDecoration? lerpFrom(Decoration? a, double t) {
    if (a is ForgeMetalDecoration) {
      return _lerp(a, this, t);
    }
    return t < 0.5 ? null : this;
  }

  @override
  ForgeMetalDecoration? lerpTo(Decoration? b, double t) {
    if (b is ForgeMetalDecoration) {
      return _lerp(this, b, t);
    }
    return t < 0.5 ? this : null;
  }

  static ForgeMetalDecoration _lerp(
    ForgeMetalDecoration a,
    ForgeMetalDecoration b,
    double t,
  ) => ForgeMetalDecoration(
    top: Color.lerp(a.top, b.top, t)!,
    bottom: Color.lerp(a.bottom, b.bottom, t)!,
    borderRadius: BorderRadius.lerp(a.borderRadius, b.borderRadius, t)!,
    highlight: Color.lerp(a.highlight, b.highlight, t),
    outline: Color.lerp(a.outline, b.outline, t),
    outlineWidth: a.outlineWidth + (b.outlineWidth - a.outlineWidth) * t,
  );

  @override
  bool operator ==(Object other) =>
      other is ForgeMetalDecoration &&
      other.top == top &&
      other.bottom == bottom &&
      other.borderRadius == borderRadius &&
      other.highlight == highlight &&
      other.outline == outline &&
      other.outlineWidth == outlineWidth;

  @override
  int get hashCode =>
      Object.hash(top, bottom, borderRadius, highlight, outline, outlineWidth);
}

class _ForgeMetalPainter extends BoxPainter {
  _ForgeMetalPainter(this._decoration);

  final ForgeMetalDecoration _decoration;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final Size? size = configuration.size;
    if (size == null || size.isEmpty) {
      return;
    }
    final Rect rect = offset & size;
    final RRect rrect = _decoration.borderRadius.toRRect(rect);

    final Paint fill = Paint();
    if (_decoration.isFlat) {
      fill.color = _decoration.top;
    } else {
      fill.shader = _decoration.gradient.createShader(rect);
    }
    canvas.drawRRect(rrect, fill);

    if (_decoration.highlight case final Color highlight) {
      // The sheen is a hairline along the top edge, clipped to the rounded
      // rect so it dies away into the corners like light on a rolled edge.
      canvas.save();
      canvas.clipRRect(rrect);
      canvas.drawRect(
        Rect.fromLTWH(
          rect.left,
          rect.top,
          rect.width,
          ForgeMetalTokens.edgeWidth,
        ),
        Paint()..color = highlight,
      );
      canvas.restore();
    }

    if (_decoration.outline case final Color outline) {
      canvas.drawRRect(
        rrect.deflate(_decoration.outlineWidth / 2),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = _decoration.outlineWidth
          ..color = outline,
      );
    }
  }
}

/// A reusable metal panel: the [ForgeMetalDecoration] treatment wrapped around
/// a [child], with the high-contrast and radius policy already applied (`A4`).
///
/// Defaults to the card radius and the card base tone, so it is a drop-in for a
/// flat card body. Set [base] to sit the surface on a different tonal step
/// (e.g. `colors.surfaceContainer` for a nested panel — Layered Clarity still
/// caps nesting at two levels).
final class ForgeMetalSurface extends StatelessWidget {
  const ForgeMetalSurface({
    required this.child,
    this.base,
    this.radius = ForgeMetalTokens.radius,
    this.padding,
    this.clipContent = true,
    super.key,
  });

  /// The panel content.
  final Widget child;

  /// The mid tone the gradient is built around. Defaults to
  /// [ForgeMetalTokens.baseOf].
  final Color? base;

  /// Corner radius. Defaults to the card radius (12 dp).
  final double radius;

  /// Optional inner padding applied inside the surface.
  final EdgeInsetsGeometry? padding;

  /// Whether the content is clipped to the surface's rounded rect. On by
  /// default so child imagery/ink respects the metal edge.
  final bool clipContent;

  @override
  Widget build(BuildContext context) {
    final ForgeMetalDecoration decoration = ForgeMetalDecoration.resolve(
      Theme.of(context).colorScheme,
      highContrast: MediaQuery.highContrastOf(context),
      base: base,
      radius: radius,
    );
    Widget content = padding == null
        ? child
        : Padding(padding: padding!, child: child);
    if (clipContent) {
      content = ClipRRect(
        borderRadius: decoration.borderRadius,
        child: content,
      );
    }
    return DecoratedBox(decoration: decoration, child: content);
  }
}

/// The documented card-plus-metal pattern as a single widget: a [Card] clipped
/// to the shared [ForgeMetalTokens.cardShape] whose body is a
/// [ForgeMetalSurface] (`A4`).
///
/// This is exactly
///
/// ```dart
/// Card(clipBehavior: Clip.antiAlias, child: ForgeMetalSurface(child: content))
/// ```
///
/// with one addition: the content sits under a transparency-only [Material], so
/// a tappable child ([ListTile], [InkWell]) still splashes *above* the gradient.
/// Without it the ink would be painted into the [Card]'s own material, which is
/// below the metal fill, and the press feedback would disappear.
///
/// It is one metal level. Do not place another metal surface inside [child] —
/// Layered Clarity caps nesting at `ForgeMotifTokens.layeredMaxNesting` (two)
/// tonal levels (`UXR-MTF-004`).
final class ForgeMetalCardBody extends StatelessWidget {
  const ForgeMetalCardBody({required this.child, this.padding, super.key});

  /// The card content.
  final Widget child;

  /// Optional inner padding. Null keeps the child's own padding (a [ListTile]
  /// already brings its own).
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) => Card(
    margin: EdgeInsets.zero,
    clipBehavior: Clip.antiAlias,
    child: ForgeMetalSurface(
      padding: padding,
      // The surface already clips to the same radius the card is cut to;
      // clipping twice buys nothing and costs a save layer.
      clipContent: false,
      child: Material(type: MaterialType.transparency, child: child),
    ),
  );
}
