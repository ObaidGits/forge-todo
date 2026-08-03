/// Forge **ember glow** — the warm halo an actively hot element casts (`A5`).
///
/// Heat is the app's language for "this is live": the focus timer while a
/// session runs, the selected navigation destination, a streak that is still
/// alive. [ForgeGlow] wraps such an element in a soft, low-opacity outer glow in
/// the heat ramp's glow colour ([ForgeHeat.glow]) so it looks lit from within
/// rather than merely coloured.
///
/// Policy, applied here once so callers never re-derive it:
///
///  * **High contrast → no glow.** A blurred halo is not a deterministic
///    contrast signal, so the glow is dropped entirely and the child renders
///    unchanged (`UXR-TKN-009`). Selection/active state must therefore always
///    also be carried by container + shape + text, never by the glow.
///  * **Reduced motion → static glow.** The glow never animates by default. The
///    opt-in [pulse] breath is suppressed when the platform reduce-motion
///    setting is on ([MediaQuery.disableAnimationsOf] via [ForgeMotion]), and
///    the halo is simply painted at its resting strength.
///  * **Decorative only.** The glow adds no semantics and no hit area.
///
/// Literals live here because `lib/core/ui` is the token registry
/// (`UXR-TKN-001`).
///
/// ## Usage
///
/// ```dart
/// // Active nav destination / streak chip: a whisper of heat.
/// ForgeGlow(enabled: isSelected, child: icon)
///
/// // Running focus timer: the one dominant ember element of the viewport.
/// ForgeGlow(
///   intensity: ForgeGlowIntensity.dominant,
///   pulse: isRunning,
///   shape: BoxShape.circle,
///   child: timerDial,
/// )
/// ```
///
/// A [ForgeGlowIntensity.dominant] glow belongs on the single dominant Ember
/// element of a viewport, so pair it with `ForgeEmberAccent` (which enforces
/// that budget) rather than scattering dominant glows.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_heat.dart';
import 'package:forge/core/ui/forge_motion.dart';
import 'package:forge/core/ui/forge_tokens.dart';

/// How much heat an element radiates.
enum ForgeGlowIntensity {
  /// A whisper of heat: active nav item, live streak, hovered hot control.
  subtle,

  /// The viewport's one genuinely hot element: a running focus session, a
  /// milestone moment.
  dominant,
}

/// Token registry for the ember glow (`A5`).
///
/// Blur/spread alias [ForgeSpacing] steps; the opacities are the only raw
/// values and are deliberately low so the halo never competes with content.
abstract final class ForgeGlowTokens {
  /// Subtle blur radius — aliases the 12 dp spacing step.
  static const double subtleBlur = ForgeSpacing.sm;

  /// Dominant blur radius — aliases the 24 dp spacing step.
  static const double dominantBlur = ForgeSpacing.lg;

  /// Subtle spread — none; the halo hugs the element.
  static const double subtleSpread = 0;

  /// Dominant spread — aliases the 4 dp spacing step.
  static const double dominantSpread = ForgeSpacing.xxs;

  /// Resting opacity of a subtle glow.
  static const double subtleOpacity = 0.18;

  /// Resting opacity of a dominant glow.
  static const double dominantOpacity = 0.32;

  /// The second, wider ambient pass is this fraction of the first pass's
  /// opacity, at [ambientBlurFactor]× its blur — that is what makes the halo
  /// fall off softly instead of ending in a ring.
  static const double ambientOpacityFactor = 0.5;

  /// Blur multiplier for the wide ambient pass.
  static const double ambientBlurFactor = 2;

  /// Peak multiplier of the opt-in pulse: the halo breathes up to 1.35× its
  /// resting opacity and back.
  static const double pulsePeak = 1.35;

  /// Half-cycle of the ember breath — 1200 ms, a component-specific duration
  /// (the same carve-out `ForgeFlare` and the navigation dimensions use). The
  /// five motion tokens describe transitions between states; an ambient breath
  /// is neither, and at any token duration it would read as a blink.
  static const Duration pulsePeriod = Duration(milliseconds: 1200);

  /// The motion token whose reduced-motion policy governs the breath. Milestone
  /// effects are suppressed outright under reduce-motion, so the glow holds
  /// static (`UXR-TKN-007`).
  static const ForgeMotionToken pulseMotion = ForgeMotionToken.milestone;

  /// Blur radius for [intensity].
  static double blurOf(ForgeGlowIntensity intensity) =>
      intensity == ForgeGlowIntensity.dominant ? dominantBlur : subtleBlur;

  /// Spread radius for [intensity].
  static double spreadOf(ForgeGlowIntensity intensity) =>
      intensity == ForgeGlowIntensity.dominant ? dominantSpread : subtleSpread;

  /// Resting opacity for [intensity].
  static double opacityOf(ForgeGlowIntensity intensity) =>
      intensity == ForgeGlowIntensity.dominant
      ? dominantOpacity
      : subtleOpacity;

  /// The two-pass shadow list for a glow of [intensity] in [color], scaled by
  /// [strength] (1.0 at rest; up to [pulsePeak] mid-pulse).
  static List<BoxShadow> shadows(
    Color color, {
    required ForgeGlowIntensity intensity,
    double strength = 1,
  }) {
    final double opacity = opacityOf(intensity) * strength;
    final double blur = blurOf(intensity);
    final double spread = spreadOf(intensity);
    return <BoxShadow>[
      BoxShadow(
        color: color.withValues(alpha: opacity.clamp(0.0, 1.0)),
        blurRadius: blur,
        spreadRadius: spread,
      ),
      BoxShadow(
        color: color.withValues(
          alpha: (opacity * ambientOpacityFactor).clamp(0.0, 1.0),
        ),
        blurRadius: blur * ambientBlurFactor,
        spreadRadius: spread,
      ),
    ];
  }
}

/// Wraps [child] in a warm ember halo (`A5`).
final class ForgeGlow extends StatefulWidget {
  const ForgeGlow({
    required this.child,
    this.intensity = ForgeGlowIntensity.subtle,
    this.enabled = true,
    this.pulse = false,
    this.color,
    this.radius = ForgeRadii.card,
    this.shape = BoxShape.rectangle,
    super.key,
  });

  /// The element that is radiating.
  final Widget child;

  /// How hot the element reads.
  final ForgeGlowIntensity intensity;

  /// Whether the glow is painted at all. Pass the element's active/selected
  /// state; `false` renders [child] untouched.
  final bool enabled;

  /// Opt-in slow breath for genuinely live elements (a running timer). Ignored
  /// under reduced motion, where the glow is static.
  final bool pulse;

  /// Glow colour. Defaults to the heat ramp's [ForgeHeat.glow].
  final Color? color;

  /// Corner radius of the glowing silhouette. Ignored when [shape] is
  /// [BoxShape.circle].
  final double radius;

  /// Silhouette shape of the glow.
  final BoxShape shape;

  @override
  State<ForgeGlow> createState() => _ForgeGlowState();
}

class _ForgeGlowState extends State<ForgeGlow>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: ForgeGlowTokens.pulsePeriod,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncPulse();
  }

  @override
  void didUpdateWidget(ForgeGlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncPulse();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Starts or stops the breath. Reduced motion resolves the `milestone` token
  /// to zero, which is the signal to hold the glow static (`UXR-TKN-007`).
  void _syncPulse() {
    final bool wanted =
        widget.pulse &&
        widget.enabled &&
        !MediaQuery.highContrastOf(context) &&
        ForgeMotion.motionDuration(context, ForgeGlowTokens.pulseMotion) >
            Duration.zero;
    if (wanted) {
      if (!_controller.isAnimating) {
        unawaited(_controller.repeat(reverse: true));
      }
      return;
    }
    if (_controller.isAnimating) {
      _controller.stop();
    }
    _controller.value = 0;
  }

  @override
  Widget build(BuildContext context) {
    // High contrast drops the halo: a blur is not a deterministic contrast
    // signal, so selection/active state is carried by the element itself.
    if (!widget.enabled || MediaQuery.highContrastOf(context)) {
      return widget.child;
    }
    final Color color = widget.color ?? ForgeHeat.of(context).glow;
    final BorderRadius? borderRadius = widget.shape == BoxShape.circle
        ? null
        : BorderRadius.all(Radius.circular(widget.radius));
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (BuildContext context, Widget? child) {
        final double strength =
            1 + (ForgeGlowTokens.pulsePeak - 1) * _controller.value;
        return DecoratedBox(
          decoration: BoxDecoration(
            shape: widget.shape,
            borderRadius: borderRadius,
            boxShadow: ForgeGlowTokens.shadows(
              color,
              intensity: widget.intensity,
              strength: strength,
            ),
          ),
          child: child,
        );
      },
    );
  }
}
