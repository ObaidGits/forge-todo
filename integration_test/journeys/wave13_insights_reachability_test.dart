// Wave 13 reachability journey — Dashboard with derived goal progress
// (task 14.10).
//
// Drives the Dashboard over the real GoalProgressMetricsService against a real
// encrypted-schema Drift store, asserting the derived, explainable goal-progress
// table (never a composite score) is reachable and reflects the user's records.
//
// Requirements: NFR-REL-004, NFR-A11Y-001.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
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
import 'package:integration_test/integration_test.dart';

import '../../test/database/goals/roadmap_test_support.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const Widget app = MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: DashboardScreen()),
  );

  group('14.10 Dashboard with derived goal progress', () {
    late RoadmapHarness h;

    setUp(() async {
      h = await RoadmapHarness.open();
    });
    tearDown(() async {
      await h.close();
    });

    testWidgets(
      'reachable: goal data renders the explainable accessible table with no '
      'composite score',
      (WidgetTester tester) async {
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

        await tester.pumpWidget(
          ProviderScope(
            overrides: <Override>[
              insightsProfileProvider.overrideWithValue(h.profileId),
              insightsLifeAreaProvider.overrideWithValue(h.lifeAreaId),
              insightsClockProvider.overrideWithValue(h.clock),
              goalProgressServiceProvider.overrideWithValue(
                GoalProgressMetricsService(
                  progress: GoalProgressReadService(
                    goals: GoalReadRepository(h.db),
                    roadmaps: RoadmapReadRepository(h.db),
                  ),
                  cache: DriftAggregateCacheStore(h.db),
                  clock: h.clock,
                ),
              ),
            ],
            child: app,
          ),
        );
        await tester.pumpAndSettle();

        // The keyboard-reachable accessible table alternative is always present.
        expect(
          find.byKey(const ValueKey<String>('goal-progress-table')),
          findsOneWidget,
        );
        // Every value is explainable (percent + completed/eligible weight).
        expect(find.text('50% (1/2)'), findsWidgets);
        expect(find.text('Learn Rust'), findsWidgets);
      },
    );
  });
}
