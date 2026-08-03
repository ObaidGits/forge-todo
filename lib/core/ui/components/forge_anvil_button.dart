/// The **Anvil button** — Forge's primary action, struck rather than tapped
/// (`E4`; `UXR-CAP-001`, `UXR-MTF-003`, `UXR-TKN-008`, `UXR-TKN-009`).
///
/// A round Material FAB is a generic affordance. Forge's primary action is a
/// *struck block*: squarer, heavier, filled with ember, lit along the top edge
/// like worked metal, and haloed by the heat it radiates. Pressing it reads as a
/// strike — the block takes the blow (a quick scale-down) and throws a brief
/// bloom of heat.
///
/// ## Colour
///
/// The fill is the reserved Ember accent pair resolved by
/// [ForgeCaptureTokens.colors] (`ember`/`onEmber`, or `primary`/`onPrimary`
/// under high contrast). Those roles *are* the heat ramp's hot end: the
/// dark-canvas ember is [ForgeHeat.glow] and the light-canvas ember matches the
/// light ramp's `hot` stop, so the block and the ramp speak one colour language.
/// The fill stays a single flat tone so the glyph keeps the token pair's
/// guaranteed ≥4.5:1 contrast (`NFR-A11Y-003`); the ramp appears only in the
/// 1 dp top-edge hairline ([ForgeHeat.whiteHot]) and in the halo, neither of
/// which sits under the content.
///
/// ## Accessibility
///
///  * **Touch target.** Never smaller than
///    [ForgeSizes.minimumInteractiveDimension] (48 dp); defaults to the 56 dp
///    capture token size (`NFR-A11Y-002`).
///  * **Semantics.** A real [Semantics] button [label] plus a [Tooltip]; the
///    glyph is decorative and excluded, so the label carries all the meaning.
///  * **Keyboard.** Focusable and activatable by keyboard, drawing the standard
///    Forge focus ring ([ForgeSemanticColors.focusRing] at
///    [ForgeBorders.focus]) *outside* its box, so focus never changes layout.
///  * **High contrast.** No halo and no top-edge sheen: a flat
///    `primary`/`onPrimary` fill with the mandatory 2 dp [ColorScheme.outline]
///    border (`UXR-TKN-009`).
///  * **Reduced motion.** No scale and no bloom — the press is an instant state
///    change (`UXR-TKN-007`).
///  * **200% text scale.** The block carries a glyph, never prose, so nothing is
///    squeezed by a [FittedBox]; the label lives in semantics and the tooltip.
///
/// Literals live under `lib/core/ui`, the token registry (`UXR-TKN-001`); every
/// dimension here aliases an existing primitive or component token.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_glow.dart';
import 'package:forge/core/ui/forge_heat.dart';
import 'package:forge/core/ui/forge_motion.dart';
import 'package:forge/core/ui/forge_surfaces.dart';
import 'package:forge/core/ui/forge_tokens.dart';

/// Token registry for the Anvil button (`E4`, `UXR-TKN-008`).
abstract final class ForgeAnvilTokens {
  /// Default block side — aliases the 56 dp capture token size.
  static const double size = ForgeCaptureTokens.size;

  /// Hard floor for the block side — aliases the 48 dp touch target.
  static const double minSize = ForgeSizes.minimumInteractiveDimension;

  /// Corner radius — aliases the *control* radius (8 dp) rather than the
  /// prominent radius, which is what makes the block read squarer and heavier
  /// than a FAB.
  static const double radius = ForgeRadii.control;

  /// Resting elevation — aliases the capture token's level 3.
  static const double elevation = ForgeCaptureTokens.elevation;

  /// Focus-ring width — aliases the 2 dp focus border.
  static const double focusRingWidth = ForgeBorders.focus;

  /// Focus-ring offset outside the block — aliases the 2 dp focus border.
  static const double focusRingOffset = ForgeBorders.focus;

  /// Focus-ring radius: the block's radius grown by the ring offset so the ring
  /// stays concentric with the struck edge.
  static const double focusRingRadius = radius + focusRingOffset;

  /// The scale the block takes under the hammer. Component-specific: it is the
  /// depth of the strike, not a spacing or radius value.
  static const double struckScale = 0.94;

  /// Motion token for the strike itself — press feedback, 80 ms.
  static const ForgeMotionToken strikeMotion = ForgeMotionToken.immediate;

  /// Motion token for the heat bloom that follows the strike — 120 ms.
  static const ForgeMotionToken bloomMotion = ForgeMotionToken.micro;

  /// Opacity of the 1 dp top-edge hairline — aliases the metal-surface sheen so
  /// the block's lit edge matches every other Forge panel.
  static const double edgeHighlightOpacity = ForgeMetalTokens.highlightOpacity;

  /// The block's rounded shape.
  static const BorderRadius shape = BorderRadius.all(Radius.circular(radius));

  /// The **edge** treatment painted over the fill: a 1 dp heat-ramp hairline
  /// along the top, or — under high contrast — the mandatory 2 dp outline with
  /// no sheen (`UXR-TKN-009`).
  ///
  /// The decoration is deliberately fill-less (`top`/`bottom` transparent): the
  /// enclosing [Material] paints the flat ember fill so ink stays visible, and a
  /// metal *gradient* would move the glyph's contrast off the token pair's
  /// guaranteed ratio.
  static ForgeMetalDecoration edge({
    required ForgeHeat heat,
    required ForgeHighContrastOutline? outline,
  }) => ForgeMetalDecoration(
    top: const Color(0x00000000),
    bottom: const Color(0x00000000),
    borderRadius: shape,
    highlight: outline != null
        ? null
        : heat.whiteHot.withValues(alpha: edgeHighlightOpacity),
    outline: outline?.color,
    outlineWidth: outline?.width ?? ForgeBorders.normal,
  );
}

/// Forge's primary action as a struck ember block (`E4`).
///
/// ```dart
/// ForgeAnvilButton(
///   onPressed: openQuickCapture,
///   label: l10n.actionQuickCapture,
///   child: const ForgeIcon.decorative(ForgeIconToken.capture),
/// )
/// ```
final class ForgeAnvilButton extends StatefulWidget {
  const ForgeAnvilButton({
    required this.onPressed,
    required this.label,
    required this.child,
    this.tooltip,
    this.size = ForgeAnvilTokens.size,
    this.autofocus = false,
    super.key,
  });

  /// Invoked on tap, Enter, or Space. `null` renders the block disabled.
  final VoidCallback? onPressed;

  /// The already-localized accessible label. Also the default [tooltip].
  final String label;

  /// The decorative glyph struck into the block.
  final Widget child;

  /// The already-localized tooltip. Defaults to [label].
  final String? tooltip;

  /// Block side. Raised to [ForgeAnvilTokens.minSize] when smaller, so the
  /// touch target is never below 48 dp (`NFR-A11Y-002`).
  final double size;

  /// Whether the block takes focus on first build. The focus node itself is
  /// created internally by [InkWell]: a shared presentation component owns no
  /// externally-shared focus node (`UXR-CMP-001`).
  final bool autofocus;

  @override
  State<ForgeAnvilButton> createState() => _ForgeAnvilButtonState();
}

class _ForgeAnvilButtonState extends State<ForgeAnvilButton> {
  bool _struck = false;
  bool _blooming = false;
  bool _focused = false;
  Timer? _bloomTimer;

  @override
  void dispose() {
    _bloomTimer?.cancel();
    super.dispose();
  }

  /// Whether the strike may animate at all. Reduced motion collapses it to an
  /// instant state change: no scale, no bloom (`UXR-TKN-007`).
  bool get _animates => !ForgeMotion.reduceMotion(context);

  void _strike() {
    if (!_animates) {
      return;
    }
    _bloomTimer?.cancel();
    setState(() {
      _struck = true;
      _blooming = true;
    });
  }

  void _release() {
    if (!_struck && !_blooming) {
      return;
    }
    setState(() => _struck = false);
    // The heat lingers for a beat after the hammer lifts, then settles.
    _bloomTimer?.cancel();
    _bloomTimer = Timer(ForgeAnvilTokens.bloomMotion.spec.duration, () {
      if (mounted) {
        setState(() => _blooming = false);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ForgeSemanticColors semantic = theme
        .extension<ForgeSemanticColors>()!;
    final bool highContrast = MediaQuery.highContrastOf(context);
    final ForgeCaptureColors palette = ForgeCaptureTokens.colors(
      theme.colorScheme,
      semantic,
      highContrast: highContrast,
    );
    final ForgeHeat heat = ForgeHeat.of(context);
    final bool enabled = widget.onPressed != null;
    final double side = widget.size < ForgeAnvilTokens.minSize
        ? ForgeAnvilTokens.minSize
        : widget.size;

    final Color fill = enabled
        ? palette.background
        : theme.colorScheme.onSurface.withValues(
            alpha: ForgeCaptureTokens.disabledContainerOpacity,
          );
    final Color content = enabled
        ? palette.foreground
        : theme.colorScheme.onSurface.withValues(
            alpha: ForgeCaptureTokens.disabledForegroundOpacity,
          );

    // The block: a flat ember fill (Material, so ink and elevation are real)
    // with the struck edge painted over it and the decorative glyph centred.
    final Widget block = Material(
      color: fill,
      elevation: ForgeAnvilTokens.elevation,
      borderRadius: ForgeAnvilTokens.shape,
      clipBehavior: Clip.antiAlias,
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: ForgeAnvilTokens.edge(heat: heat, outline: palette.outline),
        child: InkWell(
          onTap: widget.onPressed,
          onTapDown: enabled ? (TapDownDetails _) => _strike() : null,
          onTapUp: enabled ? (TapUpDetails _) => _release() : null,
          onTapCancel: enabled ? _release : null,
          onFocusChange: (bool value) {
            if (_focused != value) {
              setState(() => _focused = value);
            }
          },
          autofocus: widget.autofocus,
          borderRadius: ForgeAnvilTokens.shape,
          hoverColor: content.withValues(
            alpha: ForgeCaptureTokens.hoverOverlay,
          ),
          splashColor: content.withValues(
            alpha: ForgeCaptureTokens.pressedOverlay,
          ),
          highlightColor: content.withValues(
            alpha: ForgeCaptureTokens.pressedOverlay,
          ),
          // Focus is carried by the ring, not by an ink tint.
          focusColor: const Color(0x00000000),
          child: Center(
            child: IconTheme.merge(
              data: IconThemeData(color: content),
              child: ExcludeSemantics(child: widget.child),
            ),
          ),
        ),
      ),
    );

    // The halo: the heat this block radiates. [ForgeGlow] owns the
    // high-contrast policy, but `enabled` is passed explicitly so the intent is
    // readable — and assertable — at this call site.
    final Widget glowing = ForgeGlow(
      enabled: enabled && !highContrast,
      intensity: _blooming
          ? ForgeGlowIntensity.dominant
          : ForgeGlowIntensity.subtle,
      radius: ForgeAnvilTokens.radius,
      child: block,
    );

    final Widget struck = AnimatedScale(
      scale: _struck ? ForgeAnvilTokens.struckScale : 1,
      duration: ForgeAnvilTokens.strikeMotion.spec.duration,
      curve: ForgeAnvilTokens.strikeMotion.spec.enterCurve,
      child: glowing,
    );

    return MergeSemantics(
      child: Semantics(
        button: true,
        enabled: enabled,
        label: widget.label,
        child: Tooltip(
          message: widget.tooltip ?? widget.label,
          excludeFromSemantics: true,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minWidth: ForgeAnvilTokens.minSize,
              minHeight: ForgeAnvilTokens.minSize,
            ),
            child: SizedBox(
              width: side,
              height: side,
              // `Clip.none` lets the focus ring paint outside the block, so
              // taking focus never resizes or shifts the button.
              child: Stack(
                clipBehavior: Clip.none,
                children: <Widget>[
                  Positioned.fill(child: struck),
                  if (_focused && enabled)
                    Positioned(
                      left: -ForgeAnvilTokens.focusRingOffset,
                      top: -ForgeAnvilTokens.focusRingOffset,
                      right: -ForgeAnvilTokens.focusRingOffset,
                      bottom: -ForgeAnvilTokens.focusRingOffset,
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: const BorderRadius.all(
                              Radius.circular(ForgeAnvilTokens.focusRingRadius),
                            ),
                            border: Border.all(
                              color: semantic.focusRing,
                              width: ForgeAnvilTokens.focusRingWidth,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
