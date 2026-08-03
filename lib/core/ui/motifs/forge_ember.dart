/// Ember brand motif (`UXR-MTF-003`, `UXR-MTF-005`).
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_heat.dart';
import 'package:forge/core/ui/forge_motion.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/motifs/forge_motif_tokens.dart';

/// The reserved, allowed purposes for a dominant Ember element (`UXR-MTF-003`).
///
/// Ember is intentionally offered only for these three meanings. There is no
/// value for errors, warnings, links, or bulk decoration, so those prohibited
/// uses are unrepresentable through this API (`UXR-MTF-003`).
enum ForgeEmberPurpose {
  /// The global capture affordance.
  globalCapture,

  /// The active focus session.
  activeFocus,

  /// A one-shot genuine milestone.
  milestone,
}

/// A viewport scope that enforces "at most one dominant Ember element"
/// (`UXR-MTF-003`).
///
/// Wrap a screen/viewport in a [ForgeEmberScope]; each [ForgeEmberAccent]
/// registers with the nearest scope. In debug builds a second concurrent
/// dominant accent trips an assertion so the constraint is caught in tests and
/// development. In release builds the assertion is compiled out and the accent
/// still renders.
final class ForgeEmberScope extends StatefulWidget {
  const ForgeEmberScope({required this.child, super.key});

  final Widget child;

  /// The nearest enclosing scope state, if any.
  static ForgeEmberScopeState? maybeOf(BuildContext context) =>
      context.findAncestorStateOfType<ForgeEmberScopeState>();

  @override
  ForgeEmberScopeState createState() => ForgeEmberScopeState();
}

/// State for [ForgeEmberScope]; tracks the live dominant-accent count.
final class ForgeEmberScopeState extends State<ForgeEmberScope> {
  int _dominantCount = 0;
  bool _checkScheduled = false;

  /// The number of dominant Ember accents currently registered.
  int get dominantCount => _dominantCount;

  /// Registers a dominant accent and schedules the per-viewport budget check.
  ///
  /// The check runs after the frame settles (not during the child's build/
  /// dependency phase) so a violation is reported cleanly as a
  /// [FlutterError]/[AssertionError] without corrupting the element tree
  /// (`UXR-MTF-003`).
  void register() {
    _dominantCount++;
    _scheduleCheck();
  }

  /// Releases a previously registered dominant accent.
  void unregister() {
    _dominantCount--;
  }

  void _scheduleCheck() {
    if (_checkScheduled) {
      return;
    }
    _checkScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkScheduled = false;
      if (!mounted) {
        return;
      }
      assert(
        _dominantCount <= ForgeMotifTokens.emberMaxDominantPerViewport,
        'At most ${ForgeMotifTokens.emberMaxDominantPerViewport} dominant '
        'Ember element is allowed per viewport (UXR-MTF-003); found '
        '$_dominantCount.',
      );
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// A tokenized Ember accent (`UXR-MTF-003`).
///
/// Resolves the Ember accent color pair from [ForgeSemanticColors] so it
/// inherits the deterministic high-contrast collapse to `onSurface`
/// (`UXR-TKN-009`) and builds [child] with those colors available via
/// [background]/[foreground]. When [dominant] is true it registers with the
/// nearest [ForgeEmberScope] to enforce the one-per-viewport budget.
///
/// Ember is an accent only; it is never used for errors, warnings, links, bulk
/// decoration, or large backgrounds (`UXR-MTF-003`). The [purpose] documents
/// which reserved meaning this accent carries.
final class ForgeEmberAccent extends StatefulWidget {
  const ForgeEmberAccent({
    required this.purpose,
    required this.builder,
    this.dominant = true,
    super.key,
  });

  /// Which reserved Ember meaning this accent expresses.
  final ForgeEmberPurpose purpose;

  /// Builds the accented content with the resolved Ember [background]/
  /// [foreground] colors.
  final Widget Function(
    BuildContext context,
    Color background,
    Color foreground,
  )
  builder;

  /// Whether this is the single dominant Ember element of its viewport. When
  /// true it participates in the [ForgeEmberScope] budget (`UXR-MTF-003`).
  final bool dominant;

  @override
  State<ForgeEmberAccent> createState() => _ForgeEmberAccentState();
}

class _ForgeEmberAccentState extends State<ForgeEmberAccent> {
  ForgeEmberScopeState? _scope;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!widget.dominant) {
      return;
    }
    final ForgeEmberScopeState? scope = ForgeEmberScope.maybeOf(context);
    if (!identical(scope, _scope)) {
      _scope?.unregister();
      _scope = scope;
      _scope?.register();
    }
  }

  @override
  void dispose() {
    _scope?.unregister();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ForgeSemanticColors semantic = Theme.of(
      context,
    ).extension<ForgeSemanticColors>()!;
    return widget.builder(
      context,
      ForgeMotifTokens.emberColor(semantic),
      ForgeMotifTokens.emberForeground(semantic),
    );
  }
}

/// A slow **ember breath** around a live element (`UXR-MTF-003`,
/// `UXR-TKN-007`).
///
/// A running focus session is alive, and the Ember accent says so by breathing:
/// the glow cast *behind* [child] swells and settles over a slow cycle. Only the
/// glow changes — the shadow paints outside the child's box and never
/// participates in layout, so a timer wrapped in (or sitting next to) a breath
/// keeps its digits perfectly still (`UXR-SCR-007`).
///
/// The breath is driven by [phaseSeconds] rather than a self-running ticker: the
/// caller already owns a one-second cosmetic heartbeat for the elapsed time, so
/// the glow rides that same clock. When the heartbeat stops (paused session, or
/// a test with a controlled ticker) the glow simply holds still, and nothing
/// keeps scheduling frames.
///
/// Accessibility:
/// * reduce motion → no pulse at all, a single static glow ([restIntensity]);
/// * high contrast → no glow, since a soft coloured shadow carries no meaning
///   there and would only muddy the outline (`UXR-MTF-005`);
/// * the glow is decorative in every case: [breathing] never encodes state that
///   is not already stated in text.
final class ForgeEmberBreath extends StatelessWidget {
  const ForgeEmberBreath({
    required this.child,
    required this.breathing,
    required this.phaseSeconds,
    this.borderRadius = pill,
    super.key,
  });

  /// Glow shape for a pill/stadium control (Material's default filled button),
  /// derived from the 48 dp minimum interactive height.
  static const BorderRadius pill = BorderRadius.all(
    Radius.circular(ForgeSizes.minimumInteractiveDimension / 2),
  );

  /// Glow shape for a rectangular control or card.
  static const BorderRadius control = BorderRadius.all(
    Radius.circular(ForgeRadii.control),
  );

  /// The element the glow is cast behind. Its layout is untouched.
  final Widget child;

  /// Whether the element is live and should breathe. False (paused/idle) holds a
  /// calm static glow instead.
  final bool breathing;

  /// The caller's monotonic one-second heartbeat, used as the breath phase.
  final int phaseSeconds;

  /// The glow's shape; matches the wrapped control's own radius.
  final BorderRadius borderRadius;

  /// Length of one full inhale/exhale cycle.
  static const Duration breathCycle = Duration(seconds: 3);

  /// The interval between phase samples — one cosmetic tick.
  static const Duration breathSample = Duration(seconds: 1);

  /// The glow strength held when the element is not breathing (0..1).
  static const double restIntensity = 0.5;

  static const double _minAlpha = 0.16;
  static const double _maxAlpha = 0.42;
  static const double _minBlur = ForgeSpacing.sm;
  static const double _maxBlur = ForgeSpacing.lg;
  static const double _maxSpread = ForgeSpacing.xxs;

  /// The breath intensity (0..1) at a whole-second [phase], sampled from a sine
  /// so successive samples interpolate into one continuous swell.
  static double intensityAt(int phase) {
    final int period = breathCycle.inSeconds;
    final double turn = (phase % period) / period;
    return (0.5 + 0.5 * math.sin(2 * math.pi * turn)).clamp(0.0, 1.0);
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.highContrastOf(context)) {
      return child;
    }
    final ForgeHeat heat = ForgeHeat.of(context);
    final bool animate = breathing && !ForgeMotion.reduceMotion(context);
    final double target = animate ? intensityAt(phaseSeconds) : restIntensity;

    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: target),
      // While breathing, each sample eases into the next so the swell is
      // continuous. Settling back to the static glow uses `content`, and
      // reduced motion collapses that to an immediate change.
      duration: animate
          ? breathSample
          : ForgeMotion.duration(
              context,
              ForgeMotionToken.content.spec.duration,
            ),
      curve: Curves.easeInOut,
      builder: (BuildContext context, double intensity, Widget? inner) =>
          DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: borderRadius,
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: heat.glow.withValues(
                    alpha: _minAlpha + (_maxAlpha - _minAlpha) * intensity,
                  ),
                  blurRadius: _minBlur + (_maxBlur - _minBlur) * intensity,
                  spreadRadius: _maxSpread * intensity,
                ),
              ],
            ),
            child: inner,
          ),
      child: child,
    );
  }
}
