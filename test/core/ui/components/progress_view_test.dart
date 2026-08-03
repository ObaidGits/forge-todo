import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/components/progress_view.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_theme.dart';

class _RecordingProgressIntents implements ProgressViewIntents {
  int details = 0;

  @override
  void detailRequested() => details++;
}

Future<void> _pump(WidgetTester tester, Widget child) {
  return tester.pumpWidget(
    MaterialApp(
      theme: ForgeTheme.light(),
      home: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );
}

void main() {
  group('ProgressView states (UXR-CMP-004, UXR-FND-007)', () {
    testWidgets(
      'determinate shows ring plus text/table alternative and facts',
      (WidgetTester tester) async {
        await _pump(
          tester,
          ProgressView(
            state: const ProgressViewState(
              label: 'Weekly tasks',
              value: 0.6,
              numerator: 6,
              denominator: 10,
              valueLabel: '60%',
              rangeLabel: 'This week (Mon–Sun)',
              filtersLabel: 'Area: Work',
              formulaLabel: 'completed / scheduled',
              exclusionsLabel: 'Excludes archived',
              noDataLabel: 'Shows — when nothing is scheduled',
              detailLabel: 'How is this calculated?',
              tableRows: <ProgressTableRow>[
                ProgressTableRow(label: 'Completed', value: '6'),
                ProgressTableRow(label: 'Scheduled', value: '10'),
              ],
            ),
            intents: _RecordingProgressIntents(),
          ),
        );

        // The forge gauge is rendered with the reading in its middle.
        expect(find.byType(ForgeHeatGauge), findsOneWidget);
        expect(
          tester.widget<ForgeHeatGauge>(find.byType(ForgeHeatGauge)).value,
          0.6,
        );
        expect(find.text('60%'), findsOneWidget);
        // Explainable-metric facts (UXR-FND-007).
        expect(find.text('6 of 10'), findsOneWidget);
        expect(find.text('This week (Mon–Sun)'), findsOneWidget);
        expect(find.text('Area: Work'), findsOneWidget);
        expect(find.text('completed / scheduled'), findsOneWidget);
        expect(find.text('Excludes archived'), findsOneWidget);
        // Table alternative to the chart.
        expect(find.byType(Table), findsOneWidget);
        expect(find.text('Completed'), findsOneWidget);
      },
    );

    testWidgets('no-data pairs an icon with a message', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        ProgressView(
          state: const ProgressViewState(
            label: 'Focus minutes',
            kind: ProgressViewKind.noData,
            noDataLabel: 'No sessions yet',
          ),
          intents: _RecordingProgressIntents(),
        ),
      );
      expect(find.text('No sessions yet'), findsWidgets);
      expect(find.byIcon(Icons.data_usage_outlined), findsOneWidget);

      // The gauge stays cold/empty and never fabricates a 0% reading
      // (UXR-FND-007).
      final ForgeHeatGauge gauge = tester.widget<ForgeHeatGauge>(
        find.byType(ForgeHeatGauge),
      );
      expect(gauge.value, isNull);
      expect(find.text(ForgeGaugeTokens.emptyGlyph), findsOneWidget);
      expect(find.text('0%'), findsNothing);
    });

    testWidgets('not-computable shows a message', (WidgetTester tester) async {
      await _pump(
        tester,
        ProgressView(
          state: const ProgressViewState(
            label: 'Goal progress',
            kind: ProgressViewKind.notComputable,
          ),
          intents: _RecordingProgressIntents(),
        ),
      );
      expect(find.text('Not computable'), findsWidgets);
      expect(find.byIcon(Icons.help_outline), findsOneWidget);
      expect(
        tester.widget<ForgeHeatGauge>(find.byType(ForgeHeatGauge)).value,
        isNull,
      );
    });
  });

  group('ProgressView semantics + detail (UXR-CMP-001, UXR-FND-007)', () {
    testWidgets('exposes a value string and a reachable detail', (
      WidgetTester tester,
    ) async {
      final _RecordingProgressIntents intents = _RecordingProgressIntents();
      await _pump(
        tester,
        ProgressView(
          state: const ProgressViewState(
            label: 'Weekly tasks',
            value: 0.6,
            numerator: 6,
            denominator: 10,
            valueLabel: '60%',
            detailLabel: 'Details',
          ),
          intents: intents,
        ),
      );

      final bool hasValue = tester
          .widgetList<Semantics>(find.byType(Semantics))
          .any((Semantics s) => s.properties.value == '6 of 10');
      expect(hasValue, isTrue);

      await tester.tap(find.text('Details'));
      await tester.pump();
      expect(intents.details, 1);
    });

    test('Today ring cap constant is four', () {
      expect(maxRingsOnToday, 4);
    });
  });
}
