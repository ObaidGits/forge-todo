import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_heat.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/core/ui/forge_typography.dart';
import 'package:forge/features/home/presentation/widgets/forge_hero.dart';
import 'package:forge/l10n/generated/app_localizations_en.dart';

import '../gallery/wcag_contrast.dart';

/// Tests for the hero metric's readable heat (`A1`).
///
/// **Validates: NFR-A11Y-003, UXR-FND-007** — the headline number is legible at
/// every reading including the zero every day starts on, on both canvases and
/// under the high-contrast collapse, while still warming up as the day is
/// forged. Before this the metric took the raw ramp, so `forged == 0` resolved to
/// the ramp's cold stop: 1.83:1 against the dark canvas, i.e. an invisible
/// number every morning.
void main() {
  final AppLocalizationsEn l10n = AppLocalizationsEn();

  Widget host(ThemeData theme, {required int forged, required int planned}) =>
      MaterialApp(
        theme: theme,
        home: Scaffold(
          body: ForgeHeroHeader(
            dateLabel: 'Sunday, 15 June 2024',
            wordmark: 'Forge',
            metricLabel: l10n.homeHeroMetricLabel,
            metricSemanticsLabel: l10n.homeHeroMetricSemantics(forged, planned),
            nothingPlannedLabel: l10n.homeHeroNothingPlanned,
            forged: forged,
            planned: planned,
          ),
        ),
      );

  /// The **numerator** specifically. Since `C12` the metric is a numerator, a
  /// separator and a denominator as three distinct elements, so a finished day
  /// renders the same digits twice ("4 / 4"); the numerator is the one typeset
  /// at [ForgeHeroMetricTokens.numeratorSize].
  Finder numerator(String digits) => find.byWidgetPredicate(
    (Widget widget) =>
        widget is Text &&
        widget.data == digits &&
        widget.style?.fontSize == ForgeHeroMetricTokens.numeratorSize,
    description: 'hero numerator "$digits"',
  );

  Color metricColor(WidgetTester tester, String digits) =>
      tester.widget<Text>(numerator(digits)).style!.color!;

  group('the zero state is legible on both canvases', () {
    for (final MapEntry<String, ThemeData> variant in <String, ThemeData>{
      'dark': ForgeTheme.dark(),
      'light': ForgeTheme.light(),
      'dark high contrast': ForgeTheme.dark(highContrast: true),
      'light high contrast': ForgeTheme.light(highContrast: true),
    }.entries) {
      testWidgets('${variant.key}: 0 forged clears WCAG AA against surface', (
        WidgetTester tester,
      ) async {
        final ThemeData theme = variant.value;
        await tester.pumpWidget(host(theme, forged: 0, planned: 0));
        await tester.pumpAndSettle();

        final Color zero = metricColor(tester, '0');
        final double ratio = contrastRatio(zero, theme.colorScheme.surface);
        expect(
          ratio,
          greaterThanOrEqualTo(wcagAaNormalText),
          reason:
              'the hero metric at zero measures ${ratio.toStringAsFixed(2)}:1 '
              'against surface on the ${variant.key} canvas',
        );
        // And it is emphatically not the ramp's cold stop, which is what made it
        // disappear.
        final ForgeHeat heat = theme.extension<ForgeHeat>()!;
        expect(zero, isNot(heat.cold));
        expect(zero, theme.colorScheme.onSurface);
      });
    }

    test('the raw ramp really is illegible at zero on the dark canvas, which '
        'is why the readable ramp exists', () {
      final ThemeData theme = ForgeTheme.dark();
      final ForgeHeat heat = theme.extension<ForgeHeat>()!;
      expect(
        contrastRatio(heat.forFraction(0), theme.colorScheme.surface),
        lessThan(wcagAaLargeTextOrUi),
      );
      expect(
        contrastRatio(
          heat.readableForFraction(theme.colorScheme, 0),
          theme.colorScheme.surface,
        ),
        greaterThanOrEqualTo(wcagAaNormalText),
      );
    });

    test(
      'every reading of the readable ramp clears WCAG AA on both canvases',
      () {
        for (final ThemeData theme in <ThemeData>[
          ForgeTheme.dark(),
          ForgeTheme.light(),
        ]) {
          final ForgeHeat heat = theme.extension<ForgeHeat>()!;
          for (int step = 0; step <= 100; step += 1) {
            final double fraction = step / 100;
            expect(
              contrastRatio(
                heat.readableForFraction(theme.colorScheme, fraction),
                theme.colorScheme.surface,
              ),
              greaterThanOrEqualTo(wcagAaNormalText),
              reason:
                  'fraction $fraction on the ${theme.brightness.name} canvas',
            );
          }
        }
      },
    );
  });

  testWidgets('the metric still heats up as the day is forged', (
    WidgetTester tester,
  ) async {
    final ThemeData theme = ForgeTheme.dark();
    final ForgeHeat heat = theme.extension<ForgeHeat>()!;

    await tester.pumpWidget(host(theme, forged: 0, planned: 4));
    await tester.pumpAndSettle();
    expect(metricColor(tester, '0'), theme.colorScheme.onSurface);

    await tester.pumpWidget(host(theme, forged: 2, planned: 4));
    await tester.pumpAndSettle();
    final Color half = metricColor(tester, '2');
    expect(half, heat.readableForFraction(theme.colorScheme, 0.5));
    expect(half, isNot(theme.colorScheme.onSurface));

    await tester.pumpWidget(host(theme, forged: 4, planned: 4));
    await tester.pumpAndSettle();
    final Color full = metricColor(tester, '4');
    expect(full, heat.readableForFraction(theme.colorScheme, 1));
    expect(full, isNot(half), reason: 'a finished day reads hotter than half');
    // The metric is a tabular hero numeral throughout.
    expect(
      tester.widget<Text>(numerator('4')).style!.fontFamily,
      ForgeTypography.heroMetric(theme.textTheme).fontFamily,
    );
  });
}
