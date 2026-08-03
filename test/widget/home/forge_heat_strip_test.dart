import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_heat.dart';
import 'package:forge/core/ui/forge_surfaces.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/home/presentation/widgets/forge_heat_strip.dart';
import 'package:forge/l10n/generated/app_localizations_en.dart';

/// Widget tests for the heat streak strip (C5).
///
/// **Validates: Requirements UXR-FND-007, NFR-A11Y-003, UXR-TKN-005** — every
/// cell's count is recoverable from its semantics label, the strip carries an
/// accessible summary naming its normalization, activity level is differentiated
/// by fill **area** as well as colour so the high-contrast ramp collapse never
/// erases the signal, and the strip wraps rather than overflowing (including in
/// RTL and at 200% text scale).
void main() {
  final AppLocalizationsEn l10n = AppLocalizationsEn();

  /// Builds the strip's days from raw counts, labelling each one exactly as the
  /// Today surface does — through the real l10n strings.
  List<ForgeHeatStreakDay> daysOf(List<int> counts) => <ForgeHeatStreakDay>[
    for (int i = 0; i < counts.length; i += 1)
      ForgeHeatStreakDay(
        forged: counts[i],
        semanticsLabel: counts[i] == 0
            ? l10n.homeHeatStripDayEmpty('${i + 1} March')
            : l10n.homeHeatStripDay('${i + 1} March', counts[i]),
      ),
  ];

  Widget host(
    List<int> counts, {
    bool highContrast = false,
    TextDirection direction = TextDirection.ltr,
    double textScale = 1,
    double width = 600,
  }) {
    final List<ForgeHeatStreakDay> days = daysOf(counts);
    final int busiest = counts.fold(0, (int a, int b) => b > a ? b : a);
    final int total = counts.fold(0, (int a, int b) => a + b);
    return MaterialApp(
      theme: ForgeTheme.dark(highContrast: highContrast),
      home: Directionality(
        textDirection: direction,
        child: MediaQuery(
          data: MediaQueryData(
            textScaler: TextScaler.linear(textScale),
            highContrast: highContrast,
          ),
          child: Scaffold(
            body: SingleChildScrollView(
              child: SizedBox(
                width: width,
                child: ForgeHeatStrip(
                  title: l10n.homeHeatStripTitle,
                  rangeLabel: l10n.homeHeatStripRange(counts.length),
                  summaryLabel: busiest == 0
                      ? l10n.homeHeatStripEmptySummary(counts.length)
                      : l10n.homeHeatStripSummary(
                          total,
                          counts.length,
                          busiest,
                        ),
                  days: days,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The fill fraction of the cell at [index], or 0 when it has no fill at all.
  double fillAt(WidgetTester tester, int index) {
    final Finder cell = find.byKey(ValueKey<int>(index));
    final Finder fill = find.descendant(
      of: cell,
      matching: find.byType(FractionallySizedBox),
    );
    if (fill.evaluate().isEmpty) {
      return 0;
    }
    return tester.widget<FractionallySizedBox>(fill).heightFactor!;
  }

  Color edgeAt(WidgetTester tester, int index) {
    final Container container = tester.widget<Container>(
      find.descendant(
        of: find.byKey(ValueKey<int>(index)),
        matching: find.byType(Container),
      ),
    );
    final BoxDecoration decoration = container.decoration! as BoxDecoration;
    return decoration.border!.top.color;
  }

  group(
    'explainable progress: the count is always recoverable (UXR-FND-007)',
    () {
      testWidgets('every cell carries its date and its actual count', (
        WidgetTester tester,
      ) async {
        await tester.pumpWidget(host(<int>[0, 1, 4]));
        await tester.pumpAndSettle();

        // The real numbers, not just a colour.
        expect(
          find.bySemanticsLabel('1 March, nothing forged'),
          findsOneWidget,
        );
        expect(find.bySemanticsLabel('2 March, 1 forged'), findsOneWidget);
        expect(find.bySemanticsLabel('3 March, 4 forged'), findsOneWidget);
      });

      testWidgets(
        'the strip states its total and its normalizing busiest day',
        (WidgetTester tester) async {
          await tester.pumpWidget(host(<int>[0, 1, 4]));
          await tester.pumpAndSettle();

          // 5 forged over 3 days, busiest day 4 — the denominator the cells are
          // normalized against is named, so the heat is never an opaque score.
          expect(
            find.bySemanticsLabel(
              '5 forged over the last 3 days, busiest day 4',
            ),
            findsOneWidget,
          );
        },
      );

      testWidgets('an all-cold window says so instead of showing nothing', (
        WidgetTester tester,
      ) async {
        await tester.pumpWidget(host(<int>[0, 0, 0]));
        await tester.pumpAndSettle();

        expect(
          find.bySemanticsLabel('Nothing forged in the last 3 days'),
          findsOneWidget,
        );
        expect(
          find.bySemanticsLabel('1 March, nothing forged'),
          findsOneWidget,
        );
        // Cold days are still drawn: three cells, none of them filled.
        expect(fillAt(tester, 0), 0);
        expect(fillAt(tester, 1), 0);
        expect(fillAt(tester, 2), 0);
      });
    },
  );

  group('colour is never the only signal (NFR-A11Y-003)', () {
    testWidgets('a cold day is empty while a low-but-nonzero day is filled', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(host(<int>[0, 1, 4]));
      await tester.pumpAndSettle();

      expect(fillAt(tester, 0), 0, reason: 'a cold day has no fill at all');
      expect(
        fillAt(tester, 1),
        closeTo(ForgeHeatStripTokens.fillFor(0.25, hasActivity: true), 1e-9),
      );
      expect(
        fillAt(tester, 2),
        closeTo(ForgeHeatStripTokens.fillFor(1, hasActivity: true), 1e-9),
      );
      expect(fillAt(tester, 2), 1.0, reason: 'the busiest day fills the cell');
    });

    testWidgets('under high contrast the ramp collapses but fill area still '
        'differentiates the levels', (WidgetTester tester) async {
      await tester.pumpWidget(host(<int>[1, 4], highContrast: true));
      await tester.pumpAndSettle();

      final ForgeHeat heat = ForgeHeat.of(
        tester.element(find.byType(ForgeHeatStrip)),
      );
      // The ramp really has collapsed: every heated stop is the same colour.
      expect(heat.warming, heat.whiteHot);
      expect(edgeAt(tester, 0), edgeAt(tester, 1));

      // ...and yet the two days are still distinguishable, by area.
      expect(fillAt(tester, 0), lessThan(fillAt(tester, 1)));
      // The numbers are still there too.
      expect(find.bySemanticsLabel('1 March, 1 forged'), findsOneWidget);
      expect(find.bySemanticsLabel('2 March, 4 forged'), findsOneWidget);
    });

    testWidgets('a worked day carries a heavier outline than a cold day', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(host(<int>[0, 3], highContrast: true));
      await tester.pumpAndSettle();

      double widthAt(int index) {
        final Container container = tester.widget<Container>(
          find.descendant(
            of: find.byKey(ValueKey<int>(index)),
            matching: find.byType(Container),
          ),
        );
        return ((container.decoration! as BoxDecoration).border!).top.width;
      }

      expect(widthAt(0), ForgeHeatStripTokens.coldOutlineWidth);
      expect(widthAt(1), ForgeHeatStripTokens.activeOutlineWidth);
      expect(widthAt(1), greaterThan(widthAt(0)));
    });
  });

  group('layout stays honest at every width and direction', () {
    testWidgets('a full 30-day window renders in stable oldest-first order', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        host(List<int>.generate(30, (int i) => i % 5), width: 600),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      for (int i = 0; i < 30; i += 1) {
        expect(find.byKey(ValueKey<int>(i)), findsOneWidget);
      }
      // Oldest first: cell 0 is never after cell 29 in reading order.
      expect(
        tester.getCenter(find.byKey(const ValueKey<int>(0))).dx,
        lessThan(tester.getCenter(find.byKey(const ValueKey<int>(29))).dx),
      );
    });

    testWidgets('the panel spans the full available width like every sibling '
        'panel (A4)', (WidgetTester tester) async {
      // Three cells occupy ~44 dp; the panel used to shrink-wrap to that,
      // leaving a fragment beside full-width panels.
      await tester.pumpWidget(host(<int>[0, 1, 2], width: 600));
      await tester.pumpAndSettle();

      expect(tester.getSize(find.byType(ForgeMetalSurface)).width, 600);
    });

    testWidgets(
      'a strip narrower than the window wraps instead of overflowing',
      (WidgetTester tester) async {
        // 120 dp cannot hold 30 cells on one run.
        await tester.pumpWidget(host(List<int>.filled(30, 1), width: 120));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final double firstRunY = tester
            .getTopLeft(find.byKey(const ValueKey<int>(0)))
            .dy;
        final double lastY = tester
            .getTopLeft(find.byKey(const ValueKey<int>(29)))
            .dy;
        expect(
          lastY,
          greaterThan(firstRunY),
          reason: 'cells must wrap onto further runs',
        );
        // Nothing escapes the strip's width.
        for (int i = 0; i < 30; i += 1) {
          expect(
            tester.getBottomRight(find.byKey(ValueKey<int>(i))).dx,
            lessThanOrEqualTo(120),
          );
        }
      },
    );

    testWidgets('RTL lays the oldest day out from the right', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        host(<int>[1, 2, 3], direction: TextDirection.rtl),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      final double oldest = tester
          .getCenter(find.byKey(const ValueKey<int>(0)))
          .dx;
      final double newest = tester
          .getCenter(find.byKey(const ValueKey<int>(2)))
          .dx;
      expect(
        oldest,
        greaterThan(newest),
        reason: 'in RTL the first cell reads from the right',
      );
    });

    testWidgets('at 200% text scale the labels wrap and nothing overflows', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        host(List<int>.filled(30, 2), textScale: 2, width: 320),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      // The heading and its range are both still rendered in full.
      expect(find.text('Last 30 days'), findsOneWidget);
      expect(find.byType(FittedBox), findsNothing);
    });
  });

  group('the strip is static (no looping animation)', () {
    testWidgets('settles immediately and holds no pending frames', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(host(<int>[0, 2, 5]));
      await tester.pump();
      expect(tester.binding.hasScheduledFrame, isFalse);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });
}
