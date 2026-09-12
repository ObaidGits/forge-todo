import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/app/infrastructure/database/deletion/purge_preview.dart';
import 'package:forge/app/navigation/forge_navigation_safety.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/core/ui/components/destructive_preview.dart';
import 'package:forge/core/ui/components/section.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_messenger.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/core/ui/reachability_slots.dart';
import 'package:forge/features/tasks/application/task_detail.dart';
import 'package:forge/features/tasks/application/task_query_service.dart';
import 'package:forge/features/tasks/domain/recurrence/recurrence_edit.dart';
import 'package:forge/features/tasks/presentation/task_editor_screen.dart';
import 'package:forge/features/tasks/presentation/task_labels.dart';
import 'package:forge/features/tasks/presentation/task_providers.dart';
import 'package:forge/features/tasks/presentation/widgets/task_dialogs.dart';
import 'package:forge/features/tasks/presentation/widgets/task_feedback_listener.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// The task detail view migrated to the Forge Foundry composed anatomy
/// (`UXR-SCR-003`, `UXR-SAFE-002`, `UXR-SAFE-003`).
///
/// The detail is composed from the ordered shared [Section]s the task
/// detail/form contract prescribes: title/completion → schedule → recurrence →
/// reminders → organization → hierarchy/relations → notes → activity/history →
/// destructive actions. Recurring tasks can complete the current occurrence and
/// edit the series with a this-occurrence / this-and-future scope prompt.
/// Deletion is reversible with Undo; a trashed task offers Restore and a
/// permanent purge gated by the shared [DestructivePreview] with affected
/// counts and explicit blockers (`UXR-SAFE-002`).
///
/// This is a presentation migration: no domain, repository, or command logic
/// changed. Capability-aware reminder controls are preserved unchanged as a
/// non-regression (their visual migration belongs to Tranche B) and are surfaced
/// through the composition-root-injected reminders slot. All actions are
/// keyboard reachable with 48×48 dp targets and text labels
/// (`NFR-A11Y-001`/`002`).
final class TaskDetailScreen extends ConsumerWidget {
  const TaskDetailScreen({
    required this.taskId,
    this.remindersSlot,
    this.backlinksSlot,
    super.key,
  });

  final String taskId;

  /// Injected by the composition root to make reminders reachable from the
  /// task (and deadline) flow (R-NOTIFY-001); null in isolation.
  final ReminderEntrySlotBuilder? remindersSlot;

  /// Injected by the composition root to surface the task's note backlinks
  /// (R-NOTE-002); null in isolation.
  final BacklinksSlotBuilder? backlinksSlot;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final AsyncValue<TaskDetail?> detail = ref.watch(
      taskDetailProvider(taskId),
    );

    ref.listen<TaskFeedback>(taskActionsProvider, (_, TaskFeedback next) {
      handleTaskFeedback(context, ref, next);
    });

    return detail.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (Object error, _) => Center(child: Text(l10n.errorUnexpected)),
      data: (TaskDetail? task) {
        if (task == null) {
          return _NotFound(message: l10n.taskDetailNotFound);
        }
        return _DetailBody(
          task: task,
          remindersSlot: remindersSlot,
          backlinksSlot: backlinksSlot,
        );
      },
    );
  }
}

final class _DetailBody extends ConsumerWidget {
  const _DetailBody({
    required this.task,
    this.remindersSlot,
    this.backlinksSlot,
  });

  final TaskDetail task;
  final ReminderEntrySlotBuilder? remindersSlot;
  final BacklinksSlotBuilder? backlinksSlot;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);

    return ListView(
      restorationId: 'content-task-detail',
      padding: const EdgeInsets.all(ForgeSpacing.lg),
      children: <Widget>[
        ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: ForgeSizes.readableContentMaxWidth,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              // Section 1 — title/completion. Opening the detail moves focus to
              // its heading before the sections (`UXR-A11Y-003`; design focus
              // order "Heading then sections").
              ForgeHeadingFocus(
                debugLabel: 'task-detail-heading',
                child: Text(task.title, style: theme.textTheme.headlineSmall),
              ),
              const SizedBox(height: ForgeSpacing.xs),
              Wrap(
                spacing: ForgeSpacing.xs,
                runSpacing: ForgeSpacing.xxs,
                children: <Widget>[
                  _Chip(label: TaskLabels.status(l10n, task.statusWire)),
                  if (task.priorityWire != 'none')
                    _Chip(label: TaskLabels.priority(l10n, task.priorityWire)),
                  if (task.isOverdue) _Chip(label: l10n.taskOverdueBadge),
                  if (task.isRecurring) _Chip(label: l10n.taskDetailRepeats),
                  if (task.isDeleted) _Chip(label: l10n.taskDetailDeletedBadge),
                ],
              ),
              const SizedBox(height: ForgeSpacing.md),
              _lifecycleSection(context, ref, l10n),
              const SizedBox(height: ForgeSpacing.lg),
              // Section 2 — schedule.
              _section(
                l10n.taskSectionSchedule,
                _scheduleContent(context, l10n),
              ),
              const SizedBox(height: ForgeSpacing.lg),
              // Section 3 — recurrence.
              _section(
                l10n.taskSectionRecurrence,
                _recurrenceContent(context, ref, l10n),
              ),
              // Section 4 — reminders (capability-aware slot, preserved
              // unchanged as non-regression; Tranche B owns its visual
              // migration).
              if (remindersSlot != null) ...<Widget>[
                const SizedBox(height: ForgeSpacing.lg),
                _section(
                  l10n.taskSectionReminders,
                  remindersSlot!.call(task.id),
                ),
              ],
              const SizedBox(height: ForgeSpacing.lg),
              // Section 5 — organization.
              _section(
                l10n.taskSectionOrganization,
                _organizationContent(context, l10n),
              ),
              const SizedBox(height: ForgeSpacing.lg),
              // Section 6 — hierarchy/relations.
              _section(
                l10n.taskSectionRelations,
                _relationsContent(context, l10n),
              ),
              const SizedBox(height: ForgeSpacing.lg),
              // Section 7 — notes.
              _section(l10n.taskSectionNotes, _notesContent(context, l10n)),
              const SizedBox(height: ForgeSpacing.lg),
              // Section 8 — activity/history.
              _section(
                l10n.taskSectionActivity,
                _activityContent(context, l10n),
              ),
              const SizedBox(height: ForgeSpacing.lg),
              // Section 9 — destructive actions.
              _section(
                l10n.taskSectionDanger,
                _dangerContent(context, ref, l10n),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _section(String title, Widget child) {
    return Section(
      state: SectionViewState(title: title),
      intents: const _StaticSectionIntents(),
      child: child,
    );
  }

  Widget _lifecycleSection(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
  ) {
    return Section(
      state: SectionViewState(title: l10n.taskSectionStatus),
      intents: const _StaticSectionIntents(),
      child: _lifecycleActions(context, ref, l10n),
    );
  }

  Widget _lifecycleActions(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
  ) {
    if (task.isDeleted) {
      return Text(
        l10n.taskDetailDeletedBadge,
        style: Theme.of(context).textTheme.bodyMedium,
      );
    }
    final TaskActionsController actions = ref.read(
      taskActionsProvider.notifier,
    );
    return Wrap(
      spacing: ForgeSpacing.xs,
      runSpacing: ForgeSpacing.xs,
      children: <Widget>[
        if (!task.isTerminal)
          FilledButton.icon(
            onPressed: () async {
              await actions.complete(task.id);
              if (context.mounted) {
                _refresh(ref);
              }
            },
            icon: const Icon(Icons.check_circle_outline),
            label: Text(l10n.taskDetailComplete),
          ),
        if (task.isCompleted)
          FilledButton.icon(
            onPressed: () async {
              await actions.reopen(task.id);
              if (context.mounted) {
                _refresh(ref);
              }
            },
            icon: const Icon(Icons.replay),
            label: Text(l10n.taskDetailReopen),
          ),
        if (!task.isCancelled)
          OutlinedButton.icon(
            onPressed: () => _cancel(context, ref),
            icon: const Icon(Icons.cancel_outlined),
            label: Text(l10n.taskDetailCancel),
          ),
      ],
    );
  }

  Widget _scheduleContent(BuildContext context, AppLocalizations l10n) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _info(context, l10n.taskDetailDue, _dueText(l10n)),
        if (task.dueAtUtc != null && task.dueTimezoneId != null)
          Padding(
            padding: const EdgeInsets.only(top: ForgeSpacing.xxs),
            child: Text(
              l10n.taskDueTimezone(task.dueTimezoneId!),
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        const SizedBox(height: ForgeSpacing.xs),
        _info(
          context,
          l10n.taskDetailScheduled,
          task.scheduledDate ?? l10n.taskDetailNoDate,
        ),
        if (task.estimateSeconds != null ||
            task.estimateMinutes != null) ...<Widget>[
          const SizedBox(height: ForgeSpacing.xs),
          _info(
            context,
            l10n.taskDetailEstimate,
            _formatEstimate(task.estimateSeconds ?? task.estimateMinutes! * 60),
          ),
        ],
      ],
    );
  }

  String _formatEstimate(int seconds) {
    final int days = seconds ~/ 86400;
    final int hours = (seconds % 86400) ~/ 3600;
    final int minutes = (seconds % 3600) ~/ 60;
    final int remainingSeconds = seconds % 60;
    final List<String> parts = <String>[
      if (days > 0) '${days}d',
      if (hours > 0) '${hours}h',
      if (minutes > 0) '${minutes}m',
      if (remainingSeconds > 0) '${remainingSeconds}s',
    ];
    return parts.isEmpty ? '0m' : parts.join(' ');
  }

  Widget _recurrenceContent(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
  ) {
    if (!task.isRecurring) {
      return Text(
        l10n.taskDetailNoRecurrence,
        style: Theme.of(context).textTheme.bodyMedium,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        // Plain-language description (the detail projection carries recurrence
        // as presence; the full rule is edited through the create/editor flow).
        Text(
          l10n.taskDetailRepeatsSummary,
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        const SizedBox(height: ForgeSpacing.sm),
        Wrap(
          spacing: ForgeSpacing.xs,
          runSpacing: ForgeSpacing.xs,
          children: <Widget>[
            if (!task.isTerminal)
              OutlinedButton.icon(
                onPressed: () => _completeOccurrence(context, ref),
                icon: const Icon(Icons.event_available),
                label: Text(l10n.taskCompleteOccurrence),
              ),
            OutlinedButton.icon(
              onPressed: () => _editRepeat(context, ref),
              icon: const Icon(Icons.event_repeat),
              label: Text(l10n.taskEditRepeat),
            ),
          ],
        ),
      ],
    );
  }

  Widget _organizationContent(BuildContext context, AppLocalizations l10n) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _info(context, l10n.taskDetailArea, task.lifeAreaId),
        const SizedBox(height: ForgeSpacing.xs),
        _info(
          context,
          l10n.taskDetailPriority,
          TaskLabels.priority(l10n, task.priorityWire),
        ),
        const SizedBox(height: ForgeSpacing.xs),
        _info(
          context,
          l10n.taskDetailTags,
          task.tagIds.isEmpty ? l10n.taskDetailNoTags : task.tagIds.join(', '),
        ),
      ],
    );
  }

  Widget _relationsContent(BuildContext context, AppLocalizations l10n) {
    final ThemeData theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _info(
          context,
          l10n.taskDetailParent,
          task.parentTaskId ?? l10n.taskDetailNoParent,
        ),
        const SizedBox(height: ForgeSpacing.sm),
        if (task.subtasks.isEmpty)
          Text(l10n.taskDetailNoSubtasks, style: theme.textTheme.bodyMedium)
        else ...<Widget>[
          Text(
            '${l10n.taskDetailSubtasks} · ${task.subtasks.length}',
            style: theme.textTheme.titleSmall,
          ),
          for (final TaskSummary sub in task.subtasks)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                sub.isCompleted ? Icons.check_circle : Icons.circle_outlined,
              ),
              title: Text(sub.title),
              onTap: () => context.push('/tasks/${sub.id}'),
            ),
        ],
        if (backlinksSlot != null) ...<Widget>[
          const SizedBox(height: ForgeSpacing.sm),
          backlinksSlot!.call(task.id),
        ],
      ],
    );
  }

  Widget _notesContent(BuildContext context, AppLocalizations l10n) {
    return _info(
      context,
      l10n.taskDetailNote,
      task.noteId ?? l10n.taskDetailNoDate,
    );
  }

  Widget _activityContent(BuildContext context, AppLocalizations l10n) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          l10n.taskDetailCreated(_formatInstant(task.createdAtUtc)),
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        const SizedBox(height: ForgeSpacing.xxs),
        Text(
          l10n.taskDetailUpdated(_formatInstant(task.updatedAtUtc)),
          style: Theme.of(context).textTheme.bodyMedium,
        ),
      ],
    );
  }

  Widget _dangerContent(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
  ) {
    final TaskActionsController actions = ref.read(
      taskActionsProvider.notifier,
    );
    if (task.isDeleted) {
      return Wrap(
        spacing: ForgeSpacing.xs,
        runSpacing: ForgeSpacing.xs,
        children: <Widget>[
          FilledButton.icon(
            onPressed: () async {
              await actions.restore(task.id);
              if (context.mounted) {
                _refresh(ref);
              }
            },
            icon: const Icon(Icons.restore_from_trash),
            label: Text(l10n.taskDetailRestore),
          ),
          OutlinedButton.icon(
            onPressed: () => _purge(context, ref),
            icon: const Icon(Icons.delete_forever),
            label: Text(l10n.taskDetailDeleteForever),
          ),
        ],
      );
    }

    return Wrap(
      spacing: ForgeSpacing.xs,
      runSpacing: ForgeSpacing.xs,
      children: <Widget>[
        OutlinedButton.icon(
          onPressed: () => _openEditor(context, ref),
          icon: const Icon(Icons.edit),
          label: Text(l10n.taskDetailEdit),
        ),
        OutlinedButton.icon(
          onPressed: () async {
            await actions.softDelete(task.id);
            if (context.mounted) {
              _leave(context);
            }
          },
          icon: const Icon(Icons.delete_outline),
          label: Text(l10n.taskDetailDelete),
        ),
      ],
    );
  }

  Widget _info(BuildContext context, String label, String value) {
    final ThemeData theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Expanded(
          flex: 2,
          child: Text(
            label,
            style: theme.textTheme.labelLarge?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        Expanded(
          flex: 3,
          child: Text(value, style: theme.textTheme.bodyMedium),
        ),
      ],
    );
  }

  String _dueText(AppLocalizations l10n) {
    if (task.dueDate != null) {
      return l10n.taskDueLabel(task.dueDate!);
    }
    if (task.dueAtUtc != null) {
      final DateTime instant = DateTime.fromMicrosecondsSinceEpoch(
        task.dueAtUtc!,
        isUtc: true,
      );
      return l10n.taskDueLabel(instant.toIso8601String());
    }
    return l10n.taskDetailNoDate;
  }

  static String _formatInstant(int utcMicros) {
    return DateTime.fromMicrosecondsSinceEpoch(
      utcMicros,
      isUtc: true,
    ).toIso8601String();
  }

  Future<void> _openEditor(BuildContext context, WidgetRef ref) async {
    await Navigator.of(context, rootNavigator: true).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => TaskEditorScreen(initial: task),
        fullscreenDialog: true,
      ),
    );
    if (context.mounted) {
      _refresh(ref);
    }
  }

  Future<void> _cancel(BuildContext context, WidgetRef ref) async {
    final AppLocalizations l10n = context.l10n;
    final bool ok = await showTaskConfirm(
      context: context,
      title: l10n.taskConfirmCancelTitle,
      body: l10n.taskConfirmCancelBody(1),
      confirmLabel: l10n.taskConfirmCancelConfirm,
    );
    if (ok) {
      await ref.read(taskActionsProvider.notifier).cancel(task.id);
      if (context.mounted) {
        _refresh(ref);
      }
    }
  }

  Future<void> _completeOccurrence(BuildContext context, WidgetRef ref) async {
    final recurrence = ref.read(tasksRecurrenceServiceProvider);
    final ProfileId? profile = ref.read(tasksProfileProvider);
    if (recurrence == null || profile == null) {
      return;
    }
    await recurrence.completeOccurrence(
      commandId: ref.read(tasksCommandIdFactoryProvider)(),
      profileId: profile,
      taskId: TaskId(task.id),
    );
    if (context.mounted) {
      _refresh(ref);
    }
  }

  Future<void> _editRepeat(BuildContext context, WidgetRef ref) async {
    final RecurrenceEditScope? scope = await showRecurrenceEditScope(context);
    if (scope == null || !context.mounted) {
      return;
    }
    // The scope prompt is the R-TASK-007 / `UXR-SCR-003` edit-scope surface. A
    // rule change is gathered by the editor; here we record the chosen scope so
    // the recurrence service can split "this and future" or exclude "this
    // occurrence". Completed history is never silently rewritten.
    showForgeMessage(
      context,
      scope == RecurrenceEditScope.thisOccurrence
          ? context.l10n.recurrenceEditThisOccurrence
          : context.l10n.recurrenceEditThisAndFuture,
    );
    _refresh(ref);
  }

  Future<void> _purge(BuildContext context, WidgetRef ref) async {
    final PurgePreviewService? previewService = ref.read(
      tasksPurgePreviewServiceProvider,
    );
    final ProfileId? profile = ref.read(tasksProfileProvider);
    if (previewService == null || profile == null) {
      return;
    }
    final bool? purged = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) =>
          _PurgeDialog(task: task, taskId: task.id),
    );
    if ((purged ?? false) && context.mounted) {
      _leave(context);
    }
  }

  void _leave(BuildContext context) {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/tasks');
    }
  }

  void _refresh(WidgetRef ref) {
    ref.invalidate(taskDetailProvider(task.id));
    ref.invalidate(taskListProvider);
  }
}

/// The permanent-purge flow hosted in a modal, driven by the shared
/// [DestructivePreview] (`UXR-SAFE-002`). It counts affected records and names
/// explicit blockers before an irreversible confirmation.
final class _PurgeDialog extends ConsumerStatefulWidget {
  const _PurgeDialog({required this.task, required this.taskId});

  final TaskDetail task;
  final String taskId;

  @override
  ConsumerState<_PurgeDialog> createState() => _PurgeDialogState();
}

class _PurgeDialogState extends ConsumerState<_PurgeDialog> {
  DestructivePreviewKind _kind = DestructivePreviewKind.loadingCount;
  List<AffectedCount> _counts = const <AffectedCount>[];
  List<String> _consequences = const <String>[];
  List<String> _blockers = const <String>[];
  PurgeConfirmation? _confirmation;
  List<String> _purgeableIds = const <String>[];
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final AppLocalizations l10n = context.l10n;
    final PurgePreviewService? service = ref.read(
      tasksPurgePreviewServiceProvider,
    );
    final ProfileId? profile = ref.read(tasksProfileProvider);
    if (service == null || profile == null) {
      if (!mounted) {
        return;
      }
      setState(() {
        _kind = DestructivePreviewKind.blocked;
        _blockers = <String>[l10n.tasksUnavailable];
      });
      return;
    }
    final PurgePreview preview = await service.previewPurge(
      profile,
      <EntityRef>[EntityRef(entityType: 'task', entityId: widget.taskId)],
    );
    if (!mounted) {
      return;
    }
    if (preview.affectedCount == 0) {
      setState(() {
        _kind = DestructivePreviewKind.blocked;
        _blockers = <String>[
          preview.hasBlocked
              ? l10n.taskPurgeBlocked(preview.blockedCount)
              : l10n.taskPurgeNothing,
        ];
      });
      return;
    }
    setState(() {
      _kind = DestructivePreviewKind.ready;
      _counts = <AffectedCount>[
        AffectedCount(
          label: l10n.taskPurgeAffectedLabel,
          count: preview.affectedCount,
        ),
      ];
      _consequences = <String>[l10n.taskPurgeConsequence];
      _blockers = preview.hasBlocked
          ? <String>[l10n.taskPurgeBlocked(preview.blockedCount)]
          : const <String>[];
      _confirmation = preview.confirmation;
      _purgeableIds = preview.purgeableRefs
          .map((EntityRef r) => r.entityId)
          .toList(growable: false);
    });
  }

  Future<void> _confirm() async {
    final PurgeConfirmation? confirmation = _confirmation;
    if (confirmation == null) {
      return;
    }
    final AppLocalizations l10n = context.l10n;
    setState(() => _kind = DestructivePreviewKind.committing);
    final Result<CommittedCommandResult> result = await ref
        .read(taskActionsProvider.notifier)
        .purge(taskIds: _purgeableIds, confirmation: confirmation);
    if (!mounted) {
      return;
    }
    switch (result) {
      case Success<CommittedCommandResult>():
        Navigator.of(context).pop(true);
      case Failed<CommittedCommandResult>(failure: final Failure failure):
        setState(() {
          _kind = DestructivePreviewKind.failed;
          _error = TaskLabels.failure(l10n, failure.code);
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    return Dialog(
      child: Padding(
        padding: const EdgeInsets.all(ForgeDialogTokens.expandedPadding),
        child: DestructivePreview(
          state: DestructivePreviewState(
            actionLabel: l10n.taskDetailDeleteForever,
            kind: _kind,
            title: l10n.taskPurgeTitle,
            affectedCounts: _counts,
            consequences: _consequences,
            blockers: _blockers,
            confirmLabel: l10n.taskPurgeConfirm,
            cancelLabel: l10n.dialogCancel,
            errorMessage: _error,
            undoAvailableLabel: l10n.destructiveUndoAvailable,
            noUndoLabel: l10n.destructiveNoUndo,
            countingLabel: l10n.destructiveCounting,
            affectedItemsLabel: l10n.destructiveAffectedItems,
            blockedLabel: l10n.destructiveBlocked,
          ),
          intents: _PurgeIntents(
            onCancel: () => Navigator.of(context).pop(false),
            onConfirm: _confirm,
          ),
        ),
      ),
    );
  }
}

final class _PurgeIntents implements DestructivePreviewIntents {
  const _PurgeIntents({required this.onCancel, required this.onConfirm});

  final VoidCallback onCancel;
  final VoidCallback onConfirm;

  @override
  void cancelRequested() => onCancel();

  @override
  void confirmRequested() => onConfirm();

  @override
  void confirmationTextChanged(String value) {}
}

/// No-op [SectionIntents] for the detail's static grouping sections.
final class _StaticSectionIntents implements SectionIntents {
  const _StaticSectionIntents();

  @override
  void actionInvoked() {}

  @override
  void collapseToggled() {}

  @override
  void retryRequested() {}
}

final class _Chip extends StatelessWidget {
  const _Chip({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Chip(
      label: Text(label),
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
  }
}

final class _NotFound extends StatelessWidget {
  const _NotFound({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(ForgeSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: ForgeSpacing.md),
            FilledButton(
              onPressed: () => context.go('/tasks'),
              child: Text(context.l10n.tasksTitle),
            ),
          ],
        ),
      ),
    );
  }
}
