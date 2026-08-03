import 'dart:math' as math;

import 'package:flutter/material.dart';

/// The Forge **heat ramp** — the app's single visual language for progress.
///
/// A forge works by temperature: cold steel is untouched, and the more you work
/// it the hotter it glows. Every progress signal in Forge speaks this one
/// language, so a habit streak, a focus hour, a goal's completion, and a Life
/// Area's activity all read the same way at a glance.
///
/// The ramp has five stops from cold to white-hot. [forStep] maps a normalized
/// `0.0..1.0` value onto the ramp; [forFraction] blends between stops for a
/// smooth gradient. A value with no data resolves to [cold] and MUST be paired
/// with an explicit label — heat is never the only carrier of meaning.
///
/// [forFraction] paints *areas*. Text takes [readableForFraction] instead, which
/// keeps the same heat signal over a legible [ColorScheme.onSurface] floor, and
/// anything that must read as cold while sitting on a metal panel takes
/// [coldEdge] rather than [cold].
///
/// Literals live here because `lib/core/ui` is the token registry, the one
/// place raw design values are allowed.
@immutable
final class ForgeHeat extends ThemeExtension<ForgeHeat> {
  const ForgeHeat({
    required this.cold,
    required this.warming,
    required this.hot,
    required this.bright,
    required this.whiteHot,
    required this.onHeat,
    required this.track,
    required this.coldEdge,
    required this.glow,
  });

  /// Untouched / no data — cold steel.
  final Color cold;

  /// Just started — dull red heat.
  final Color warming;

  /// Working — orange.
  final Color hot;

  /// Strong — bright amber.
  final Color bright;

  /// Peak — white-hot.
  final Color whiteHot;

  /// Foreground that stays legible on [hot]/[bright]/[whiteHot].
  final Color onHeat;

  /// The unfilled track behind a heat bar/gauge.
  final Color track;

  /// Cold steel that stays **visible on a metal panel** (`A3`, `B7`).
  ///
  /// [cold] is the ramp's semantic cold stop and is deliberately close to the
  /// canvas, which is why it vanishes once an element sits on a
  /// `ForgeMetalSurface` — on the dark canvas [cold] measures only 1.7:1 against
  /// the panel tone. Anything that must read as cold *and* still be seen — an
  /// empty heat-bar trough's outline, a resting row's heat spine — uses this
  /// lighter steel instead. Both ramp values clear the 3:1 non-text minimum
  /// against `surface` **and** against the metal panel on both canvases
  /// (`NFR-A11Y-003`).
  final Color coldEdge;

  /// The warm glow cast by an actively heated element.
  final Color glow;

  /// The five ramp stops, cold → white-hot.
  List<Color> get ramp => <Color>[cold, warming, hot, bright, whiteHot];

  /// The ramp stop for a normalized [value] (`0.0..1.0`), snapped to a stop.
  /// Used where a discrete, countable step is clearer than a blend.
  Color forStep(double value) {
    final double v = value.clamp(0.0, 1.0);
    if (v <= 0) {
      return cold;
    }
    final int index = (v * (ramp.length - 1)).ceil().clamp(1, ramp.length - 1);
    return ramp[index];
  }

  /// The blended colour for a normalized [value] (`0.0..1.0`), interpolating
  /// between adjacent stops so a rising bar heats up smoothly.
  Color forFraction(double value) {
    final double v = value.clamp(0.0, 1.0);
    if (v <= 0) {
      return cold;
    }
    final double scaled = v * (ramp.length - 1);
    final int lower = scaled.floor().clamp(0, ramp.length - 1);
    final int upper = (lower + 1).clamp(0, ramp.length - 1);
    final double t = scaled - lower;
    return Color.lerp(ramp[lower], ramp[upper], t) ?? ramp[upper];
  }

  /// The fraction at which a readable metric reaches its full heat share, so a
  /// barely-started day already looks warm instead of washed out.
  static const double readableFullHeatAt = 0.35;

  /// The largest share of the ramp colour a **readable** heat value ever takes.
  ///
  /// The remaining share always stays [ColorScheme.onSurface], which is the
  /// legibility floor: at `0` the value is pure `onSurface`, and even white-hot
  /// keeps 30% of it. That floor is what keeps a hero numeral above 4.5:1 on
  /// both canvases (`NFR-A11Y-003`).
  static const double readableHeatCeiling = 0.7;

  /// The heat colour for a normalized [value] **that is also legible as text**.
  ///
  /// [forFraction] is correct for a *filled* shape — a bar, an arc, a cell —
  /// where the ramp paints an area against a known background. It is wrong for a
  /// glyph: at `value == 0` it returns the ramp's [cold] stop, which on the
  /// near-black forge canvas measures 1.8:1 against `surface` and effectively
  /// disappears. Since every day starts at zero, the app's headline number would
  /// be blank every morning (`A1`).
  ///
  /// This resolves the same ramp position, then blends it toward
  /// [ColorScheme.onSurface]: fully `onSurface` at the cold end, warming to
  /// [readableHeatCeiling] of the ramp colour by [readableFullHeatAt] and
  /// climbing the ramp from there. The heat signal survives — the number visibly
  /// heats up as the day is forged — but it can never fall below a legible
  /// floor, on either canvas or under the high-contrast collapse.
  Color readableForFraction(ColorScheme colors, double value) {
    final double v = value.clamp(0.0, 1.0);
    final double share =
        readableHeatCeiling * (v / readableFullHeatAt).clamp(0.0, 1.0);
    return Color.lerp(colors.onSurface, forFraction(v), share) ??
        colors.onSurface;
  }

  /// The ramp position of the [warming] stop.
  ///
  /// The ramp has five stops, so stop *n* sits at `n / 4`: [cold] at `0.0`,
  /// [warming] at `0.25`, [hot] at `0.5`, [bright] at `0.75`, [whiteHot] at
  /// `1.0`. `forFraction(warmingRampPosition)` therefore returns exactly
  /// [warming].
  static const double warmingRampPosition = 0.25;

  /// The minimum **ramp position** a dimension that has *started* paints at.
  ///
  /// This is a floor on **colour**, never on size. A bar's width is the honest
  /// reading — one item out of fifty is a 2% bar and stays a 2% bar. But at a 2%
  /// reading [gradientTo] samples the ramp at `0.009`–`0.02`, which is
  /// indistinguishable from [cold], so a dimension that had actually been worked
  /// looked exactly like one that had not. Flooring the *ramp position* (and not
  /// the width) means a started dimension always reads as having heat in it
  /// while the bar keeps telling the truth about how much.
  ///
  /// The floor is [warmingRampPosition], i.e. the [warming] stop: "started",
  /// not "going well". A **cooling** dimension is deliberately excluded — it
  /// resolves to the cold end regardless of what is scheduled, because
  /// temperature is about recent work.
  static const double startedMinimumRamp = warmingRampPosition;

  /// The gradient used for a heat bar or gauge arc filled to [value].
  ///
  /// [minimumRamp] floors the ramp position both stops are sampled at, so a
  /// caller can guarantee a minimum *colour* without touching the geometry it
  /// paints into — see [startedMinimumRamp]. It defaults to `0`, i.e. the raw
  /// reading.
  LinearGradient gradientTo(double value, {double minimumRamp = 0}) {
    final double v = value.clamp(0.0, 1.0);
    final double floor = minimumRamp.clamp(0.0, 1.0);
    final double from = math.max(v * 0.45, floor);
    final double to = math.max(v, floor);
    return LinearGradient(
      colors: <Color>[forFraction(from), forFraction(to)],
      begin: Alignment.centerLeft,
      end: Alignment.centerRight,
    );
  }

  /// The dark-canvas ramp: deep forge colours against near-black charcoal.
  static const ForgeHeat darkRamp = ForgeHeat(
    cold: Color(0xFF39414D),
    warming: Color(0xFF8C2F1A),
    hot: Color(0xFFD9541F),
    bright: Color(0xFFF5921F),
    whiteHot: Color(0xFFFFD98A),
    onHeat: Color(0xFF1A0E06),
    track: Color(0xFF1E242E),
    // 3.63:1 against the metal panel's lit top edge, 4.10:1 against `surface`.
    coldEdge: Color(0xFF6B7686),
    glow: Color(0xFFFF7A33),
  );

  /// The light-canvas ramp: the same progression, darkened so every stop keeps
  /// contrast against a light surface.
  static const ForgeHeat lightRamp = ForgeHeat(
    cold: Color(0xFF98A2B0),
    warming: Color(0xFF9E3316),
    hot: Color(0xFFC2461A),
    bright: Color(0xFFD9761A),
    whiteHot: Color(0xFFB8801F),
    onHeat: Color(0xFFFFFFFF),
    track: Color(0xFFE4E7EC),
    // 4.31:1 against the metal panel's lit top edge, 4.17:1 against `surface`.
    coldEdge: Color(0xFF6E7A88),
    glow: Color(0xFFE2571F),
  );

  /// High contrast collapses the ramp to foreground/surface so heat never
  /// carries meaning by colour alone; callers keep the mandatory label.
  static ForgeHeat highContrastOf(ColorScheme colors) => ForgeHeat(
    cold: colors.outline,
    warming: colors.onSurface,
    hot: colors.onSurface,
    bright: colors.onSurface,
    whiteHot: colors.onSurface,
    onHeat: colors.surface,
    track: colors.surface,
    coldEdge: colors.onSurface,
    glow: colors.onSurface,
  );

  /// Reads the ramp from [context]; falls back to [darkRamp] when unattached.
  static ForgeHeat of(BuildContext context) =>
      Theme.of(context).extension<ForgeHeat>() ?? darkRamp;

  @override
  ForgeHeat copyWith({
    Color? cold,
    Color? warming,
    Color? hot,
    Color? bright,
    Color? whiteHot,
    Color? onHeat,
    Color? track,
    Color? coldEdge,
    Color? glow,
  }) => ForgeHeat(
    cold: cold ?? this.cold,
    warming: warming ?? this.warming,
    hot: hot ?? this.hot,
    bright: bright ?? this.bright,
    whiteHot: whiteHot ?? this.whiteHot,
    onHeat: onHeat ?? this.onHeat,
    track: track ?? this.track,
    coldEdge: coldEdge ?? this.coldEdge,
    glow: glow ?? this.glow,
  );

  @override
  ForgeHeat lerp(ThemeExtension<ForgeHeat>? other, double t) {
    if (other is! ForgeHeat) {
      return this;
    }
    return ForgeHeat(
      cold: Color.lerp(cold, other.cold, t) ?? cold,
      warming: Color.lerp(warming, other.warming, t) ?? warming,
      hot: Color.lerp(hot, other.hot, t) ?? hot,
      bright: Color.lerp(bright, other.bright, t) ?? bright,
      whiteHot: Color.lerp(whiteHot, other.whiteHot, t) ?? whiteHot,
      onHeat: Color.lerp(onHeat, other.onHeat, t) ?? onHeat,
      track: Color.lerp(track, other.track, t) ?? track,
      coldEdge: Color.lerp(coldEdge, other.coldEdge, t) ?? coldEdge,
      glow: Color.lerp(glow, other.glow, t) ?? glow,
    );
  }
}
