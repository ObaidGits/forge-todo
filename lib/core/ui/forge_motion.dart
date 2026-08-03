import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_tokens.dart';

/// Motion curves for the Forge Foundry motion tokens (`UXR-TKN-007`).
abstract final class ForgeCurves {
  /// Standard easing used by `immediate`, `micro`, `content`, and `milestone`.
  static const Cubic standard = Cubic(0.2, 0, 0, 1);

  /// Decelerate curve for `spatial` **enter** transitions.
  static const Cubic spatialEnter = Cubic(0, 0, 0.2, 1);

  /// Accelerate curve for `spatial` **exit** transitions.
  static const Cubic spatialExit = Cubic(0.4, 0, 1, 1);
}

/// The immutable specification behind a single [ForgeMotionToken].
@immutable
final class ForgeMotionSpec {
  const ForgeMotionSpec({
    required this.duration,
    required this.enterCurve,
    required this.exitCurve,
    required this.reducible,
  });

  /// The token duration under normal motion.
  final Duration duration;

  /// Curve for entering/forward transitions.
  final Curve enterCurve;

  /// Curve for exiting/reverse transitions (equals [enterCurve] unless the
  /// token defines a distinct exit, e.g. `spatial`).
  final Curve exitCurve;

  /// Whether reduced motion collapses this token's movement to [Duration.zero].
  /// True only for spatial movement and milestone effects (`UXR-TKN-007`).
  final bool reducible;
}

/// The five — and only five — Forge Foundry motion tokens (`UXR-TKN-007`),
/// re-exposed under one motion-token API.
///
/// Feature code selects a token by meaning and resolves its effective duration
/// through [ForgeMotion.motionDuration] / [ForgeMotion.motionSpec] so the
/// reduced-motion policy is applied in exactly one place.
enum ForgeMotionToken {
  /// Press / color feedback — 80 ms.
  immediate(
    ForgeMotionSpec(
      duration: ForgeDurations.immediate,
      enterCurve: ForgeCurves.standard,
      exitCurve: ForgeCurves.standard,
      reducible: false,
    ),
  ),

  /// Hover, check, small reveal — 120 ms.
  micro(
    ForgeMotionSpec(
      duration: ForgeDurations.micro,
      enterCurve: ForgeCurves.standard,
      exitCurve: ForgeCurves.standard,
      reducible: false,
    ),
  ),

  /// List / pane state — 200 ms.
  content(
    ForgeMotionSpec(
      duration: ForgeDurations.content,
      enterCurve: ForgeCurves.standard,
      exitCurve: ForgeCurves.standard,
      reducible: false,
    ),
  ),

  /// Sheet / detail spatial continuity — 280 ms, distinct enter/exit curves.
  /// Suppressed under reduced motion.
  spatial(
    ForgeMotionSpec(
      duration: ForgeDurations.spatial,
      enterCurve: ForgeCurves.spatialEnter,
      exitCurve: ForgeCurves.spatialExit,
      reducible: true,
    ),
  ),

  /// One-shot genuine milestone only — 560 ms. Suppressed under reduced motion.
  milestone(
    ForgeMotionSpec(
      duration: ForgeDurations.milestone,
      enterCurve: ForgeCurves.standard,
      exitCurve: ForgeCurves.standard,
      reducible: true,
    ),
  );

  const ForgeMotionToken(this.spec);

  /// The immutable specification for this token.
  final ForgeMotionSpec spec;
}

/// Reduced-motion helpers and the motion-token resolution API shared across
/// every feature (`UXR-TKN-007`; ux-design §10, `NFR-A11Y-001`).
///
/// When the platform reduce-motion setting is on (surfaced by Flutter as
/// [MediaQueryData.disableAnimations]) Forge sets spatial movement and
/// milestone effects to 0 ms and preserves state with immediate layout plus a
/// 120 ms opacity change ([reducedOpacityFade]). Non-spatial tokens
/// (`immediate`, `micro`, `content`) are unchanged. Widgets route their motion
/// decisions through these helpers so the behavior is consistent and testable
/// rather than re-derived per screen.
abstract final class ForgeMotion {
  /// The opacity-change duration used to preserve state when spatial movement
  /// is suppressed under reduced motion (`UXR-TKN-007`).
  static const Duration reducedOpacityFade = ForgeDurations.micro;

  /// Whether non-essential animation should be suppressed for [context].
  static bool reduceMotion(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context);

  /// Collapses [duration] to [Duration.zero] when reduce-motion is active so a
  /// transition resolves to its end state immediately.
  static Duration duration(BuildContext context, Duration duration) =>
      reduceMotion(context) ? Duration.zero : duration;

  /// The effective duration for [token] in [context], applying the
  /// reduced-motion policy: spatial/milestone collapse to zero, others keep
  /// their token duration (`UXR-TKN-007`).
  static Duration motionDuration(BuildContext context, ForgeMotionToken token) {
    if (reduceMotion(context) && token.spec.reducible) {
      return Duration.zero;
    }
    return token.spec.duration;
  }

  /// The effective spec for [token] in [context]. Under reduced motion a
  /// reducible token yields a zero-duration spec so callers reading the spec
  /// get the same suppression as [motionDuration].
  static ForgeMotionSpec motionSpec(
    BuildContext context,
    ForgeMotionToken token,
  ) {
    if (reduceMotion(context) && token.spec.reducible) {
      return ForgeMotionSpec(
        duration: Duration.zero,
        enterCurve: token.spec.enterCurve,
        exitCurve: token.spec.exitCurve,
        reducible: token.spec.reducible,
      );
    }
    return token.spec;
  }
}

/// A drop-in [AnimatedSwitcher] that honors the platform reduce-motion setting.
///
/// With reduce motion on, the [child] is shown immediately with no cross-fade;
/// otherwise it animates over [duration]. Callers get consistent, accessible
/// behavior without repeating the branch (ux-design §10).
final class ForgeAnimatedSwitcher extends StatelessWidget {
  const ForgeAnimatedSwitcher({
    required this.child,
    this.duration = const Duration(milliseconds: 200),
    super.key,
  });

  final Widget child;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    if (ForgeMotion.reduceMotion(context)) {
      return child;
    }
    return AnimatedSwitcher(duration: duration, child: child);
  }
}
