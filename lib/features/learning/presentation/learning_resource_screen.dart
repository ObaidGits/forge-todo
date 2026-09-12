import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/ui/components/action_row.dart';
import 'package:forge/core/ui/components/presentation_contracts.dart';
import 'package:forge/core/ui/components/progress_view.dart';
import 'package:forge/core/ui/components/section.dart';
import 'package:forge/core/ui/components/state_view.dart';
import 'package:forge/core/ui/forge_messenger.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/core/ui/reachability_slots.dart';
import 'package:forge/features/learning/domain/learning_item.dart';
import 'package:forge/features/learning/domain/learning_policies.dart';
import 'package:forge/features/learning/domain/learning_progress_mode.dart';
import 'package:forge/features/learning/presentation/learning_labels.dart';
import 'package:forge/features/learning/presentation/learning_providers.dart';
import 'package:forge/features/learning/presentation/learning_source_open.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// The detail surface for one Learning Resource, migrated to the Forge Foundry
/// composed anatomy (`UXR-SCR-006`, `UXR-SCR-001`, `UXR-SCR-009`).
///
/// It composes a focus-on-open route heading (`UXR-SCR-001` (a)), the resource
/// type/status, its transparent progress via the shared [ProgressView], an
/// explicit **Resume** action that opens the resume item without changing it
/// (record without auto-completion, `UXR-SCR-006`), an explicit **Open source**
/// action routed through the URI policy (`UXR-SCR-006`), an in-app study-session
/// control that logs a durable session (R-LEARN-002, R-LEARN-003), and the
/// ordered items in a shared [Section]. Eligible items are shared [ActionRow]s
/// whose completion is a separate control from opening the item detail
/// (list → resource → item, `UXR-SCR-006`); logging a session or opening the
/// source never auto-completes an item (R-LEARN-004). Content is reconstructed
/// from the local generation, so it is available offline (R-GEN-001).
final class LearningResourceScreen extends ConsumerStatefulWidget {
  const LearningResourceScreen({
    required this.resourceId,
    this.remindersSlot,
    this.backlinksSlot,
    super.key,
  });

  final String resourceId;

  /// Injected by the composition root to make reminders reachable from the
  /// study flow (R-NOTIFY-001); null in isolation.
  final ReminderEntrySlotBuilder? remindersSlot;

  /// Injected by the composition root to surface the resource's note backlinks
  /// (R-NOTE-002); null in isolation.
  final BacklinksSlotBuilder? backlinksSlot;

  @override
  ConsumerState<LearningResourceScreen> createState() =>
      _LearningResourceScreenState();
}

class _LearningResourceScreenState
    extends ConsumerState<LearningResourceScreen> {
  final FocusNode _headingFocus = FocusNode(
    debugLabel: 'learn-resource-heading',
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        // Opening the route moves focus to its heading (`UXR-SCR-001` (a)).
        _headingFocus.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _headingFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final AsyncValue<LearningResourceDetail?> detail = ref.watch(
      learningResourceDetailProvider(widget.resourceId),
    );

    ref.listen<LearningFeedback>(learningActionsProvider, (
      _,
      LearningFeedback next,
    ) {
      if (next is LearningFeedbackError) {
        // Blocking: a failure must not auto-dismiss while being read.
        showForgeMessage(
          context,
          l10n.errorUnexpected,
          tier: ForgeMessageTier.blocking,
        );
        ref.read(learningActionsProvider.notifier).dismiss();
      }
    });

    return detail.when(
      loading: () => StateView(
        autofocus: false,
        state: StateViewState(
          kind: StateViewKind.loading,
          title: l10n.navLearningResources,
          explanation: l10n.navLearningResources,
        ),
        intents: const _NoStateIntents(),
      ),
      error: (Object error, _) => StateView(
        autofocus: false,
        state: StateViewState(
          kind: StateViewKind.error,
          title: l10n.navLearningResources,
          explanation: l10n.errorUnexpected,
        ),
        intents: const _NoStateIntents(),
      ),
      data: (LearningResourceDetail? data) {
        if (data == null) {
          return StateView(
            autofocus: false,
            state: StateViewState(
              kind: StateViewKind.empty,
              title: l10n.navLearningResources,
              explanation: l10n.learnResourceNotFound,
            ),
            intents: const _NoStateIntents(),
          );
        }
        return _Detail(
          resourceId: widget.resourceId,
          detail: data,
          headingFocus: _headingFocus,
          remindersSlot: widget.remindersSlot,
          backlinksSlot: widget.backlinksSlot,
        );
      },
    );
  }
}

final class _Detail extends ConsumerWidget {
  const _Detail({
    required this.resourceId,
    required this.detail,
    required this.headingFocus,
    this.remindersSlot,
    this.backlinksSlot,
  });

  final String resourceId;
  final LearningResourceDetail detail;
  final FocusNode headingFocus;
  final ReminderEntrySlotBuilder? remindersSlot;
  final BacklinksSlotBuilder? backlinksSlot;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final String? runningResourceId = ref.watch(learningStudyTimerProvider);
    final bool studying = runningResourceId == resourceId;
    final String? resumeTitle = _resumeTitle(detail);
    final int eligibleCount = detail.items
        .where((LearningItem i) => i.isEligible)
        .length;

    return FocusTraversalGroup(
      child: ListView(
        restorationId: 'content-learn-$resourceId',
        padding: const EdgeInsets.all(ForgeSpacing.md),
        children: <Widget>[
          ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: ForgeSizes.readableContentMaxWidth,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Focus(
                  focusNode: headingFocus,
                  child: Semantics(
                    header: true,
                    child: Text(
                      detail.resource.title,
                      style: theme.textTheme.headlineSmall,
                    ),
                  ),
                ),
                const SizedBox(height: ForgeSpacing.xs),
                Text(
                  <String>[
                    LearningLabels.resourceType(l10n, detail.resource.type),
                    LearningLabels.status(l10n, detail.resource.status),
                  ].join(' · '),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: ForgeSpacing.md),
                ProgressView(
                  state: _progressState(l10n, detail.progress),
                  intents: const _NoProgressIntents(),
                ),
                const SizedBox(height: ForgeSpacing.sm),
                _StudyControls(
                  resourceId: resourceId,
                  studying: studying,
                  resumeItemId: detail.resume.itemId,
                  sessionCount: detail.sessions.length,
                ),
                const SizedBox(height: ForgeSpacing.sm),
                _ResumeControl(
                  resourceId: resourceId,
                  resumeItemId: detail.resume.itemId,
                  resumeTitle: resumeTitle,
                ),
                // A stored source URL is opened only by this explicit,
                // user-initiated action; it is never fetched or auto-opened
                // (`UXR-SCR-006`).
                if (detail.resource.sourceUri != null) ...<Widget>[
                  const SizedBox(height: ForgeSpacing.sm),
                  LearningSourceOpenButton(
                    sourceUri: detail.resource.sourceUri,
                  ),
                ],
                // Reminders are reachable from the study flow (R-NOTIFY-001).
                // The composition root injects the owning notifications widget.
                if (remindersSlot != null) ...<Widget>[
                  const SizedBox(height: ForgeSpacing.sm),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: remindersSlot!.call(resourceId),
                  ),
                ],
                const SizedBox(height: ForgeSpacing.lg),
                Section(
                  state: SectionViewState(
                    title: l10n.learnItemsLabel,
                    kind: detail.items.isEmpty
                        ? SectionKind.empty
                        : SectionKind.normal,
                    count: detail.items.isEmpty ? null : eligibleCount,
                    emptyLabel: l10n.learnNoItems,
                  ),
                  intents: const _NoSectionIntents(),
                  child: detail.items.isEmpty
                      ? null
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            for (final LearningItem item in detail.items)
                              _buildItem(context, ref, l10n, item),
                          ],
                        ),
                ),
                const SizedBox(height: ForgeSpacing.lg),
                backlinksSlot?.call(resourceId) ?? const SizedBox.shrink(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildItem(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
    LearningItem item,
  ) {
    // A section is a structural container, never an eligible progress leaf, so
    // it carries no completion control (R-LEARN-004).
    if (!item.isEligible) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: ForgeSpacing.xs),
        child: Semantics(
          header: true,
          child: Text(
            item.title,
            style: Theme.of(context).textTheme.titleSmall,
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: ForgeSpacing.xxs),
      child: ActionRow(
        key: ValueKey<String>('learn-item-${item.id}'),
        state: ActionRowViewState(
          id: OpaqueRouteId(item.id),
          title: item.title,
          metadata: <String>[if (item.isComplete) l10n.learnItemDone],
          isCompleted: item.isComplete,
          hasMenu: false,
          committedLabel: l10n.learnItemDone,
        ),
        intents: _ItemRowIntents(
          context: context,
          ref: ref,
          resourceId: resourceId,
          l10n: l10n,
        ),
      ),
    );
  }

  ProgressViewState _progressState(
    AppLocalizations l10n,
    LearningProgress progress,
  ) {
    // "Not started / no computable progress" is honestly a no-data state, never
    // a misleading 0% (R-LEARN-004).
    if (!progress.isStarted) {
      return ProgressViewState(
        label: l10n.learnProgressLabel,
        kind: ProgressViewKind.noData,
        noDataLabel: l10n.learnProgressNotStarted,
      );
    }
    final bool derivedCountable =
        progress.mode == LearningProgressMode.derived &&
        progress.eligibleCount > 0;
    return ProgressViewState(
      label: l10n.learnProgressLabel,
      value: progress.fraction.clamp(0.0, 1.0),
      valueLabel: LearningLabels.progress(l10n, progress),
      numerator: derivedCountable ? progress.completedCount : null,
      denominator: derivedCountable ? progress.eligibleCount : null,
      formulaLabel: derivedCountable
          ? l10n.learnProgressCount(
              progress.completedCount,
              progress.eligibleCount,
            )
          : null,
    );
  }

  String? _resumeTitle(LearningResourceDetail detail) {
    final String? resumeId = detail.resume.itemId;
    if (resumeId == null) {
      return null;
    }
    for (final LearningItem item in detail.items) {
      if (item.id == resumeId) {
        return item.title;
      }
    }
    return null;
  }
}

/// The explicit resume affordance. When an incomplete resume point exists it is
/// an actionable control that opens that item detail **without changing it**
/// (R-LEARN-003, `UXR-SCR-006`); when everything is complete it is a calm
/// status line.
final class _ResumeControl extends StatelessWidget {
  const _ResumeControl({
    required this.resourceId,
    required this.resumeItemId,
    required this.resumeTitle,
  });

  final String resourceId;
  final String? resumeItemId;
  final String? resumeTitle;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);

    if (resumeItemId == null || resumeTitle == null) {
      return Text(
        l10n.learnResumeComplete,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      );
    }

    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Semantics(
        button: true,
        label: l10n.learnResumeActionLabel(resumeTitle!),
        child: FilledButton.tonalIcon(
          key: const ValueKey<String>('learn-resume'),
          style: FilledButton.styleFrom(
            minimumSize: const Size.fromHeight(
              ForgeSizes.minimumInteractiveDimension,
            ),
          ),
          onPressed: () =>
              unawaited(context.push('/learn/$resourceId/item/$resumeItemId')),
          icon: const Icon(Icons.play_arrow),
          label: Text('${l10n.learnResumeAction} · $resumeTitle'),
        ),
      ),
    );
  }
}

/// Routes [ActionRow] intents for a learning item: completion toggles
/// complete/reopen (record without auto-completion) and opening pushes the item
/// detail (`UXR-SCR-006`).
final class _ItemRowIntents implements ActionRowIntents {
  _ItemRowIntents({
    required this.context,
    required this.ref,
    required this.resourceId,
    required this.l10n,
  });

  final BuildContext context;
  final WidgetRef ref;
  final String resourceId;
  final AppLocalizations l10n;

  @override
  Future<CommitResult<OpaqueRouteId>> toggleRequested(OpaqueRouteId id) async {
    final LearningActionsController actions = ref.read(
      learningActionsProvider.notifier,
    );
    // Read the current completion from the live projection so the toggle maps
    // to the correct command.
    final LearningResourceDetail? detail = ref
        .read(learningResourceDetailProvider(resourceId))
        .value;
    bool isComplete = false;
    if (detail != null) {
      for (final LearningItem i in detail.items) {
        if (i.id == id.value) {
          isComplete = i.isComplete;
          break;
        }
      }
    }
    final bool ok = isComplete
        ? await actions.reopenItem(resourceId, id.value)
        : await actions.completeItem(resourceId, id.value);
    return ok
        ? CommitCommitted<OpaqueRouteId>(id)
        : CommitFailure<OpaqueRouteId>(l10n.errorUnexpected);
  }

  @override
  void openRequested(OpaqueRouteId id) {
    unawaited(context.push('/learn/$resourceId/item/${id.value}'));
  }

  @override
  void menuRequested(OpaqueRouteId id) {}

  @override
  void moveRequested(OpaqueRouteId id, int delta) {}
}

final class _StudyControls extends ConsumerWidget {
  const _StudyControls({
    required this.resourceId,
    required this.studying,
    required this.resumeItemId,
    required this.sessionCount,
  });

  final String resourceId;
  final bool studying;
  final String? resumeItemId;
  final int sessionCount;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final LearningActionsController actions = ref.read(
      learningActionsProvider.notifier,
    );
    return Row(
      children: <Widget>[
        if (studying)
          FilledButton.icon(
            onPressed: () => unawaited(
              actions.stopStudySession(resourceId, itemId: resumeItemId),
            ),
            icon: const Icon(Icons.stop),
            label: Text(l10n.learnStopStudy),
          )
        else
          FilledButton.tonalIcon(
            onPressed: () => actions.startStudySession(resourceId),
            icon: const Icon(Icons.play_arrow),
            label: Text(l10n.learnStartStudy),
          ),
        const SizedBox(width: ForgeSpacing.md),
        Expanded(
          child: Text(
            studying
                ? l10n.learnStudyingNow
                : l10n.learnSessionCount(sessionCount),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      ],
    );
  }
}

/// A [ProgressViewIntents] for a metric that exposes no reachable detail action.
final class _NoProgressIntents implements ProgressViewIntents {
  const _NoProgressIntents();

  @override
  void detailRequested() {}
}

/// A [SectionIntents] for a static (non-collapsible, non-actionable) section.
final class _NoSectionIntents implements SectionIntents {
  const _NoSectionIntents();

  @override
  void actionInvoked() {}

  @override
  void collapseToggled() {}

  @override
  void retryRequested() {}
}

/// A [StateViewIntents] for states that expose no action.
final class _NoStateIntents implements StateViewIntents {
  const _NoStateIntents();

  @override
  void primaryActionInvoked() {}

  @override
  void secondaryActionInvoked() {}
}
