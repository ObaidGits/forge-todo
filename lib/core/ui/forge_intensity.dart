/// Visual intensity: the Calm / Forge presentation dial.
///
/// Forge's identity is a forge — ember glow, heat, and the occasional flare.
/// That is the default ([ForgeIntensity.forge]). Some people want the same
/// structure without the fire, so [ForgeIntensity.calm] turns the *decorative*
/// half off: no ember glow, no decorative motion. Essential transitions (press
/// feedback, hover, list/pane state) stay, because removing them would make the
/// app feel broken rather than calm.
///
/// **Calm is in addition to reduced motion, never a replacement for it.** The
/// platform reduce-motion setting ([MediaQueryData.disableAnimations], surfaced
/// by [ForgeMotion.reduceMotion]) is an accessibility signal and is always
/// honored regardless of intensity. Calm is a user preference layered on top:
/// [ForgeIntensityResolution] ORs the two so either one alone suppresses
/// decorative motion, and neither can re-enable what the other suppressed.
///
/// This file holds the enum, the pure resolution, and the inherited scope only.
/// The durable preference is owned by the settings feature (its `settings`-table
/// preference store); nothing here reads or writes storage.
library;

import 'package:flutter/widgets.dart';
import 'package:forge/core/ui/forge_motion.dart';

/// The two visual intensities a user can choose (`G2`).
enum ForgeIntensity {
  /// Glow off, decorative motion off. Essential transitions preserved.
  calm,

  /// The Forge identity: ember glow on, motion/flare on. The default.
  forge;

  /// The dark-first, fire-first default when nothing has been chosen.
  static const ForgeIntensity fallback = ForgeIntensity.forge;

  /// The stable durable token for this intensity.
  String get wire => name;

  /// Parses [raw] back into an intensity, or null when it is absent/unknown.
  /// Total and never throws, so a corrupt preference can fall back safely.
  static ForgeIntensity? tryParse(String? raw) {
    if (raw == null || raw.isEmpty) {
      return null;
    }
    for (final ForgeIntensity value in ForgeIntensity.values) {
      if (value.wire == raw) {
        return value;
      }
    }
    return null;
  }
}

/// The effective visual intensity for a subtree: the user's [intensity] choice
/// combined with the OS [reduceMotion] setting.
///
/// Read it with [ForgeIntensityScope.resolve] so both inputs are gathered in
/// one place and the composition rule is applied identically everywhere.
@immutable
final class ForgeIntensityResolution {
  const ForgeIntensityResolution({
    required this.intensity,
    required this.reduceMotion,
  });

  /// The user's chosen intensity.
  final ForgeIntensity intensity;

  /// Whether the platform reduce-motion accessibility setting is on. Always
  /// respected; Calm can never turn this off.
  final bool reduceMotion;

  /// Whether Calm is active (the user asked for the quiet presentation).
  bool get isCalm => intensity == ForgeIntensity.calm;

  /// Whether ember glow / heat bloom may be painted. Off in Calm. Unaffected by
  /// reduced motion, because a static glow is not motion.
  bool get emberGlowEnabled => !isCalm;

  /// Whether *decorative* (non-essential) motion may run. Off when either Calm
  /// is chosen or the OS asks for reduced motion.
  bool get decorativeMotionEnabled => !isCalm && !reduceMotion;

  /// Collapses a decorative [duration] to zero when decorative motion is off.
  /// Use this for flare/glow/pulse animations that carry no state change.
  Duration decorativeDuration(Duration duration) =>
      decorativeMotionEnabled ? duration : Duration.zero;

  /// The effective duration for [token] under both signals.
  ///
  /// Reducible tokens (`spatial`, `milestone` — the decorative half of the
  /// motion scale) collapse to zero when reduced motion is on **or** Calm is
  /// chosen. Non-reducible tokens (`immediate`, `micro`, `content`) are
  /// essential transitions and keep their duration in every mode.
  Duration motionDuration(ForgeMotionToken token) {
    if (token.spec.reducible && (reduceMotion || isCalm)) {
      return Duration.zero;
    }
    return token.spec.duration;
  }

  @override
  bool operator ==(Object other) =>
      other is ForgeIntensityResolution &&
      other.intensity == intensity &&
      other.reduceMotion == reduceMotion;

  @override
  int get hashCode => Object.hash(intensity, reduceMotion);

  @override
  String toString() =>
      'ForgeIntensityResolution(${intensity.wire}, reduceMotion: $reduceMotion)';
}

/// Publishes the chosen [ForgeIntensity] to a subtree.
///
/// Install it once, above the app's `MaterialApp`, from whichever layer owns the
/// preference; every widget below then reads the resolved value with
/// [ForgeIntensityScope.resolve] without knowing where the preference is stored.
/// When no scope is installed (isolated widget tests, the component gallery)
/// lookups fall back to [ForgeIntensity.fallback], so widgets always render.
final class ForgeIntensityScope extends InheritedWidget {
  const ForgeIntensityScope({
    required this.intensity,
    required super.child,
    super.key,
  });

  /// The intensity published to this subtree.
  final ForgeIntensity intensity;

  /// The nearest published intensity, or null when no scope is installed.
  static ForgeIntensity? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<ForgeIntensityScope>()
      ?.intensity;

  /// The nearest published intensity, falling back to the Forge default.
  static ForgeIntensity of(BuildContext context) =>
      maybeOf(context) ?? ForgeIntensity.fallback;

  /// The intensity resolved against the platform reduce-motion setting — the
  /// value widgets should branch on.
  static ForgeIntensityResolution resolve(BuildContext context) =>
      ForgeIntensityResolution(
        intensity: of(context),
        reduceMotion: ForgeMotion.reduceMotion(context),
      );

  @override
  bool updateShouldNotify(ForgeIntensityScope oldWidget) =>
      oldWidget.intensity != intensity;
}
