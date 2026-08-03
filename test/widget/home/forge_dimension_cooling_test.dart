import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_heat.dart';
import 'package:forge/core/ui/forge_surfaces.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/forge_typography.dart';
import 'package:forge/features/home/presentation/widgets/forge_hero.dart';
import 'package:forge/l10n/generated/app_localizations_en.dart';

/// The WCAG 2.2 relative-luminance contrast ratio between [a] and [b], so no
/// colour in this file is called visible without being measured.
double _ratio(Color a, Color b) {
  final double la = a.computeLuminance();
  final double lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

/// Widget tests for the "cooling down" reading on the strength panel (C3).
///
/// **Validates: Requirements UXR-FND-007, NFR-A11Y-003** — a dimension untouched
/// for three or more days drops to the ramp's cold end and says how long it has
/// been cold, a wired-but-never-used dimension says "no data yet" instead, and
/// in every case the honest reading and the note travel in the semantics label
/// rather than in the colour alone.
void main() {
  final AppLocalizationsEn l10n = AppLocalizationsEn();

  Widget host(ForgeDimension dimension) => MaterialApp(
    theme: ForgeTheme.dark(),
    home: Scaffold(
      body: ForgeStrengthPanel(
        title: l10n.homeStrengthTitle,
        dimensions: <ForgeDimension>[dimension],
      ),
    ),
  );

  /// A panel pumped at a known width, so the width the trough *should* have is
  /// arithmetic rather than a guess: the panel width less the panel's own
  /// padding on both sides.
  const double panelWidth = 480;
  const double contentWidth = panelWidth - 2 * ForgeSpacing.md;

  Widget sizedHost(ForgeDimension dimension) => MaterialApp(
    theme: ForgeTheme.dark(),
    home: Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: panelWidth,
          child: ForgeStrengthPanel(
            title: l10n.homeStrengthTitle,
            dimensions: <ForgeDimension>[dimension],
          ),
        ),
      ),
    ),
  );

  double fill(WidgetTester tester) => tester
      .widget<FractionallySizedBox>(find.byType(FractionallySizedBox))
      .widthFactor!;

  BoxDecoration decoration(WidgetTester tester) =>
      tester
              .widget<DecoratedBox>(
                find.descendant(
                  of: find.byType(FractionallySizedBox),
                  matching: find.byType(DecoratedBox),
                ),
              )
              .decoration
          as BoxDecoration;

  testWidgets('a cooling dimension resolves to the ramp cold end and names its '
      'day count', (WidgetTester tester) async {
    await tester.pumpWidget(
      host(
        ForgeDimension(
          label: l10n.homeDimensionHabits,
          reading: l10n.homeDimensionReading(0, 2),
          done: 0,
          total: 2,
          cooling: true,
          note: l10n.homeDimensionCoolingDown(4),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final ForgeHeat heat = ForgeHeat.of(
      tester.element(find.byType(ForgeStrengthPanel)),
    );
    // Cold steel, not a heated gradient.
    expect(decoration(tester).color, heat.cold);
    expect(decoration(tester).gradient, isNull);
    // Still a measurable sliver, so the row reads as cold rather than absent.
    expect(fill(tester), greaterThan(0));

    // The micro-label states the honest reason, uppercased for the blueprint
    // voice, and never shames the user.
    expect(find.text('COOLING DOWN · COLD FOR 4 DAYS'), findsOneWidget);
    // The screen-reader label keeps both the numbers and the reason.
    expect(
      find.bySemanticsLabel('Habits: 0 / 2. Cooling down · cold for 4 days'),
      findsOneWidget,
    );
  });

  testWidgets('a wired dimension with no history ever says "no data yet", '
      'which is not cooling down', (WidgetTester tester) async {
    await tester.pumpWidget(
      host(
        ForgeDimension(
          label: l10n.homeDimensionStudy,
          reading: l10n.homeDimensionNothingScheduled,
          done: 0,
          total: 0,
          note: l10n.homeDimensionNoDataYet,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('NO DATA YET'), findsOneWidget);
    expect(find.textContaining('COOLING'), findsNothing);
    // No data is a zero-width fill, distinct from a cooling sliver.
    expect(fill(tester), 0);
    expect(
      find.bySemanticsLabel('Study: nothing scheduled. No data yet'),
      findsOneWidget,
    );
  });

  testWidgets('a warm dimension shows no note and keeps its heat gradient', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      host(
        ForgeDimension(
          label: l10n.homeDimensionWork,
          reading: l10n.homeDimensionReading(2, 4),
          done: 2,
          total: 4,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(decoration(tester).gradient, isNotNull);
    expect(decoration(tester).color, isNull);
    expect(fill(tester), closeTo(0.5, 1e-9));
    expect(find.textContaining('COOLING'), findsNothing);
    expect(find.textContaining('NO DATA'), findsNothing);
    expect(find.bySemanticsLabel('Work: 2 / 4'), findsOneWidget);
  });

  testWidgets('an unavailable dimension carries no cooling note at all', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      host(
        ForgeDimension.unavailable(
          l10n.homeDimensionFitness,
          reading: l10n.homeDimensionNotTracked,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(fill(tester), 0);
    expect(find.textContaining('COOLING'), findsNothing);
    expect(find.bySemanticsLabel('Fitness: not tracked'), findsOneWidget);
  });

  group('each dimension reads as one unit (A2)', () {
    testWidgets('rows are separated by a hairline and far more air than the '
        'space inside a row', (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ForgeTheme.dark(),
          home: Scaffold(
            body: ForgeStrengthPanel(
              title: l10n.homeStrengthTitle,
              dimensions: <ForgeDimension>[
                ForgeDimension(
                  label: l10n.homeDimensionWork,
                  reading: l10n.homeDimensionReading(0, 2),
                  done: 0,
                  total: 2,
                  note: l10n.homeDimensionNoDataYet,
                ),
                ForgeDimension(
                  label: l10n.homeDimensionHabits,
                  reading: l10n.homeDimensionNothingScheduled,
                  done: 0,
                  total: 0,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // One hairline between the two rows, in a tone that is actually visible
      // on the metal panel. It used to be `outlineVariant`, which measures
      // 1.28:1 against the panel base — the grouping was in the widget tree and
      // absent from the screen.
      expect(find.byType(Divider), findsOneWidget);
      final ColorScheme colors = ForgeTheme.dark().colorScheme;
      final Color divider = tester.widget<Divider>(find.byType(Divider)).color!;
      expect(divider, ForgeMetalTokens.boundaryOn(colors));
      expect(divider, isNot(colors.outlineVariant));
      expect(
        _ratio(
          divider,
          ForgeMetalTokens.topOf(ForgeMetalTokens.baseOf(colors)),
        ),
        greaterThanOrEqualTo(ForgeMetalTokens.boundaryMinContrast),
        reason: 'the divider must clear 3:1 against the panel\'s lit top edge',
      );

      // The note now sits far nearer its own bar than the next row's label, so
      // it can no longer be misread as that row's heading. Every gap *inside* a
      // row is dwarfed by the gap *between* rows.
      final Rect workLabel = tester.getRect(find.text(l10n.homeDimensionWork));
      final Rect note = tester.getRect(find.text('NO DATA YET'));
      final Rect habitsLabel = tester.getRect(
        find.text(l10n.homeDimensionHabits),
      );
      final Rect bar = tester.getRect(
        find
            .ancestor(
              of: find.byType(FractionallySizedBox),
              matching: find.byType(Container),
            )
            .first,
      );
      final double insideRow = math.max(
        bar.top - workLabel.bottom,
        note.top - bar.bottom,
      );
      final double betweenRows = habitsLabel.top - note.bottom;
      expect(
        betweenRows,
        greaterThan(insideRow * 3),
        reason:
            'the gap between rows ($betweenRows) must dominate the largest gap '
            'inside a row ($insideRow)',
      );
    });
  });

  /// The trough boundary, verified by **geometry** rather than by decoration
  /// properties (`A3`).
  ///
  /// ### Why the previous assertions were insufficient — twice
  ///
  /// **First miss — decoration properties.** The oldest test read the trough
  /// `Container`'s `foregroundDecoration` and asserted its border colour and
  /// width. Those assertions were true, and the screen still showed nothing: the
  /// stroke was a 1 dp `foregroundDecoration` border on a `Container` that sat
  /// *inside* a `ClipRRect` **of the same radius**, so the stroke landed exactly
  /// on the clip boundary and was antialiased out of existence. A widget-tree
  /// assertion cannot see that, because the border really was configured — it
  /// just had nowhere to paint. Goldens are unavailable here, so the substitute
  /// is the structural fact that makes clipping impossible, asserted as
  /// geometry:
  ///
  /// 1. the widget carrying the boundary is an **ancestor** of the clip, never a
  ///    descendant of it, so no clip can reach the stroke;
  /// 2. the clip's painted rect is **strictly inset** from the boundary's rect by
  ///    the stroke width on all four sides, so the stroke has its own dp of room;
  /// 3. the boundary's painted size is non-zero, so it is laid out at all.
  ///
  /// Restore the old nesting and (1) and (2) both fail.
  ///
  /// **Second miss — geometry, but only *relative* geometry.** (1)-(3) all
  /// passed while the trough was ~2 px wide on screen. They proved the stroke
  /// had **room to paint**; they never proved the trough had **width**. The
  /// `_HeatBar` `Column` used `CrossAxisAlignment.start`, so the trough chain got
  /// a loose horizontal constraint and had no intrinsic width of its own — the
  /// inner `Container` sized to its child, and that child is a
  /// `FractionallySizedBox` sized `widthFactor × maxWidth`. So the trough
  /// shrink-wrapped to its own fill: a ~26 px fragment at the 4% cold sliver, and
  /// a ~2 px tick of nothing but the two border strokes at `heated == 0`.
  /// `outer.width > 0` and `inner.width < outer.width` are both perfectly happy
  /// with 2 px.
  ///
  /// So the assertions below add **absolute** final rendered width, pumped at a
  /// known panel width:
  ///
  /// 4. the trough's painted width is essentially the full content width (the
  ///    panel width less the panel's own padding);
  /// 5. that width is **identical across every dimension state**, so it cannot
  ///    vary with the fill fraction. (5) is the one that actually catches this
  ///    bug: it fails for any trough whose width is a function of its fill.
  group('the trough boundary cannot be clipped away (A3)', () {
    /// The widget that paints the trough boundary, found by the decoration it
    /// carries rather than by type, so the test does not care how the row is
    /// composed — only that *something* paints the stroke outside the clip.
    Finder boundaryOf(Color color) => find.byWidgetPredicate((Widget widget) {
      if (widget is! DecoratedBox) {
        return false;
      }
      final Decoration decoration = widget.decoration;
      return decoration is BoxDecoration &&
          decoration.border?.top.color == color &&
          decoration.border?.top.width == ForgeHeatBarTokens.boundaryWidth;
    }, description: 'the heat-bar trough boundary');

    /// Every state a dimension can be in. The trough has to be bounded in all of
    /// them, including the two that paint no fill at all.
    final Map<String, ForgeDimension> states = <String, ForgeDimension>{
      'no source wired': ForgeDimension.unavailable(
        l10n.homeDimensionFitness,
        reading: l10n.homeDimensionNotTracked,
      ),
      'nothing scheduled': ForgeDimension(
        label: l10n.homeDimensionStudy,
        reading: l10n.homeDimensionNothingScheduled,
        done: 0,
        total: 0,
      ),
      'scheduled, nothing done': ForgeDimension(
        label: l10n.homeDimensionWork,
        reading: l10n.homeDimensionReading(0, 2),
        done: 0,
        total: 2,
      ),
      'cooling': ForgeDimension(
        label: l10n.homeDimensionHabits,
        reading: l10n.homeDimensionReading(0, 2),
        done: 0,
        total: 2,
        cooling: true,
        note: l10n.homeDimensionCoolingDown(5),
      ),
      'fully forged': ForgeDimension(
        label: l10n.homeDimensionWork,
        reading: l10n.homeDimensionReading(4, 4),
        done: 4,
        total: 4,
      ),
    };

    for (final MapEntry<String, ForgeDimension> state in states.entries) {
      testWidgets('${state.key}: the boundary is an ancestor of the clip and '
          'the clip is inset inside it', (WidgetTester tester) async {
        await tester.pumpWidget(host(state.value));
        await tester.pumpAndSettle();

        final ForgeHeat heat = ForgeHeat.of(
          tester.element(find.byType(ForgeStrengthPanel)),
        );
        final Finder boundary = boundaryOf(heat.coldEdge);
        expect(boundary, findsOneWidget, reason: 'every row is bounded');

        // (1) The clip lives inside the boundary, and the boundary is not inside
        // the clip. This is the whole defect, stated as a tree relationship.
        final Finder clip = find.descendant(
          of: boundary,
          matching: find.byType(ClipRRect),
        );
        expect(clip, findsOneWidget);
        expect(
          find.ancestor(of: clip, matching: boundary),
          findsOneWidget,
          reason: 'the boundary must be an ANCESTOR of the clip',
        );
        expect(
          find.descendant(of: clip, matching: boundary),
          findsNothing,
          reason: 'nothing inside the clip may carry the boundary stroke',
        );

        // (2) + (3) Painted geometry: the boundary has real size, and the clip
        // is inset from it by exactly the stroke width on all four sides, so the
        // stroke is never coincident with the clip edge.
        final Rect outer = tester.getRect(boundary);
        final Rect inner = tester.getRect(clip);
        expect(outer.width, greaterThan(0));
        expect(outer.height, greaterThan(0));
        const double stroke = ForgeHeatBarTokens.boundaryWidth;
        expect(inner.left - outer.left, closeTo(stroke, 0.01));
        expect(inner.top - outer.top, closeTo(stroke, 0.01));
        expect(outer.right - inner.right, closeTo(stroke, 0.01));
        expect(outer.bottom - inner.bottom, closeTo(stroke, 0.01));
        expect(
          inner.width,
          lessThan(outer.width),
          reason: 'the clip must be strictly smaller than the boundary',
        );

        // The boundary colour is measured against the plane it sits on, not
        // assumed: the panel's lit top edge is the strict case on this canvas.
        final ColorScheme colors = ForgeTheme.dark().colorScheme;
        expect(
          _ratio(
            heat.coldEdge,
            ForgeMetalTokens.topOf(ForgeMetalTokens.baseOf(colors)),
          ),
          greaterThanOrEqualTo(ForgeMetalTokens.boundaryMinContrast),
        );
      });

      testWidgets('${state.key}: the trough spans the full content width, '
          'whatever the fill says', (WidgetTester tester) async {
        await tester.pumpWidget(sizedHost(state.value));
        await tester.pumpAndSettle();

        final ForgeHeat heat = ForgeHeat.of(
          tester.element(find.byType(ForgeStrengthPanel)),
        );
        final Rect trough = tester.getRect(boundaryOf(heat.coldEdge));
        // Absolute width, not a relationship: a 2 px tick satisfies every
        // relative assertion above and is exactly the bug.
        expect(
          trough.width,
          closeTo(contentWidth, 0.5),
          reason:
              'the trough must span the panel ($contentWidth dp), not '
              'shrink-wrap to its fill (${trough.width} dp)',
        );
        // The fill lives inside the trough and is bounded by it, so a full-width
        // trough is not being bought by an over-wide fill.
        final Rect painted = tester.getRect(find.byType(FractionallySizedBox));
        expect(painted.width, lessThanOrEqualTo(trough.width));
      });
    }

    testWidgets('the trough width is identical in every dimension state, so it '
        'cannot be a function of the fill', (WidgetTester tester) async {
      final Map<String, double> widths = <String, double>{};
      final Map<String, double> fills = <String, double>{};

      for (final MapEntry<String, ForgeDimension> state in states.entries) {
        await tester.pumpWidget(sizedHost(state.value));
        await tester.pumpAndSettle();

        final ForgeHeat heat = ForgeHeat.of(
          tester.element(find.byType(ForgeStrengthPanel)),
        );
        widths[state.key] = tester.getRect(boundaryOf(heat.coldEdge)).width;
        fills[state.key] = fill(tester);
      }

      // The states really do span the fill range, so "same width" is a
      // meaningful claim rather than a comparison of identical inputs.
      expect(fills.values.reduce(math.min), 0);
      expect(fills.values.reduce(math.max), 1);

      for (final MapEntry<String, double> entry in widths.entries) {
        expect(
          entry.value,
          closeTo(contentWidth, 0.5),
          reason: '"${entry.key}" trough is ${entry.value} dp wide',
        );
      }
      expect(
        widths.values.reduce(math.max) - widths.values.reduce(math.min),
        lessThan(0.5),
        reason:
            'the trough width must not vary with the fill fraction: $widths',
      );
    });

    testWidgets('stretching the trough leaves the label, reading and note '
        'left-aligned', (WidgetTester tester) async {
      await tester.pumpWidget(sizedHost(states['cooling']!));
      await tester.pumpAndSettle();

      final ForgeHeat heat = ForgeHeat.of(
        tester.element(find.byType(ForgeStrengthPanel)),
      );
      final double left = tester.getRect(boundaryOf(heat.coldEdge)).left;
      // The row's text starts on the same left edge as the trough — the full
      // width the trough now claims is not shared out by centring anything.
      expect(
        tester.getRect(find.text(l10n.homeDimensionHabits)).left,
        closeTo(left, 0.5),
      );
      expect(
        tester.getRect(find.text('COOLING DOWN · COLD FOR 5 DAYS')).left,
        closeTo(left, 0.5),
      );
      // The reading still sits beside its label rather than at the panel edge.
      final Rect label = tester.getRect(find.text(l10n.homeDimensionHabits));
      final Rect reading = tester.getRect(
        find.text(l10n.homeDimensionReading(0, 2)),
      );
      expect(reading.left - label.right, lessThan(ForgeSpacing.md));
      expect(reading.left - label.right, greaterThanOrEqualTo(0));
    });

    testWidgets('an empty dimension still claims nothing inside its bounded '
        'trough', (WidgetTester tester) async {
      await tester.pumpWidget(
        host(
          ForgeDimension.unavailable(
            l10n.homeDimensionFitness,
            reading: l10n.homeDimensionNotTracked,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final ForgeHeat heat = ForgeHeat.of(
        tester.element(find.byType(ForgeStrengthPanel)),
      );
      // The channel behind the fill is still the cold track...
      final Container channel = tester.widget<Container>(
        find
            .ancestor(
              of: find.byType(FractionallySizedBox),
              matching: find.byType(Container),
            )
            .first,
      );
      expect((channel.decoration! as BoxDecoration).color, heat.track);
      // ...and the fill itself is empty: nothing is being claimed.
      expect(fill(tester), 0);
    });
  });

  group('a started dimension reads warm, not cold (colour floor only)', () {
    testWidgets('a 3-of-50 reading keeps a 6% bar but paints at least warming', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        host(
          ForgeDimension(
            label: l10n.homeDimensionWork,
            reading: l10n.homeDimensionReading(3, 50),
            done: 3,
            total: 50,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final ForgeHeat heat = ForgeHeat.of(
        tester.element(find.byType(ForgeStrengthPanel)),
      );
      // The width stays honest — 3/50 is still 3/50, and in particular it is NOT
      // inflated to the ramp floor.
      expect(fill(tester), closeTo(0.06, 1e-9));
      expect(fill(tester), lessThan(ForgeHeat.startedMinimumRamp));
      // The colour does not: both gradient stops are at least `warming`, so the
      // row reads as steel that has been worked.
      final List<Color> stops = decoration(tester).gradient!.colors;
      expect(stops, hasLength(2));
      for (final Color stop in stops) {
        expect(
          stop.computeLuminance(),
          greaterThanOrEqualTo(heat.warming.computeLuminance() - 1e-9),
          reason: 'a started dimension never paints below the warming stop',
        );
      }
      expect(stops.first, heat.warming);
      // And it is genuinely different from the cold end.
      expect(stops.first, isNot(heat.cold));
    });

    testWidgets('a dimension with nothing scheduled stays cold', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        host(
          ForgeDimension(
            label: l10n.homeDimensionStudy,
            reading: l10n.homeDimensionNothingScheduled,
            done: 0,
            total: 0,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final ForgeHeat heat = ForgeHeat.of(
        tester.element(find.byType(ForgeStrengthPanel)),
      );
      expect(fill(tester), 0);
      expect(decoration(tester).gradient!.colors.last, heat.cold);
    });

    testWidgets('a cooling dimension still resolves to cold steel', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        host(
          ForgeDimension(
            label: l10n.homeDimensionHabits,
            reading: l10n.homeDimensionReading(0, 2),
            done: 0,
            total: 2,
            cooling: true,
            note: l10n.homeDimensionCoolingDown(6),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final ForgeHeat heat = ForgeHeat.of(
        tester.element(find.byType(ForgeStrengthPanel)),
      );
      expect(decoration(tester).gradient, isNull);
      expect(decoration(tester).color, heat.cold);
    });
  });

  group('the reading sits next to its label, not at the panel edge', () {
    testWidgets('the gap between a label and its reading is a fraction of the '
        'panel width', (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ForgeTheme.dark(),
          home: Scaffold(
            body: SizedBox(
              width: 1000,
              child: ForgeStrengthPanel(
                title: l10n.homeStrengthTitle,
                dimensions: <ForgeDimension>[
                  ForgeDimension(
                    label: l10n.homeDimensionWork,
                    reading: l10n.homeDimensionReading(0, 2),
                    done: 0,
                    total: 2,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final Rect label = tester.getRect(find.text(l10n.homeDimensionWork));
      final Rect reading = tester.getRect(
        find.text(l10n.homeDimensionReading(0, 2)),
      );
      // The reading used to be pushed to the far edge of a 1000 dp panel, ~730 dp
      // from its label. It now sits one spacing step away.
      expect(reading.left - label.right, lessThan(ForgeSpacing.md));
      expect(reading.left - label.right, greaterThanOrEqualTo(0));
      // They are on the same line, so they read as one fact.
      expect(reading.center.dy, closeTo(label.center.dy, 1));
    });

    testWidgets('at 200% text scale the reading wraps below the label instead '
        'of clipping', (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ForgeTheme.dark(),
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: Scaffold(
              body: SingleChildScrollView(
                child: SizedBox(
                  width: 200,
                  child: ForgeStrengthPanel(
                    title: l10n.homeStrengthTitle,
                    dimensions: <ForgeDimension>[
                      ForgeDimension(
                        label: l10n.homeDimensionFitness,
                        reading: l10n.homeDimensionReading(0, 2),
                        done: 0,
                        total: 2,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(FittedBox), findsNothing);
      expect(find.text(l10n.homeDimensionReading(0, 2)), findsOneWidget);
    });
  });

  group('panel headings carry the ember accent, not grey (Part 2)', () {
    testWidgets('the STRENGTH micro-label is the ember accent and clears AA on '
        'the panel', (WidgetTester tester) async {
      await tester.pumpWidget(
        host(
          ForgeDimension(
            label: l10n.homeDimensionWork,
            reading: l10n.homeDimensionReading(0, 2),
            done: 0,
            total: 2,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final ThemeData theme = ForgeTheme.dark();
      final Color ember = ForgeSectionTokens.accent(
        theme.colorScheme,
        theme.extension<ForgeSemanticColors>(),
        highContrast: false,
      );
      final Text heading = tester.widget<Text>(
        find.text(ForgeTypography.microLabelText(l10n.homeStrengthTitle)),
      );
      expect(heading.style?.color, ember);
      expect(heading.style?.color, isNot(theme.colorScheme.onSurfaceVariant));
      // Measured on the plane it sits on: 6.91:1 against the panel base.
      expect(
        _ratio(ember, ForgeMetalTokens.baseOf(theme.colorScheme)),
        greaterThanOrEqualTo(4.5),
      );
    });

    testWidgets('under high contrast it collapses to onSurface, never ember', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ForgeTheme.dark(highContrast: true),
          home: MediaQuery(
            data: const MediaQueryData(highContrast: true),
            child: Scaffold(
              body: ForgeStrengthPanel(
                title: l10n.homeStrengthTitle,
                dimensions: <ForgeDimension>[
                  ForgeDimension(
                    label: l10n.homeDimensionWork,
                    reading: l10n.homeDimensionReading(0, 2),
                    done: 0,
                    total: 2,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final ThemeData theme = ForgeTheme.dark(highContrast: true);
      final Text heading = tester.widget<Text>(
        find.text(ForgeTypography.microLabelText(l10n.homeStrengthTitle)),
      );
      // The deterministic high-contrast foreground, not a custom hue
      // (`UXR-TKN-009`). The divider collapses with it.
      expect(heading.style?.color, theme.colorScheme.onSurface);
      // The panel's own boundary tone collapses with it: deterministic
      // `outline`, no computed tone.
      expect(
        ForgeMetalTokens.boundaryOn(theme.colorScheme, highContrast: true),
        theme.colorScheme.outline,
      );
    });
  });

  testWidgets('the cooling note wraps at 200% text scale instead of clipping', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ForgeTheme.dark(),
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: Scaffold(
            body: SingleChildScrollView(
              child: SizedBox(
                width: 260,
                child: ForgeStrengthPanel(
                  title: l10n.homeStrengthTitle,
                  dimensions: <ForgeDimension>[
                    ForgeDimension(
                      label: l10n.homeDimensionHabits,
                      reading: l10n.homeDimensionReading(0, 3),
                      done: 0,
                      total: 3,
                      cooling: true,
                      note: l10n.homeDimensionCoolingDown(12),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(FittedBox), findsNothing);
    expect(find.text('COOLING DOWN · COLD FOR 12 DAYS'), findsOneWidget);
  });
}
