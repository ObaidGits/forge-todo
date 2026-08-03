import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/core/ui/forge_typography.dart';

void main() {
  // UXR-TKN-005: exact role overrides (size / height / weight / tracking).
  // Each entry: role getter, size, lineHeight, weight, tracking.
  final List<_Expected> table = <_Expected>[
    // B1: heading tracking relaxed now that a real condensed display face is
    // bundled (the old values faked condensation out of a wide system font).
    _Expected((TextTheme t) => t.displayLarge, 44, 48, FontWeight.w800, -0.5),
    _Expected((TextTheme t) => t.headlineLarge, 36, 40, FontWeight.w800, -0.4),
    _Expected((TextTheme t) => t.headlineMedium, 30, 36, FontWeight.w800, -0.3),
    _Expected((TextTheme t) => t.headlineSmall, 24, 30, FontWeight.w700, -0.2),
    _Expected((TextTheme t) => t.titleLarge, 22, 28, FontWeight.w700, -0.1),
    _Expected((TextTheme t) => t.titleMedium, 16, 24, FontWeight.w600, 0.1),
    _Expected((TextTheme t) => t.titleSmall, 14, 20, FontWeight.w600, 0.1),
    _Expected((TextTheme t) => t.bodyLarge, 16, 24, FontWeight.w400, 0.2),
    _Expected((TextTheme t) => t.bodyMedium, 14, 20, FontWeight.w400, 0.2),
    _Expected((TextTheme t) => t.bodySmall, 12, 16, FontWeight.w400, 0.3),
    _Expected((TextTheme t) => t.labelLarge, 14, 20, FontWeight.w600, 0.1),
    _Expected((TextTheme t) => t.labelMedium, 12, 16, FontWeight.w700, 1.1),
    _Expected((TextTheme t) => t.labelSmall, 11, 16, FontWeight.w700, 1.4),
  ];

  test('theme text roles use the exact Foundry metric overrides', () {
    final TextTheme theme = ForgeTheme.light().textTheme;
    for (final _Expected e in table) {
      final TextStyle style = e.select(theme)!;
      expect(style.fontSize, e.size, reason: 'size for ${e.size}');
      expect(style.fontWeight, e.weight, reason: 'weight for ${e.size}');
      expect(style.letterSpacing, e.tracking, reason: 'tracking for ${e.size}');
      expect(
        style.height,
        closeTo(e.lineHeight / e.size, 1e-9),
        reason: 'height for ${e.size}',
      );
    }
  });

  test('body/label/small-title roles keep the platform font family', () {
    // UXR-TKN-005: reading text and UI chrome stay platform-managed — the
    // bundled display family is for headings/metrics only.
    final TextTheme base = ThemeData(useMaterial3: true).textTheme;
    final TextTheme applied = ForgeTypography.apply(base);

    final Map<String, (TextStyle?, TextStyle?)> platformRoles =
        <String, (TextStyle?, TextStyle?)>{
          'titleMedium': (base.titleMedium, applied.titleMedium),
          'titleSmall': (base.titleSmall, applied.titleSmall),
          'bodyLarge': (base.bodyLarge, applied.bodyLarge),
          'bodyMedium': (base.bodyMedium, applied.bodyMedium),
          'bodySmall': (base.bodySmall, applied.bodySmall),
          'labelLarge': (base.labelLarge, applied.labelLarge),
          'labelMedium': (base.labelMedium, applied.labelMedium),
          'labelSmall': (base.labelSmall, applied.labelSmall),
        };

    platformRoles.forEach((String role, (TextStyle?, TextStyle?) styles) {
      final TextStyle expected = styles.$1!;
      final TextStyle actual = styles.$2!;
      expect(actual.fontFamily, expected.fontFamily, reason: role);
      expect(
        actual.fontFamily,
        isNot(ForgeTypography.displayFamily),
        reason: role,
      );
      expect(
        actual.fontFamilyFallback,
        expected.fontFamilyFallback,
        reason: role,
      );
    });
  });

  test('display/headline/titleLarge roles use the bundled display family', () {
    // B1: the display family is bundled for headings/metrics, and every such
    // role declares a fallback chain so a missing asset still renders text.
    final TextTheme base = ThemeData(useMaterial3: true).textTheme;
    final TextTheme applied = ForgeTypography.apply(base);

    final Map<String, TextStyle?> displayRoles = <String, TextStyle?>{
      'displayLarge': applied.displayLarge,
      'displayMedium': applied.displayMedium,
      'displaySmall': applied.displaySmall,
      'headlineLarge': applied.headlineLarge,
      'headlineMedium': applied.headlineMedium,
      'headlineSmall': applied.headlineSmall,
      'titleLarge': applied.titleLarge,
    };

    displayRoles.forEach((String role, TextStyle? style) {
      expect(style!.fontFamily, ForgeTypography.displayFamily, reason: role);
      expect(style.fontFamilyFallback, isNotNull, reason: role);
      expect(style.fontFamilyFallback, isNotEmpty, reason: role);
      expect(
        style.fontFamilyFallback,
        isNot(contains(ForgeTypography.displayFamily)),
        reason: role,
      );
    });
  });

  test('heroMetric uses the display family and tabular figures', () {
    final TextTheme theme = ForgeTheme.light().textTheme;
    final TextStyle metric = ForgeTypography.heroMetric(theme);
    expect(metric.fontFamily, ForgeTypography.displayFamily);
    expect(metric.fontFamilyFallback, isNotEmpty);
    expect(metric.fontFeatures, contains(const FontFeature.tabularFigures()));
    expect(metric.letterSpacing, -0.5);
  });

  test('asTabular enables tabular figures and keeps existing features', () {
    // UXR-TKN-005: timers/tables use tabular/monospaced digits.
    const TextStyle plain = TextStyle(fontSize: 14);
    final TextStyle tabular = ForgeTypography.asTabular(plain);
    expect(tabular.fontFeatures, contains(const FontFeature.tabularFigures()));

    const TextStyle withFeature = TextStyle(
      fontFeatures: <FontFeature>[FontFeature.enable('smcp')],
    );
    final TextStyle merged = ForgeTypography.asTabular(withFeature);
    expect(merged.fontFeatures, contains(const FontFeature.enable('smcp')));
    expect(merged.fontFeatures, contains(const FontFeature.tabularFigures()));
  });

  testWidgets('core labels wrap at 200% text scale and are not scaled down', (
    WidgetTester tester,
  ) async {
    // UXR-TKN-005: labels wrap/reflow at 200% and never use FittedBox.
    Future<double> heightAt(TextScaler scaler) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ForgeTheme.light(),
          home: MediaQuery(
            data: MediaQueryData(textScaler: scaler),
            child: const Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 120,
                  child: Text('A reasonably long core label that must wrap'),
                ),
              ),
            ),
          ),
        ),
      );
      return tester
          .getSize(find.text('A reasonably long core label that must wrap'))
          .height;
    }

    final double single = await heightAt(const TextScaler.linear(1));
    final double doubled = await heightAt(const TextScaler.linear(2));

    // No FittedBox is used to conceal overflow, and the label reflows taller at
    // 200% instead of being scaled down to a fixed height.
    expect(find.byType(FittedBox), findsNothing);
    expect(doubled, greaterThan(single));
  });
}

class _Expected {
  _Expected(
    this.select,
    this.size,
    this.lineHeight,
    this.weight,
    this.tracking,
  );
  final TextStyle? Function(TextTheme) select;
  final double size;
  final double lineHeight;
  final FontWeight weight;
  final double tracking;
}
