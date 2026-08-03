import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/navigation/forge_bottom_chrome_budget.dart';

/// Unit coverage for the compact bottom-chrome budget (design.md "Bottom-chrome
/// budget (compact)").
///
/// The budget is a pure, deterministic function of the safe viewport height,
/// the (possibly grown) bottom-bar height, and whether the active route is the
/// compact Today screen. It governs whether the 56 dp capture FAB is shown, the
/// bottom scroll padding a content view must add so the FAB never covers the
/// last item, and whether the primary content keeps its usable minimum.
///
/// **Validates: Requirements UXR-SHL-009**
void main() {
  group('ForgeBottomChromeBudget.resolve', () {
    test('shows the FAB on a non-Today compact route with a tall viewport', () {
      final ForgeBottomChromeBudget budget = ForgeBottomChromeBudget.resolve(
        safeViewportHeight: 800,
        navBarHeight: 80,
        isTodayRoute: false,
      );
      expect(budget.showFab, isTrue);
      // Content scroll padding = FAB height (56) + 32 dp clearance.
      expect(
        budget.contentBottomPadding,
        ForgeBottomChromeBudget.fabSize +
            ForgeBottomChromeBudget.fabScrollClearance,
      );
      expect(budget.honorsMinimum, isTrue);
      // Remaining content stays at or above 50% of the safe viewport.
      expect(budget.remainingContentHeight, greaterThanOrEqualTo(400));
    });

    test('suppresses the FAB on Today compact (inline capture is primary)', () {
      final ForgeBottomChromeBudget budget = ForgeBottomChromeBudget.resolve(
        safeViewportHeight: 800,
        navBarHeight: 80,
        isTodayRoute: true,
      );
      expect(budget.showFab, isFalse);
      // No FAB, so no FAB clearance padding is reserved.
      expect(budget.contentBottomPadding, 0);
      expect(budget.honorsMinimum, isTrue);
    });

    test('suppresses the FAB first on a too-short viewport, never the bar', () {
      // A short landscape/split-view height where showing the FAB would drop
      // content below the 50% minimum.
      const double viewport = 300;
      final ForgeBottomChromeBudget budget = ForgeBottomChromeBudget.resolve(
        safeViewportHeight: viewport,
        navBarHeight: 80,
        isTodayRoute: false,
      );
      // FAB suppressed to protect content...
      expect(budget.showFab, isFalse);
      expect(budget.contentBottomPadding, 0);
      // ...but the navigation bar is never suppressed (height preserved).
      expect(budget.navBarHeight, 80);
      // With the FAB dropped, content is the whole region above the bar.
      expect(budget.remainingContentHeight, viewport - 80);
    });

    test(
      'the navigation bar height is always preserved (never suppressed)',
      () {
        for (final double viewport in <double>[120, 300, 640, 900]) {
          final ForgeBottomChromeBudget budget =
              ForgeBottomChromeBudget.resolve(
                safeViewportHeight: viewport,
                navBarHeight: 96,
                isTodayRoute: false,
              );
          expect(
            budget.navBarHeight,
            96,
            reason: 'bar is never suppressed at viewport $viewport',
          );
        }
      },
    );

    test('reports the minimum is not honored on an extreme short viewport', () {
      // Even with the FAB suppressed the bar alone leaves < 50% content.
      final ForgeBottomChromeBudget budget = ForgeBottomChromeBudget.resolve(
        safeViewportHeight: 120,
        navBarHeight: 80,
        isTodayRoute: false,
      );
      expect(budget.showFab, isFalse);
      expect(budget.honorsMinimum, isFalse);
      // The bar still stays; content is whatever remains above it.
      expect(budget.remainingContentHeight, 40);
    });

    test('a grown bar reduces the FAB budget deterministically', () {
      // A tall bar (two-line labels at large text) plus the FAB must still
      // leave the usable minimum for the FAB to appear.
      final ForgeBottomChromeBudget tall = ForgeBottomChromeBudget.resolve(
        safeViewportHeight: 400,
        navBarHeight: 128,
        isTodayRoute: false,
      );
      // 400 - 128 - (56 + 32) = 184 < 200 (50%), so the FAB is dropped.
      expect(tall.showFab, isFalse);
      expect(tall.remainingContentHeight, 400 - 128);
    });
  });
}
