import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/forge_typography.dart';
import 'package:forge/features/home/presentation/widgets/forge_hero.dart';
import 'package:forge/l10n/generated/app_localizations_en.dart';

import '../gallery/wcag_contrast.dart';

/// Tests for the hero metric's **structure** (`C12`).
///
/// **Validates: UXR-FND-007, NFR-A11Y-003, UXR-TKN-005, UXR-TKN-009,
/// UXR-MTF-003** — the metric is a numerator, a separator and a denominator as
/// three distinct elements rather than one localized sentence with a number in
/// the middle, so each can be styled independently with no string surgery. The
/// denominator is always visible, the zero-denominator case keeps its own honest
/// statement instead of rendering `0 / 0`, the whole metric announces one
/// localized sentence, and at 200% text scale the ratio wraps rather than being
/// shrunk to fit.
void main() {
  final AppLocalizationsEn l10n = AppLocalizationsEn();

  Widget host(
    ThemeData theme, {
    required int forged,
    required int planned,
    double textScale = 1,
  }) => MaterialApp(
    theme: theme,
    home: Builder(
      builder: (BuildContext context) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale)),
        child: Scaffold(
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
      ),
    ),
  );

  Finder numeralOfSize(String digits, double size) => find.byWidgetPredicate(
    (Widget widget) =>
        widget is Text &&
        widget.data == digits &&
        widget.style?.fontSize == size,
    description: 'numeral "$digits" at ${size}px',
  );

  Finder numerator(String digits) =>
      numeralOfSize(digits, ForgeHeroMetricTokens.numeratorSize);
  Finder denominator(String digits) =>
      numeralOfSize(digits, ForgeHeroMetricTokens.denominatorSize);
  final Finder separator = find.text(ForgeHeroMetricTokens.separatorGlyph);

  group('the metric is three distinct elements, not a sentence', () {
    testWidgets('numerator, separator and denominator each render separately', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(host(ForgeTheme.dark(), forged: 3, planned: 8));
      await tester.pumpAndSettle();

      // Three elements, each its own Text — nothing is picked out of a string.
      expect(numerator('3'), findsOneWidget);
      expect(denominator('8'), findsOneWidget);
      expect(separator, findsOneWidget);

      // And the localized copy beside them carries no numbers at all, so it can
      // be translated freely without the view ever needing to split it.
      expect(l10n.homeHeroMetricLabel, isNot(contains('3')));
      expect(l10n.homeHeroMetricLabel, isNot(contains('8')));
      expect(
        find.text(ForgeTypography.microLabelText(l10n.homeHeroMetricLabel)),
        findsOneWidget,
      );
    });

    testWidgets('each element carries its own independently resolved colour', (
      WidgetTester tester,
    ) async {
      final ThemeData theme = ForgeTheme.dark();
      await tester.pumpWidget(host(theme, forged: 3, planned: 8));
      await tester.pumpAndSettle();

      final Color numeratorColor = tester
          .widget<Text>(numerator('3'))
          .style!
          .color!;
      final Color separatorColor = tester.widget<Text>(separator).style!.color!;
      final Color denominatorColor = tester
          .widget<Text>(denominator('8'))
          .style!
          .color!;

      expect(
        denominatorColor,
        ForgeHeroMetricTokens.denominator(
          theme.colorScheme,
          theme.extension<ForgeSemanticColors>(),
          highContrast: false,
        ),
      );
      expect(
        separatorColor,
        ForgeHeroMetricTokens.separator(theme.colorScheme),
      );
      // Three genuinely different roles: the readable heat ramp, the quiet
      // variant foreground, and the ember accent.
      expect(numeratorColor, isNot(separatorColor));
      expect(denominatorColor, isNot(separatorColor));
      expect(denominatorColor, isNot(numeratorColor));
    });

    testWidgets('the denominator reads as context, not a second headline', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(host(ForgeTheme.dark(), forged: 3, planned: 8));
      await tester.pumpAndSettle();

      expect(
        ForgeHeroMetricTokens.denominatorSize,
        lessThan(ForgeHeroMetricTokens.numeratorSize),
      );
      expect(
        tester.getSize(denominator('8')).height,
        lessThan(tester.getSize(numerator('3')).height),
      );
    });
  });

  group('the denominator is always visible (UXR-FND-007)', () {
    for (final List<int> reading in <List<int>>[
      <int>[0, 1],
      <int>[0, 7],
      <int>[4, 4],
      <int>[9, 12],
    ]) {
      testWidgets(
        '${reading[0]} of ${reading[1]} still shows its denominator',
        (WidgetTester tester) async {
          await tester.pumpWidget(
            host(ForgeTheme.dark(), forged: reading[0], planned: reading[1]),
          );
          await tester.pumpAndSettle();

          expect(
            denominator('${reading[1]}'),
            findsOneWidget,
            reason:
                'the denominator can never be hidden to tidy the layout — it '
                'is what stops the numerator being read as an opaque score',
          );
          expect(separator, findsOneWidget);
        },
      );
    }

    testWidgets('a zero denominator keeps its own statement, never "0 / 0"', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(host(ForgeTheme.dark(), forged: 0, planned: 0));
      await tester.pumpAndSettle();

      // The honest statement replaces the separator and the denominator.
      expect(find.text(l10n.homeHeroNothingPlanned), findsOneWidget);
      expect(separator, findsNothing);
      expect(denominator('0'), findsNothing);
      // The forged count itself is still the hero numeral.
      expect(numerator('0'), findsOneWidget);
      // And "nothing on the anvil" stays a distinct statement from the label a
      // real reading carries.
      expect(l10n.homeHeroNothingPlanned, isNot(l10n.homeHeroMetricLabel));
      expect(
        find.text(ForgeTypography.microLabelText(l10n.homeHeroMetricLabel)),
        findsNothing,
      );
    });
  });

  group('the metric announces one localized sentence', () {
    testWidgets('a real reading announces "N of M forged today"', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(host(ForgeTheme.dark(), forged: 3, planned: 8));
      await tester.pumpAndSettle();

      expect(
        find.bySemanticsLabel(l10n.homeHeroMetricSemantics(3, 8)),
        findsOneWidget,
      );
      handle.dispose();
    });

    testWidgets('a zero denominator announces the honest statement', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(host(ForgeTheme.dark(), forged: 0, planned: 0));
      await tester.pumpAndSettle();

      expect(
        find.bySemanticsLabel(l10n.homeHeroNothingPlanned),
        findsOneWidget,
      );
      handle.dispose();
    });
  });

  group('the ember denominator is measured, not assumed', () {
    for (final MapEntry<String, ThemeData> variant in <String, ThemeData>{
      'dark': ForgeTheme.dark(),
      'light': ForgeTheme.light(),
      'dark high contrast': ForgeTheme.dark(highContrast: true),
      'light high contrast': ForgeTheme.light(highContrast: true),
    }.entries) {
      test('${variant.key}: the denominator clears WCAG AA on the canvas', () {
        final ThemeData theme = variant.value;
        final bool highContrast = variant.key.contains('high contrast');
        final Color color = ForgeHeroMetricTokens.denominator(
          theme.colorScheme,
          theme.extension<ForgeSemanticColors>(),
          highContrast: highContrast,
        );
        final double ratio = contrastRatio(color, theme.colorScheme.surface);
        expect(
          ratio,
          greaterThanOrEqualTo(wcagAaNormalText),
          reason:
              'the hero denominator measures ${ratio.toStringAsFixed(2)}:1 '
              'against the ${variant.key} canvas',
        );
        // High contrast renders no ember at all: the accent collapses to the
        // deterministic `onSurface` (`UXR-TKN-009`).
        if (highContrast) {
          expect(color, theme.colorScheme.onSurface);
        } else {
          expect(color, theme.extension<ForgeSemanticColors>()!.ember);
        }
      });
    }

    test('the separator stays quiet but legible', () {
      for (final ThemeData theme in <ThemeData>[
        ForgeTheme.dark(),
        ForgeTheme.light(),
      ]) {
        final double ratio = contrastRatio(
          ForgeHeroMetricTokens.separator(theme.colorScheme),
          theme.colorScheme.surface,
        );
        expect(ratio, greaterThanOrEqualTo(wcagAaNormalText));
      }
    });
  });

  testWidgets('200% text scale wraps the metric and never shrinks it '
      '(UXR-TKN-005)', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      host(ForgeTheme.dark(), forged: 12, planned: 34, textScale: 2),
    );
    await tester.pumpAndSettle();

    // Nothing overflows and nothing is scaled to fit.
    expect(tester.takeException(), isNull);
    expect(find.byType(FittedBox), findsNothing);

    // The ratio flowed onto a second run: the denominator sits below the
    // numerator rather than being squeezed beside it, and stays in bounds.
    final Rect numeratorRect = tester.getRect(numerator('12'));
    final Rect denominatorRect = tester.getRect(denominator('34'));
    expect(denominatorRect.top, greaterThan(numeratorRect.top));
    expect(denominatorRect.right, lessThanOrEqualTo(360));
  });

  testWidgets('the ratio stays on one line at normal scale, one element gap '
      'apart', (WidgetTester tester) async {
    await tester.pumpWidget(host(ForgeTheme.dark(), forged: 3, planned: 8));
    await tester.pumpAndSettle();

    final Rect numeratorRect = tester.getRect(numerator('3'));
    final Rect separatorRect = tester.getRect(separator);
    final Rect denominatorRect = tester.getRect(denominator('8'));

    // Same run, on a common bottom edge, `elementGap` between each element.
    expect(separatorRect.bottom, closeTo(numeratorRect.bottom, 1));
    expect(denominatorRect.bottom, closeTo(numeratorRect.bottom, 1));
    expect(
      separatorRect.left - numeratorRect.right,
      closeTo(ForgeHeroMetricTokens.elementGap, 0.5),
    );
    expect(
      denominatorRect.left - separatorRect.right,
      closeTo(ForgeHeroMetricTokens.elementGap, 0.5),
    );
  });
}
