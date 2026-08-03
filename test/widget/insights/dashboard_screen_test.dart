import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/goals/application/goal_progress_read_service.dart';
import 'package:forge/features/goals/domain/roadmap_topic_status.dart';
import 'package:forge/features/goals/infrastructure/goal_read_repository.dart';
import 'package:forge/features/goals/infrastructure/roadmap_read_repository.dart';
import 'package:forge/features/insights/application/goal_progress_metrics_service.dart';
import 'package:forge/features/insights/infrastructure/drift_aggregate_cache_store.dart';
import 'package:forge/features/insights/presentation/dashboard_providers.dart';
import 'package:forge/features/insights/presentation/dashboard_screen.dart';
import 'package:forge/features/insights/presentation/insights_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

import '../../database/goals/roadmap_test_support.dart';

/// Widget tests for the Dashboard screen (task 14.10; R-INSIGHT-006,
/// R-INSIGHT-002, R-INSIGHT-003).
///
/// The Dashboard aggregates derived goal progress computed from the user's own
/// goal/roadmap records under the versioned metric policy. Every figure is
/// explainable (its completed/eligible topic weight is shown), there is no
/// composite/opaque score, a period with no eligible data shows an honest
/// "no data" state rather than 0%, and the chart always has an accessible
/// data-table alternative. When nothing is wired the screen shows a calm
/// not-available state and requires no user configuration otherwise. The
/// compute service is the real [GoalProgressMetricsService] over a real
/// encrypted-schema Drift store, so the test exercises the true composition
/// path (design.md §4, §17).
void main() {
  final Widget app = MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    theme: ForgeTheme.light(),
    home: const Scaffold(body: DashboardScreen()),
  );

  late RoadmapHarness h;

  setUp(() async {
    h = await RoadmapHarness.open();
  });

  tearDown(() async {
    await h.close();
  });

  GoalProgressMetricsService service() => GoalProgressMetricsService(
    progress: GoalProgressReadService(
      goals: GoalReadRepository(h.db),
      roadmaps: RoadmapReadRepository(h.db),
    ),
    cache: DriftAggregateCacheStore(h.db),
    clock: h.clock,
  );

  List<Override> wired() => <Override>[
    insightsProfileProvider.overrideWithValue(h.profileId),
    insightsLifeAreaProvider.overrideWithValue(h.lifeAreaId),
    insightsClockProvider.overrideWithValue(h.clock),
    goalProgressServiceProvider.overrideWithValue(service()),
  ];

  testWidgets('given_not_wired_when_opened_then_shows_not_available_state', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(ProviderScope(child: app));
    await tester.pumpAndSettle();

    expect(find.text("The dashboard isn't available yet."), findsOneWidget);
  });

  testWidgets('given_goal_data_when_opened_then_renders_explainable_table', (
    WidgetTester tester,
  ) async {
    final String goal = await h.createGoal(title: 'Learn Rust', seed: 'g');
    final String roadmap = await h.createRoadmap(goal, seed: 'r');
    final String section = await h.addSection(roadmap, seed: 's');
    final String t1 = await h.addTopic(
      section,
      title: 'T1',
      weight: 1,
      seed: 't1',
    );
    await h.addTopic(section, title: 'T2', weight: 1, seed: 't2');
    await h.setTopicStatus(t1, RoadmapTopicStatus.completed, seed: 't1c');

    await tester.pumpWidget(ProviderScope(overrides: wired(), child: app));
    await tester.pumpAndSettle();

    // The accessible data-table alternative is always present (R-INSIGHT-003).
    expect(
      find.byKey(const ValueKey<String>('goal-progress-table')),
      findsOneWidget,
    );
    // Every value is explainable: rounded percent plus completed/eligible
    // weight, never a composite score (R-INSIGHT-006).
    expect(find.text('50% (1/2)'), findsWidgets);
    expect(find.text('All goals'), findsOneWidget);
    expect(find.text('Learn Rust'), findsWidgets);
    // Both weekly and monthly windows are offered without configuration.
    expect(find.text('Weekly'), findsOneWidget);
    expect(find.text('Monthly'), findsOneWidget);
  });

  testWidgets('given_no_eligible_data_when_opened_then_shows_no_data_not_zero', (
    WidgetTester tester,
  ) async {
    // A goal with only an empty section: no eligible topic weight anywhere.
    final String goal = await h.createGoal(title: 'Empty', seed: 'g');
    final String roadmap = await h.createRoadmap(goal, seed: 'r');
    await h.addSection(roadmap, seed: 's');

    await tester.pumpWidget(ProviderScope(overrides: wired(), child: app));
    await tester.pumpAndSettle();

    // The aggregate row reads "No data", never a misleading 0% (R-INSIGHT-002).
    expect(find.text('No data'), findsWidgets);
    expect(find.text('0% (0/0)'), findsNothing);
  });
}
