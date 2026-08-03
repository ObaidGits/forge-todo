import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/forge_heat.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/home/presentation/widgets/forge_hero.dart';
import 'package:forge/l10n/generated/app_localizations_en.dart';

/// Tests for the heat-up transition on the strength panel's heat bars
/// (`UXR-TKN-007`).
///
/// **Validates: NFR-A11Y-001** — the bar heats up over the `content` motion
/// token when a dimension changes, and reduced motion shows the final state
/// immediately instead of animating.
void main() {
  final AppLocalizationsEn l10n = AppLocalizationsEn();

  Widget host({required int done, bool disableAnimations = false}) =>
      MaterialApp(
        theme: ForgeTheme.light(),
        home: Builder(
          builder: (BuildContext context) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(disableAnimations: disableAnimations),
            child: Scaffold(
              body: ForgeStrengthPanel(
                title: l10n.homeStrengthTitle,
                dimensions: <ForgeDimension>[
                  ForgeDimension(
                    label: l10n.homeDimensionStudy,
                    reading: l10n.homeDimensionReading(done, 4),
                    done: done,
                    total: 4,
                  ),
                ],
              ),
            ),
          ),
        ),
      );

  double fill(WidgetTester tester) => tester
      .widget<FractionallySizedBox>(find.byType(FractionallySizedBox))
      .widthFactor!;

  Color hottest(WidgetTester tester) {
    final BoxDecoration decoration =
        tester
                .widget<DecoratedBox>(
                  find.descendant(
                    of: find.byType(FractionallySizedBox),
                    matching: find.byType(DecoratedBox),
                  ),
                )
                .decoration
            as BoxDecoration;
    return (decoration.gradient! as LinearGradient).colors.last;
  }

  testWidgets('a rising dimension heats up instead of jumping', (
    WidgetTester tester,
  ) async {
    // Nothing done yet: a visible sliver on the cold end of the ramp.
    await tester.pumpWidget(host(done: 0));
    expect(fill(tester), closeTo(0.04, 1e-9));

    await tester.pumpWidget(host(done: 2));
    await tester.pump(const Duration(milliseconds: 100));

    // Part way through the transition the bar is between its old and new
    // reading, and its colour is still climbing the ramp.
    final double midway = fill(tester);
    final Color midColour = hottest(tester);
    expect(midway, greaterThan(0.04));
    expect(midway, lessThan(0.5));

    await tester.pumpAndSettle();
    expect(fill(tester), closeTo(0.5, 1e-9));
    expect(hottest(tester), isNot(midColour));
    expect(
      hottest(tester),
      ForgeHeat.of(
        tester.element(find.byType(ForgeStrengthPanel)),
      ).forFraction(0.5),
    );
  });

  testWidgets('reduced motion shows the final heat immediately', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(host(done: 0, disableAnimations: true));
    expect(fill(tester), closeTo(0.04, 1e-9));

    await tester.pumpWidget(host(done: 2, disableAnimations: true));
    await tester.pump();

    expect(fill(tester), closeTo(0.5, 1e-9));
  });

  testWidgets('an untracked dimension stays cold with an honest reading', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ForgeTheme.light(),
        home: Scaffold(
          body: ForgeStrengthPanel(
            title: l10n.homeStrengthTitle,
            dimensions: <ForgeDimension>[
              ForgeDimension.unavailable(
                l10n.homeDimensionFitness,
                reading: l10n.homeDimensionNotTracked,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(fill(tester), 0.0);
    expect(find.text(l10n.homeDimensionNotTracked), findsOneWidget);
  });
}
