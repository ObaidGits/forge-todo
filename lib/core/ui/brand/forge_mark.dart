import 'package:flutter/widgets.dart';
import 'package:forge/core/ui/forge_heat.dart';

/// The Forge mark: a struck anvil, cold steel except its working face.
///
/// This file is the **source of truth for the brand artwork**. Every launcher
/// icon in `android/`, `ios/`, `macos/`, `windows/` and `assets/` is rasterised
/// from these painters, so the committed PNGs are derived artefacts and this is
/// the thing to edit. Regenerate with
/// `flutter test tool/icon/generate_platform_icons_test.dart`.
///
/// ## Why it looks like this
///
/// No colour here is chosen freely. Every stop comes from [ForgeHeat.darkRamp],
/// the steel-heating ramp the app already uses to show progress, and the canvas
/// is the charcoal from `ForgeTheme`. That is not tidiness for its own sake: the
/// theme states the rule the whole app follows, and an icon is the one place it
/// would be most conspicuous to break it —
///
///   "A forge is dark and lit by its own fire ... the ember hue is reserved for
///    things that are actually hot."
///
/// So the anvil's mass is cold steel and only its working face runs warming to
/// white-hot. An icon painted entirely in ember would contradict every screen
/// behind it.
///
/// ## Geometry conventions
///
/// Marks paint on a unit square scaled by `size`, so one definition serves 16 px
/// and 1024 px with no separate small-size drawing. The app-icon variants are
/// **full-bleed squares**: every platform masks its own corner shape, and baking
/// a radius in yields a rounded icon inside a rounded mask.
abstract final class ForgeMark {
  /// The ramp every variant samples.
  static const ForgeHeat _heat = ForgeHeat.darkRamp;

  /// The charcoal field behind the mark, and the Android adaptive-icon
  /// background layer.
  ///
  /// Named `fieldColour` rather than `canvas` on purpose: the painters take a
  /// `Canvas canvas`, and a colour called `canvas` is shadowed by it inside every
  /// one of them.
  static const Color fieldColour = Color(0xFF0F1115);
  static const Color _fieldDeep = Color(0xFF07090C);

  /// The margin the mark's visible content stays inside, as a fraction of the
  /// tile. Enforced by `test/widget/brand/forge_mark_test.dart`, because the
  /// first drafts of this mark had 2 % clearance at the top against 24 % of dead
  /// space at the bottom — an imbalance that reads as "something is off" without
  /// being locatable by eye.
  static const double safeMargin = 0.06;

  /// Android adaptive icons are 108 dp with only the central 72 dp guaranteed
  /// visible, and the OS may parallax-shift the layers. The foreground is scaled
  /// to this fraction so no part of the anvil can be masked or shifted away.
  static const double adaptiveSafeFraction = 72 / 108;

  /// The full-bleed app icon: charcoal field plus the mark.
  static void paintAppIcon(Canvas canvas, double size) {
    _paintField(canvas, size);
    _paintAnvil(canvas, size, withGlow: true);
  }

  /// The Android adaptive foreground layer: the mark alone on transparency,
  /// inset into the guaranteed-visible area.
  static void paintAdaptiveForeground(Canvas canvas, double size) {
    final double inset = size * (1 - adaptiveSafeFraction) / 2;
    canvas
      ..save()
      ..translate(inset, inset);
    _paintAnvil(canvas, size * adaptiveSafeFraction, withGlow: true);
    canvas.restore();
  }

  /// The system-tray glyph: the anvil silhouette only, on transparency.
  ///
  /// Deliberately not the app icon shrunk. A tray sits against an unknown
  /// panel colour at ~22 px, so a charcoal tile would show as a dark square on a
  /// dark panel and the heat gradient would average into mud. A single flat
  /// silhouette is what a tray icon is for.
  static void paintTrayGlyph(Canvas canvas, double size, {Color? colour}) {
    final Paint paint = Paint()..color = colour ?? const Color(0xFFF2F4F7);
    canvas
      ..save()
      // The tray glyph is drawn larger than the app-icon mark: there is no
      // charcoal field to give it breathing room, so it uses the whole tile.
      ..translate(size * 0.5, size * 0.5)
      ..scale(1.22)
      ..translate(-size * 0.5, -size * 0.5);
    for (final Path path in _anvilPaths(size)) {
      canvas.drawPath(path, paint);
    }
    canvas.restore();
  }

  // -------------------------------------------------------------------------

  /// The charcoal field, darkest at the top so the tile reads as lit from below
  /// — by the work, not by an external light source.
  static void _paintField(Canvas canvas, double size) {
    final Rect bounds = Rect.fromLTWH(0, 0, size, size);
    canvas.drawRect(
      bounds,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment(0, -1),
          end: Alignment(0, 1),
          colors: <Color>[_fieldDeep, fieldColour],
        ).createShader(bounds),
    );
  }

  /// The anvil, composed so the whole drawing can be shifted as one unit.
  ///
  /// The vertical offset is a measured correction, not a guess: the spark above
  /// the face counts as part of the mark, so the tool's optical centre sits
  /// higher than its silhouette's geometric centre.
  static void _paintAnvil(Canvas canvas, double s, {required bool withGlow}) {
    canvas
      ..save()
      ..translate(0, 0.080 * s);

    if (withGlow) {
      _paintGlow(canvas, s, const Offset(0.5, 0.36), 0.34, _heat.glow);
    }

    // Waist, tapering inward as it descends. Drawn before the face so the face
    // reads as the lit top surface rather than a separate object.
    final Rect waistRect = Rect.fromLTRB(
      0.41 * s,
      0.40 * s,
      0.59 * s,
      0.63 * s,
    );
    canvas.drawPath(_waist(s), _steel(waistRect));

    final RRect base = RRect.fromRectAndRadius(
      Rect.fromLTRB(0.275 * s, 0.615 * s, 0.725 * s, 0.760 * s),
      Radius.circular(s * 0.042),
    );
    canvas.drawRRect(base, _steel(base.outerRect));

    // The horn: the tapered point that makes this an anvil and not a hammer
    // head. It runs warm because it is part of the working surface.
    canvas.drawPath(
      _horn(s),
      _gradient(Rect.fromLTRB(0.11 * s, 0.30 * s, 0.25 * s, 0.42 * s), <Color>[
        _heat.warming,
        _heat.hot,
      ]),
    );

    // Working face: the only genuinely hot part, dull red at the cold end and
    // white-hot where the hammer lands.
    final RRect face = _capsule(0.230, 0.298, 0.885, 0.420, s);
    canvas.drawRRect(
      face,
      _gradient(face.outerRect, <Color>[
        _heat.warming,
        _heat.hot,
        _heat.bright,
        _heat.whiteHot,
      ]),
    );

    // One spark, not a shower: the app's motif rule allows at most one dominant
    // ember element per viewport, and the icon is a viewport.
    canvas
      ..drawCircle(
        Offset(0.770 * s, 0.212 * s),
        0.030 * s,
        Paint()..color = _heat.whiteHot,
      )
      ..drawCircle(
        Offset(0.846 * s, 0.162 * s),
        0.015 * s,
        Paint()..color = _heat.bright,
      )
      ..restore();
  }

  /// The anvil silhouette as flat paths, for the monochrome tray glyph.
  static List<Path> _anvilPaths(double s) {
    return <Path>[
      _waist(s),
      _horn(s),
      Path()..addRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTRB(0.275 * s, 0.615 * s, 0.725 * s, 0.760 * s),
          Radius.circular(s * 0.042),
        ),
      ),
      Path()..addRRect(_capsule(0.230, 0.298, 0.885, 0.420, s)),
    ];
  }

  static Path _waist(double s) => Path()
    ..moveTo(0.415 * s, 0.415 * s)
    ..lineTo(0.585 * s, 0.415 * s)
    ..lineTo(0.560 * s, 0.620 * s)
    ..lineTo(0.440 * s, 0.620 * s)
    ..close();

  static Path _horn(double s) => Path()
    ..moveTo(0.115 * s, 0.372 * s)
    ..lineTo(0.245 * s, 0.300 * s)
    ..lineTo(0.245 * s, 0.418 * s)
    ..close();

  /// A bar with fully rounded short sides — the forged-bar look, and the shape
  /// that survives downsampling best.
  static RRect _capsule(
    double left,
    double top,
    double right,
    double bottom,
    double s,
  ) {
    final Rect rect = Rect.fromLTRB(left * s, top * s, right * s, bottom * s);
    final double radius =
        (rect.width < rect.height ? rect.width : rect.height) / 2;
    return RRect.fromRectAndRadius(rect, Radius.circular(radius));
  }

  static Paint _steel(Rect rect) =>
      _gradient(rect, <Color>[_heat.cold, _heat.coldEdge], vertical: true);

  static Paint _gradient(
    Rect rect,
    List<Color> stops, {
    bool vertical = false,
  }) {
    return Paint()
      ..shader = LinearGradient(
        begin: vertical ? const Alignment(0, 1) : const Alignment(-1, 0),
        end: vertical ? const Alignment(0, -1) : const Alignment(1, 0),
        colors: stops,
      ).createShader(rect);
  }

  /// A soft ember halo, kept deliberately weak: at 16 px a strong glow eats the
  /// silhouette it is meant to support.
  static void _paintGlow(
    Canvas canvas,
    double s,
    Offset centre,
    double radius,
    Color colour,
  ) {
    final Offset origin = Offset(centre.dx * s, centre.dy * s);
    canvas.drawCircle(
      origin,
      radius * s,
      Paint()
        ..shader = RadialGradient(
          colors: <Color>[
            colour.withValues(alpha: 0.42),
            colour.withValues(alpha: 0),
          ],
        ).createShader(Rect.fromCircle(center: origin, radius: radius * s)),
    );
  }
}

/// Paints the Forge mark inside a widget, for in-app use such as an about
/// surface or a first-run header. Shares one definition with the launcher icons
/// so the two can never drift.
final class ForgeMarkPainter extends CustomPainter {
  const ForgeMarkPainter({
    this.variant = ForgeMarkVariant.appIcon,
    this.colour,
  });

  final ForgeMarkVariant variant;

  /// Only consulted by [ForgeMarkVariant.trayGlyph].
  final Color? colour;

  @override
  void paint(Canvas canvas, Size size) {
    final double side = size.shortestSide;
    switch (variant) {
      case ForgeMarkVariant.appIcon:
        ForgeMark.paintAppIcon(canvas, side);
      case ForgeMarkVariant.trayGlyph:
        ForgeMark.paintTrayGlyph(canvas, side, colour: colour);
    }
  }

  @override
  bool shouldRepaint(ForgeMarkPainter oldDelegate) =>
      oldDelegate.variant != variant || oldDelegate.colour != colour;
}

/// Which rendering of the mark to paint.
enum ForgeMarkVariant {
  /// Full-bleed charcoal tile plus the heated anvil.
  appIcon,

  /// Flat silhouette on transparency, for a system tray.
  trayGlyph,
}
