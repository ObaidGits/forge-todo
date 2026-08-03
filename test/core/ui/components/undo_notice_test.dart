import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/components/undo_notice.dart';
import 'package:forge/core/ui/forge_theme.dart';

class _RecordingUndoIntents implements UndoNoticeIntents {
  int undo = 0;
  int open = 0;

  @override
  void undoRequested() => undo++;

  @override
  void openRequested() => open++;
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

Semantics? _liveRegionWith(WidgetTester tester, Pattern label) {
  for (final Semantics s in tester.widgetList<Semantics>(
    find.byType(Semantics),
  )) {
    final String? l = s.properties.label;
    if ((s.properties.liveRegion ?? false) && l != null && l.contains(label)) {
      return s;
    }
  }
  return null;
}

void main() {
  group('UndoNotice anatomy (UXR-CMP-003, UXR-TKN-008)', () {
    testWidgets('shows the summary with Undo first and Open second', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        UndoNotice(
          state: const UndoNoticeState(
            phase: UndoNoticePhase.visible,
            actionSummary: 'Task created',
            undoLabel: 'Undo',
            openLabel: 'Open',
          ),
          intents: _RecordingUndoIntents(),
        ),
      );

      expect(find.text('Task created'), findsOneWidget);
      final Offset undo = tester.getCenter(find.text('Undo'));
      final Offset open = tester.getCenter(find.text('Open'));
      // Undo is first (left of) Open.
      expect(undo.dx, lessThan(open.dx));
    });
  });

  group('UndoNotice intents (UXR-CMP-001, UXR-SAFE-001)', () {
    testWidgets('Undo and Open emit their typed intents', (
      WidgetTester tester,
    ) async {
      final _RecordingUndoIntents intents = _RecordingUndoIntents();
      await _pump(
        tester,
        UndoNotice(
          state: const UndoNoticeState(
            phase: UndoNoticePhase.visible,
            actionSummary: 'Task created',
            undoLabel: 'Undo',
            openLabel: 'Open',
          ),
          intents: intents,
        ),
      );

      await tester.tap(find.text('Undo'));
      await tester.tap(find.text('Open'));
      expect(intents.undo, 1);
      expect(intents.open, 1);
    });

    testWidgets('acting phase disables both actions', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        UndoNotice(
          state: const UndoNoticeState(
            phase: UndoNoticePhase.acting,
            actionSummary: 'Task created',
            undoLabel: 'Undo',
            openLabel: 'Open',
          ),
          intents: _RecordingUndoIntents(),
        ),
      );

      for (final TextButton button in tester.widgetList<TextButton>(
        find.byType(TextButton),
      )) {
        expect(button.onPressed, isNull);
      }
    });

    testWidgets('failed phase shows the error and keeps Undo actionable', (
      WidgetTester tester,
    ) async {
      final _RecordingUndoIntents intents = _RecordingUndoIntents();
      await _pump(
        tester,
        UndoNotice(
          state: const UndoNoticeState(
            phase: UndoNoticePhase.failed,
            actionSummary: 'Task created',
            undoLabel: 'Undo',
            errorMessage: 'Could not undo. Try again.',
          ),
          intents: intents,
        ),
      );

      expect(find.text('Could not undo. Try again.'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      expect(intents.undo, 1);
    });
  });

  group('UndoNotice announcement (UXR-SAFE-001, UXR-SAFE-004)', () {
    testWidgets('announces politely once and includes the shortcut hint', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        UndoNotice(
          state: const UndoNoticeState(
            phase: UndoNoticePhase.visible,
            actionSummary: 'Task created',
            undoLabel: 'Undo',
            shortcutHint: 'Press Control+Z to undo',
          ),
          intents: _RecordingUndoIntents(),
        ),
      );

      final Semantics? live = _liveRegionWith(tester, 'Task created');
      expect(live, isNotNull);
      expect(live!.properties.label, contains('Press Control+Z to undo'));
    });

    testWidgets('does not steal focus (focus stays at origin)', (
      WidgetTester tester,
    ) async {
      final FocusNode origin = FocusNode(debugLabel: 'origin');
      addTearDown(origin.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: ForgeTheme.light(),
          home: Scaffold(
            body: Column(
              children: <Widget>[
                // The invoking control that held focus before the notice
                // appeared.
                Focus(
                  focusNode: origin,
                  autofocus: true,
                  child: const SizedBox(height: 24, width: 24),
                ),
                UndoNotice(
                  state: const UndoNoticeState(
                    phase: UndoNoticePhase.visible,
                    actionSummary: 'Task created',
                    undoLabel: 'Undo',
                    openLabel: 'Open',
                  ),
                  intents: _RecordingUndoIntents(),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // The notice autofocuses nothing, so focus remains at the origin.
      expect(origin.hasPrimaryFocus, isTrue);
    });
  });
}
