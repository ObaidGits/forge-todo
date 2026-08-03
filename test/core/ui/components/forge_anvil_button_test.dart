import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/components/forge_anvil_button.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_glow.dart';
import 'package:forge/core/ui/forge_surfaces.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/core/ui/forge_tokens.dart';

/// Tests for the Anvil button — Forge's struck primary action (`E4`,
/// `UXR-CAP-001`, `UXR-TKN-008`, `UXR-TKN-009`, `UXR-TKN-007`).
///
/// **Validates: NFR-A11Y-001, NFR-A11Y-002, NFR-A11Y-003** — a real semantics
/// label and tooltip, a ≥48 dp touch target, no strike animation under reduced
/// motion, no halo under high contrast (flat fill + 2 dp outline), the standard
/// focus ring on keyboard focus, and ≥4.5:1 glyph contrast against the ember
/// fill on both canvases.
void main() {
  Widget host({
    VoidCallback? onPressed,
    bool disableAnimations = false,
    bool highContrast = false,
    bool dark = true,
    double textScale = 1.0,
  }) => MaterialApp(
    theme: dark
        ? ForgeTheme.dark(highContrast: highContrast)
        : ForgeTheme.light(highContrast: highContrast),
    home: Builder(
      builder: (BuildContext outer) => MediaQuery(
        data: MediaQuery.of(outer).copyWith(
          disableAnimations: disableAnimations,
          highContrast: highContrast,
          textScaler: TextScaler.linear(textScale),
        ),
        child: Scaffold(
          body: Center(
            child: ForgeAnvilButton(
              onPressed: onPressed ?? () {},
              label: 'Quick capture',
              child: const Icon(Icons.add),
            ),
          ),
        ),
      ),
    ),
  );

  AnimatedScale strike(WidgetTester tester) => tester.widget<AnimatedScale>(
    find.descendant(
      of: find.byType(ForgeAnvilButton),
      matching: find.byType(AnimatedScale),
    ),
  );

  ForgeGlow halo(WidgetTester tester) => tester.widget<ForgeGlow>(
    find.descendant(
      of: find.byType(ForgeAnvilButton),
      matching: find.byType(ForgeGlow),
    ),
  );

  ForgeMetalDecoration edge(WidgetTester tester) => tester
      .widgetList<DecoratedBox>(
        find.descendant(
          of: find.byType(ForgeAnvilButton),
          matching: find.byType(DecoratedBox),
        ),
      )
      .map((DecoratedBox box) => box.decoration)
      .whereType<ForgeMetalDecoration>()
      .first;

  testWidgets('renders a real semantics label and a tooltip', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    await tester.pumpWidget(host());

    expect(find.bySemanticsLabel('Quick capture'), findsOneWidget);

    // The glyph carries no meaning of its own.
    expect(
      find.ancestor(
        of: find.byIcon(Icons.add),
        matching: find.byType(ExcludeSemantics),
      ),
      findsOneWidget,
    );

    // A real tooltip, distinct from the semantics label so it is not announced
    // twice.
    final Tooltip tooltip = tester.widget<Tooltip>(
      find.descendant(
        of: find.byType(ForgeAnvilButton),
        matching: find.byType(Tooltip),
      ),
    );
    expect(tooltip.message, 'Quick capture');
    expect(tooltip.excludeFromSemantics, isTrue);
    handle.dispose();
  });

  testWidgets('invokes its action once per strike', (
    WidgetTester tester,
  ) async {
    int strikes = 0;
    await tester.pumpWidget(host(onPressed: () => strikes++));

    await tester.tap(find.byType(ForgeAnvilButton));
    await tester.pumpAndSettle();

    expect(strikes, 1);
  });

  testWidgets('meets the 48 dp minimum touch target (NFR-A11Y-002)', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(host());

    final Size size = tester.getSize(find.byType(ForgeAnvilButton));
    expect(
      size.width,
      greaterThanOrEqualTo(ForgeSizes.minimumInteractiveDimension),
    );
    expect(
      size.height,
      greaterThanOrEqualTo(ForgeSizes.minimumInteractiveDimension),
    );
    // Default is the 56 dp capture token size.
    expect(size.width, ForgeCaptureTokens.size);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
  });

  testWidgets('a requested size below the floor is raised to 48 dp', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ForgeTheme.dark(),
        home: Scaffold(
          body: Center(
            child: ForgeAnvilButton(
              onPressed: () {},
              label: 'Strike',
              size: ForgeSpacing.lg,
              child: const Icon(Icons.add),
            ),
          ),
        ),
      ),
    );

    expect(
      tester.getSize(find.byType(ForgeAnvilButton)),
      const Size(
        ForgeSizes.minimumInteractiveDimension,
        ForgeSizes.minimumInteractiveDimension,
      ),
    );
  });

  testWidgets('a press reads as a strike: scale down, then a heat bloom', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(host());
    expect(strike(tester).scale, 1.0);
    expect(halo(tester).intensity, ForgeGlowIntensity.subtle);

    final TestGesture gesture = await tester.startGesture(
      tester.getCenter(find.byType(ForgeAnvilButton)),
    );
    await tester.pump(kPressTimeout);

    expect(strike(tester).scale, ForgeAnvilTokens.struckScale);
    expect(halo(tester).intensity, ForgeGlowIntensity.dominant);

    await gesture.up();
    await tester.pump();
    // The block springs back immediately; the heat lingers for a beat.
    expect(strike(tester).scale, 1.0);
    expect(halo(tester).intensity, ForgeGlowIntensity.dominant);

    await tester.pumpAndSettle();
    expect(halo(tester).intensity, ForgeGlowIntensity.subtle);
  });

  testWidgets('reduced motion removes the scale and the bloom entirely '
      '(UXR-TKN-007)', (WidgetTester tester) async {
    await tester.pumpWidget(host(disableAnimations: true));

    final TestGesture gesture = await tester.startGesture(
      tester.getCenter(find.byType(ForgeAnvilButton)),
    );
    await tester.pump(kPressTimeout);

    // Instant state change only: the block never moves and never blooms.
    expect(strike(tester).scale, 1.0);
    expect(halo(tester).intensity, ForgeGlowIntensity.subtle);

    await gesture.up();
    await tester.pumpAndSettle();

    expect(strike(tester).scale, 1.0);
    expect(halo(tester).intensity, ForgeGlowIntensity.subtle);
  });

  testWidgets('high contrast drops the halo and uses a flat fill with a 2 dp '
      'outline (UXR-TKN-009)', (WidgetTester tester) async {
    await tester.pumpWidget(host(highContrast: true));

    expect(halo(tester).enabled, isFalse);

    final ForgeMetalDecoration decoration = edge(tester);
    expect(decoration.isFlat, isTrue);
    expect(decoration.highlight, isNull, reason: 'no sheen in high contrast');
    expect(decoration.outline, isNotNull);
    expect(decoration.outlineWidth, ForgeBorders.focus);
  });

  testWidgets('the halo is on and the struck edge is lit in normal contrast', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(host());

    expect(halo(tester).enabled, isTrue);
    final ForgeMetalDecoration decoration = edge(tester);
    expect(decoration.highlight, isNotNull);
    expect(decoration.outline, isNull);
  });

  testWidgets('keyboard focus draws the standard focus ring without changing '
      'the layout', (WidgetTester tester) async {
    await tester.pumpWidget(host());
    final Size resting = tester.getSize(find.byType(ForgeAnvilButton));

    Finder ring() => find.byWidgetPredicate((Widget widget) {
      if (widget is! DecoratedBox) {
        return false;
      }
      final Decoration decoration = widget.decoration;
      return decoration is BoxDecoration &&
          decoration.border is Border &&
          (decoration.border! as Border).top.width == ForgeBorders.focus;
    });

    expect(ring(), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();

    expect(ring(), findsOneWidget);
    final ForgeSemanticColors semantic = Theme.of(
      tester.element(find.byType(ForgeAnvilButton)),
    ).extension<ForgeSemanticColors>()!;
    final BoxDecoration decoration =
        tester.widget<DecoratedBox>(ring()).decoration as BoxDecoration;
    expect((decoration.border! as Border).top.color, semantic.focusRing);

    // The ring paints outside the block, so focus never resizes the button.
    expect(tester.getSize(find.byType(ForgeAnvilButton)), resting);
  });

  testWidgets('a disabled block offers no halo and no action', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ForgeTheme.dark(),
        home: const Scaffold(
          body: Center(
            child: ForgeAnvilButton(
              onPressed: null,
              label: 'Quick capture',
              child: Icon(Icons.add),
            ),
          ),
        ),
      ),
    );

    expect(halo(tester).enabled, isFalse);
    await tester.tap(find.byType(ForgeAnvilButton));
    await tester.pumpAndSettle();
    expect(strike(tester).scale, 1.0);
  });

  testWidgets('the label wraps rather than shrinking at 200% text scale', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(host(textScale: 2));

    // The block carries a glyph only, so no text is scaled down to fit.
    expect(
      find.descendant(
        of: find.byType(ForgeAnvilButton),
        matching: find.byType(FittedBox),
      ),
      findsNothing,
    );
    expect(
      tester.getSize(find.byType(ForgeAnvilButton)),
      const Size(ForgeCaptureTokens.size, ForgeCaptureTokens.size),
    );
  });

  group('glyph contrast against the ember fill (NFR-A11Y-003)', () {
    for (final (String name, ThemeData theme) in <(String, ThemeData)>[
      ('dark', ForgeTheme.dark()),
      ('light', ForgeTheme.light()),
      ('dark high contrast', ForgeTheme.dark(highContrast: true)),
      ('light high contrast', ForgeTheme.light(highContrast: true)),
    ]) {
      test('$name resolves at least 4.5:1', () {
        for (final bool highContrast in <bool>[false, true]) {
          final ForgeCaptureColors palette = ForgeCaptureTokens.colors(
            theme.colorScheme,
            theme.extension<ForgeSemanticColors>()!,
            highContrast: highContrast,
          );
          expect(
            _contrastRatio(palette.foreground, palette.background),
            greaterThanOrEqualTo(4.5),
            reason:
                'the Anvil fill is flat, so the glyph contrast is exactly the '
                'token pair ratio ($name, highContrast: $highContrast)',
          );
        }
      });
    }
  });
}

/// WCAG 2.1 relative-luminance contrast ratio: `(Ll + 0.05) / (Ld + 0.05)`.
double _contrastRatio(Color a, Color b) {
  final double la = a.computeLuminance();
  final double lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}
