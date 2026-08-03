import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/features/insights/application/goal_progress_metrics_service.dart';
import 'package:forge/features/insights/domain/goal_progress_summary.dart';
import 'package:forge/features/insights/domain/insight_period.dart';
import 'package:forge/features/insights/presentation/insights_providers.dart';

// ---------------------------------------------------------------------------
// Dashboard composition seams (R-INSIGHT-006).
//
// The Dashboard reuses the Insights feature's own seams for the profile, clock,
// Life Area, and weekly/monthly toggle so both surfaces agree on the selected
// window, and adds one seam for the derived goal-progress metrics service. The
// presentation depends only on the application + domain, never on another
// feature's presentation or infrastructure (design.md §4).
// ---------------------------------------------------------------------------

/// The derived goal-progress metrics service. Null until wired, in which case
/// the Dashboard shows goal progress as not-configured.
final Provider<GoalProgressMetricsService?> goalProgressServiceProvider =
    Provider<GoalProgressMetricsService?>((Ref ref) => null);

/// Whether the goal-progress compute stack is wired at all (used for the
/// not-configured distinction in the UI). Requires no user configuration
/// beyond an open generation (R-INSIGHT-006).
final Provider<bool> dashboardConfiguredProvider = Provider<bool>((Ref ref) {
  return ref.watch(insightsProfileProvider) != null &&
      ref.watch(goalProgressServiceProvider) != null;
});

/// Computes the derived goal-progress summary for the currently selected weekly
/// or monthly window (R-INSIGHT-006, R-INSIGHT-002, R-INSIGHT-004).
///
/// The value is derived solely from the user's own goal/roadmap records under
/// the pure derived-progress policy and reproduced from a source watermark, so
/// it is never a cross-user benchmark or an opaque composite score
/// (R-INSIGHT-006). A window with no eligible topic weight yields a no-data
/// summary (`value == null`), rendered as "no data" rather than 0%
/// (R-INSIGHT-002).
final class DashboardGoalProgressController
    extends AsyncNotifier<GoalProgressSummary?> {
  @override
  Future<GoalProgressSummary?> build() async {
    final ProfileId? profile = ref.watch(insightsProfileProvider);
    final GoalProgressMetricsService? service = ref.watch(
      goalProgressServiceProvider,
    );
    final Clock clock = ref.watch(insightsClockProvider);
    final InsightPeriodKind kind = ref.watch(insightPeriodProvider);
    // The Dashboard scopes goal progress to the same Life Area filter as the
    // period metrics when one is wired; a null filter is unscoped (all areas).
    final LifeAreaId? area = ref.watch(insightsLifeAreaProvider);
    if (profile == null || service == null) {
      return null;
    }

    final DateTime now = clock.utcNow();
    final String timezoneId = clock.timezoneId();
    final LocalDate anchor = LocalDate(now.year, now.month, now.day);
    final InsightPeriod period = resolveInsightPeriod(kind, anchor, timezoneId);

    return service.goalProgress(profile, period, lifeAreaId: area);
  }

  void reload() => ref.invalidateSelf();
}

final AsyncNotifierProvider<
  DashboardGoalProgressController,
  GoalProgressSummary?
>
dashboardGoalProgressProvider =
    AsyncNotifierProvider<
      DashboardGoalProgressController,
      GoalProgressSummary?
    >(DashboardGoalProgressController.new);
