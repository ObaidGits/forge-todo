/// The `ForgeFlare` completion effect (`UXR-CMP-004`, `UXR-CMP-005`,
/// `UXR-TKN-007`).
///
/// Finishing a task in a forge throws a spark. [ForgeFlare] is that spark: one
/// short, warm ember flare that scales up and fades out over
/// [ForgeFlareTokens.duration] and then leaves no trace. It is deliberately not
/// confetti — a single chingari, sized to the control it decorates, so the
/// reward reads as heat rather than celebration noise.
///
/// The flare is a **milestone effect**, so it obeys the reduced-motion policy
/// (`UXR-TKN-007`, `NFR-A11Y-001`): when
/// [MediaQuery.disableAnimationsOf] is true the flare is skipped entirely — no
/// overlay is built and no animation is started. Nothing depends on the flare
/// for meaning; the completion state is carried by the checkbox, the row
/// semantics, and the committed label.
///
/// It is presentation-only: it takes a plain [child], an integer [trigger], and
/// the ambient [ForgeHeat] ramp. It owns no controllers other than its own
/// ticker, no focus nodes, and no repositories (`UXR-CMP-001`).
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_heat.dart';
import 'package:forge/core/ui/forge_motion.dart';
import 'package:forge/core/ui/forge_tokens.dart';

/// Component tokens for the ember flare.
abstract final class ForgeFlareTokens {
  /// One-shot flare duration — 360 ms, between the `spatial` (280 ms) and
  /// `milestone` (560 ms) motion tokens. It is a component-specific duration
  /// (the same carve-out the navigation/capture dimensions use): long enough to
  /// read as a spark, short enough to never delay the next strike.
  static const Duration duration = Duration(milliseconds: 360);

  /// The motion token whose reduced-motion policy governs the flare. Milestone
  /// effects are suppressed outright under reduce-motion (`UXR-TKN-007`).
  static const ForgeMotionToken motion = ForgeMotionToken.milestone;

  /// Easing for the scale/fade — the standard Forge curve.
  static const Curve curve = ForgeCurves.standard;

  /// Scale of the glow at the start of the flare, as a fraction of the child.
  static const double startScale = 0.45;

  /// Scale of the glow at the end of the flare.
  static const double endScale = 1.9;

  /// Number of spark spokes thrown by the flare.
  static const int sparkCount = 6;

  /// Spoke stroke width — aliases the 2 dp focus border.
  static const double sparkStrokeWidth = ForgeBorders.focus;
}

/// Wraps [child] with a one-shot ember flare fired whenever [trigger] changes.
///
/// [trigger] is a monotonic counter owned by the parent (e.g. "completions
/// committed so far"); each new value fires exactly one flare. A rebuild with an
/// unchanged trigger never re-fires, so the effect stays one-shot.
final class ForgeFlare extends StatefulWidget {
  const ForgeFlare({
    required this.child,
    this.trigger = 0,
    this.color,
    super.key,
  });

  /// The content the flare is thrown around (usually a completion control).
  final Widget child;

  /// Monotonic fire counter. Each change fires one flare.
  final int trigger;

  /// Optional override for the ember colour; defaults to the ambient
  /// [ForgeHeat] glow so the flare speaks the same heat language as everything
  /// else.
  final Color? color;

  /// Key on the decorative spark layer. Present only while a flare is in
  /// flight, and never present at all under reduced motion — which is exactly
  /// the reduced-motion contract a test asserts (`UXR-TKN-007`).
  static const Key overlayKey = ValueKey<String>('forge.flare.overlay');

  @override
  State<ForgeFlare> createState() => _ForgeFlareState();
}

class _ForgeFlareState extends State<ForgeFlare>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ticker;

  @override
  void initState() {
    super.initState();
    // Created eagerly (not lazily) so a row that never flares — e.g. under
    // reduced motion — still has a controller to dispose cleanly.
    _ticker = AnimationController(
      vsync: this,
      duration: ForgeFlareTokens.duration,
    );
  }

  @override
  void didUpdateWidget(ForgeFlare oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.trigger != oldWidget.trigger) {
      _fire();
    }
  }

  /// Fires one flare, unless reduced motion is requested — in which case the
  /// effect is skipped entirely rather than shortened (`UXR-TKN-007`).
  void _fire() {
    if (ForgeMotion.reduceMotion(context)) {
      return;
    }
    unawaited(_ticker.forward(from: 0));
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Under reduce-motion the flare is not built at all: no overlay, no ticker
    // work, no layout change (the child is returned verbatim).
    if (ForgeMotion.reduceMotion(context)) {
      return widget.child;
    }
    final ForgeHeat heat = ForgeHeat.of(context);
    final Color ember = widget.color ?? heat.glow;
    return Stack(
      alignment: Alignment.center,
      children: <Widget>[
        widget.child,
        // Purely decorative: excluded from semantics and from hit testing so it
        // can never intercept a completion tap.
        Positioned.fill(
          child: IgnorePointer(
            child: ExcludeSemantics(
              child: AnimatedBuilder(
                animation: _ticker,
                builder: (BuildContext context, Widget? _) {
                  // The spark exists only while it is in flight: before the
                  // first flare and after it burns out there is nothing in the
                  // tree at all.
                  if (!_ticker.isAnimating) {
                    return const SizedBox.shrink();
                  }
                  return CustomPaint(
                    key: ForgeFlare.overlayKey,
                    painter: _FlarePainter(
                      progress: ForgeFlareTokens.curve.transform(_ticker.value),
                      ember: ember,
                      core: heat.whiteHot,
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Paints the spark: a warm radial core plus a handful of short spokes, both
/// scaling outward while fading to nothing.
class _FlarePainter extends CustomPainter {
  const _FlarePainter({
    required this.progress,
    required this.ember,
    required this.core,
  });

  /// Eased 0..1 flare progress.
  final double progress;

  /// The outer ember colour.
  final Color ember;

  /// The hot centre colour.
  final Color core;

  @override
  void paint(Canvas canvas, Size size) {
    final double t = progress.clamp(0.0, 1.0);
    if (t <= 0 || t >= 1) {
      return;
    }
    final Offset center = size.center(Offset.zero);
    final double base = math.min(size.width, size.height) / 2;
    final double scale =
        ForgeFlareTokens.startScale +
        (ForgeFlareTokens.endScale - ForgeFlareTokens.startScale) * t;
    final double radius = base * scale;
    // Fade out over the whole flare so it disappears rather than snapping off.
    final double alpha = 1 - t;

    final Paint glow = Paint()
      ..shader = RadialGradient(
        colors: <Color>[
          core.withValues(alpha: alpha),
          ember.withValues(alpha: alpha * 0.6),
          ember.withValues(alpha: 0),
        ],
        stops: const <double>[0, 0.55, 1],
      ).createShader(Rect.fromCircle(center: center, radius: radius));
    canvas.drawCircle(center, radius, glow);

    final Paint spark = Paint()
      ..color = ember.withValues(alpha: alpha)
      ..strokeWidth = ForgeFlareTokens.sparkStrokeWidth
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    for (int i = 0; i < ForgeFlareTokens.sparkCount; i++) {
      final double angle =
          (i / ForgeFlareTokens.sparkCount) * 2 * math.pi - math.pi / 2;
      final Offset direction = Offset(math.cos(angle), math.sin(angle));
      canvas.drawLine(
        center + direction * (radius * 0.7),
        center + direction * (radius * 1.15),
        spark,
      );
    }
  }

  @override
  bool shouldRepaint(_FlarePainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.ember != ember ||
      oldDelegate.core != core;
}
