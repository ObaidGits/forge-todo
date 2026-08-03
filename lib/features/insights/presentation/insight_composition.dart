import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/ui/components/progress_view.dart';
import 'package:forge/core/ui/components/section.dart';
import 'package:forge/core/ui/components/state_view.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/insights/domain/insight_period.dart';
import 'package:forge/features/insights/presentation/insights_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Shared Foundry composition pieces for the Dashboard and Insights surfaces
/// (`UXR-SCR-008`, `UXR-FND-007`, `UXR-SCR-009`).
///
/// Both surfaces follow the same composed anatomy — summary → modules → tables,
/// one column on compact — so the period toggle, the responsive explainable
/// metric grid, and the shared state intents live here rather than being
/// duplicated per screen.

/// The weekly/monthly period toggle. A segmented control keeps both options
/// visible and keyboard-operable; the text labels carry the meaning, never
/// color alone (`UXR-A11Y-001`, `UXR-CMP-004`).
final class InsightPeriodToggle extends ConsumerWidget {
  const InsightPeriodToggle({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final InsightPeriodKind selected = ref.watch(insightPeriodProvider);
    return Semantics(
      container: true,
      label: l10n.insightsPeriodLabel,
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minHeight: ForgeSizes.minimumInteractiveDimension,
        ),
        child: SegmentedButton<InsightPeriodKind>(
          segments: <ButtonSegment<InsightPeriodKind>>[
            ButtonSegment<InsightPeriodKind>(
              value: InsightPeriodKind.weekly,
              label: Text(l10n.insightsWeekly),
              icon: const Icon(Icons.view_week_outlined),
            ),
            ButtonSegment<InsightPeriodKind>(
              value: InsightPeriodKind.monthly,
              label: Text(l10n.insightsMonthly),
              icon: const Icon(Icons.calendar_view_month_outlined),
            ),
          ],
          selected: <InsightPeriodKind>{selected},
          onSelectionChanged: (Set<InsightPeriodKind> selection) =>
              ref.read(insightPeriodProvider.notifier).select(selection.first),
        ),
      ),
    );
  }
}

/// One explainable metric rendered as the shared [ProgressView] inside a module
/// card, with a reachable "view details" dialog exposing the full explanation
/// (`UXR-FND-007`). The ring is decorative; every fact is text.
final class ExplainableMetricCard extends StatelessWidget {
  const ExplainableMetricCard({required this.state, super.key});

  final ProgressViewState state;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(ForgeSpacing.md),
        child: ProgressView(
          state: state,
          intents: _MetricDetailIntents(() => _showDetail(context)),
        ),
      ),
    );
  }

  void _showDetail(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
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
              if (state.fractionText.isNotEmpty) Text(state.fractionText),
              if (state.rangeLabel != null) Text(state.rangeLabel!),
              if (state.filtersLabel != null) Text(state.filtersLabel!),
              if (state.formulaLabel != null) Text(state.formulaLabel!),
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

/// A responsive one-column (compact) / two-column (medium+) grid of explainable
/// metric modules (`UXR-SCR-008` — summary → modules → tables, one column on
/// compact). Modules keep a uniform width per row so the layout never overlaps
/// or clips at any supported width (`UXR-SCR-009`).
final class MetricModuleGrid extends StatelessWidget {
  const MetricModuleGrid({required this.modules, super.key});

  final List<Widget> modules;

  @override
  Widget build(BuildContext context) {
    if (modules.isEmpty) {
      return const SizedBox.shrink();
    }
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // One column on compact; two columns once the shell has medium width.
        final int columns = constraints.maxWidth >= ForgeBreakpoints.compact
            ? 2
            : 1;
        if (columns == 1) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              for (int i = 0; i < modules.length; i++) ...<Widget>[
                if (i > 0) const SizedBox(height: ForgeSpacing.md),
                modules[i],
              ],
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            for (int i = 0; i < modules.length; i += columns) ...<Widget>[
              if (i > 0) const SizedBox(height: ForgeSpacing.md),
              Row(
                // Top-aligned so modules size to their natural height without
                // an IntrinsicHeight pass (which mis-sizes wrapping metric text).
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  for (int c = 0; c < columns; c++) ...<Widget>[
                    if (c > 0) const SizedBox(width: ForgeSpacing.md),
                    Expanded(
                      child: i + c < modules.length
                          ? modules[i + c]
                          : const SizedBox.shrink(),
                    ),
                  ],
                ],
              ),
            ],
          ],
        );
      },
    );
  }
}

/// A [ProgressViewIntents] that opens the explainable-metric detail.
final class _MetricDetailIntents implements ProgressViewIntents {
  const _MetricDetailIntents(this.onDetail);

  final VoidCallback onDetail;

  @override
  void detailRequested() => onDetail();
}

/// A [SectionIntents] that runs a single optional action and otherwise inert.
final class StaticSectionIntents implements SectionIntents {
  const StaticSectionIntents();

  @override
  void actionInvoked() {}

  @override
  void collapseToggled() {}

  @override
  void retryRequested() {}
}

/// A [StateViewIntents] running a single primary action (retry).
final class RetryStateIntents implements StateViewIntents {
  const RetryStateIntents(this.onPrimary);

  final VoidCallback onPrimary;

  @override
  void primaryActionInvoked() => onPrimary();

  @override
  void secondaryActionInvoked() {}
}

/// An inert [StateViewIntents] for states that offer no action.
final class InertStateIntents implements StateViewIntents {
  const InertStateIntents();

  @override
  void primaryActionInvoked() {}

  @override
  void secondaryActionInvoked() {}
}
