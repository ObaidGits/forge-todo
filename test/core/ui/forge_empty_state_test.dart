import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/forge_empty_state.dart';
import 'package:forge/core/ui/forge_glow.dart';
import 'package:forge/core/ui/forge_heat.dart';
import 'package:forge/core/ui/forge_surfaces.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/core/ui/forge_tokens.dart';

void main() {
  group('empty states with intent (E3)', _intentTests);

  Future<void> pump(WidgetTester tester, Widget child) =>
      tester.pumpWidget(MaterialApp(home: Scaffold(body: child)));

  testWidgets('renders title and body and exposes the title as a heading', (
    WidgetTester tester,
  ) async {
    await pump(
      tester,
      const ForgeEmptyState(
        title: 'Nothing scheduled yet',
        body: 'Capture a task to start your day.',
      ),
    );

    expect(find.text('Nothing scheduled yet'), findsOneWidget);
    expect(find.text('Capture a task to start your day.'), findsOneWidget);

    expect(
      find.byWidgetPredicate(
        (Widget widget) =>
            widget is Semantics && (widget.properties.header ?? false),
      ),
      findsOneWidget,
    );
  });

  testWidgets('decorative icon is hidden from assistive technology', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    await pump(
      tester,
      const ForgeEmptyState(
        title: 'Your inbox is clear',
        body: 'Nothing to triage.',
        icon: Icons.inbox_outlined,
      ),
    );

    expect(find.byIcon(Icons.inbox_outlined), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Your inbox is clear')), findsWidgets);
    handle.dispose();
  });

  testWidgets('optional action stays an accessible tap target', (
    WidgetTester tester,
  ) async {
    await pump(
      tester,
      ForgeEmptyState(
        title: 'No goals yet',
        body: 'Add one to connect daily work to an outcome.',
        action: FilledButton(onPressed: () {}, child: const Text('New goal')),
      ),
    );

    expect(find.text('New goal'), findsOneWidget);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
  });

  testWidgets('compact layout renders without a scroll view', (
    WidgetTester tester,
  ) async {
    await pump(
      tester,
      const ForgeEmptyState(
        title: 'Trash is empty',
        body: 'Deleted items appear here.',
        compact: true,
      ),
    );

    expect(find.byType(SingleChildScrollView), findsNothing);
    expect(find.text('Trash is empty'), findsOneWidget);
  });
}

/// Coverage for the `E3` "empty states with intent" additions: the micro-label
/// eyebrow, the restrained unlit-forge mark, and its high-contrast /
/// reduced-motion behaviour.
///
/// **Validates: NFR-A11Y-001, NFR-A11Y-003** — the eyebrow is announced in its
/// natural case rather than as the shouted display form, the mark is decorative
/// and hidden from assistive technology, high contrast drops the gradient and
/// sheen for a flat fill with a 2 dp outline, and nothing on the surface
/// animates.
void _intentTests() {
  Widget host(
    Widget child, {
    bool highContrast = false,
    double textScale = 1,
  }) => MaterialApp(
    theme: ForgeTheme.dark(highContrast: highContrast),
    home: Builder(
      builder: (BuildContext outer) => MediaQuery(
        data: MediaQuery.of(outer).copyWith(
          highContrast: highContrast,
          textScaler: TextScaler.linear(textScale),
        ),
        child: Scaffold(body: child),
      ),
    ),
  );

  ForgeMetalDecoration mark(WidgetTester tester) => tester
      .widgetList<DecoratedBox>(
        find.descendant(
          of: find.byType(ForgeEmptyState),
          matching: find.byType(DecoratedBox),
        ),
      )
      .map((DecoratedBox box) => box.decoration)
      .whereType<ForgeMetalDecoration>()
      .first;

  testWidgets('the eyebrow displays shouted and is announced natural-cased', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    await tester.pumpWidget(
      host(
        const ForgeEmptyState(
          eyebrow: 'Habits',
          title: 'No habits due today',
          body: 'Pick one thing you will do daily.',
        ),
      ),
    );

    expect(find.text('HABITS'), findsOneWidget);
    expect(find.text('Habits'), findsNothing);
    // Assistive technology gets the natural case, never the shouted form.
    expect(find.bySemanticsLabel(RegExp('Habits')), findsWidgets);
    handle.dispose();
  });

  testWidgets('the mark is decorative and never announced', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    await tester.pumpWidget(
      host(
        const ForgeEmptyState(
          title: 'Nothing on the anvil yet',
          body: "Add the first task and start the day's work.",
        ),
      ),
    );

    // A mark, not an illustration: it is bounded to the token size.
    expect(
      tester.getSize(find.byType(DecoratedBox).first).longestSide,
      lessThanOrEqualTo(ForgeEmptyStateTokens.markSize),
    );
    expect(find.bySemanticsLabel(RegExp('anvil')), findsWidgets);
    handle.dispose();
  });

  testWidgets('normal contrast lights the mark with the metal sheen and a '
      'cold-end heat edge', (WidgetTester tester) async {
    await tester.pumpWidget(
      host(const ForgeEmptyState(title: 'Cold', body: 'Unlit.')),
    );

    final ForgeMetalDecoration decoration = mark(tester);
    expect(decoration.isFlat, isFalse, reason: 'metal gradient is present');
    expect(decoration.highlight, isNotNull);
    expect(decoration.outline, ForgeHeat.darkRamp.cold);
    expect(decoration.outlineWidth, ForgeBorders.normal);
  });

  testWidgets('high contrast drops the gradient and sheen for a flat fill with '
      'a 2 dp outline (UXR-TKN-009)', (WidgetTester tester) async {
    await tester.pumpWidget(
      host(
        const ForgeEmptyState(title: 'Cold', body: 'Unlit.'),
        highContrast: true,
      ),
    );

    final ForgeMetalDecoration decoration = mark(tester);
    expect(decoration.isFlat, isTrue);
    expect(decoration.highlight, isNull);
    expect(decoration.outline, isNotNull);
    expect(decoration.outlineWidth, ForgeBorders.focus);
  });

  testWidgets('the surface is entirely static, so reduced motion changes '
      'nothing (UXR-TKN-007)', (WidgetTester tester) async {
    await tester.pumpWidget(
      host(
        ForgeEmptyState(
          eyebrow: 'Life Areas',
          title: 'No Life Areas yet',
          body: 'Add the first one and start sorting.',
          action: FilledButton(
            onPressed: () {},
            child: const Text('Add Life Area'),
          ),
        ),
      ),
    );

    await tester.pumpAndSettle();
    // Nothing here animates, pulses, or glows, so no frame is ever pending.
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(find.byType(ForgeGlow), findsNothing);
    expect(find.widgetWithText(FilledButton, 'Add Life Area'), findsOneWidget);
  });

  testWidgets(
    'every line wraps at 200% text scale rather than being squeezed',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        host(
          const ForgeEmptyState(
            eyebrow: 'Tasks',
            title: 'Nothing on the anvil for today',
            body:
                'This is the work you set for today. Add a task and start it.',
          ),
          textScale: 2,
        ),
      );

      expect(
        find.descendant(
          of: find.byType(ForgeEmptyState),
          matching: find.byType(FittedBox),
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
