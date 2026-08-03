import 'dart:async';

import 'package:flutter/material.dart';
import 'package:forge/core/ui/components/progress_view.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/goals/domain/goal_progress.dart';
import 'package:forge/features/goals/domain/goal_progress_mode.dart';
import 'package:forge/features/goals/presentation/goal_labels.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Maps a domain [GoalProgress] onto the shared [ProgressViewState] so goal and
/// roadmap progress is presented through the canonical Foundry `ProgressView`
/// explainable-metric contract (`UXR-FND-007`, `UXR-SCR-006`).
///
/// The mapping is the single place goal progress becomes an explainable metric:
/// it always exposes the transparent formula, the eligible-topic count, and the
/// completed/total weight (numerator/denominator) that R-GOAL-004 requires, and
/// it never renders a misleading 0% — a non-computable surface resolves to the
/// [ProgressViewKind.noData] state with the neutral "not started" explanation.
ProgressViewState goalProgressViewState(
  AppLocalizations l10n,
  GoalProgress progress, {
  String? label,
}) {
  final bool computable = progress.isComputable;
  final int? percent = computable ? (progress.value! * 100).round() : null;

  // Numerator/denominator (`UXR-FND-007`): the completed/total eligible weight
  // for a derived surface, or the manual value scaled to 100 for a manual one.
  // These are deliberately distinct from the percent value label so the ring's
  // headline value is never double-printed as a fact.
  final num? numerator;
  final num? denominator;
  if (progress.mode == GoalProgressMode.manual) {
    numerator = percent;
    denominator = percent == null ? null : 100;
  } else if (computable) {
    numerator = progress.completedWeight;
    denominator = progress.totalWeight;
  } else {
    numerator = null;
    denominator = null;
  }

  return ProgressViewState(
    label: label ?? l10n.goalProgressHeading,
    kind: computable ? ProgressViewKind.determinate : ProgressViewKind.noData,
    value: progress.value,
    numerator: numerator,
    denominator: denominator,
    valueLabel: computable ? l10n.goalProgressPercent(percent!) : null,
    // The transparent derivation (R-GOAL-004), always visible even when the
    // surface is not computable so the explanation is never opaque.
    formulaLabel: l10n.goalProgressFormulaLabel(progress.formula),
    filtersLabel: l10n.goalProgressLeafCount(progress.eligibleCount),
    exclusionsLabel: l10n.goalProgressWeights(
      _fmt(progress.completedWeight),
      _fmt(progress.totalWeight),
    ),
    noDataLabel: computable ? null : l10n.goalProgressNotStarted,
    detailLabel: l10n.progressViewDetails,
    // The explainable facts above (fraction, formula, eligible count, weights)
    // are themselves the text alternative to the decorative ring
    // (`UXR-FND-007`); a redundant table would only re-print the same values.
    tableRows: const <ProgressTableRow>[],
  );
}

/// The transparent progress surface for a goal or roadmap (R-GOAL-004),
/// rendered through the shared Foundry [ProgressView] (`UXR-FND-007`).
///
/// It always shows how the value was derived — the human-readable formula, the
/// eligible-topic count, and the completed/total weight — and a reachable
/// "View details" explanation. When no progress is computable it says
/// "not started / no computable progress" rather than a misleading 0%. The ring
/// is decorative; the value and derivation are text so color is never the sole
/// signal (ux-design §5, §11; `UXR-FND-007`).
final class GoalProgressCard extends StatelessWidget {
  const GoalProgressCard({required this.progress, super.key});

  final GoalProgress progress;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ProgressViewState state = goalProgressViewState(l10n, progress);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(ForgeSpacing.md),
        child: ProgressView(
          state: state,
          intents: _GoalProgressIntents(
            () => _showDetail(context, l10n, state),
          ),
        ),
      ),
    );
  }

  void _showDetail(
    BuildContext context,
    AppLocalizations l10n,
    ProgressViewState state,
  ) {
    unawaited(
      showDialog<void>(
        context: context,
        builder: (BuildContext context) => AlertDialog(
          title: Text(state.label),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              if (state.valueLabel != null) Text(state.valueLabel!),
              if (state.formulaLabel != null) Text(state.formulaLabel!),
              if (state.filtersLabel != null) Text(state.filtersLabel!),
              if (state.exclusionsLabel != null) Text(state.exclusionsLabel!),
              if (state.noDataLabel != null) Text(state.noDataLabel!),
            ],
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(l10n.actionClose),
            ),
          ],
        ),
      ),
    );
  }
}

String _fmt(num value) {
  if (value is int || value == value.roundToDouble()) {
    return value.toInt().toString();
  }
  return value.toStringAsFixed(2);
}

/// A [ProgressViewIntents] adapter that surfaces the explainable-metric detail.
final class _GoalProgressIntents implements ProgressViewIntents {
  const _GoalProgressIntents(this.onDetail);

  final VoidCallback onDetail;

  @override
  void detailRequested() => onDetail();
}

/// A compact, presentation-only per-section aggregation label (R-GOAL-004).
/// Sections carry no completion weight of their own; this simply reports the
/// aggregation of eligible descendant topic weights using the identical
/// formula, so it can never diverge from or double-count against the total.
final class SectionAggregationChip extends StatelessWidget {
  const SectionAggregationChip({required this.aggregation, super.key});

  final GoalProgress aggregation;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final String valueText = GoalLabels.progressValue(l10n, aggregation);
    return Tooltip(
      message: l10n.goalSectionAggregationTooltip(aggregation.eligibleCount),
      child: Chip(
        label: Text(valueText),
        visualDensity: VisualDensity.compact,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    );
  }
}
