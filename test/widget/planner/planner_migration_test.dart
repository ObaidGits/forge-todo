import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/planner/domain/planning_entry.dart';
import 'package:forge/features/planner/domain/planning_entry_role.dart';
import 'package:forge/features/planner/domain/planning_reference_type.dart';

import 'planner_widget_harness.dart';

/// Widget tests for the Tranche B Planner migration (task 9.4, `UXR-SCR-007`,
/// `UXR-SCR-009`, R-PLAN-002, R-PLAN-003, R-PLAN-005).
///
/// These cover the redesign-specific obligations that the pre-migration tab did
/// not: the agenda-first composition, keyboard-reachable date navigation, and
/// the carry-forward preview that states "Task dates will not change" and never
/// silently reschedules.
void main() {
  late PlannerWidgetHarness harness;

  setUp(() async {
    harness = await PlannerWidgetHarness.open(
      initialUtc: DateTime.utc(2024, 6, 15, 9),
    );
  });

  tearDown(() async {
    await harness.close();
  });

  testWidgets('renders the agenda section and its linked references', (
    WidgetTester tester,
  ) async {
    await harness.seedReference(
      periodKey: '2024-06-15',
      referenceType: PlanningReferenceType.task,
      entityId: 'task-abc',
    );
    await harness.pumpApp(tester);

    // Agenda-first composition: the Agenda section and its reference render.
    expect(find.text('Agenda (1)'), findsOneWidget);
    // The row shows the reference type plus a short tie-breaker, not the full
    // entity id: a raw uuid identified nothing to the user and made every
    // reference of the same type look identical.
    expect(find.textContaining('#sk-abc'), findsOneWidget);
    expect(find.textContaining('task-abc'), findsNothing);
  });

  testWidgets('date navigation moves the shown planning day', (
    WidgetTester tester,
  ) async {
    await harness.pumpApp(tester);

    // The current planning day is shown.
    expect(find.text('Planning day 2024-06-15'), findsOneWidget);

    // Desktop date navigation exposes labelled, keyboard-reachable controls.
    expect(find.widgetWithText(OutlinedButton, 'Next day'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, 'Previous day'), findsOneWidget);

    await tester.tap(find.widgetWithText(OutlinedButton, 'Next day'));
    await tester.pumpAndSettle();
    expect(find.text('Planning day 2024-06-16'), findsOneWidget);

    // "Today" returns to the current planning day.
    await tester.tap(find.widgetWithText(TextButton, 'Today'));
    await tester.pumpAndSettle();
    expect(find.text('Planning day 2024-06-15'), findsOneWidget);
  });

  testWidgets(
    'carry-forward preview lists incomplete references and states that task '
    'dates will not change',
    (WidgetTester tester) async {
      // Yesterday has an incomplete reference eligible to carry forward.
      await harness.seedReference(
        periodKey: '2024-06-14',
        referenceType: PlanningReferenceType.task,
        entityId: 'task-carry',
      );
      await harness.pumpApp(tester);

      await tester.tap(find.widgetWithText(TextButton, 'Carry forward'));
      await tester.pumpAndSettle();

      // The non-negotiable promise is stated plainly in the preview.
      expect(find.text('Task dates will not change.'), findsOneWidget);
      // Same here: the carry-forward choice stays distinguishable via a short
      // suffix rather than a full uuid.
      // The incomplete reference from the previous day is offered.
      expect(find.textContaining('#-carry'), findsOneWidget);
      expect(find.textContaining('task-carry'), findsNothing);
    },
  );

  testWidgets(
    'carry-forward records the carry relation without altering source entries',
    (WidgetTester tester) async {
      await harness.seedReference(
        periodKey: '2024-06-14',
        referenceType: PlanningReferenceType.task,
        entityId: 'task-carry',
      );
      await harness.pumpApp(tester);

      await tester.tap(find.widgetWithText(TextButton, 'Carry forward'));
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(FilledButton, 'Carry forward'));
      await tester.pumpAndSettle();

      // The source day's entry is untouched (no reschedule, still planned).
      final List<PlanningEntry> source = await harness.entriesForDay(
        '2024-06-14',
      );
      expect(source, hasLength(1));
      expect(source.single.role, PlanningEntryRole.planned);
      expect(source.single.entityId, 'task-carry');

      // The active day now holds a carried entry linked to the source.
      final List<PlanningEntry> target = await harness.entriesForDay(
        '2024-06-15',
      );
      expect(target, hasLength(1));
      expect(target.single.role, PlanningEntryRole.carry);
      expect(target.single.entityId, 'task-carry');
      expect(target.single.carriedFromEntryId, source.single.id);
    },
  );
}
