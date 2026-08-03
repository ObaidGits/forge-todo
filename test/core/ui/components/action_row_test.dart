import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/components/action_row.dart';
import 'package:forge/core/ui/components/forge_flare.dart';
import 'package:forge/core/ui/components/presentation_contracts.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_heat.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/core/ui/forge_tokens.dart';

/// Records intents and lets a test control when the single-flight toggle
/// completes (`UXR-CMP-002`).
class _RecordingActionRowIntents implements ActionRowIntents {
  int toggleCalls = 0;
  int openCalls = 0;
  int menuCalls = 0;
  int moveCalls = 0;
  Completer<CommitResult<OpaqueRouteId>>? pending;

  @override
  Future<CommitResult<OpaqueRouteId>> toggleRequested(OpaqueRouteId id) {
    toggleCalls++;
    final Completer<CommitResult<OpaqueRouteId>> completer =
        Completer<CommitResult<OpaqueRouteId>>();
    pending = completer;
    return completer.future;
  }

  void completeToggle(OpaqueRouteId id) {
    pending?.complete(CommitCommitted<OpaqueRouteId>(id));
    pending = null;
  }

  @override
  void openRequested(OpaqueRouteId id) => openCalls++;

  @override
  void menuRequested(OpaqueRouteId id) => menuCalls++;

  @override
  void moveRequested(OpaqueRouteId id, int delta) => moveCalls++;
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

const OpaqueRouteId _id = OpaqueRouteId('row-1');

/// The resolved fill of the row's leading heat spine, identified by its capsule
/// radius (the only surface in the row drawn at [
/// ForgeActionRowTokens.spineRadius]).
Color _spineColor(WidgetTester tester) {
  final BoxDecoration spine = tester
      .widgetList<DecoratedBox>(find.byType(DecoratedBox))
      .map((DecoratedBox box) => box.decoration)
      .whereType<BoxDecoration>()
      .firstWhere(
        (BoxDecoration d) =>
            d.borderRadius ==
            BorderRadius.circular(ForgeActionRowTokens.spineRadius),
      );
  return spine.color!;
}

void main() {
  group('ActionRow states (UXR-CMP-004)', () {
    testWidgets('renders title, metadata and menu', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        ActionRow(
          state: const ActionRowViewState(
            id: _id,
            title: 'Buy milk',
            metadata: <String>['Today', 'Groceries'],
            relation: '2 of 3 subtasks',
          ),
          intents: _RecordingActionRowIntents(),
        ),
      );

      expect(find.text('Buy milk'), findsOneWidget);
      // Metadata is typeset as blueprint micro-labels (uppercased for display)
      // while the natural-case string stays the accessible name.
      expect(find.text('TODAY'), findsOneWidget);
      expect(find.text('GROCERIES'), findsOneWidget);
      final Iterable<Semantics> metaNodes = tester.widgetList<Semantics>(
        find.byType(Semantics),
      );
      expect(
        metaNodes.any((Semantics s) => s.properties.label == 'Today'),
        isTrue,
        reason: 'the uppercased micro-label keeps a natural-case a11y label',
      );
      expect(find.text('2 of 3 subtasks'), findsOneWidget);
      expect(find.byType(Checkbox), findsOneWidget);
    });

    testWidgets('renders a heat spine whose colour comes from the ramp', (
      WidgetTester tester,
    ) async {
      // A cold row: the spine is drawn in the ramp's *visible* cold steel and no
      // heat chip is shown. It is deliberately not `ForgeHeat.cold`, which is
      // near the canvas by design and vanishes on a metal panel (`B7`).
      await _pump(
        tester,
        ActionRow(
          state: const ActionRowViewState(id: _id, title: 'Someday'),
          intents: _RecordingActionRowIntents(),
        ),
      );
      expect(_spineColor(tester), ForgeHeat.lightRamp.coldEdge);
      expect(_spineColor(tester), isNot(ForgeHeat.lightRamp.cold));

      // A warming row: the spine heats up AND pairs an icon with a label, so
      // urgency is never colour-only (UXR-CMP-004).
      await _pump(
        tester,
        ActionRow(
          state: const ActionRowViewState(
            id: _id,
            title: 'Standup',
            heat: RowHeat.warming,
            heatLabel: 'Due today',
          ),
          intents: _RecordingActionRowIntents(),
        ),
      );
      expect(
        _spineColor(tester),
        ForgeHeat.lightRamp.forFraction(RowHeat.warming.intensity),
      );
      expect(find.text('Due today'), findsOneWidget);
      expect(find.byIcon(Icons.local_fire_department_outlined), findsOneWidget);
    });

    testWidgets('an overdue row burns hot without an explicit heat', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        ActionRow(
          state: const ActionRowViewState(
            id: _id,
            title: 'File taxes',
            state: RowVisualState.overdue,
            overdueLabel: 'Overdue',
          ),
          intents: _RecordingActionRowIntents(),
        ),
      );
      expect(
        _spineColor(tester),
        ForgeHeat.lightRamp.forFraction(RowHeat.hot.intensity),
      );
      // The overdue chip already carries the text, so the row does not repeat
      // the same label twice.
      expect(find.text('Overdue'), findsOneWidget);
    });

    testWidgets('the completion control fills with ember once checked', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        ActionRow(
          state: const ActionRowViewState(
            id: _id,
            title: 'Task',
            isCompleted: true,
          ),
          intents: _RecordingActionRowIntents(),
        ),
      );

      final Checkbox box = tester.widget<Checkbox>(find.byType(Checkbox));
      final ForgeSemanticColors semantic = ForgeTheme.light()
          .extension<ForgeSemanticColors>()!;
      expect(
        box.fillColor?.resolve(<WidgetState>{WidgetState.selected}),
        semantic.ember,
      );
    });

    testWidgets('overdue state pairs an icon with a text label (not color)', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        ActionRow(
          state: const ActionRowViewState(
            id: _id,
            title: 'File taxes',
            state: RowVisualState.overdue,
            overdueLabel: 'Overdue',
          ),
          intents: _RecordingActionRowIntents(),
        ),
      );

      expect(find.text('Overdue'), findsOneWidget);
      expect(find.byIcon(Icons.schedule_outlined), findsOneWidget);
    });

    testWidgets('conflict state pairs an icon with a text label', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        ActionRow(
          state: const ActionRowViewState(
            id: _id,
            title: 'Synced note',
            state: RowVisualState.conflict,
            conflictLabel: 'Conflict',
          ),
          intents: _RecordingActionRowIntents(),
        ),
      );

      expect(find.text('Conflict'), findsOneWidget);
      expect(find.byIcon(Icons.merge_type_outlined), findsOneWidget);
    });

    testWidgets('disabled row does not open or toggle', (
      WidgetTester tester,
    ) async {
      final _RecordingActionRowIntents intents = _RecordingActionRowIntents();
      await _pump(
        tester,
        ActionRow(
          state: const ActionRowViewState(
            id: _id,
            title: 'Locked',
            state: RowVisualState.disabled,
          ),
          intents: intents,
        ),
      );

      await tester.tap(find.text('Locked'));
      await tester.pump();
      expect(intents.openCalls, 0);
    });

    testWidgets('meets tap-target guidelines', (WidgetTester tester) async {
      await _pump(
        tester,
        ActionRow(
          state: const ActionRowViewState(id: _id, title: 'Task'),
          intents: _RecordingActionRowIntents(),
        ),
      );
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    });
  });

  group('ActionRow keyboard/focus (UXR-CMP-002)', () {
    testWidgets('Enter opens and Space toggles', (WidgetTester tester) async {
      final _RecordingActionRowIntents intents = _RecordingActionRowIntents();
      await _pump(
        tester,
        ActionRow(
          autofocus: true,
          state: const ActionRowViewState(id: _id, title: 'Task'),
          intents: intents,
        ),
      );
      await tester.pumpAndSettle();

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(intents.openCalls, 1);

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(intents.toggleCalls, 1);
    });

    testWidgets('tapping the menu emits menuRequested', (
      WidgetTester tester,
    ) async {
      final _RecordingActionRowIntents intents = _RecordingActionRowIntents();
      await _pump(
        tester,
        ActionRow(
          state: const ActionRowViewState(id: _id, title: 'Task'),
          intents: intents,
        ),
      );

      await tester.tap(find.byIcon(Icons.more_vert));
      await tester.pump();
      expect(intents.menuCalls, 1);
    });
  });

  group('ActionRow single-flight commit (UXR-CMP-002)', () {
    testWidgets('ignores a second toggle while one is in flight', (
      WidgetTester tester,
    ) async {
      final _RecordingActionRowIntents intents = _RecordingActionRowIntents();
      await _pump(
        tester,
        ActionRow(
          state: const ActionRowViewState(id: _id, title: 'Task'),
          intents: intents,
        ),
      );

      // First toggle starts and stays in flight.
      await tester.tap(find.byType(Checkbox));
      await tester.pump();
      expect(intents.toggleCalls, 1);
      // A committing spinner replaces the checkbox.
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      // A second toggle attempt while in flight is ignored (single-flight).
      await tester.tap(
        find.byType(CircularProgressIndicator),
        warnIfMissed: false,
      );
      await tester.pump();
      expect(intents.toggleCalls, 1);

      // Completing the commit re-enables the control.
      intents.completeToggle(_id);
      await tester.pump();
      expect(find.byType(Checkbox), findsOneWidget);
    });

    testWidgets('ignores completion after disposal', (
      WidgetTester tester,
    ) async {
      final _RecordingActionRowIntents intents = _RecordingActionRowIntents();
      await _pump(
        tester,
        ActionRow(
          state: const ActionRowViewState(id: _id, title: 'Task'),
          intents: intents,
        ),
      );

      await tester.tap(find.byType(Checkbox));
      await tester.pump();
      expect(intents.toggleCalls, 1);

      // Dispose the row, then complete the toggle. No exception is thrown.
      await _pump(tester, const SizedBox.shrink());
      intents.completeToggle(_id);
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });

  group('ActionRow completion flare (UXR-TKN-007)', () {
    testWidgets('a committed completion throws one ember flare', (
      WidgetTester tester,
    ) async {
      final _RecordingActionRowIntents intents = _RecordingActionRowIntents();
      await _pump(
        tester,
        ActionRow(
          state: const ActionRowViewState(id: _id, title: 'Task'),
          intents: intents,
        ),
      );

      expect(find.byType(ForgeFlare), findsOneWidget);
      expect(find.byKey(ForgeFlare.overlayKey), findsNothing);

      await tester.tap(find.byType(Checkbox));
      await tester.pump();
      intents.completeToggle(_id);
      await tester.pump();

      // The spark is in flight…
      expect(find.byKey(ForgeFlare.overlayKey), findsOneWidget);
      // …and it is one-shot: it is gone once the flare finishes.
      await tester.pumpAndSettle();
      expect(find.byKey(ForgeFlare.overlayKey), findsNothing);
    });

    testWidgets('reduced motion skips the flare entirely', (
      WidgetTester tester,
    ) async {
      final _RecordingActionRowIntents intents = _RecordingActionRowIntents();
      await tester.pumpWidget(
        MaterialApp(
          theme: ForgeTheme.light(),
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(disableAnimations: true),
              child: ActionRow(
                state: const ActionRowViewState(id: _id, title: 'Task'),
                intents: intents,
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byType(Checkbox));
      await tester.pump();
      intents.completeToggle(_id);
      await tester.pump();

      expect(find.byKey(ForgeFlare.overlayKey), findsNothing);
      // The completion itself still happened — only the effect is suppressed.
      expect(intents.toggleCalls, 1);
    });
  });

  group('ActionRow semantics (UXR-CMP-001)', () {
    testWidgets('exposes selected + toggled state', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        ActionRow(
          state: const ActionRowViewState(
            id: _id,
            title: 'Task',
            state: RowVisualState.selected,
            isCompleted: true,
          ),
          intents: _RecordingActionRowIntents(),
        ),
      );

      final Iterable<Semantics> nodes = tester.widgetList<Semantics>(
        find.byType(Semantics),
      );
      final bool hasSelectedToggled = nodes.any(
        (Semantics s) =>
            (s.properties.selected ?? false) && (s.properties.toggled ?? false),
      );
      expect(hasSelectedToggled, isTrue);
    });
  });
}
