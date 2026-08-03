import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/components/filter_bar.dart';
import 'package:forge/core/ui/forge_theme.dart';

class _RecordingFilterIntents implements FilterBarIntents {
  final List<String> cleared = <String>[];
  int clearAllCalls = 0;
  final List<String> activated = <String>[];
  int dismissCalls = 0;

  @override
  void clearDimension(String id) => cleared.add(id);

  @override
  void clearAll() => clearAllCalls++;

  @override
  void dimensionActivated(String id) => activated.add(id);

  @override
  void panelDismissed() => dismissCalls++;
}

Future<void> _pump(WidgetTester tester, Widget child) {
  return tester.pumpWidget(
    MaterialApp(
      theme: ForgeTheme.light(),
      home: Scaffold(body: child),
    ),
  );
}

void main() {
  group('FilterBar states (UXR-CMP-004)', () {
    testWidgets('idle shows no chips and no clear-all', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        FilterBar(
          state: const FilterBarViewState(),
          intents: _RecordingFilterIntents(),
        ),
      );
      expect(find.byType(InputChip), findsNothing);
      expect(find.text('Clear all'), findsNothing);
    });

    testWidgets('active shows chips, summary and clear-all', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        FilterBar(
          state: const FilterBarViewState(
            kind: FilterBarKind.active,
            summary: '2 filters',
            dimensions: <FilterChipData>[
              FilterChipData(id: 'area', label: 'Area: Work'),
              FilterChipData(id: 'tag', label: 'Tag: urgent'),
            ],
          ),
          intents: _RecordingFilterIntents(),
        ),
      );
      expect(find.text('2 filters'), findsOneWidget);
      expect(find.byType(InputChip), findsNWidgets(2));
      expect(find.text('Clear all'), findsOneWidget);
    });

    testWidgets('invalid pairs an icon with a text message', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        FilterBar(
          state: const FilterBarViewState(
            kind: FilterBarKind.invalid,
            invalidMessage: 'Start date is after end date.',
          ),
          intents: _RecordingFilterIntents(),
        ),
      );
      expect(find.text('Start date is after end date.'), findsOneWidget);
      expect(find.byIcon(Icons.error_outline), findsOneWidget);
    });

    testWidgets('missing reference pairs an icon with a text message', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        FilterBar(
          state: const FilterBarViewState(
            kind: FilterBarKind.missingReference,
            missingReferenceMessage: 'A saved tag was removed.',
          ),
          intents: _RecordingFilterIntents(),
        ),
      );
      expect(find.text('A saved tag was removed.'), findsOneWidget);
      expect(find.byIcon(Icons.link_off_outlined), findsOneWidget);
    });
  });

  group('FilterBar intents and keyboard (UXR-CMP-001)', () {
    testWidgets('clear one, clear all, and activate emit intents', (
      WidgetTester tester,
    ) async {
      final _RecordingFilterIntents intents = _RecordingFilterIntents();
      await _pump(
        tester,
        FilterBar(
          state: const FilterBarViewState(
            kind: FilterBarKind.active,
            dimensions: <FilterChipData>[
              FilterChipData(id: 'area', label: 'Area: Work'),
            ],
          ),
          intents: intents,
        ),
      );

      await tester.tap(find.text('Area: Work'));
      await tester.pump();
      expect(intents.activated, <String>['area']);

      await tester.tap(find.byIcon(Icons.close));
      await tester.pump();
      expect(intents.cleared, <String>['area']);

      await tester.tap(find.text('Clear all'));
      await tester.pump();
      expect(intents.clearAllCalls, 1);
    });

    testWidgets('Escape closes the panel', (WidgetTester tester) async {
      final _RecordingFilterIntents intents = _RecordingFilterIntents();
      await _pump(
        tester,
        FilterBar(
          state: const FilterBarViewState(
            kind: FilterBarKind.active,
            dimensions: <FilterChipData>[
              FilterChipData(id: 'area', label: 'Area: Work'),
            ],
          ),
          intents: intents,
        ),
      );

      // Move focus into the bar (first focusable child), then press Escape so
      // it bubbles to the bar's shortcut handler.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(intents.dismissCalls, greaterThanOrEqualTo(1));
    });
  });
}
