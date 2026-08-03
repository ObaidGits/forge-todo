import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/components/pane_host.dart';
import 'package:forge/core/ui/components/progress_view.dart';
import 'package:forge/features/goals/domain/goal_progress_mode.dart';
import 'package:forge/features/goals/domain/roadmap_topic_status.dart';

import 'goals_widget_harness.dart';

/// Foundry migration coverage for the Goal/Roadmap routes (task 9.1):
///   * explainable progress renders through the shared `ProgressView`
///     (`UXR-FND-007`, `UXR-SCR-006`),
///   * the roadmap outline is a keyboard-navigable tree with expand/collapse
///     (`UXR-SCR-006`),
///   * a relationship inspector appears at the `large` shell class and is
///     absent below it (`UXR-SHL-005`).
///
/// **Validates: Requirements UXR-SCR-006, UXR-FND-007, UXR-SCR-009**
void main() {
  late GoalsWidgetHarness harness;

  setUp(() async {
    harness = await GoalsWidgetHarness.open();
  });

  tearDown(() async {
    await harness.close();
  });

  Future<String> seedRoadmap() async {
    final String goalId = await harness.createGoal(
      title: 'Learn Rust',
      progressMode: GoalProgressMode.derived,
    );
    final String roadmapId = await harness.createRoadmap(goalId, title: 'Path');
    final String sectionId = await harness.addSection(
      roadmapId,
      title: 'Fundamentals',
    );
    await harness.addTopic(sectionId, title: 'Ownership', weight: 2);
    await harness.addTopic(
      sectionId,
      title: 'Borrowing',
      weight: 1,
      status: RoadmapTopicStatus.completed,
    );
    return goalId;
  }

  testWidgets('goal detail renders progress through the shared ProgressView', (
    WidgetTester tester,
  ) async {
    final String goalId = await harness.createGoal(
      title: 'Read 12 books',
      progressMode: GoalProgressMode.manual,
      manualProgress: 0.5,
    );
    await harness.pumpApp(tester, initialLocation: '/goals/$goalId');

    expect(find.byType(ProgressView), findsOneWidget);
    // The explainable-metric facts remain visible (`UXR-FND-007`).
    expect(find.text('50%'), findsOneWidget);
    expect(find.text('Formula: manual(clamped 0..1)'), findsOneWidget);
  });

  testWidgets('roadmap outline renders explainable ProgressView', (
    WidgetTester tester,
  ) async {
    final String goalId = await seedRoadmap();
    await harness.pumpApp(tester, initialLocation: '/goals/$goalId/roadmap');

    expect(find.byType(ProgressView), findsWidgets);
  });

  testWidgets(
    'roadmap tree collapses and expands a section with the keyboard',
    (WidgetTester tester) async {
      final String goalId = await seedRoadmap();
      await harness.pumpApp(tester, initialLocation: '/goals/$goalId/roadmap');

      expect(find.text('Ownership'), findsOneWidget);

      // Focus the section node and collapse it with Arrow Left (tree nav).
      Focus.of(tester.element(find.text('Fundamentals'))).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(find.text('Ownership'), findsNothing);

      // Arrow Right re-expands the section.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(find.text('Ownership'), findsOneWidget);
    },
  );

  testWidgets(
    'relationship inspector is hidden below large and shown at large',
    (WidgetTester tester) async {
      final String goalId = await seedRoadmap();

      // Below the large shell class the roadmap has no relationship inspector,
      // so the parent goal title is not surfaced beside the tree.
      await harness.pumpApp(
        tester,
        initialLocation: '/goals/$goalId/roadmap',
        size: const Size(1000, 1400),
      );
      expect(find.byType(PaneHost<Widget>), findsNothing);
      expect(find.text('Learn Rust'), findsNothing);

      // At the large shell class the inspector appears with the parent goal.
      await harness.pumpApp(
        tester,
        initialLocation: '/goals/$goalId/roadmap',
        size: const Size(1600, 1200),
      );
      expect(find.byType(PaneHost<Widget>), findsOneWidget);
      expect(find.text('Learn Rust'), findsWidgets);
    },
  );
}
