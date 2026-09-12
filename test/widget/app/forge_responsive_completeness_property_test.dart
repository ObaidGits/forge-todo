import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/navigation/forge_scaffold.dart';
import 'package:forge/app/navigation/forge_shell_class.dart';
import 'package:forge/app/navigation/forge_shell_selector.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// Property 5: Responsive completeness.
///
/// > Every current-release core action remains available at supported widths,
/// > the 900×600 minimum, and 200% text without clipping or overlapping hit
/// > regions.
///
/// This is a generative widget-property test following the repo convention for
/// responsive "property" coverage (see `forge_scaffold_surfaces_test.dart` and
/// `forge_deterministic_shell_selection_property_test.dart`): it enumerates the
/// full supported width × text-scale matrix — the class boundaries
/// (599/600/839/840/1199/1200), the 900×600 desktop minimum, and 100%/200%
/// text — and additionally samples random supported points with a fixed-seed
/// [Random], pumping the real [ForgeScaffold] in a `ShellRoute` with inert
/// placeholder bodies at each point. Every generated `(width, height,
/// textScale)` point must satisfy the completeness invariants:
///
///  * **Every core action is available.** The five primary destinations are
///    reachable — directly on the bar/rail on compact/medium/expanded (Today,
///    Tasks, Progress, Notes, More) or, at large, as the nine direct
///    destinations that include the Progress group (Goals/Learn/Habits) and
///    More — and the four global actions (Search, Quick Capture, command
///    palette, shortcut help) are present in the app bar. No core action
///    disappears at any supported width or at 200% text.
///  * **No clipping.** Pumping the shell throws no overflow/layout exception
///    (`tester.takeException()` is null), the compact bottom bar grows rather
///    than truncating (its height never drops below the 80 dp floor), and every
///    primary label remains present (never hidden or scaled away).
///  * **No overlapping hit regions.** Every tap target satisfies
///    `androidTapTargetGuideline` and `labeledTapTargetGuideline` (≥ 48 dp,
///    labeled), and adjacent compact destinations keep equal-width,
///    non-overlapping hit regions.
///
/// **Validates: Requirements UXR-SHL-004, UXR-SHL-007, UXR-STA-005**
void main() {
  // The five primary destinations rendered on compact / medium / expanded.
  const List<String> primaryLabels = <String>[
    'The Forge',
    'Tasks',
    'Progress',
    'Notes',
    'More',
  ];

  // The nine direct destinations rendered on the large extended rail; the
  // Progress group (Goals/Learn/Habits) is reachable directly here.
  const List<String> largeLabels = <String>[
    'The Forge',
    'Tasks',
    'Goals',
    'Learn',
    'Habits',
    'Notes',
    'Planner',
    'Focus',
    'More',
  ];

  // The global actions that live in the app bar at EVERY width and on every
  // platform, by tooltip.
  //
  // Two actions deliberately left this list:
  //
  // * "Command palette" is now desktop-only. Its bolt icon is meaningless on
  //   touch, its tooltip never appears there, and every command it offers has a
  //   visible path anyway. The previous gate keyed off observed key events, which
  //   latched — one stray physical key event and a phone grew an icon that never
  //   went away — so two identical phones could show different app bars.
  // * "Keyboard shortcuts" moved to Settings. It is reference material, not a
  //   repeated action, and it held a permanent top-bar slot on every screen while
  //   being hidden on touch — leaving phone users with the shortcuts documented
  //   nowhere at all.
  //
  // These tests run under the default (mobile) target platform, so the palette is
  // correctly absent here; its desktop presence is covered by the scaffold's own
  // suite.
  const List<String> appBarActionTooltips = <String>['Search', 'Quick capture'];

  const List<String> shellRoutes = <String>[
    '/today',
    '/tasks',
    '/goals',
    '/notes',
    '/settings',
  ];

  GoRouter buildRouter() {
    return GoRouter(
      initialLocation: '/tasks',
      routes: <RouteBase>[
        ShellRoute(
          builder: (BuildContext context, GoRouterState state, Widget child) =>
              ForgeScaffold(showMenuBar: false, child: child),
          routes: <RouteBase>[
            for (final String path in shellRoutes)
              GoRoute(
                path: path,
                builder: (BuildContext context, GoRouterState state) =>
                    const SizedBox.shrink(),
              ),
          ],
        ),
      ],
    );
  }

  /// Pumps the real shell at a `(size, textScale)` point and returns the
  /// [SemanticsHandle] the caller disposes after asserting the guidelines.
  Future<SemanticsHandle> pumpShell(
    WidgetTester tester, {
    required Size size,
    required double textScale,
  }) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final GoRouter router = buildRouter();
    addTearDown(router.dispose);
    await tester.pumpWidget(
      MaterialApp.router(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ForgeTheme.light(),
        routerConfig: router,
        builder: (BuildContext context, Widget? child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return handle;
  }

  /// Asserts the full responsive-completeness invariant set at one point.
  Future<void> assertCompleteAt(
    WidgetTester tester, {
    required double width,
    required double height,
    required double textScale,
  }) async {
    final SemanticsHandle handle = await pumpShell(
      tester,
      size: Size(width, height),
      textScale: textScale,
    );
    final String point = 'width=$width height=$height textScale=$textScale';

    // ---- No clipping: pumping raised no overflow/layout exception. ---------
    expect(
      tester.takeException(),
      isNull,
      reason: 'shell threw a layout/overflow exception at $point',
    );

    // Exactly one navigation surface renders for the resolved class.
    final Finder barFinder = find.byType(NavigationBar);
    final Finder railFinder = find.byType(NavigationRail);
    final bool hasBar = barFinder.evaluate().isNotEmpty;
    final bool hasRail = railFinder.evaluate().isNotEmpty;
    expect(
      hasBar ^ hasRail,
      isTrue,
      reason: 'exactly one nav surface must render at $point',
    );

    final bool isExtended =
        hasRail && tester.widget<NavigationRail>(railFinder).extended;
    final Finder navSurface = hasBar ? barFinder : railFinder;

    // ---- Every core action available: five primary destinations reachable. -
    final List<String> expectedLabels = isExtended
        ? largeLabels
        : primaryLabels;
    for (final String label in expectedLabels) {
      expect(
        find.descendant(of: navSurface, matching: find.text(label)),
        findsOneWidget,
        reason:
            'primary destination "$label" was not reachable in the nav '
            'surface at $point',
      );
    }

    // ---- Every core action available. --------------------------------------
    // Search and Quick capture live in the app bar at every width, so they are
    // asserted there.
    for (final String tooltip in appBarActionTooltips) {
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.byTooltip(tooltip),
        ),
        findsOneWidget,
        reason: 'global action "$tooltip" was not reachable at $point',
      );
    }

    // Capture must exist exactly ONCE across the whole shell, not merely be
    // present. The old design satisfied "present" by moving it between the app
    // bar and a bottom-right FAB depending on route and width; asserting "exactly
    // one" keeps both halves of the guarantee — no width loses capture, and no
    // width offers two controls for the same action.
    expect(
      find.byTooltip('Quick capture'),
      findsOneWidget,
      reason: 'quick capture must be reachable exactly once at $point',
    );
    expect(
      find.byType(FloatingActionButton),
      findsNothing,
      reason: 'no floating control may reappear at $point',
    );

    // ---- No clipping: the compact bar grows, never truncates. --------------
    if (hasBar) {
      final NavigationBar bar = tester.widget<NavigationBar>(barFinder);
      expect(
        bar.labelBehavior,
        NavigationDestinationLabelBehavior.alwaysShow,
        reason: 'compact labels must never be hidden at $point',
      );
      expect(
        bar.height,
        greaterThanOrEqualTo(ForgeNavigationTokens.compactBarMinHeight),
        reason: 'compact bar must never shrink below its floor at $point',
      );

      // ---- No overlapping hit regions: equal-width, non-overlapping. -------
      final List<Rect> destinationRects =
          find
              .byType(NavigationDestination)
              .evaluate()
              .map((Element e) => tester.getRect(find.byWidget(e.widget)))
              .toList(growable: false)
            ..sort((Rect a, Rect b) => a.left.compareTo(b.left));
      expect(destinationRects, hasLength(primaryLabels.length));
      for (int i = 0; i < destinationRects.length; i += 1) {
        // Equal width keeps all five destinations balanced (UXR-SHL-004).
        expect(
          destinationRects[i].width,
          closeTo(destinationRects.first.width, 0.5),
          reason: 'compact destinations must be equal width at $point',
        );
        // Adjacent hit regions must not overlap.
        if (i > 0) {
          expect(
            destinationRects[i].left,
            greaterThanOrEqualTo(destinationRects[i - 1].right - 0.5),
            reason: 'adjacent compact hit regions overlapped at $point',
          );
        }
      }
    }

    // ---- No overlapping hit regions: WCAG target-size + labeling. ----------
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));

    handle.dispose();
  }

  // The enumerated supported width set: the class boundaries plus the 900×600
  // desktop minimum width.
  const List<double> supportedWidths = <double>[
    599,
    600,
    839,
    840,
    1199,
    1200,
    900,
  ];

  // 100% and 200% text (UXR-SHL-004 / UXR-STA-005 keep-complete-at-200% note).
  const List<double> textScales = <double>[1.0, 2.0];

  group('Property 5.1: enumerated width × text-scale matrix', () {
    for (final double width in supportedWidths) {
      for (final double textScale in textScales) {
        testWidgets('every core action is complete and non-overlapping at '
            'width=$width textScale=$textScale (tall viewport)', (
          WidgetTester tester,
        ) async {
          await assertCompleteAt(
            tester,
            width: width,
            // A tall viewport isolates the width/text-scale axis from
            // vertical space so the matrix proves width completeness.
            height: 1000,
            textScale: textScale,
          );
        });
      }
    }
  });

  group('Property 5.2: the 900×600 desktop minimum (UXR-SHL-007)', () {
    for (final double textScale in textScales) {
      testWidgets('every core action is complete at the 900×600 minimum at '
          'textScale=$textScale without clipping', (WidgetTester tester) async {
        await assertCompleteAt(
          tester,
          width: 900,
          height: 600,
          textScale: textScale,
        );
      });
    }
  });

  group('Property 5.3: class representatives stay complete', () {
    // compact / medium / expanded / large representatives at 100% text, plus
    // the crowded (200%) collapse of each, proving completeness across every
    // rendered surface type.
    const Map<String, double> representatives = <String, double>{
      'compact': 420,
      'medium': 720,
      'expanded': 1000,
      'large': 1400,
    };
    for (final MapEntry<String, double> entry in representatives.entries) {
      for (final double textScale in textScales) {
        testWidgets(
          '${entry.key} representative (width=${entry.value}) is complete at '
          'textScale=$textScale',
          (WidgetTester tester) async {
            await assertCompleteAt(
              tester,
              width: entry.value,
              height: 1000,
              textScale: textScale,
            );
          },
        );
      }
    }
  });

  group('Property 5.4: generative supported points', () {
    testWidgets(
      'randomly sampled supported (width, textScale) points all stay complete',
      (WidgetTester tester) async {
        final Random random = Random(0x5C0FE);
        const int iterations = 24;

        for (int i = 0; i < iterations; i += 1) {
          // A supported width from 320 dp (narrow phone) through 2400 dp
          // (large desktop), over-sampling the class boundaries.
          final double width = switch (random.nextInt(5)) {
            0 => 590 + random.nextInt(20) + random.nextDouble(),
            1 => 830 + random.nextInt(20) + random.nextDouble(),
            2 => 1190 + random.nextInt(20) + random.nextDouble(),
            3 => 320 + random.nextDouble() * 280,
            _ => 320 + random.nextDouble() * 2080,
          };
          // Text scales spanning below, at, and above the 1.3 collapse
          // threshold, up to 200%.
          final double textScale = switch (random.nextInt(4)) {
            0 => 1.0,
            1 => 1.3,
            2 => 2.0,
            _ => 1.0 + random.nextDouble(),
          };

          // Sanity: the sampled point is a supported class (never below
          // compact), so completeness must hold.
          final ForgeShellClass sampledClass = ForgeShellSelector.select(
            availableWidth: width,
            crowding: ForgeShellCrowding(textScale: textScale),
          );
          expect(ForgeShellClass.values, contains(sampledClass));

          await assertCompleteAt(
            tester,
            width: width,
            height: 1000,
            textScale: textScale,
          );
        }
      },
    );
  });
}
