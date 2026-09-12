import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/navigation/forge_navigation_safety.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/core/ui/components/section.dart';
import 'package:forge/core/ui/components/state_view.dart';
import 'package:forge/core/ui/forge_messenger.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/planner/domain/planner_repository.dart';
import 'package:forge/features/planner/domain/planning_reference_type.dart';
import 'package:forge/features/planner/presentation/planner_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// The accessible daily planning record for the active planning day, migrated
/// to the Forge Foundry composed anatomy (`UXR-SCR-007`, `UXR-SCR-009`,
/// R-PLAN-001..005).
///
/// The Planner tab is agenda-first: the day's linked work leads on compact and
/// stands beside the record editor on desktop, where a prominent date
/// navigation bar moves between planning days (`UXR-SCR-007`, R-PLAN-005). It
/// renders the single area-scoped daily record for the default Life Area — its
/// three named free-text sections — and a carry-forward preview that lists the
/// previous day's incomplete references and states plainly that **task dates
/// will not change**, applying the carry without any silent reschedule
/// (R-PLAN-003). Every non-populated state (unavailable, loading, command
/// failure) renders through the shared [StateView] (`UXR-SCR-009`, `UXR-STA-001`),
/// and content is reconstructed from the local generation so it is available
/// offline (R-GEN-001).
final class PlannerScreen extends ConsumerWidget {
  const PlannerScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;

    ref.listen<PlannerFeedback>(plannerActionsProvider, (
      _,
      PlannerFeedback next,
    ) {
      if (next is PlannerFeedbackSaved) {
        showForgeMessage(context, l10n.plannerSaved);
        ref.read(plannerActionsProvider.notifier).dismiss();
      } else if (next is PlannerFeedbackError) {
        showForgeMessage(
          context,
          l10n.errorUnexpected,
          tier: ForgeMessageTier.blocking,
        );
        ref.read(plannerActionsProvider.notifier).dismiss();
      }
    });

    if (!ref.watch(plannerConfiguredProvider)) {
      return StateView(
        autofocus: false,
        state: StateViewState(
          kind: StateViewKind.permission,
          title: l10n.navPlanner,
          explanation: l10n.plannerUnavailable,
        ),
        intents: const _NoopStateIntents(),
      );
    }

    final AsyncValue<PlannerDailyView?> daily = ref.watch(plannerDailyProvider);
    return daily.when(
      loading: () => StateView(
        autofocus: false,
        state: StateViewState(
          kind: StateViewKind.loading,
          title: l10n.navPlanner,
          explanation: l10n.plannerFormLabel,
        ),
        intents: const _NoopStateIntents(),
      ),
      error: (Object error, _) => StateView(
        autofocus: false,
        state: StateViewState(
          kind: StateViewKind.error,
          title: l10n.errorTitle,
          explanation: l10n.errorUnexpected,
          primaryActionLabel: l10n.actionRetry,
        ),
        intents: _RetryStateIntents(
          () => ref.read(plannerDailyProvider.notifier).reload(),
        ),
      ),
      data: (PlannerDailyView? view) {
        if (view == null) {
          return StateView(
            autofocus: false,
            state: StateViewState(
              kind: StateViewKind.permission,
              title: l10n.navPlanner,
              explanation: l10n.plannerUnavailable,
            ),
            intents: const _NoopStateIntents(),
          );
        }
        return _PlannerDailyBody(
          key: ValueKey<String>('planner-${view.periodKey}'),
          view: view,
        );
      },
    );
  }
}

/// The stateful editor for one planning day's three named sections plus the
/// agenda-first composition and date navigation. Its controllers are seeded
/// from the persisted record and owned for the lifetime of the day's
/// [ValueKey], so navigating to another day rebuilds them cleanly.
final class _PlannerDailyBody extends ConsumerStatefulWidget {
  const _PlannerDailyBody({required this.view, super.key});

  final PlannerDailyView view;

  @override
  ConsumerState<_PlannerDailyBody> createState() => _PlannerDailyBodyState();
}

class _PlannerDailyBodyState extends ConsumerState<_PlannerDailyBody> {
  late final TextEditingController _morning;
  late final TextEditingController _daily;
  late final TextEditingController _evening;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _morning = TextEditingController(text: widget.view.morningPlanMd);
    _daily = TextEditingController(text: widget.view.dailyPlanMd);
    _evening = TextEditingController(text: widget.view.eveningReflectionMd);
  }

  @override
  void dispose() {
    _morning.dispose();
    _daily.dispose();
    _evening.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    await ref
        .read(plannerActionsProvider.notifier)
        .saveDaily(
          lifeAreaId: widget.view.lifeAreaId,
          periodKey: widget.view.periodKey,
          morningPlanMd: _morning.text,
          dailyPlanMd: _daily.text,
          eveningReflectionMd: _evening.text,
        );
    if (mounted) {
      setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool isDesktop =
            constraints.maxWidth >= ForgeBreakpoints.expanded;
        return FocusTraversalGroup(
          child: Semantics(
            label: l10n.plannerFormLabel,
            child: ListView(
              restorationId: 'content-planner',
              padding: const EdgeInsets.all(ForgeSpacing.lg),
              children: <Widget>[
                _Header(periodKey: widget.view.periodKey),
                const SizedBox(height: ForgeSpacing.sm),
                _DateNavigationBar(
                  periodKey: widget.view.periodKey,
                  prominent: isDesktop,
                ),
                const SizedBox(height: ForgeSpacing.lg),
                if (isDesktop)
                  _desktopLayout(context)
                else
                  _compactLayout(context),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Compact is one agenda-first stream: the linked-work agenda leads, then the
  /// record's free-text sections (R-PLAN-005 agenda-first).
  Widget _compactLayout(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: ForgeSizes.formMaxWidth),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _AgendaSection(
              targetPeriodKey: widget.view.periodKey,
              lifeAreaId: widget.view.lifeAreaId,
            ),
            const SizedBox(height: ForgeSpacing.lg),
            _recordEditor(context),
          ],
        ),
      ),
    );
  }

  /// Desktop places the agenda beside the record editor beneath the prominent
  /// date navigation bar (period navigation + agenda, `UXR-SCR-007`).
  Widget _desktopLayout(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: _AgendaSection(
            targetPeriodKey: widget.view.periodKey,
            lifeAreaId: widget.view.lifeAreaId,
          ),
        ),
        const SizedBox(width: ForgeSpacing.xl),
        Expanded(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: ForgeSizes.formMaxWidth,
            ),
            child: _recordEditor(context),
          ),
        ),
      ],
    );
  }

  Widget _recordEditor(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _SectionField(
          controller: _morning,
          label: l10n.plannerMorningLabel,
          hint: l10n.plannerMorningHint,
        ),
        const SizedBox(height: ForgeSpacing.lg),
        _SectionField(
          controller: _daily,
          label: l10n.plannerDailyLabel,
          hint: l10n.plannerDailyHint,
        ),
        const SizedBox(height: ForgeSpacing.lg),
        _SectionField(
          controller: _evening,
          label: l10n.plannerEveningLabel,
          hint: l10n.plannerEveningHint,
        ),
        const SizedBox(height: ForgeSpacing.lg),
        Align(
          alignment: Alignment.centerRight,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: ForgeSizes.minimumInteractiveDimension,
            ),
            child: FilledButton.icon(
              onPressed: _saving ? null : () => unawaited(_save()),
              icon: _saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.save_outlined),
              label: Text(l10n.plannerSave),
            ),
          ),
        ),
      ],
    );
  }
}

/// The composed heading. Opening the route moves focus to the heading before
/// its content (`UXR-A11Y-003`), then the planning date is shown beneath it.
final class _Header extends StatelessWidget {
  const _Header({required this.periodKey});

  final String periodKey;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        ForgeHeadingFocus(
          debugLabel: 'planner-heading',
          child: Text(l10n.navPlanner, style: theme.textTheme.headlineSmall),
        ),
        const SizedBox(height: ForgeSpacing.xxs),
        Text(
          l10n.plannerPlanningDate(periodKey),
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

/// Keyboard-reachable date navigation (`UXR-SCR-007`, R-PLAN-005). On compact
/// it is a compact row of icon buttons; on desktop it is a prominent labelled
/// bar. Moving between days changes the session-local selection only; no record
/// is mutated by navigating.
final class _DateNavigationBar extends ConsumerWidget {
  const _DateNavigationBar({required this.periodKey, required this.prominent});

  final String periodKey;
  final bool prominent;

  void _goto(WidgetRef ref, String? day) {
    ref.read(plannerSelectedDayProvider.notifier).select(day);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final LocalDate current = LocalDate.parse(periodKey);
    final String previous = current.addDays(-1).iso;
    final String next = current.addDays(1).iso;
    final String today = ref.watch(plannerCurrentDayProvider);
    final bool isToday = periodKey == today;

    final Widget previousButton = prominent
        ? OutlinedButton.icon(
            onPressed: () => _goto(ref, previous),
            icon: const Icon(Icons.chevron_left),
            label: Text(l10n.plannerPreviousDay),
          )
        : IconButton(
            onPressed: () => _goto(ref, previous),
            icon: const Icon(Icons.chevron_left),
            tooltip: l10n.plannerPreviousDay,
          );

    final Widget nextButton = prominent
        ? OutlinedButton.icon(
            onPressed: () => _goto(ref, next),
            icon: const Icon(Icons.chevron_right),
            label: Text(l10n.plannerNextDay),
          )
        : IconButton(
            onPressed: () => _goto(ref, next),
            icon: const Icon(Icons.chevron_right),
            tooltip: l10n.plannerNextDay,
          );

    final Widget todayButton = TextButton(
      onPressed: isToday ? null : () => _goto(ref, null),
      child: Text(l10n.plannerToday),
    );

    return Semantics(
      container: true,
      label: l10n.plannerDateNavigationLabel,
      child: Row(
        children: <Widget>[
          previousButton,
          const SizedBox(width: ForgeSpacing.xs),
          if (prominent) ...<Widget>[
            Expanded(
              child: Text(
                periodKey,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            const SizedBox(width: ForgeSpacing.xs),
          ] else
            const Spacer(),
          todayButton,
          const SizedBox(width: ForgeSpacing.xs),
          nextButton,
        ],
      ),
    );
  }
}

/// The agenda-first section: the day's linked references, with the carry-forward
/// preview available from the section heading action (`UXR-SCR-007`,
/// R-PLAN-002, R-PLAN-003).
final class _AgendaSection extends ConsumerWidget {
  const _AgendaSection({
    required this.targetPeriodKey,
    required this.lifeAreaId,
  });

  final String targetPeriodKey;
  final LifeAreaId lifeAreaId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final AsyncValue<List<PlannerAgendaItem>> agenda = ref.watch(
      plannerAgendaProvider,
    );
    final List<PlannerAgendaItem> items = agenda.maybeWhen(
      data: (List<PlannerAgendaItem> list) => list,
      orElse: () => const <PlannerAgendaItem>[],
    );

    return Section(
      state: SectionViewState(
        title: l10n.plannerAgendaTitle,
        count: items.isEmpty ? null : items.length,
        kind: items.isEmpty ? SectionKind.empty : SectionKind.normal,
        emptyLabel: l10n.plannerAgendaEmpty,
        actionLabel: l10n.plannerCarryForward,
      ),
      intents: _AgendaSectionIntents(
        onCarryForward: () => _openCarryForward(context, ref),
      ),
      child: Semantics(
        label: l10n.plannerAgendaLabel,
        container: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            for (final PlannerAgendaItem item in items)
              Padding(
                padding: const EdgeInsets.only(bottom: ForgeSpacing.xxs),
                child: _AgendaTile(item: item),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _openCarryForward(BuildContext context, WidgetRef ref) {
    return showDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) => _CarryForwardDialog(
        targetPeriodKey: targetPeriodKey,
        lifeAreaId: lifeAreaId,
      ),
    );
  }
}

/// One agenda reference, shown as an icon + reference-kind label + opaque id,
/// with a "carried forward" badge for the carried subset so it is auditable and
/// never presented as new work (R-PLAN-003).
final class _AgendaTile extends ConsumerWidget {
  const _AgendaTile({required this.item});

  final PlannerAgendaItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final String typeLabel = _referenceLabel(l10n, item.referenceType);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(ForgeRadii.control),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minHeight: ForgeSizes.minimumInteractiveDimension,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: ForgeSpacing.sm,
            vertical: ForgeSpacing.xs,
          ),
          child: Row(
            children: <Widget>[
              ExcludeSemantics(
                child: Icon(
                  _referenceIcon(item.referenceType),
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: ForgeSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(typeLabel),
                    _ReferenceTitle(
                      type: item.referenceType,
                      entityId: item.entityId,
                    ),
                    if (item.isCarried)
                      Text(
                        l10n.plannerReferenceCarried,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The carry-forward preview dialog: it lists the previous day's incomplete
/// references, states plainly that **task dates will not change**, and carries
/// only the user-selected subset — recording the carry relation with no silent
/// reschedule (`UXR-SCR-007`, R-PLAN-003).
final class _CarryForwardDialog extends ConsumerStatefulWidget {
  const _CarryForwardDialog({
    required this.targetPeriodKey,
    required this.lifeAreaId,
  });

  final String targetPeriodKey;
  final LifeAreaId lifeAreaId;

  @override
  ConsumerState<_CarryForwardDialog> createState() =>
      _CarryForwardDialogState();
}

class _CarryForwardDialogState extends ConsumerState<_CarryForwardDialog> {
  final Set<String> _selected = <String>{};
  bool _seeded = false;
  bool _applying = false;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final AsyncValue<PlannerCarryForwardPreview> preview = ref.watch(
      plannerCarryForwardPreviewProvider,
    );

    return AlertDialog(
      scrollable: true,
      title: Text(l10n.plannerCarryForwardTitle),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: preview.when(
          loading: () => const SizedBox(
            height: 96,
            child: Center(child: CircularProgressIndicator()),
          ),
          error: (Object error, _) => Text(l10n.errorUnexpected),
          data: (PlannerCarryForwardPreview data) =>
              _content(context, l10n, data),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: _applying ? null : () => Navigator.of(context).pop(),
          child: Text(l10n.dialogCancel),
        ),
        FilledButton(
          onPressed: _canConfirm(preview) ? () => _confirm(preview) : null,
          child: _applying
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(l10n.plannerCarryForwardConfirm),
        ),
      ],
    );
  }

  Widget _content(
    BuildContext context,
    AppLocalizations l10n,
    PlannerCarryForwardPreview data,
  ) {
    final ThemeData theme = Theme.of(context);
    // Seed the selection with every candidate on first render.
    if (!_seeded) {
      _seeded = true;
      _selected.addAll(
        data.candidates.map((CarryForwardCandidate c) => c.entry.id),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        // The non-negotiable promise, stated plainly and up front
        // (`UXR-SCR-007`).
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            ExcludeSemantics(
              child: Icon(
                Icons.info_outline,
                size: 18,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(width: ForgeSpacing.xs),
            Expanded(
              child: Text(
                l10n.plannerCarryForwardDatesUnchanged,
                style: theme.textTheme.bodyMedium,
              ),
            ),
          ],
        ),
        const SizedBox(height: ForgeSpacing.sm),
        if (!data.hasCandidates)
          Text(
            l10n.plannerCarryForwardEmpty,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          )
        else ...<Widget>[
          Text(
            l10n.plannerCarryForwardBody(data.sourceDay),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: ForgeSpacing.xs),
          for (final CarryForwardCandidate candidate in data.candidates)
            CheckboxListTile(
              value: _selected.contains(candidate.entry.id),
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(_referenceLabel(l10n, candidate.entry.referenceType)),
                  _ReferenceTitle(
                    type: candidate.entry.referenceType,
                    entityId: candidate.entry.entityId,
                  ),
                ],
              ),
              controlAffinity: ListTileControlAffinity.leading,
              onChanged: _applying
                  ? null
                  : (bool? checked) {
                      setState(() {
                        if (checked ?? false) {
                          _selected.add(candidate.entry.id);
                        } else {
                          _selected.remove(candidate.entry.id);
                        }
                      });
                    },
            ),
        ],
      ],
    );
  }

  bool _canConfirm(AsyncValue<PlannerCarryForwardPreview> preview) {
    if (_applying) {
      return false;
    }
    final PlannerCarryForwardPreview? data = preview.value;
    return data != null && data.hasCandidates && _selected.isNotEmpty;
  }

  Future<void> _confirm(AsyncValue<PlannerCarryForwardPreview> preview) async {
    final PlannerCarryForwardPreview? data = preview.value;
    if (data == null || data.sourcePeriodId == null || _selected.isEmpty) {
      return;
    }
    setState(() => _applying = true);
    final int carried = await ref
        .read(plannerActionsProvider.notifier)
        .carryForward(
          lifeAreaId: widget.lifeAreaId,
          targetPeriodKey: widget.targetPeriodKey,
          sourcePeriodId: data.sourcePeriodId!,
          sourceEntryIds: _selected.toList(growable: false),
        );
    if (!mounted) {
      return;
    }
    setState(() => _applying = false);
    if (carried >= 0) {
      final AppLocalizations l10n = context.l10n;
      showForgeMessage(context, l10n.plannerCarryForwardApplied(carried));
      Navigator.of(context).pop();
    }
  }
}

/// Displays a resolved title without leaking an opaque id into the planner.
/// Missing/unavailable targets remain explicit so a stale plan is not mistaken
/// for a successfully resolved item.
final class _ReferenceTitle extends ConsumerWidget {
  const _ReferenceTitle({required this.type, required this.entityId});

  final PlanningReferenceType type;
  final String entityId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final String? title = ref
        .watch(plannerReferenceTitleFamily('${type.wire}|$entityId'))
        .value;
    return Text(
      title?.trim().isNotEmpty == true
          ? title!
          : l10n.noteLinkTargetUnavailable,
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    );
  }
}

String _referenceLabel(AppLocalizations l10n, PlanningReferenceType type) {
  return switch (type) {
    PlanningReferenceType.task => l10n.plannerReferenceTask,
    PlanningReferenceType.goal => l10n.plannerReferenceGoal,
    PlanningReferenceType.habit => l10n.plannerReferenceHabit,
    PlanningReferenceType.note => l10n.plannerReferenceNote,
  };
}

IconData _referenceIcon(PlanningReferenceType type) {
  return switch (type) {
    PlanningReferenceType.task => Icons.check_circle_outline,
    PlanningReferenceType.goal => Icons.flag_outlined,
    PlanningReferenceType.habit => Icons.repeat,
    PlanningReferenceType.note => Icons.description_outlined,
  };
}

/// One labelled, multiline free-text section. The label carries the meaning so
/// the field is understandable without color (NFR-A11Y-001/003).
final class _SectionField extends StatelessWidget {
  const _SectionField({
    required this.controller,
    required this.label,
    required this.hint,
  });

  final TextEditingController controller;
  final String label;
  final String hint;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      minLines: 3,
      maxLines: null,
      keyboardType: TextInputType.multiline,
      textInputAction: TextInputAction.newline,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        alignLabelWithHint: true,
        border: const OutlineInputBorder(),
      ),
    );
  }
}

/// Routes the agenda section's heading action to the carry-forward preview.
final class _AgendaSectionIntents implements SectionIntents {
  const _AgendaSectionIntents({required this.onCarryForward});

  final VoidCallback onCarryForward;

  @override
  void actionInvoked() => onCarryForward();

  @override
  void collapseToggled() {}

  @override
  void retryRequested() {}
}

/// A [StateViewIntents] that routes the error-state primary action to retry.
final class _RetryStateIntents implements StateViewIntents {
  const _RetryStateIntents(this.onRetry);

  final VoidCallback onRetry;

  @override
  void primaryActionInvoked() => onRetry();

  @override
  void secondaryActionInvoked() {}
}

/// An inert [StateViewIntents] for states that offer no action.
final class _NoopStateIntents implements StateViewIntents {
  const _NoopStateIntents();

  @override
  void primaryActionInvoked() {}

  @override
  void secondaryActionInvoked() {}
}
