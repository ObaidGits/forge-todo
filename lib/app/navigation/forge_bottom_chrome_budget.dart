/// The compact bottom-chrome budget (`UXR-SHL-009`, design.md "Bottom-chrome
/// budget (compact)").
///
/// On the `compact` shell class the bottom navigation bar is the only fixed
/// bottom chrome. This module owns the pure, deterministic geometry that keeps it
/// within a bounded budget so primary content stays usable on short viewports
/// (landscape phones, split-view/multitasking thirds) and at large text.
///
/// ## There is no longer a capture FAB
///
/// This budget used to arbitrate a 56 dp capture FAB as well: whether it fitted,
/// how much scroll clearance it needed, and which route suppressed it. The FAB
/// has been removed — capture is a single fixed app-bar action on every route and
/// every width — so the budget no longer reserves anything for it. What is left
/// is genuinely simpler: the bar always occupies its band, and everything above
/// it is content.
///
/// The budget stays a pure value so it can be exercised by fast unit tests and
/// shared with `ForgeScaffold`. It never renders anything itself.
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// The resolved compact bottom-chrome budget for one viewport
/// (`UXR-SHL-009`).
@immutable
final class ForgeBottomChromeBudget {
  const ForgeBottomChromeBudget({
    required this.navBarHeight,
    required this.contentBottomPadding,
    required this.remainingContentHeight,
    required this.honorsMinimum,
  });

  /// The bottom navigation bar height consumed at the bottom of the viewport.
  /// The bar is *never* suppressed (`UXR-SHL-009`); it only grows for two-line
  /// labels (see `ForgeScaffold`).
  final double navBarHeight;

  /// Bottom scroll padding a content scroll view SHALL add.
  ///
  /// Zero now that no floating chrome overlaps the content: the navigation bar's
  /// own band is already excluded from the scaffold body, so the last list item
  /// needs no extra clearance to be reachable. Kept as a field rather than
  /// deleted so callers keep a single place to read content insets from if
  /// floating chrome is ever reintroduced.
  final double contentBottomPadding;

  /// The primary-content height that remains after the bar is accounted for.
  final double remainingContentHeight;

  /// Whether [remainingContentHeight] meets the usable minimum
  /// (≥ 50% of the safe viewport height). When even the bar-only layout cannot
  /// honor this on an extreme viewport, the bar still stays (never suppressed)
  /// and this reports `false` so callers can surface the constraint.
  final bool honorsMinimum;

  /// The fraction of the safe viewport height that primary content must retain.
  static const double minContentFraction = 0.5;

  /// Resolves the budget for a compact viewport (`UXR-SHL-009`).
  ///
  /// [safeViewportHeight] is the height available to the shell after safe areas.
  /// [navBarHeight] is the (possibly grown) bottom-bar height. The
  /// usable-content minimum is measured against the safe viewport height per the
  /// design budget table.
  ///
  /// The navigation bar is never dropped, so on an extreme viewport this reports
  /// `honorsMinimum: false` rather than silently removing chrome the user needs
  /// in order to navigate.
  static ForgeBottomChromeBudget resolve({
    required double safeViewportHeight,
    required double navBarHeight,
  }) {
    final double viewport = math.max(0, safeViewportHeight);
    final double barHeight = math.max(0, navBarHeight);
    final double minContent = viewport * minContentFraction;

    // Content region above the bar (the bar always occupies its band).
    final double remaining = math.max(0, viewport - barHeight);

    return ForgeBottomChromeBudget(
      navBarHeight: barHeight,
      contentBottomPadding: 0,
      remainingContentHeight: remaining,
      honorsMinimum: remaining >= minContent,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ForgeBottomChromeBudget &&
      other.navBarHeight == navBarHeight &&
      other.contentBottomPadding == contentBottomPadding &&
      other.remainingContentHeight == remainingContentHeight &&
      other.honorsMinimum == honorsMinimum;

  @override
  int get hashCode => Object.hash(
    navBarHeight,
    contentBottomPadding,
    remainingContentHeight,
    honorsMinimum,
  );

  @override
  String toString() =>
      'ForgeBottomChromeBudget(navBarHeight: $navBarHeight, '
      'contentBottomPadding: $contentBottomPadding, '
      'remainingContentHeight: $remainingContentHeight, '
      'honorsMinimum: $honorsMinimum)';
}
