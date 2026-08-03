/// Shell inset behaviour: IME insets and fold-hinge avoidance (`UXR-SHL-007`).
///
/// `UXR-SHL-007` layers three usable-region guarantees on top of the
/// deterministic shell class:
///
///  * **Minimum size** — the supported desktop minimum is 900×600, and windows
///    narrower than that remain usable by degrading to compact/medium through
///    [ForgeShellSelector] rather than clipping. That degradation is owned by
///    the selector and the scaffold's [LayoutBuilder]; this module owns the two
///    inset behaviours that the selector cannot express as a width alone.
///  * **IME insets** — WHEN a keyboard/IME inset appears, sheet/content height
///    reduces and the focused field stays visible. [forgeImeInset],
///    [ForgeImeInsetSheet], and [ForgeKeepFocusedFieldVisible] provide the
///    reusable pieces; the scaffold applies them to the route body.
///  * **Fold hinges** — a fold/hinge divides usable regions and is never
///    crossed by a control. [forgeHingesFrom] extracts the dividing hinges,
///    [forgeLargestUsableRegion] computes the largest control-safe region, and
///    [ForgeHingeAware] keeps its child inside it (a transparent pass-through
///    on the common no-hinge device).
///
/// The geometry helpers are pure and unit-tested in isolation; the widgets are
/// thin wrappers over them so the scaffold and sheet surfaces share one
/// implementation instead of re-deriving inset math per surface.
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_motion.dart';

// ---------------------------------------------------------------------------
// IME insets (`UXR-SHL-007`).
// ---------------------------------------------------------------------------

/// The current bottom IME/keyboard inset in logical pixels (`UXR-SHL-007`).
///
/// Reads `MediaQuery.viewInsetsOf(context).bottom`, which is the height the
/// on-screen keyboard currently occludes. Sheets and content that must reduce
/// their height when the IME appears add this value as bottom padding so the
/// focused field is lifted clear of the keyboard.
double forgeImeInset(BuildContext context) =>
    MediaQuery.viewInsetsOf(context).bottom;

/// Wraps sheet content so it reduces height and lifts its focused field clear
/// of the IME when the keyboard appears (`UXR-SHL-007`).
///
/// Bottom sheets are drawn above the system keyboard, so — unlike the scaffold
/// body — they are not resized by `Scaffold.resizeToAvoidBottomInset`. This
/// widget adds the live [forgeImeInset] as bottom padding, so as the keyboard
/// opens the sheet's usable content region shrinks by exactly the inset and the
/// focused field (kept in view by [ForgeKeepFocusedFieldVisible] or a scroll
/// view's own ensure-visible) stays above the keyboard rather than behind it.
///
/// When no IME inset is present the padding is zero, so the sheet renders at its
/// natural height.
final class ForgeImeInsetSheet extends StatelessWidget {
  const ForgeImeInsetSheet({required this.child, super.key});

  /// The sheet content.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: forgeImeInset(context)),
      child: child,
    );
  }
}

/// Keeps the currently focused descendant visible when the IME inset changes
/// (`UXR-SHL-007`).
///
/// Wrap a scrollable form/sheet body with this widget. Whenever the bottom
/// [forgeImeInset] grows (the keyboard opens or resizes), it scrolls the
/// primary-focused field into view after the frame settles, so the field the
/// user is editing is never left hidden behind the keyboard. It renders no
/// visible chrome and is a no-op while nothing is focused or the inset is
/// unchanged.
final class ForgeKeepFocusedFieldVisible extends StatefulWidget {
  const ForgeKeepFocusedFieldVisible({
    required this.child,
    this.alignment = 0.5,
    super.key,
  });

  /// The subtree containing the focusable fields.
  final Widget child;

  /// Where to align the focused field within the viewport once revealed
  /// (0 = top, 1 = bottom). Defaults to the vertical centre of the remaining
  /// space so the field sits comfortably above the keyboard.
  final double alignment;

  @override
  State<ForgeKeepFocusedFieldVisible> createState() =>
      _ForgeKeepFocusedFieldVisibleState();
}

class _ForgeKeepFocusedFieldVisibleState
    extends State<ForgeKeepFocusedFieldVisible> {
  double _lastInset = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final double inset = forgeImeInset(context);
    // Only react when the inset grows (keyboard opening/resizing up); closing
    // the keyboard reveals space and needs no scroll correction.
    if (inset > _lastInset) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _ensureVisible());
    }
    _lastInset = inset;
  }

  void _ensureVisible() {
    if (!mounted) {
      return;
    }
    final BuildContext? focused = FocusManager.instance.primaryFocus?.context;
    if (focused == null) {
      return;
    }
    unawaited(
      Scrollable.ensureVisible(
        focused,
        alignment: widget.alignment,
        // Functional reveal scroll routed through the reduced-motion policy so it
        // resolves instantly when animations are suppressed (`UXR-TKN-007`).
        duration: ForgeMotion.motionDuration(context, ForgeMotionToken.content),
        curve: Curves.easeOut,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

// ---------------------------------------------------------------------------
// Fold-hinge avoidance (`UXR-SHL-007`).
// ---------------------------------------------------------------------------

/// A fold or hinge that divides the usable region (`UXR-SHL-007`).
///
/// Extracted from `MediaQuery.displayFeatures` by [forgeHingesFrom]. [bounds]
/// is the occluded/dividing band in logical pixels within the shell's local
/// coordinate space; [isVertical] is true when the band runs top-to-bottom and
/// therefore splits the region into left/right halves (a book-fold posture),
/// and false when it runs left-to-right and splits into top/bottom halves.
@immutable
final class ForgeHinge {
  const ForgeHinge({required this.bounds, required this.isVertical});

  /// The dividing band in logical pixels.
  final Rect bounds;

  /// Whether the hinge runs vertically (splits left/right).
  final bool isVertical;

  @override
  bool operator ==(Object other) =>
      other is ForgeHinge &&
      other.bounds == bounds &&
      other.isVertical == isVertical;

  @override
  int get hashCode => Object.hash(bounds, isVertical);

  @override
  String toString() => 'ForgeHinge(bounds: $bounds, isVertical: $isVertical)';
}

/// Extracts the dividing fold/hinge display features (`UXR-SHL-007`).
///
/// Only features whose type is a hinge or fold and whose posture actually
/// divides the region (postliminary/half-opened folds and physical hinges,
/// i.e. [DisplayFeatureState.postureHalfOpened] or
/// [DisplayFeatureState.postureFlat] with a non-zero band, plus any hinge with
/// a non-empty band) are treated as dividers. A flat, seamless fold with a
/// zero-thickness band is not a divider and is ignored, so a control may span
/// it. Features with an empty band are skipped.
List<ForgeHinge> forgeHingesFrom(Iterable<DisplayFeature> features) {
  final List<ForgeHinge> hinges = <ForgeHinge>[];
  for (final DisplayFeature feature in features) {
    final bool isHingeType =
        feature.type == DisplayFeatureType.hinge ||
        feature.type == DisplayFeatureType.fold;
    if (!isHingeType) {
      continue;
    }
    final Rect bounds = feature.bounds;
    // A hinge always occludes; a fold divides only when it is not lying flat
    // and seamless. Either way it must have a real band to divide anything.
    final bool isHinge = feature.type == DisplayFeatureType.hinge;
    final bool foldDivides =
        feature.state == DisplayFeatureState.postureHalfOpened;
    if (!isHinge && !foldDivides) {
      continue;
    }
    if (bounds.width <= 0 && bounds.height <= 0) {
      continue;
    }
    hinges.add(
      ForgeHinge(bounds: bounds, isVertical: bounds.height >= bounds.width),
    );
  }
  return hinges;
}

/// Computes the largest control-safe region for [size] that no hinge in
/// [hinges] crosses (`UXR-SHL-007`).
///
/// A control placed anywhere inside the returned rectangle is guaranteed never
/// to be crossed by a hinge, satisfying "fold hinges … SHALL never be crossed
/// by a control". With no hinges the whole [size] is returned. With one or more
/// hinges the region is repeatedly cut to the larger surviving half on each
/// hinge's dividing axis, so the result is the single largest uninterrupted
/// pane. Coordinates are in the shell's local space (origin at the top-left of
/// [size]).
Rect forgeLargestUsableRegion(Size size, List<ForgeHinge> hinges) {
  Rect region = Offset.zero & size;
  for (final ForgeHinge hinge in hinges) {
    region = _cutAwayFromHinge(region, hinge);
  }
  return region;
}

/// Returns the larger of the two sub-regions produced by removing [hinge]'s
/// band from [region]. When the band lies entirely outside [region] the region
/// is returned unchanged.
Rect _cutAwayFromHinge(Rect region, ForgeHinge hinge) {
  final Rect band = hinge.bounds;
  if (hinge.isVertical) {
    // Splits into a left and a right sub-region around the band.
    final double leftWidth = math.max(0, band.left - region.left);
    final double rightWidth = math.max(0, region.right - band.right);
    if (leftWidth <= 0 && rightWidth <= 0) {
      return region;
    }
    if (leftWidth >= rightWidth) {
      return Rect.fromLTWH(region.left, region.top, leftWidth, region.height);
    }
    return Rect.fromLTWH(band.right, region.top, rightWidth, region.height);
  }
  // Horizontal hinge: splits into a top and a bottom sub-region.
  final double topHeight = math.max(0, band.top - region.top);
  final double bottomHeight = math.max(0, region.bottom - band.bottom);
  if (topHeight <= 0 && bottomHeight <= 0) {
    return region;
  }
  if (topHeight >= bottomHeight) {
    return Rect.fromLTWH(region.left, region.top, region.width, topHeight);
  }
  return Rect.fromLTWH(region.left, band.bottom, region.width, bottomHeight);
}

/// Keeps its [child]'s controls out of any fold/hinge occlusion region
/// (`UXR-SHL-007`).
///
/// Reads `MediaQuery.displayFeatures` and, when a dividing hinge is present,
/// insets the child to the largest control-safe region ([forgeLargestUsableRegion])
/// so no control is ever rendered across the hinge. On the overwhelmingly
/// common device with no hinge it is a transparent pass-through and adds no
/// layout cost. This is intended to wrap a cluster of controls (a bottom bar,
/// a dialog, a FAB stack) or a whole route body whose interactive elements must
/// stay on one side of the fold.
final class ForgeHingeAware extends StatelessWidget {
  const ForgeHingeAware({required this.child, super.key});

  /// The subtree whose controls must not cross a hinge.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final MediaQueryData media = MediaQuery.of(context);
    final List<ForgeHinge> hinges = forgeHingesFrom(media.displayFeatures);
    if (hinges.isEmpty) {
      return child;
    }
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        if (!constraints.hasBoundedWidth || !constraints.hasBoundedHeight) {
          return child;
        }
        final Size size = Size(constraints.maxWidth, constraints.maxHeight);
        final Rect region = forgeLargestUsableRegion(size, hinges);
        // Translate the surviving region into padding on each edge so the child
        // lays out entirely inside it, clear of the hinge band.
        final EdgeInsets insets = EdgeInsets.fromLTRB(
          region.left,
          region.top,
          math.max(0, size.width - region.right),
          math.max(0, size.height - region.bottom),
        );
        return Padding(padding: insets, child: child);
      },
    );
  }
}
