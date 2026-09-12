/// The compact bottom-chrome budget (`UXR-SHL-009`).
///
/// The budget used to arbitrate a capture FAB — whether it fitted, how much
/// scroll clearance it needed, and which route suppressed it. The FAB is gone
/// (capture is one fixed app-bar action on every route and width), so what
/// remains is the navigation bar and the guarantee that content keeps its usable
/// minimum.
///
/// The property worth pinning is the one that survived: **the bar is never
/// suppressed**, so an extreme viewport reports the constraint rather than
/// silently removing the chrome the user needs in order to navigate.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/navigation/forge_bottom_chrome_budget.dart';

void main() {
  group('resolve (UXR-SHL-009)', () {
    test('content is everything above the navigation bar', () {
      final ForgeBottomChromeBudget budget = ForgeBottomChromeBudget.resolve(
        safeViewportHeight: 800,
        navBarHeight: 80,
      );

      expect(budget.navBarHeight, 80);
      expect(budget.remainingContentHeight, 720);
      expect(budget.honorsMinimum, isTrue);
    });

    test('no bottom padding is reserved, because nothing floats', () {
      // With no FAB overlapping the list, the last item is already reachable and
      // extra padding would just be dead space at the end of every scroll view.
      final ForgeBottomChromeBudget budget = ForgeBottomChromeBudget.resolve(
        safeViewportHeight: 800,
        navBarHeight: 80,
      );

      expect(budget.contentBottomPadding, 0);
    });

    test('the bar is never suppressed, even when it breaks the minimum', () {
      // The navigation bar is how a user leaves the screen. Dropping it to win
      // back content height would trade a cramped screen for a trapped one, so
      // the budget reports the breach instead.
      final ForgeBottomChromeBudget budget = ForgeBottomChromeBudget.resolve(
        safeViewportHeight: 140,
        navBarHeight: 80,
      );

      expect(budget.navBarHeight, 80, reason: 'the bar stays');
      expect(budget.remainingContentHeight, 60);
      expect(
        budget.honorsMinimum,
        isFalse,
        reason: '60 of 140 is under the 50% floor, and the caller is told',
      );
    });

    test('the minimum is exactly half the safe viewport', () {
      final ForgeBottomChromeBudget exact = ForgeBottomChromeBudget.resolve(
        safeViewportHeight: 200,
        navBarHeight: 100,
      );
      expect(exact.honorsMinimum, isTrue, reason: '100 of 200 meets the floor');

      final ForgeBottomChromeBudget under = ForgeBottomChromeBudget.resolve(
        safeViewportHeight: 200,
        navBarHeight: 101,
      );
      expect(under.honorsMinimum, isFalse);
    });

    test('negative inputs clamp to zero instead of producing nonsense', () {
      // A negative viewport is not reachable through the widget tree, but the
      // budget is a pure value others may call; returning a negative height
      // would propagate into layout as an unbounded constraint error.
      final ForgeBottomChromeBudget budget = ForgeBottomChromeBudget.resolve(
        safeViewportHeight: -10,
        navBarHeight: -5,
      );

      expect(budget.navBarHeight, 0);
      expect(budget.remainingContentHeight, 0);
    });

    test('a bar taller than the viewport leaves zero, not a negative', () {
      final ForgeBottomChromeBudget budget = ForgeBottomChromeBudget.resolve(
        safeViewportHeight: 50,
        navBarHeight: 200,
      );

      expect(budget.remainingContentHeight, 0);
      expect(budget.honorsMinimum, isFalse);
    });
  });

  group('value semantics', () {
    test('equal budgets compare equal and hash alike', () {
      const ForgeBottomChromeBudget a = ForgeBottomChromeBudget(
        navBarHeight: 80,
        contentBottomPadding: 0,
        remainingContentHeight: 720,
        honorsMinimum: true,
      );
      const ForgeBottomChromeBudget b = ForgeBottomChromeBudget(
        navBarHeight: 80,
        contentBottomPadding: 0,
        remainingContentHeight: 720,
        honorsMinimum: true,
      );

      expect(a, b);
      expect(a.hashCode, b.hashCode);
    });

    test('a differing field breaks equality', () {
      const ForgeBottomChromeBudget a = ForgeBottomChromeBudget(
        navBarHeight: 80,
        contentBottomPadding: 0,
        remainingContentHeight: 720,
        honorsMinimum: true,
      );
      const ForgeBottomChromeBudget b = ForgeBottomChromeBudget(
        navBarHeight: 96,
        contentBottomPadding: 0,
        remainingContentHeight: 704,
        honorsMinimum: true,
      );

      expect(a, isNot(b));
    });

    test('toString names every field for diagnostics', () {
      const ForgeBottomChromeBudget budget = ForgeBottomChromeBudget(
        navBarHeight: 80,
        contentBottomPadding: 0,
        remainingContentHeight: 720,
        honorsMinimum: true,
      );

      expect(budget.toString(), contains('navBarHeight: 80'));
      expect(budget.toString(), contains('honorsMinimum: true'));
    });
  });
}
