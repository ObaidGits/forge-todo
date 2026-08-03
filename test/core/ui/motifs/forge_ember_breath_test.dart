import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/core/ui/motifs/forge_ember.dart';

/// Tests for the ember breath around a live element (`UXR-MTF-003`,
/// `UXR-SCR-007`, `UXR-TKN-007`).
///
/// **Validates: NFR-A11Y-001** (reduced motion / high contrast) and the stable
/// non-moving timer contract: the breath must change the glow only, never
/// layout.
void main() {
  Widget host({
    required bool breathing,
    required int phaseSeconds,
    bool highContrast = false,
    bool disableAnimations = false,
  }) => MaterialApp(
    theme: ForgeTheme.light(highContrast: highContrast),
    home: Builder(
      builder: (BuildContext context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          highContrast: highContrast,
          disableAnimations: disableAnimations,
        ),
        child: Scaffold(
          body: Center(
            child: ForgeEmberBreath(
              breathing: breathing,
              phaseSeconds: phaseSeconds,
              child: const SizedBox(
                key: ValueKey<String>('breath-child'),
                width: 200,
                height: 48,
              ),
            ),
          ),
        ),
      ),
    ),
  );

  List<BoxShadow> glow(WidgetTester tester) {
    for (final DecoratedBox box in tester.widgetList<DecoratedBox>(
      find.descendant(
        of: find.byType(ForgeEmberBreath),
        matching: find.byType(DecoratedBox),
      ),
    )) {
      final Decoration decoration = box.decoration;
      if (decoration is BoxDecoration &&
          (decoration.boxShadow?.isNotEmpty ?? false)) {
        return decoration.boxShadow!;
      }
    }
    return const <BoxShadow>[];
  }

  testWidgets('a running element glows and the glow follows the phase', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(host(breathing: true, phaseSeconds: 0));
    final List<BoxShadow> first = glow(tester);
    expect(first, hasLength(1));

    // The next cosmetic tick is a new breath sample; the glow eases toward it.
    await tester.pumpWidget(host(breathing: true, phaseSeconds: 1));
    await tester.pump(const Duration(milliseconds: 500));
    final List<BoxShadow> swelling = glow(tester);
    expect(swelling.single.blurRadius, greaterThan(first.single.blurRadius));
    expect(swelling.single.color.a, greaterThan(first.single.color.a));
  });

  testWidgets('the breath never moves the element it wraps (UXR-SCR-007)', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(host(breathing: true, phaseSeconds: 0));
    final Finder child = find.byKey(const ValueKey<String>('breath-child'));
    final Rect before = tester.getRect(child);

    await tester.pumpWidget(host(breathing: true, phaseSeconds: 1));
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.getRect(child), before);

    await tester.pumpWidget(host(breathing: true, phaseSeconds: 2));
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.getRect(child), before);
  });

  testWidgets('a paused element holds a static glow instead of pulsing', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(host(breathing: false, phaseSeconds: 0));
    await tester.pumpAndSettle();
    final List<BoxShadow> resting = glow(tester);
    expect(resting, hasLength(1));

    // A later phase changes nothing while paused.
    await tester.pumpWidget(host(breathing: false, phaseSeconds: 1));
    await tester.pumpAndSettle();
    expect(glow(tester).single.blurRadius, resting.single.blurRadius);
  });

  testWidgets('reduced motion keeps a static glow with no pulse', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      host(breathing: true, phaseSeconds: 0, disableAnimations: true),
    );
    await tester.pumpAndSettle();
    final List<BoxShadow> resting = glow(tester);
    expect(resting, hasLength(1));

    await tester.pumpWidget(
      host(breathing: true, phaseSeconds: 1, disableAnimations: true),
    );
    await tester.pumpAndSettle();
    expect(glow(tester).single.blurRadius, resting.single.blurRadius);
    expect(glow(tester).single.color, resting.single.color);
  });

  testWidgets('high contrast drops the soft glow entirely (UXR-MTF-005)', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      host(breathing: true, phaseSeconds: 1, highContrast: true),
    );
    await tester.pumpAndSettle();
    expect(glow(tester), isEmpty);
  });

  test('the breath samples one continuous cycle', () {
    // A full cycle returns to where it started, so successive samples never
    // jump: rest -> swell -> settle -> rest.
    expect(
      ForgeEmberBreath.intensityAt(0),
      closeTo(ForgeEmberBreath.restIntensity, 1e-9),
    );
    expect(
      ForgeEmberBreath.intensityAt(ForgeEmberBreath.breathCycle.inSeconds),
      closeTo(ForgeEmberBreath.intensityAt(0), 1e-9),
    );
    expect(
      ForgeEmberBreath.intensityAt(1),
      greaterThan(ForgeEmberBreath.intensityAt(0)),
    );
    expect(
      ForgeEmberBreath.intensityAt(2),
      lessThan(ForgeEmberBreath.intensityAt(0)),
    );
  });
}
