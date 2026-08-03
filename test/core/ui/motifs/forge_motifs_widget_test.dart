import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/motifs/motifs.dart';

void main() {
  Widget host({
    bool highContrast = false,
    bool disableAnimations = false,
    required Widget child,
  }) {
    return MaterialApp(
      theme: ForgeTheme.light(highContrast: highContrast),
      home: Builder(
        builder: (BuildContext context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            highContrast: highContrast,
            disableAnimations: disableAnimations,
          ),
          child: Scaffold(body: child),
        ),
      ),
    );
  }

  Iterable<Color?> coloredBoxColors(WidgetTester tester) => tester
      .widgetList<ColoredBox>(find.byType(ColoredBox))
      .map((ColoredBox box) => box.color);

  group('ForgeThreadline (UXR-MTF-001, UXR-MTF-005)', () {
    testWidgets('renders content and keeps its semantics', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        host(child: const ForgeThreadline(child: Text('Milestone A'))),
      );
      expect(find.text('Milestone A'), findsOneWidget);
    });

    testWidgets('decorative thread is hidden from semantics', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        host(child: const ForgeThreadline(child: Text('Milestone A'))),
      );
      // The thread visuals (node) live inside an ExcludeSemantics.
      expect(
        find.descendant(
          of: find.byType(ExcludeSemantics),
          matching: find.byType(AnimatedContainer),
        ),
        findsOneWidget,
      );
    });

    testWidgets('current node uses primary; non-current uses outlineVariant', (
      WidgetTester tester,
    ) async {
      final ColorScheme colors = ForgeTheme.light().colorScheme;

      await tester.pumpWidget(
        host(child: const ForgeThreadline(isCurrent: true, child: Text('C'))),
      );
      AnimatedContainer node = tester.widget<AnimatedContainer>(
        find.byType(AnimatedContainer),
      );
      expect((node.decoration! as BoxDecoration).color, colors.primary);

      await tester.pumpWidget(
        host(child: const ForgeThreadline(child: Text('N'))),
      );
      node = tester.widget<AnimatedContainer>(find.byType(AnimatedContainer));
      expect((node.decoration! as BoxDecoration).color, colors.outlineVariant);
    });

    testWidgets('high contrast strokes use onSurface', (
      WidgetTester tester,
    ) async {
      final ColorScheme hc = ForgeTheme.light(highContrast: true).colorScheme;
      await tester.pumpWidget(
        host(
          highContrast: true,
          child: const ForgeThreadline(
            isFirst: false,
            isLast: false,
            child: Text('C'),
          ),
        ),
      );
      // Connecting segments are onSurface in high contrast.
      expect(coloredBoxColors(tester), contains(hc.onSurface));
      final AnimatedContainer node = tester.widget<AnimatedContainer>(
        find.byType(AnimatedContainer),
      );
      expect((node.decoration! as BoxDecoration).color, hc.onSurface);
    });

    testWidgets('reduced motion removes node movement', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        host(
          disableAnimations: true,
          child: const ForgeThreadline(child: Text('C')),
        ),
      );
      final AnimatedContainer node = tester.widget<AnimatedContainer>(
        find.byType(AnimatedContainer),
      );
      expect(node.duration, Duration.zero);

      await tester.pumpWidget(
        host(child: const ForgeThreadline(child: Text('C'))),
      );
      final AnimatedContainer moving = tester.widget<AnimatedContainer>(
        find.byType(AnimatedContainer),
      );
      expect(moving.duration, ForgeDurations.content);
    });
  });

  group('ForgeHorizon (UXR-MTF-002, UXR-MTF-005)', () {
    testWidgets('renders the required label as visible text', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(host(child: ForgeHorizon(label: 'Now')));
      expect(find.text('Now'), findsOneWidget);
    });

    testWidgets('empty label is rejected', (WidgetTester tester) async {
      expect(() => ForgeHorizon(label: '   '), throwsAssertionError);
    });

    testWidgets('line + marker are decorative and hidden from semantics', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(host(child: ForgeHorizon(label: 'Now')));
      expect(
        find.descendant(
          of: find.byType(ExcludeSemantics),
          matching: find.byType(AnimatedAlign),
        ),
        findsOneWidget,
      );
    });

    testWidgets('marker uses primary, line uses outlineVariant normally', (
      WidgetTester tester,
    ) async {
      final ColorScheme colors = ForgeTheme.light().colorScheme;
      await tester.pumpWidget(host(child: ForgeHorizon(label: 'Now')));
      final Iterable<Color?> painted = coloredBoxColors(tester);
      expect(painted, contains(colors.primary));
      expect(painted, contains(colors.outlineVariant));
    });

    testWidgets('high contrast collapses line + marker to onSurface', (
      WidgetTester tester,
    ) async {
      final ColorScheme hc = ForgeTheme.light(highContrast: true).colorScheme;
      await tester.pumpWidget(
        host(highContrast: true, child: ForgeHorizon(label: 'Now')),
      );
      final Iterable<Color?> painted = coloredBoxColors(tester);
      expect(painted, contains(hc.onSurface));
      expect(painted, isNot(contains(hc.primary)));
    });

    testWidgets('reduced motion removes marker movement', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        host(disableAnimations: true, child: ForgeHorizon(label: 'Now')),
      );
      expect(
        tester.widget<AnimatedAlign>(find.byType(AnimatedAlign)).duration,
        Duration.zero,
      );

      await tester.pumpWidget(host(child: ForgeHorizon(label: 'Now')));
      expect(
        tester.widget<AnimatedAlign>(find.byType(AnimatedAlign)).duration,
        ForgeDurations.content,
      );
    });
  });

  group('ForgeEmberAccent / ForgeEmberScope (UXR-MTF-003)', () {
    testWidgets('resolves the ember accent pair for its builder', (
      WidgetTester tester,
    ) async {
      final ThemeData theme = ForgeTheme.light();
      final ForgeSemanticColors semantic = theme
          .extension<ForgeSemanticColors>()!;
      late Color background;
      late Color foreground;
      await tester.pumpWidget(
        host(
          child: ForgeEmberScope(
            child: ForgeEmberAccent(
              purpose: ForgeEmberPurpose.globalCapture,
              builder: (BuildContext context, Color bg, Color fg) {
                background = bg;
                foreground = fg;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      expect(background, semantic.ember);
      expect(foreground, semantic.onEmber);
    });

    testWidgets('a single dominant accent registers without asserting', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        host(
          child: ForgeEmberScope(
            child: ForgeEmberAccent(
              purpose: ForgeEmberPurpose.activeFocus,
              builder: (_, _, _) => const SizedBox.shrink(),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('two dominant accents in one viewport assert', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        host(
          child: ForgeEmberScope(
            child: Column(
              children: <Widget>[
                ForgeEmberAccent(
                  purpose: ForgeEmberPurpose.globalCapture,
                  builder: (_, _, _) => const SizedBox.shrink(),
                ),
                ForgeEmberAccent(
                  purpose: ForgeEmberPurpose.milestone,
                  builder: (_, _, _) => const SizedBox.shrink(),
                ),
              ],
            ),
          ),
        ),
      );
      expect(tester.takeException(), isA<AssertionError>());
    });

    testWidgets('non-dominant accents do not consume the budget', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        host(
          child: ForgeEmberScope(
            child: Column(
              children: <Widget>[
                ForgeEmberAccent(
                  purpose: ForgeEmberPurpose.globalCapture,
                  builder: (_, _, _) => const SizedBox.shrink(),
                ),
                ForgeEmberAccent(
                  purpose: ForgeEmberPurpose.activeFocus,
                  dominant: false,
                  builder: (_, _, _) => const SizedBox.shrink(),
                ),
              ],
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('ForgeLayeredClarity (UXR-MTF-004)', () {
    testWidgets('level 1 uses surfaceContainerLow with no shadow', (
      WidgetTester tester,
    ) async {
      final ColorScheme colors = ForgeTheme.light().colorScheme;
      await tester.pumpWidget(
        host(child: const ForgeLayeredClarity(child: Text('Group'))),
      );
      final DecoratedBox box = tester.widget<DecoratedBox>(
        find
            .descendant(
              of: find.byType(ForgeLayeredClarity),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      final BoxDecoration decoration = box.decoration as BoxDecoration;
      expect(decoration.color, colors.surfaceContainerLow);
      // Surface step, never a shadow (UXR-MTF-004).
      expect(decoration.boxShadow, anyOf(isNull, isEmpty));
    });

    testWidgets('nesting to level 2 is allowed', (WidgetTester tester) async {
      final ColorScheme colors = ForgeTheme.light().colorScheme;
      await tester.pumpWidget(
        host(
          child: const ForgeLayeredClarity(
            child: ForgeLayeredClarity(child: Text('Inner')),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      final Iterable<Color> surfaces = tester
          .widgetList<DecoratedBox>(
            find.descendant(
              of: find.byType(ForgeLayeredClarity),
              matching: find.byType(DecoratedBox),
            ),
          )
          .map((DecoratedBox b) => (b.decoration as BoxDecoration).color!);
      expect(surfaces, contains(colors.surfaceContainerLow));
      expect(surfaces, contains(colors.surfaceContainerHigh));
    });

    testWidgets('nesting beyond two levels asserts', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        host(
          child: const ForgeLayeredClarity(
            child: ForgeLayeredClarity(
              child: ForgeLayeredClarity(child: Text('Too deep')),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isA<AssertionError>());
    });

    testWidgets('optional border uses outlineVariant at 1 dp', (
      WidgetTester tester,
    ) async {
      final ColorScheme colors = ForgeTheme.light().colorScheme;
      await tester.pumpWidget(
        host(
          child: const ForgeLayeredClarity(
            showBorder: true,
            child: Text('Bordered'),
          ),
        ),
      );
      final DecoratedBox box = tester.widget<DecoratedBox>(
        find
            .descendant(
              of: find.byType(ForgeLayeredClarity),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      final Border border = (box.decoration as BoxDecoration).border! as Border;
      expect(border.top.color, colors.outlineVariant);
      expect(border.top.width, 1);
    });
  });
}
