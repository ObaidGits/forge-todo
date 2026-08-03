import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/forge_glow.dart';
import 'package:forge/core/ui/forge_surfaces.dart';
import 'package:forge/core/ui/forge_theme.dart';

/// Coverage for the metal surface (`A4`) and the ember glow (`A5`).
///
/// Both treatments are decoration with an accessibility policy attached, so the
/// asserts are about that policy: high contrast renders flat + outlined and
/// casts no glow, and the opt-in glow pulse is suppressed under reduced motion.
Widget _host({
  required Widget child,
  bool highContrast = false,
  bool disableAnimations = false,
}) => MaterialApp(
  theme: ForgeTheme.dark(highContrast: highContrast),
  home: MediaQuery(
    data: MediaQueryData(
      highContrast: highContrast,
      disableAnimations: disableAnimations,
    ),
    child: Scaffold(body: Center(child: child)),
  ),
);

void main() {
  testWidgets('metal surface paints a gradient + highlight normally', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host(
        child: const SizedBox(
          width: 200,
          height: 100,
          child: ForgeMetalSurface(child: Text('metal')),
        ),
      ),
    );
    final DecoratedBox box = tester.widget<DecoratedBox>(
      find.byType(DecoratedBox).first,
    );
    final ForgeMetalDecoration decoration =
        box.decoration as ForgeMetalDecoration;
    expect(decoration.isFlat, isFalse);
    expect(decoration.highlight, isNotNull);
    expect(decoration.outline, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('metal surface is flat + outlined in high contrast', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host(
        highContrast: true,
        child: const SizedBox(
          width: 200,
          height: 100,
          child: ForgeMetalSurface(child: Text('metal')),
        ),
      ),
    );
    final DecoratedBox box = tester.widget<DecoratedBox>(
      find.byType(DecoratedBox).first,
    );
    final ForgeMetalDecoration decoration =
        box.decoration as ForgeMetalDecoration;
    expect(decoration.isFlat, isTrue);
    expect(decoration.highlight, isNull);
    expect(decoration.outline, isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('glow paints shadows normally and none in high contrast', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host(child: const ForgeGlow(child: Icon(Icons.local_fire_department))),
    );
    final Iterable<DecoratedBox> boxes = tester.widgetList<DecoratedBox>(
      find.byType(DecoratedBox),
    );
    expect(
      boxes.any(
        (DecoratedBox b) =>
            b.decoration is BoxDecoration &&
            ((b.decoration as BoxDecoration).boxShadow?.isNotEmpty ?? false),
      ),
      isTrue,
    );

    await tester.pumpWidget(
      _host(
        highContrast: true,
        child: const ForgeGlow(child: Icon(Icons.local_fire_department)),
      ),
    );
    final Iterable<DecoratedBox> hcBoxes = tester.widgetList<DecoratedBox>(
      find.byType(DecoratedBox),
    );
    expect(
      hcBoxes.any(
        (DecoratedBox b) =>
            b.decoration is BoxDecoration &&
            ((b.decoration as BoxDecoration).boxShadow?.isNotEmpty ?? false),
      ),
      isFalse,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('pulse is suppressed under reduced motion', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host(
        disableAnimations: true,
        child: const ForgeGlow(
          pulse: true,
          intensity: ForgeGlowIntensity.dominant,
          shape: BoxShape.circle,
          child: SizedBox(width: 48, height: 48),
        ),
      ),
    );
    // A static glow settles; a running pulse would never settle.
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(
      _host(
        child: const ForgeGlow(
          pulse: true,
          intensity: ForgeGlowIntensity.dominant,
          shape: BoxShape.circle,
          child: SizedBox(width: 48, height: 48),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.hasRunningAnimations, isTrue);
  });
}
