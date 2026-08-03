import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/navigation/forge_navigation_safety.dart';
import 'package:forge/core/ui/components/section.dart';
import 'package:forge/core/ui/components/state_view.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/insights/domain/goal_progress_summary.dart';
import 'package:forge/features/insights/domain/insight_trend.dart';
import 'package:forge/features/insights/presentation/dashboard_providers.dart';
import 'package:forge/features/insights/presentation/goal_progress_table.dart';
import 'package:forge/features/insights/presentation/insight_composition.dart';
import 'package:forge/features/insights/presentation/insight_data_table.dart';
import 'package:forge/features/insights/presentation/insight_labels.dart';
import 'package:forge/features/insights/presentation/insights_providers.dart';
import 'package:forge/features/insights/presentation/metric_progress.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// The Dashboard migrated to the Forge Foundry composed anatomy (`UXR-SCR-008`,
/// `UXR-FND-007`, `UXR-SCR-009`; R-INSIGHT-006, R-INSIGHT-002, R-INSIGHT-003).
///
/// One calm screen aggregates derived goal progress with the existing period
/// metrics for the selected weekly or monthly window in the canonical
/// **summary → modules → tables** layout, one column on compact and two-column
/// modules once the shell reaches medium width. Every figure is explainable
/// through the shared [ProgressView] — goal progress exposes its
/// completed/eligible topic weight, its range, filter, formula, exclusions, and
/// no-data behavior — and there is **no composite/opaque productivity score**
/// (R-INSIGHT-006). The Dashboard requires no user configuration to show
/// content: as soon as a generation is open it renders goal progress derived
/// from the user's own records. A period with no goal data shows an honest
/// no-data state, never a misleading 0% (R-INSIGHT-002). Every chart has a
/// keyboard-reachable, screen-reader-navigable table alternative in the tables
/// region (R-INSIGHT-003). Loading/error fall back to the shared [StateView]
/// (`UXR-SCR-009`, `UXR-STA-001`).
final class DashboardScreen extends ConsumerWidget {
  const DashboardScreen({super.key});

  static const InsightLabels _insightLabels = InsightLabels.en;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;

    if (!ref.watch(dashboardConfiguredProvider)) {
      // Analytical surfaces need no capability (state matrix marks it N/A); the
      // not-wired state is an honest no-data state, never a bare empty screen.
      return StateView(
        autofocus: false,
        state: StateViewState(
          kind: StateViewKind.noData,
          title: l10n.dashboardTitle,
          explanation: l10n.dashboardUnavailable,
        ),
        intents: const InertStateIntents(),
      );
    }

    final AsyncValue<GoalProgressSummary?> goalProgress = ref.watch(
      dashboardGoalProgressProvider,
    );
    final PeriodInsightComparison? insights = ref
        .watch(insightComparisonProvider)
        .value;

    final GoalProgressLabels goalLabels = GoalProgressLabels(
      title: l10n.dashboardGoalProgressTitle,
      goalColumn: l10n.dashboardGoalColumn,
      progressColumn: l10n.dashboardProgressColumn,
      overall: l10n.dashboardAllGoals,
      noData: l10n.dashboardNoData,
      noGoalData: l10n.dashboardNoGoalData,
      formulaNote: l10n.dashboardGoalFormulaNote,
      detailLabel: l10n.progressViewDetails,
    );

    return goalProgress.when(
      loading: () => StateView(
        autofocus: false,
        state: StateViewState(
          kind: StateViewKind.loading,
          title: l10n.dashboardTitle,
          explanation: l10n.dashboardGoalProgressTitle,
          hasLocalProjection: true,
        ),
        intents: const InertStateIntents(),
      ),
      error: (Object error, _) => StateView(
        autofocus: false,
        state: StateViewState(
          kind: StateViewKind.error,
          title: l10n.errorTitle,
          explanation: l10n.errorUnexpected,
          primaryActionLabel: l10n.actionRetry,
        ),
        intents: RetryStateIntents(
          () => ref.read(dashboardGoalProgressProvider.notifier).reload(),
        ),
      ),
      data: (GoalProgressSummary? summary) {
        if (summary == null) {
          return StateView(
            autofocus: false,
            state: StateViewState(
              kind: StateViewKind.noData,
              title: l10n.dashboardGoalProgressTitle,
              explanation: l10n.dashboardNoGoalData,
            ),
            intents: const InertStateIntents(),
          );
        }
        return _DashboardView(
          summary: summary,
          insights: insights,
          goalLabels: goalLabels,
          insightLabels: _insightLabels,
        );
      },
    );
  }
}

/// The composed summary → modules → tables body (`UXR-SCR-008`).
final class _DashboardView extends StatelessWidget {
  const _DashboardView({
    required this.summary,
    required this.insights,
    required this.goalLabels,
    required this.insightLabels,
  });

  final GoalProgressSummary summary;
  final PeriodInsightComparison? insights;
  final GoalProgressLabels goalLabels;
  final InsightLabels insightLabels;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);

    final List<Widget> modules = <Widget>[
      ExplainableMetricCard(
        key: const ValueKey<String>('metric-goal-progress'),
        state: MetricProgress.goalSummary(summary: summary, labels: goalLabels),
      ),
      if (insights != null) ...<Widget>[
        ExplainableMetricCard(
          key: const ValueKey<String>('metric-task-completion'),
          state: MetricProgress.ratio(
            label: insightLabels.taskCompletion,
            ratio: insights!.current.taskCompletion,
            insight: insights!.current,
            formula: insightLabels.taskCompletionFormula,
            labels: insightLabels,
          ),
        ),
        ExplainableMetricCard(
          key: const ValueKey<String>('metric-habit-consistency'),
          state: MetricProgress.ratio(
            label: insightLabels.habitConsistency,
            ratio: insights!.current.habitConsistency,
            insight: insights!.current,
            formula: insightLabels.habitConsistencyFormula,
            labels: insightLabels,
          ),
        ),
      ],
    ];

    return FocusTraversalGroup(
      child: ListView(
        restorationId: 'content-dashboard',
        padding: const EdgeInsets.symmetric(
          horizontal: ForgeSpacing.md,
          vertical: ForgeSpacing.sm,
        ),
        children: <Widget>[
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: ForgeBreakpoints.large,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  ForgeHeadingFocus(
                    debugLabel: 'dashboard-heading',
                    child: Text(
                      l10n.dashboardTitle,
                      style: theme.textTheme.titleLarge,
                    ),
                  ),
                  const SizedBox(height: ForgeSpacing.md),
                  // Summary: period toggle + explaining caption.
                  Section(
                    state: SectionViewState(title: goalLabels.summaryTitle),
                    intents: const StaticSectionIntents(),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        const InsightPeriodToggle(),
                        const SizedBox(height: ForgeSpacing.sm),
                        Text(
                          GoalProgressFormat.caption(summary),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: ForgeSpacing.lg),
                  // Modules: explainable metric rings (goal progress + period
                  // metrics when available). No composite score (R-INSIGHT-006).
                  Section(
                    state: SectionViewState(title: goalLabels.metricsTitle),
                    intents: const StaticSectionIntents(),
                    child: MetricModuleGrid(modules: modules),
                  ),
                  const SizedBox(height: ForgeSpacing.lg),
                  // Tables: the always-present text/table alternative to every
                  // chart (R-INSIGHT-003, `UXR-FND-007`).
                  Section(
                    state: SectionViewState(title: goalLabels.dataTableTitle),
                    intents: const StaticSectionIntents(),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        GoalProgressTable(summary: summary, labels: goalLabels),
                        if (insights != null) ...<Widget>[
                          const SizedBox(height: ForgeSpacing.md),
                          InsightDataTable(
                            comparison: insights!,
                            labels: insightLabels,
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
