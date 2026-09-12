import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/features/insights/domain/goal_progress_summary.dart';

/// Localization-agnostic display strings for the Dashboard goal-progress
/// surfaces (R-INSIGHT-006, R-INSIGHT-003).
///
/// The widgets take their copy from a [GoalProgressLabels] instance so the
/// presentation stays free of any specific localization binding and remains
/// directly testable, mirroring the Insights feature's `InsightLabels`. The
/// Dashboard screen supplies strings sourced from `context.l10n`;
/// [GoalProgressLabels.en] is an English fallback. Every value is rendered as
/// text, never colour alone (R-INSIGHT-003).
final class GoalProgressLabels {
  const GoalProgressLabels({
    required this.title,
    required this.goalColumn,
    required this.progressColumn,
    required this.overall,
    required this.noData,
    required this.noGoalData,
    required this.formulaNote,
    this.summaryTitle = 'Summary',
    this.metricsTitle = 'Metrics',
    this.dataTableTitle = 'Data table',
    this.rangeLabelPrefix = 'Range',
    this.filterLabelPrefix = 'Filter',
    this.allAreasFilter = 'all Life Areas',
    this.detailLabel = 'View details',
    this.exclusionsNote = 'Goals with no eligible topics are excluded.',
  });

  /// The section title, e.g. "Goal progress".
  final String title;

  /// The goal-name column header.
  final String goalColumn;

  /// The progress-value column header.
  final String progressColumn;

  /// The label for the aggregate all-goals row.
  final String overall;

  /// Shown when a value has no eligible weight: "no data", never 0%
  /// (R-INSIGHT-002).
  final String noData;

  /// The whole-surface empty state when a period has no goal data at all.
  final String noGoalData;

  /// The explaining formula note stating how progress is derived.
  final String formulaNote;

  // --- Foundry composed-anatomy / explainable-metric copy (UXR-SCR-008,
  // UXR-FND-007). These describe the summary → modules → tables layout and the
  // per-metric explanation the shared `ProgressView` renders.

  /// The "summary" region heading (summary → modules → tables).
  final String summaryTitle;

  /// The "modules" region heading holding the explainable metric ring.
  final String metricsTitle;

  /// The "tables" region heading holding the text/table alternative.
  final String dataTableTitle;

  /// Prefix for the metric's covered range fact (`UXR-FND-007`).
  final String rangeLabelPrefix;

  /// Prefix for the metric's active-filter fact (`UXR-FND-007`).
  final String filterLabelPrefix;

  /// The unscoped (all Life Areas) filter value.
  final String allAreasFilter;

  /// The reachable "view details" action label on the metric.
  final String detailLabel;

  /// The exclusions fact stated on the aggregate metric (`UXR-FND-007`).
  final String exclusionsNote;

  /// The already-formatted active-filter value for [lifeAreaId].
  String filterValue(String? lifeAreaId) =>
      lifeAreaId == null ? allAreasFilter : 'one Life Area';

  static const GoalProgressLabels en = GoalProgressLabels(
    title: 'Goal progress',
    goalColumn: 'Goal',
    progressColumn: 'Progress',
    overall: 'All goals',
    noData: 'No data',
    noGoalData:
        'No goal progress to show yet. Add roadmap topics to a goal to see '
        'derived progress here.',
    formulaNote:
        'Progress is derived from completed roadmap-topic weight over eligible '
        'topic weight; goals with no eligible topics are omitted.',
  );
}

/// A single accessible goal-progress row rendered as plain text (R-INSIGHT-003,
/// R-INSIGHT-006).
final class GoalProgressRow {
  const GoalProgressRow({
    required this.label,
    required this.value,
    required this.hasData,
  });

  final String label;
  final String value;

  /// Whether the row had eligible weight. A false value means [value] is the
  /// "no data" string, not a computed 0%.
  final bool hasData;

  /// A single-string semantic reading of the whole row.
  String get semanticLabel => '$label: $value';
}

/// Pure formatting for goal-progress display, independent of Flutter
/// (R-INSIGHT-002, R-INSIGHT-003, R-INSIGHT-006).
abstract final class GoalProgressFormat {
  /// A derived fraction as a rounded percentage with its explaining
  /// completed/eligible weight, or the "no data" label when there is no
  /// eligible weight (R-INSIGHT-002).
  static String value(
    double? fraction,
    num completedWeight,
    num eligibleWeight,
    GoalProgressLabels labels,
  ) {
    if (fraction == null || eligibleWeight == 0) {
      return labels.noData;
    }
    final int percent = (fraction * 100).round();
    return '$percent% (${_trim(completedWeight)}/${_trim(eligibleWeight)})';
  }

  /// The ordered accessible rows for a summary: the aggregate first, then each
  /// contributing goal (R-INSIGHT-003, R-INSIGHT-006).
  static List<GoalProgressRow> rows(
    GoalProgressSummary summary,
    GoalProgressLabels labels,
  ) {
    return <GoalProgressRow>[
      GoalProgressRow(
        label: labels.overall,
        value: value(
          summary.value,
          summary.completedWeight,
          summary.eligibleWeight,
          labels,
        ),
        hasData: summary.hasData,
      ),
      for (final GoalProgressEntry entry in summary.goals)
        GoalProgressRow(
          label: entry.title,
          value: value(
            entry.value,
            entry.completedWeight,
            entry.eligibleWeight,
            labels,
          ),
          hasData: entry.hasData,
        ),
    ];
  }

  /// The caption line stating the range, timezone, filter, and formula version
  /// (R-INSIGHT-002).
  static String caption(GoalProgressSummary summary) {
    final String first = summary.period.dayKeys.first;
    final String last = summary.period.dayKeys.last;
    // Scope is stated, the identifier is not: a raw area uuid is meaningless to a
    // user. The metric policy version stays, as R-INSIGHT-002 requires.
    final String filter = summary.lifeAreaId == null
        ? 'all areas'
        : 'one Life Area';
    return '$first – $last · ${summary.period.timezoneId} · $filter · '
        '${summary.metricPolicyVersion}';
  }

  /// Renders a weight without a trailing `.0` so whole weights read cleanly.
  static String _trim(num weight) {
    if (weight is int || weight == weight.roundToDouble()) {
      return weight.toInt().toString();
    }
    return weight.toString();
  }
}

/// The accessible data-table alternative for the goal-progress chart
/// (R-INSIGHT-003, R-INSIGHT-006, NFR-A11Y).
///
/// It mirrors the Insights feature's `InsightDataTable`: every value in the
/// graph has a screen-reader-navigable text row exposing its rounded percentage
/// and explaining completed/eligible weight, never relying on colour. A goal or
/// aggregate with no eligible weight shows "no data", not a misleading 0%
/// (R-INSIGHT-002). The caption states the range, timezone, filter, and formula
/// version, and a note explains the derivation (R-INSIGHT-006).
final class GoalProgressTable extends StatelessWidget {
  const GoalProgressTable({
    required this.summary,
    this.labels = GoalProgressLabels.en,
    super.key,
  });

  final GoalProgressSummary summary;
  final GoalProgressLabels labels;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final List<GoalProgressRow> rows = GoalProgressFormat.rows(summary, labels);
    final TextStyle? captionStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );

    return Card(
      key: const ValueKey<String>('goal-progress-table'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(ForgeSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Semantics(
              header: true,
              child: Text(labels.title, style: theme.textTheme.titleMedium),
            ),
            const SizedBox(height: ForgeSpacing.xs),
            Text(GoalProgressFormat.caption(summary), style: captionStyle),
            const SizedBox(height: ForgeSpacing.sm),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                key: const ValueKey<String>('goal-progress-data'),
                columns: <DataColumn>[
                  DataColumn(label: Text(labels.goalColumn)),
                  DataColumn(label: Text(labels.progressColumn)),
                ],
                rows: <DataRow>[
                  for (final GoalProgressRow row in rows)
                    DataRow(
                      cells: <DataCell>[
                        DataCell(Text(row.label)),
                        DataCell(Text(row.value)),
                      ],
                    ),
                ],
              ),
            ),
            const SizedBox(height: ForgeSpacing.sm),
            Text(labels.formulaNote, style: captionStyle),
          ],
        ),
      ),
    );
  }
}
