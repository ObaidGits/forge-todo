/// The compact bottom-chrome budget (`UXR-SHL-009`, design.md "Bottom-chrome
/// budget (compact)").
///
/// On the `compact` shell class several pieces of bottom chrome can be present
/// at once: the bottom navigation bar, the 56 dp global capture FAB (where
/// applicable), and — on Today only — an inline capture field that is the first
/// section of the scroll body rather than fixed chrome. This module owns the
/// pure, deterministic geometry that keeps that chrome within a bounded budget
/// so primary content stays usable on short viewports (landscape phones,
/// split-view/multitasking thirds) and at large text.
///
/// The budget is a pure value so it can be exercised by fast unit tests and
/// shared by both `ForgeScaffold` (task 4.2 — applies the content scroll
/// padding and honors FAB suppression) and the capture entry points (task 5.3 —
/// renders the actual Ember FAB). It never renders anything itself.
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_tokens.dart';

/// The resolved compact bottom-chrome budget for one viewport
/// (`UXR-SHL-009`).
@immutable
final class ForgeBottomChromeBudget {
  const ForgeBottomChromeBudget({
    required this.navBarHeight,
    required this.showFab,
    required this.contentBottomPadding,
    required this.remainingContentHeight,
    required this.honorsMinimum,
  });

  /// The bottom navigation bar height consumed at the bottom of the viewport.
  /// The bar is *never* suppressed (`UXR-SHL-009`); it only grows for two-line
  /// labels (see `ForgeScaffold`).
  final double navBarHeight;

  /// Whether the 56 dp capture FAB is shown. It is suppressed on Today compact
  /// (the inline capture surface is the primary control) and is the *first*
  /// element suppressed when the viewport is too short to honor the minimum
  /// content height — the navigation bar is never suppressed in its place.
  final bool showFab;

  /// Bottom scroll padding a content scroll view SHALL add so the FAB never
  /// covers the last item: `FAB height + 32 dp` where the FAB is shown, else 0
  /// (the navigation bar's own band is already excluded by the scaffold body).
  final double contentBottomPadding;

  /// The primary-content height that remains after the bar and the FAB
  /// clearance are accounted for.
  final double remainingContentHeight;

  /// Whether [remainingContentHeight] meets the usable minimum
  /// (≥ 50% of the safe viewport height). When even the bar-only layout cannot
  /// honor this on an extreme viewport, the bar still stays (never suppressed)
  /// and this reports `false` so callers can surface the constraint.
  final bool honorsMinimum;

  /// The capture FAB edge length (`ForgeCaptureTokens.size`, 56 dp).
  static const double fabSize = ForgeCaptureTokens.size;

  /// The inset between the FAB and the navigation bar / trailing edge (16 dp).
  static const double fabInset = ForgeSpacing.md;

  /// Additional scroll padding above the FAB so the last list item clears it
  /// (32 dp; `FAB height + 32` is the design's content scroll padding).
  static const double fabScrollClearance = ForgeSpacing.xl;

  /// The fraction of the safe viewport height that primary content must retain.
  static const double minContentFraction = 0.5;

  /// Resolves the budget for a compact viewport (`UXR-SHL-009`).
  ///
  /// [safeViewportHeight] is the height available to the shell after safe
  /// areas. [navBarHeight] is the (possibly grown) bottom-bar height.
  /// [isTodayRoute] suppresses the FAB on Today compact. The usable-content
  /// minimum is measured against the safe viewport height per the design
  /// budget table.
  ///
  /// Suppression order honors the design contract: the FAB is the first
  /// element dropped when the viewport is too short, and the navigation bar is
  /// never dropped in its place.
  static ForgeBottomChromeBudget resolve({
    required double safeViewportHeight,
    required double navBarHeight,
    required bool isTodayRoute,
  }) {
    final double viewport = math.max(0, safeViewportHeight);
    final double barHeight = math.max(0, navBarHeight);
    final double minContent = viewport * minContentFraction;

    // Content region above the bar (the bar always occupies its band).
    final double barOnlyContent = math.max(0, viewport - barHeight);

    // Showing the FAB reserves `fabSize + 32` of scroll clearance inside the
    // content region so the FAB never covers the last item.
    final double fabClearance = fabSize + fabScrollClearance;
    final double withFabContent = math.max(0, barOnlyContent - fabClearance);

    // The FAB is suppressed on Today compact, and otherwise only shown when it
    // still leaves the usable minimum. It is the first element suppressed on a
    // too-short viewport; the bar is never suppressed.
    final bool fabFits = withFabContent >= minContent;
    final bool showFab = !isTodayRoute && fabFits;

    final double remaining = showFab ? withFabContent : barOnlyContent;
    return ForgeBottomChromeBudget(
      navBarHeight: barHeight,
      showFab: showFab,
      contentBottomPadding: showFab ? fabClearance : 0,
      remainingContentHeight: remaining,
      honorsMinimum: remaining >= minContent,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ForgeBottomChromeBudget &&
      other.navBarHeight == navBarHeight &&
      other.showFab == showFab &&
      other.contentBottomPadding == contentBottomPadding &&
      other.remainingContentHeight == remainingContentHeight &&
      other.honorsMinimum == honorsMinimum;

  @override
  int get hashCode => Object.hash(
    navBarHeight,
    showFab,
    contentBottomPadding,
    remainingContentHeight,
    honorsMinimum,
  );

  @override
  String toString() =>
      'ForgeBottomChromeBudget(navBarHeight: $navBarHeight, showFab: $showFab, '
      'contentBottomPadding: $contentBottomPadding, '
      'remainingContentHeight: $remainingContentHeight, '
      'honorsMinimum: $honorsMinimum)';
}
