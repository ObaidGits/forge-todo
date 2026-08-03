import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/redesign/presentation/resolved_area_chip.dart';

/// Widget tests for the visible resolved-area chip (`UXR-CTX-005`).
///
/// **Validates: Requirements UXR-CTX-005**
class _RecordingChipIntents implements ResolvedAreaChipIntents {
  int edits = 0;

  @override
  void editRequested() => edits++;
}

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  bool highContrast = false,
}) {
  return tester.pumpWidget(
    MaterialApp(
      theme: ForgeTheme.light(highContrast: highContrast),
      home: Scaffold(
        body: MediaQuery(
          data: MediaQueryData(highContrast: highContrast),
          child: Align(child: child),
        ),
      ),
    ),
  );
}

void main() {
  group('ResolvedAreaChip rendering (UXR-CTX-005)', () {
    testWidgets('shows the resolved area name', (WidgetTester tester) async {
      await _pump(
        tester,
        ResolvedAreaChip(
          state: const ResolvedAreaChipViewState(areaName: 'Health'),
          intents: _RecordingChipIntents(),
        ),
      );

      expect(find.text('Health'), findsOneWidget);
    });

    testWidgets('an editable chip is a tappable button that emits edit', (
      WidgetTester tester,
    ) async {
      final _RecordingChipIntents intents = _RecordingChipIntents();
      await _pump(
        tester,
        ResolvedAreaChip(
          state: const ResolvedAreaChipViewState(areaName: 'Health'),
          intents: intents,
        ),
      );

      final SemanticsData data = tester
          .getSemantics(find.byType(ResolvedAreaChip))
          .getSemanticsData();
      expect(data.label, 'Health');
      expect(data.flagsCollection.isButton, isTrue);
      expect(data.hasAction(SemanticsAction.tap), isTrue);

      await tester.tap(find.text('Health'));
      expect(intents.edits, 1);
    });

    testWidgets('uses a provided accessible label when supplied', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        ResolvedAreaChip(
          state: const ResolvedAreaChipViewState(areaName: 'Health'),
          intents: _RecordingChipIntents(),
          semanticLabel: 'Life Area: Health, edit',
        ),
      );

      final SemanticsData data = tester
          .getSemantics(find.byType(ResolvedAreaChip))
          .getSemanticsData();
      expect(data.label, 'Life Area: Health, edit');
      expect(data.flagsCollection.isButton, isTrue);
      expect(data.hasAction(SemanticsAction.tap), isTrue);
    });

    testWidgets('a non-editable chip is read-only and does not emit edit', (
      WidgetTester tester,
    ) async {
      final _RecordingChipIntents intents = _RecordingChipIntents();
      await _pump(
        tester,
        ResolvedAreaChip(
          state: const ResolvedAreaChipViewState(
            areaName: 'Health',
            editable: false,
          ),
          intents: intents,
        ),
      );

      expect(find.byType(InkWell), findsNothing);
      await tester.tap(find.text('Health'));
      expect(intents.edits, 0);
    });

    testWidgets('renders the mandatory outline border in high contrast', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        ResolvedAreaChip(
          state: const ResolvedAreaChipViewState(areaName: 'Health'),
          intents: _RecordingChipIntents(),
        ),
        highContrast: true,
      );

      final Material material = tester.widget<Material>(
        find
            .descendant(
              of: find.byType(ResolvedAreaChip),
              matching: find.byType(Material),
            )
            .first,
      );
      final ShapeBorder? shape = material.shape;
      expect(shape, isA<RoundedRectangleBorder>());
      expect((shape! as RoundedRectangleBorder).side.width, greaterThan(0));
    });
  });
}
