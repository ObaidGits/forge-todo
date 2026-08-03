import 'dart:async';

import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_heat.dart';
import 'package:forge/core/ui/forge_motion.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/forge_typography.dart';
import 'package:forge/core/ui/icons/forge_icon.dart';
import 'package:forge/core/ui/icons/forge_icon_token.dart';
import 'package:forge/core/ui/motifs/forge_ember.dart';

/// The genuine milestones Forge celebrates — and only these (`UXR-MTF-003`).
///
/// A celebration is spent currency: every extra one devalues the rest. The enum
/// deliberately has no member for "task done", "note saved", or any routine
/// completion, so a decorative celebration is unrepresentable through this API.
enum ForgeMilestoneKind {
  /// A habit streak reached a milestone length.
  habitStreak(ForgeIconToken.habits),

  /// A goal was completed.
  goalComplete(ForgeIconToken.goals),

  /// A planned deep-focus block ran to completion.
  deepFocusBlock(ForgeIconToken.focus);

  const ForgeMilestoneKind(this.icon);

  /// The semantic icon that names this kind of milestone.
  final ForgeIconToken icon;
}

/// A screen-level, one-shot milestone moment (`UXR-MTF-003`, `UXR-TKN-007`).
///
/// The Forge is a workshop, not a party: this is the single place the app allows
/// itself a flourish, and it fires only for a [ForgeMilestoneKind] — a habit
/// streak milestone, a completed goal, a finished deep-focus block. It shows the
/// **number** that was earned plus a short label, wrapped in one ember pulse
/// over the `milestone` motion token (560 ms), then leaves on its own. It never
/// steals input: the overlay is inert, so the surface underneath stays usable
/// while it plays.
///
/// Use it either as [ForgeMilestone.show] (screen-level overlay, self
/// dismissing) or by embedding the widget where a host already owns the
/// lifetime.
///
/// Accessibility (`UXR-TKN-007`, `NFR-A11Y-001`): under reduced motion the
/// milestone effect is suppressed entirely — no scale, no swell, no movement of
/// any kind. State is preserved with a single 120 ms opacity change
/// ([ForgeMotion.reducedOpacityFade]) and an otherwise static message. In both
/// modes the number and label are real text in a live region, so the milestone
/// is announced and never carried by motion or colour alone.
final class ForgeMilestone extends StatefulWidget {
  const ForgeMilestone({
    required this.kind,
    required this.value,
    required this.label,
    this.hold = defaultHold,
    this.onCompleted,
    super.key,
  });

  /// Which genuine milestone this is.
  final ForgeMilestoneKind kind;

  /// The earned number/quantity, already formatted and localized (e.g. `30`,
  /// `25:00`). It is the largest thing on screen because it is the proof.
  final String value;

  /// The short, localized sentence naming what was achieved.
  final String label;

  /// How long the fully-visible moment is held between the pulse in and the
  /// fade out.
  final Duration hold;

  /// Called once the moment has finished playing and faded out. [show] uses it
  /// to remove its overlay entry.
  final VoidCallback? onCompleted;

  /// The default visible hold between the pulse in and the fade out.
  static const Duration defaultHold = Duration(milliseconds: 1400);

  /// Plays a milestone moment above the current screen and removes it when it
  /// finishes. Safe to call from an intent handler: it never blocks input and
  /// is a no-op when [context] has no [Overlay] (e.g. during teardown).
  static void show(
    BuildContext context, {
    required ForgeMilestoneKind kind,
    required String value,
    required String label,
    Duration hold = defaultHold,
  }) {
    final OverlayState? overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) {
      return;
    }
    // The moment plays in the root overlay, which sits *above* the calling
    // surface, so it carries that surface's theme and accessibility settings
    // with it. Without this the overlay would resolve reduce-motion and high
    // contrast from the app root and could ignore a scoped override.
    final ThemeData theme = Theme.of(context);
    final MediaQueryData media = MediaQuery.of(context);
    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (BuildContext context) => Theme(
        data: theme,
        child: MediaQuery(
          data: media,
          child: ForgeMilestone(
            kind: kind,
            value: value,
            label: label,
            hold: hold,
            onCompleted: () {
              if (entry.mounted) {
                entry.remove();
              }
            },
          ),
        ),
      ),
    );
    overlay.insert(entry);
  }

  @override
  State<ForgeMilestone> createState() => _ForgeMilestoneState();
}

class _ForgeMilestoneState extends State<ForgeMilestone>
    with SingleTickerProviderStateMixin {
  static const double _enterScale = 0.94;
  static const double _glowPeakAlpha = 0.45;
  static const double _glowRestAlpha = 0.18;
  static const double _glowBlur = ForgeSpacing.xl;

  late final AnimationController _controller = AnimationController(vsync: this);
  bool _started = false;
  bool _reducedMotion = false;
  double _pulseFraction = 1;
  double _fadeFraction = 1;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) {
      return;
    }
    _started = true;
    _reducedMotion = ForgeMotion.reduceMotion(context);
    // Reduced motion replaces the 560 ms milestone effect with the 120 ms
    // opacity change the motion contract prescribes (`UXR-TKN-007`).
    final Duration pulse = _reducedMotion
        ? ForgeMotion.reducedOpacityFade
        : ForgeMotionToken.milestone.spec.duration;
    final Duration total = pulse + widget.hold + pulse;
    _pulseFraction = pulse.inMicroseconds / total.inMicroseconds;
    _fadeFraction = _pulseFraction;
    _controller
      ..duration = total
      ..addStatusListener(_onStatus);
    unawaited(_controller.forward());
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      widget.onCompleted?.call();
    }
  }

  @override
  void dispose() {
    _controller
      ..removeStatusListener(_onStatus)
      ..dispose();
    super.dispose();
  }

  /// Opacity for the elapsed fraction [t]: in over the pulse, held, then out.
  double _opacityAt(double t) {
    if (t < _pulseFraction) {
      return ForgeCurves.standard.transform(
        (t / _pulseFraction).clamp(0.0, 1.0),
      );
    }
    final double fadeStart = 1 - _fadeFraction;
    if (t <= fadeStart) {
      return 1;
    }
    final double out = ((t - fadeStart) / _fadeFraction).clamp(0.0, 1.0);
    return 1 - ForgeCurves.standard.transform(out);
  }

  /// The ember swell (0..1) for the elapsed fraction [t]: it rises with the
  /// pulse and eases back to a resting glow while the moment is held. Reduced
  /// motion holds the resting glow for the entire moment — no swell at all.
  double _swellAt(double t) {
    if (_reducedMotion) {
      return 0;
    }
    final double rising = (t / _pulseFraction).clamp(0.0, 1.0);
    if (rising < 1) {
      return ForgeCurves.standard.transform(rising);
    }
    final double settling = ((t - _pulseFraction) / (1 - _pulseFraction)).clamp(
      0.0,
      1.0,
    );
    return 1 - 0.5 * settling;
  }

  /// The scale for the elapsed fraction [t]. Under reduced motion this is a
  /// hard `1`: the card is at its final size on the very first frame and never
  /// moves (`UXR-TKN-007`).
  double _scaleAt(double t) =>
      _reducedMotion ? 1 : _enterScale + (1 - _enterScale) * _swellAt(t);

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final ForgeHeat heat = ForgeHeat.of(context);
    final bool highContrast = MediaQuery.highContrastOf(context);

    return IgnorePointer(
      child: Semantics(
        container: true,
        liveRegion: true,
        label: '${widget.value} ${widget.label}',
        child: ExcludeSemantics(
          child: SafeArea(
            child: Center(
              child: AnimatedBuilder(
                animation: _controller,
                builder: (BuildContext context, Widget? child) {
                  final double t = _controller.value;
                  final double swell = _swellAt(t);
                  return Opacity(
                    opacity: _opacityAt(t),
                    child: Transform.scale(
                      scale: _scaleAt(t),
                      child: _MilestoneCard(
                        kind: widget.kind,
                        value: widget.value,
                        label: widget.label,
                        // The ember pulse. In high contrast the soft glow is
                        // dropped and the outlined card carries the moment
                        // (`UXR-MTF-005`).
                        glow: highContrast
                            ? null
                            : heat.glow.withValues(
                                alpha:
                                    _glowRestAlpha +
                                    (_glowPeakAlpha - _glowRestAlpha) * swell,
                              ),
                        glowBlur: _glowBlur,
                        outline: highContrast ? colors.onSurface : null,
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The static content of a milestone moment: icon, the earned number, and the
/// label. Everything animated lives in the parent, so this reads as one calm
/// card at any point of the moment.
final class _MilestoneCard extends StatelessWidget {
  const _MilestoneCard({
    required this.kind,
    required this.value,
    required this.label,
    required this.glow,
    required this.glowBlur,
    required this.outline,
  });

  final ForgeMilestoneKind kind;
  final String value;
  final String label;
  final Color? glow;
  final double glowBlur;
  final Color? outline;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;

    return ForgeEmberAccent(
      purpose: ForgeEmberPurpose.milestone,
      // The moment plays *over* a surface that may already own the one dominant
      // Ember element of its viewport (a capture affordance, a running focus
      // session), so the celebration borrows the accent colour without claiming
      // the dominance budget (`UXR-MTF-003`).
      dominant: false,
      builder: (BuildContext context, Color ember, Color onEmber) =>
          ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: ForgeSizes.formMaxWidth,
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.surfaceContainerHigh,
                borderRadius: const BorderRadius.all(
                  Radius.circular(ForgeRadii.prominent),
                ),
                border: Border.all(
                  color: outline ?? ember,
                  width: outline == null
                      ? ForgeBorders.normal
                      : ForgeBorders.focus,
                ),
                boxShadow: glow == null
                    ? null
                    : <BoxShadow>[
                        BoxShadow(color: glow!, blurRadius: glowBlur),
                      ],
              ),
              child: Padding(
                padding: const EdgeInsets.all(ForgeSpacing.lg),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    ForgeIcon.decorative(
                      kind.icon,
                      selected: true,
                      size: ForgeSpacing.xl,
                      color: outline ?? ember,
                    ),
                    const SizedBox(height: ForgeSpacing.sm),
                    Text(
                      value,
                      textAlign: TextAlign.center,
                      style: ForgeTypography.heroMetric(
                        theme.textTheme,
                      ).copyWith(color: outline ?? ember),
                    ),
                    const SizedBox(height: ForgeSpacing.xxs),
                    Text(
                      label,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: colors.onSurface,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
    );
  }
}
