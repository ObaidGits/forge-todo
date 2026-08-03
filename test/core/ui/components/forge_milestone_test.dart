import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/components/forge_milestone.dart';
import 'package:forge/core/ui/forge_motion.dart';
import 'package:forge/core/ui/forge_theme.dart';

/// Tests for the one-shot milestone moment (`UXR-MTF-003`, `UXR-TKN-007`).
///
/// **Validates: NFR-A11Y-001** — under reduced motion the milestone effect is
/// suppressed and replaced by a single 120 ms opacity change with a static
/// message; the number and label are always real, announced text.
void main() {
  const Duration hold = Duration(milliseconds: 100);

  Widget host({bool disableAnimations = false, bool highContrast = false}) =>
      MaterialApp(
        theme: ForgeTheme.light(highContrast: highContrast),
        home: Builder(
          builder: (BuildContext outer) => MediaQuery(
            data: MediaQuery.of(outer).copyWith(
              disableAnimations: disableAnimations,
              highContrast: highContrast,
            ),
            child: Scaffold(
              body: Builder(
                builder: (BuildContext context) => Center(
                  child: TextButton(
                    onPressed: () => ForgeMilestone.show(
                      context,
                      kind: ForgeMilestoneKind.deepFocusBlock,
                      value: '25:00',
                      label: 'Deep focus block complete',
                      hold: hold,
                    ),
                    child: const Text('finish'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

  double opacity(WidgetTester tester) => tester
      .widget<Opacity>(
        find.descendant(
          of: find.byType(ForgeMilestone),
          matching: find.byType(Opacity),
        ),
      )
      .opacity;

  double scale(WidgetTester tester) => tester
      .widget<Transform>(
        find.descendant(
          of: find.byType(ForgeMilestone),
          matching: find.byType(Transform),
        ),
      )
      .transform
      .storage[0];

  testWidgets('a milestone states the number and the label, then leaves', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(host());
    await tester.tap(find.text('finish'));
    await tester.pump();

    expect(find.byType(ForgeMilestone), findsOneWidget);
    expect(find.text('25:00'), findsOneWidget);
    expect(find.text('Deep focus block complete'), findsOneWidget);

    // One shot: it plays and removes itself without any dismissal action.
    await tester.pumpAndSettle();
    expect(find.byType(ForgeMilestone), findsNothing);
    expect(find.text('25:00'), findsNothing);
  });

  testWidgets('the moment pulses in over the milestone token and never blocks '
      'the surface underneath', (WidgetTester tester) async {
    await tester.pumpWidget(host());
    await tester.tap(find.text('finish'));
    await tester.pump();

    // Inert overlay: the celebration cannot swallow the next strike.
    expect(
      find.descendant(
        of: find.byType(ForgeMilestone),
        matching: find.byType(IgnorePointer),
      ),
      findsOneWidget,
    );

    // Half way through the 560 ms pulse the moment is still arriving: it has
    // neither reached full opacity nor its final size.
    await tester.pump(
      ForgeMotion.motionDuration(
            tester.element(find.byType(ForgeMilestone)),
            ForgeMotionToken.milestone,
          ) ~/
          2,
    );
    expect(opacity(tester), greaterThan(0.0));
    expect(opacity(tester), lessThan(1.0));
    expect(scale(tester), lessThan(1.0));

    await tester.pumpAndSettle();
  });

  testWidgets('reduced motion replaces the effect with a 120 ms opacity change '
      'and a static message (UXR-TKN-007)', (WidgetTester tester) async {
    await tester.pumpWidget(host(disableAnimations: true));
    await tester.tap(find.text('finish'));
    await tester.pump();

    // No movement at any point: the card never scales.
    expect(scale(tester), 1.0);

    // Mid-fade the opacity is changing over ForgeMotion.reducedOpacityFade.
    await tester.pump(ForgeMotion.reducedOpacityFade ~/ 2);
    expect(opacity(tester), greaterThan(0.0));
    expect(opacity(tester), lessThan(1.0));
    expect(scale(tester), 1.0);

    // By the end of the 120 ms change the message is fully shown and static.
    await tester.pump(ForgeMotion.reducedOpacityFade);
    expect(opacity(tester), 1.0);
    expect(scale(tester), 1.0);
    expect(find.text('25:00'), findsOneWidget);

    await tester.pumpAndSettle();
    expect(find.byType(ForgeMilestone), findsNothing);
  });

  testWidgets('the milestone is announced as text, not carried by motion', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    await tester.pumpWidget(host());
    await tester.tap(find.text('finish'));
    await tester.pump();

    expect(
      find.bySemanticsLabel('25:00 Deep focus block complete'),
      findsOneWidget,
    );

    await tester.pumpAndSettle();
    handle.dispose();
  });
}
