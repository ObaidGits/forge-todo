import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/navigation/forge_navigation_safety.dart';
import 'package:forge/core/ui/components/section.dart';
import 'package:forge/core/ui/components/state_view.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/insights/domain/insight_trend.dart';
import 'package:forge/features/insights/domain/period_insight.dart';
import 'package:forge/features/insights/presentation/insight_composition.dart';
import 'package:forge/features/insights/presentation/insight_data_table.dart';
import 'package:forge/features/insights/presentation/insight_labels.dart';
import 'package:forge/features/insights/presentation/insights_providers.dart';
import 'package:forge/features/insights/presentation/metric_progress.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// The accessible weekly/monthly Insights screen migrated to the Forge Foundry
/// composed anatomy (`UXR-SCR-008`, `UXR-FND-007`, `UXR-SCR-009`).
///
/// One calm screen renders the current weekly or monthly Insight for the active
/// profile in the canonical **summary → modules → tables** layout, one column
/// on compact and two-column modules once the shell reaches medium width. The
/// summary carries the period toggle and the explaining caption (range,
/// timezone, filter, formula version). The modules present each ratio metric
/// through the shared [ProgressView]: every figure is explainable — it exposes
/// its range, active filters, formula/policy, numerator/denominator,
/// exclusions, and no-data behavior (`UXR-FND-007`) — and no opaque composite
/// score is ever produced (R-INSIGHT-005). A zero-denominator metric renders as
/// "no data", never a misleading 0% (R-INSIGHT-002). The tables region carries
/// the always-present text/table alternative to every chart via the reused
/// [InsightDataTable]. The populated-absent states (loading, error) fall back
/// to the shared [StateView] so the screen is never a bare spinner
/// (`UXR-SCR-009`, `UXR-STA-001`).
///
/// Insights has no navigation-rail tab; it is reached from the More group.
final class InsightsScreen extends ConsumerWidget {
  const InsightsScreen({super.key});

  static const InsightLabels _labels = InsightLabels.en;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;

    if (!ref.watch(insightsConfiguredProvider)) {
      // The compute stack is not wired: an honest analytical no-data state
      // (`UXR-STA-001`; capability is N/A for analytical surfaces), never a
      // bare empty screen.
      return StateView(
        autofocus: false,
        state: StateViewState(
          kind: StateViewKind.noData,
          title: l10n.insightsTitle,
          explanation: l10n.insightsUnavailable,
        ),
        intents: const InertStateIntents(),
      );
    }

    final AsyncValue<PeriodInsightComparison?> comparison = ref.watch(
      insightComparisonProvider,
    );
    return comparison.when(
      loading: () => StateView(
        autofocus: false,
        state: StateViewState(
          kind: StateViewKind.loading,
          title: l10n.insightsTitle,
          explanation: l10n.insightsPeriodLabel,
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
          () => ref.read(insightComparisonProvider.notifier).reload(),
        ),
      ),
      data: (PeriodInsightComparison? data) {
        if (data == null) {
          // Nothing to compute *yet* is a different statement from "not
          // available": the no-data state says what produces the numbers and
          // what to do to make them appear (`E3`).
          return StateView(
            autofocus: false,
            state: StateViewState(
              kind: StateViewKind.noData,
              title: l10n.insightsTitle,
              explanation: l10n.insightsNoData,
            ),
            intents: const InertStateIntents(),
          );
        }
        return _InsightsView(comparison: data, labels: _labels);
      },
    );
  }
}

/// The composed summary → modules → tables body (`UXR-SCR-008`).
final class _InsightsView extends StatelessWidget {
  const _InsightsView({required this.comparison, required this.labels});

  final PeriodInsightComparison comparison;
  final InsightLabels labels;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final PeriodInsight current = comparison.current;

    return FocusTraversalGroup(
      child: ListView(
        restorationId: 'content-insights',
        padding: const EdgeInsets.symmetric(
          horizontal: ForgeSpacing.md,
          vertical: ForgeSpacing.sm,
        ),
        children: <Widget>[
          Center(
            child: ConstrainedBox(
              // Dashboards read at up to the large content width; modules wrap
              // to one column on compact (design.md content-width rules).
              constraints: const BoxConstraints(
                maxWidth: ForgeBreakpoints.large,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  // Opening the route moves focus to its heading first
                  // (`UXR-A11Y-003`).
                  ForgeHeadingFocus(
                    debugLabel: 'insights-heading',
                    child: Text(
                      l10n.insightsTitle,
                      style: theme.textTheme.titleLarge,
                    ),
                  ),
                  const SizedBox(height: ForgeSpacing.md),
                  // Summary: period toggle + the explaining caption.
                  Section(
                    state: SectionViewState(title: labels.summaryTitle),
                    intents: const StaticSectionIntents(),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        const InsightPeriodToggle(),
                        const SizedBox(height: ForgeSpacing.sm),
                        Text(
                          InsightFormat.caption(current),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: ForgeSpacing.lg),
                  // Modules: explainable metric rings.
                  Section(
                    state: SectionViewState(title: labels.metricsTitle),
                    intents: const StaticSectionIntents(),
                    child: MetricModuleGrid(
                      modules: <Widget>[
                        ExplainableMetricCard(
                          key: const ValueKey<String>('metric-task-completion'),
                          state: MetricProgress.ratio(
                            label: labels.taskCompletion,
                            ratio: current.taskCompletion,
                            insight: current,
                            formula: labels.taskCompletionFormula,
                            labels: labels,
                          ),
                        ),
                        ExplainableMetricCard(
                          key: const ValueKey<String>(
                            'metric-habit-consistency',
                          ),
                          state: MetricProgress.ratio(
                            label: labels.habitConsistency,
                            ratio: current.habitConsistency,
                            insight: current,
                            formula: labels.habitConsistencyFormula,
                            labels: labels,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: ForgeSpacing.lg),
                  // Tables: the always-present text/table alternative to every
                  // chart (`UXR-FND-007`).
                  Section(
                    state: SectionViewState(title: labels.dataTableTitle),
                    intents: const StaticSectionIntents(),
                    child: InsightDataTable(
                      comparison: comparison,
                      labels: labels,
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
