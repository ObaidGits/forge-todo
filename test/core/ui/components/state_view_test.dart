import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/components/state_view.dart';
import 'package:forge/core/ui/forge_theme.dart';

/// Records the typed intents a [StateView] emits so tests can assert the
/// view-state/intent boundary (`UXR-CMP-001`).
class _RecordingStateViewIntents implements StateViewIntents {
  int primary = 0;
  int secondary = 0;

  @override
  void primaryActionInvoked() => primary++;

  @override
  void secondaryActionInvoked() => secondary++;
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
          child: child,
        ),
      ),
    ),
  );
}

bool _hasBorderedCircle(WidgetTester tester) {
  return tester.widgetList<DecoratedBox>(find.byType(DecoratedBox)).any((
    DecoratedBox box,
  ) {
    final Decoration decoration = box.decoration;
    return decoration is BoxDecoration &&
        decoration.shape == BoxShape.circle &&
        decoration.border != null;
  });
}

void main() {
  group('StateView states (UXR-STA-003, UXR-CMP-004)', () {
    for (final StateViewKind kind in <StateViewKind>[
      StateViewKind.empty,
      StateViewKind.permission,
      StateViewKind.offline,
      StateViewKind.error,
      StateViewKind.noData,
    ]) {
      testWidgets('$kind renders heading, explanation, and a semantic icon', (
        WidgetTester tester,
      ) async {
        await _pump(
          tester,
          StateView(
            autofocus: false,
            state: StateViewState(
              kind: kind,
              title: 'Title for $kind',
              explanation: 'Explanation for $kind',
            ),
            intents: _RecordingStateViewIntents(),
          ),
        );

        expect(find.text('Title for $kind'), findsOneWidget);
        expect(find.text('Explanation for $kind'), findsOneWidget);
        // The heading is exposed as a semantic header.
        expect(
          find.byWidgetPredicate(
            (Widget w) => w is Semantics && (w.properties.header ?? false),
          ),
          findsOneWidget,
        );
        // A shape (icon surface) is rendered so meaning is never color-only.
        expect(find.byType(Icon), findsWidgets);
      });
    }

    testWidgets('optional detail is rendered when present', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        StateView(
          autofocus: false,
          state: const StateViewState(
            kind: StateViewKind.error,
            title: 'Something failed',
            explanation: 'Try again in a moment.',
            detail: 'Storage write returned an error.',
          ),
          intents: _RecordingStateViewIntents(),
        ),
      );

      expect(find.text('Storage write returned an error.'), findsOneWidget);
    });
  });

  group('StateView loading + local projection (UXR-STA-002)', () {
    testWidgets('shows a skeleton when there is no local projection', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        StateView(
          state: const StateViewState(
            kind: StateViewKind.loading,
            title: 'Loading',
            explanation: 'Fetching your tasks…',
          ),
          intents: _RecordingStateViewIntents(),
        ),
      );

      // No spinning indicator; a static skeleton (multiple placeholder bars).
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byType(FractionallySizedBox), findsWidgets);
    });

    testWidgets(
      'shows a quiet non-replacing indicator when a local projection exists',
      (WidgetTester tester) async {
        await _pump(
          tester,
          StateView(
            state: const StateViewState(
              kind: StateViewKind.loading,
              title: 'Refreshing',
              explanation: 'Updating…',
              hasLocalProjection: true,
            ),
            intents: _RecordingStateViewIntents(),
          ),
        );

        // A quiet indicator is shown instead of a full skeleton so cached
        // content is not replaced.
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.byType(FractionallySizedBox), findsNothing);
        expect(find.text('Refreshing'), findsOneWidget);
      },
    );
  });

  group('StateView intents and keyboard/focus (UXR-CMP-001, UXR-STA-003)', () {
    testWidgets('tapping primary and secondary actions emits typed intents', (
      WidgetTester tester,
    ) async {
      final _RecordingStateViewIntents intents = _RecordingStateViewIntents();
      await _pump(
        tester,
        StateView(
          autofocus: false,
          state: const StateViewState(
            kind: StateViewKind.empty,
            title: 'No tasks yet',
            explanation: 'Capture your first task.',
            primaryActionLabel: 'New task',
            secondaryActionLabel: 'Import',
          ),
          intents: intents,
        ),
      );

      await tester.tap(find.text('New task'));
      await tester.tap(find.text('Import'));
      expect(intents.primary, 1);
      expect(intents.secondary, 1);
    });

    testWidgets('primary action receives focus and responds to Enter', (
      WidgetTester tester,
    ) async {
      final _RecordingStateViewIntents intents = _RecordingStateViewIntents();
      await _pump(
        tester,
        StateView(
          state: const StateViewState(
            kind: StateViewKind.empty,
            title: 'No tasks yet',
            explanation: 'Capture your first task.',
            primaryActionLabel: 'New task',
          ),
          intents: intents,
        ),
      );
      await tester.pumpAndSettle();

      // Autofocus placed focus on the primary action; Enter activates it.
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(intents.primary, 1);
    });

    testWidgets('meets tap-target guidelines for its actions', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        StateView(
          autofocus: false,
          state: const StateViewState(
            kind: StateViewKind.permission,
            title: 'Notifications are off',
            explanation: 'Enable notifications to get reminders.',
            primaryActionLabel: 'Open settings',
          ),
          intents: _RecordingStateViewIntents(),
        ),
      );

      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    });
  });

  group('StateView high contrast (UXR-CMP-004, UXR-TKN-009)', () {
    testWidgets('adds a 2 dp outline around the state shape', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        StateView(
          autofocus: false,
          state: const StateViewState(
            kind: StateViewKind.offline,
            title: 'Offline',
            explanation: 'Showing local data.',
          ),
          intents: _RecordingStateViewIntents(),
        ),
        highContrast: true,
      );

      expect(_hasBorderedCircle(tester), isTrue);
    });
  });
}
