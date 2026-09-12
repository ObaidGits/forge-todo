import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/app/infrastructure/database/deletion/purge_preview.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/core/ui/components/action_row.dart';
import 'package:forge/core/ui/components/filter_bar.dart';
import 'package:forge/core/ui/components/presentation_contracts.dart';
import 'package:forge/core/ui/components/state_view.dart';
import 'package:forge/core/ui/forge_messenger.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/core/ui/range_selection.dart';
import 'package:forge/features/tasks/application/task_query_service.dart';
import 'package:forge/features/tasks/application/task_views.dart';
import 'package:forge/features/tasks/presentation/task_editor_screen.dart';
import 'package:forge/features/tasks/presentation/task_labels.dart';
import 'package:forge/features/tasks/presentation/task_providers.dart';
import 'package:forge/features/tasks/presentation/widgets/task_dialogs.dart';
import 'package:forge/features/tasks/presentation/widgets/task_feedback_listener.dart';
import 'package:forge/features/tasks/presentation/widgets/task_filter_bar.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// The accessible, adaptive Tasks list for all in-route views, migrated to the
/// Forge Foundry composed anatomy (`UXR-SCR-001`, `UXR-SCR-002`).
///
/// One screen renders the existing `TaskListView` set — Today, Upcoming,
/// Inbox/No Date, Completed and Trash — plus recalled Saved Filters, switched
/// by the view selector (never as new routes). Each view composes the canonical
/// anatomy: route heading + count, view selector, the shared [FilterBar] active
/// summary + clear, an optional manual-order notice, a virtualized [ActionRow]
/// list, the selection toolbar, and a [StateView] for the empty/loading/error
/// states its state-applicability entry marks `R` (`UXR-STA-001`).
///
/// Behavior is preserved from the pre-Foundry screen: keyboard-first
/// multi-select with atomic bulk actions and affected-count confirmations
/// (`NFR-UX-002`), immediate Undo for reversible actions
/// (`R-TASK-009`, `R-GEN-003`), and fully offline reconstruction from the local
/// generation (`R-GEN-001`, `R-HOME-005`). New in the migration: completion is a
/// separate control from selection (`UXR-SCR-002`), rows are virtualized shared
/// [ActionRow]s (`UXR-SCR-002`, `UXR-STA-005`), and manual-order reorder uses
/// keyboard-accessible move buttons with polite position announcements
/// (`UXR-SCR-002`, `UXR-A11Y-002`).
///
/// State-applicability `N/A` reasons for this route:
///  * Offline/sync — task reads run against the local generation, so cached
///    content always stays visible (`UXR-STA-002`); there is no separate
///    offline empty screen.
///  * Permission/capability — the list itself gates no capability; reminder
///    capability lives on the task detail (Tranche B).
///  * Locked/maintenance — gated by `ForgeScaffold`, not the list body
///    (`UXR-STA-006`).
///  * Draft/conflict — surfaced on the task detail, not the list.
final class TaskListScreen extends ConsumerStatefulWidget {
  const TaskListScreen({
    this.initialView = TaskListView.today,
    this.initialFilter,
    super.key,
  });

  final TaskListView initialView;

  /// When set, the composable filter is applied on first build so the list
  /// opens narrowed (e.g. a recalled saved filter, R-SEARCH-002, R-TASK-008).
  /// When null the existing live filter is left untouched.
  final TaskFilter? initialFilter;

  @override
  ConsumerState<TaskListScreen> createState() => _TaskListScreenState();
}

class _TaskListScreenState extends ConsumerState<TaskListScreen> {
  final FocusNode _headingFocus = FocusNode(debugLabel: 'tasks-heading');

  /// Whether the dedicated manual-order reorder mode is engaged (`UXR-SCR-002`).
  bool _reorderMode = false;

  /// The latest polite reorder announcement carried to assistive technology.
  String _reorderAnnouncement = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      ref.read(taskViewProvider.notifier).set(widget.initialView);
      final TaskFilter? initialFilter = widget.initialFilter;
      if (initialFilter != null) {
        ref.read(taskFilterProvider.notifier).set(initialFilter);
      }
      ref.read(taskSelectionProvider.notifier).clear();
      // Opening the route moves focus to its heading (`UXR-SCR-001` (a)).
      _headingFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _headingFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final AsyncValue<List<TaskSummary>> tasks = ref.watch(taskListProvider);
    final TaskListView view = ref.watch(taskViewProvider);
    final TaskSelectionState selection = ref.watch(taskSelectionProvider);
    final TaskFilter filter = ref.watch(taskFilterProvider);

    // Clear any live selection and leave reorder mode when the view changes.
    ref.listen<TaskListView>(taskViewProvider, (
      TaskListView? previous,
      TaskListView next,
    ) {
      ref.read(taskSelectionProvider.notifier).clear();
      if (_reorderMode) {
        setState(() => _reorderMode = false);
      }
    });

    // Surface reversible Undo offers and errors near the command (R-GEN-003).
    ref.listen<TaskFeedback>(taskActionsProvider, (_, TaskFeedback next) {
      handleTaskFeedback(context, ref, next);
    });

    final List<TaskSummary> list = tasks.value ?? const <TaskSummary>[];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _Header(
          focusNode: _headingFocus,
          view: view,
          count: tasks.hasValue ? list.length : null,
        ),
        _Toolbar(
          view: view,
          selection: selection,
          reorderMode: _reorderMode,
          onNewTask: () => _openEditor(context),
          onToggleSelection: () {
            final TaskSelectionController controller = ref.read(
              taskSelectionProvider.notifier,
            );
            selection.active ? controller.clear() : controller.enter();
          },
          onSelectAll: () => _selectAll(ref),
          canReorder: _canReorder(view),
          onToggleReorder: () {
            setState(() {
              _reorderMode = !_reorderMode;
              _reorderAnnouncement = '';
            });
            if (_reorderMode) {
              ref.read(taskSelectionProvider.notifier).clear();
            }
          },
        ),
        _TaskFilterSummary(filter: filter),
        if (_reorderMode)
          _ManualOrderNotice(announcement: _reorderAnnouncement),
        const Divider(height: 1),
        Expanded(child: _body(context, tasks, view, list, selection)),
        if (!_reorderMode && selection.active && !selection.isEmpty)
          _BulkActionBar(view: view, selection: selection),
      ],
    );
  }

  Widget _body(
    BuildContext context,
    AsyncValue<List<TaskSummary>> tasks,
    TaskListView view,
    List<TaskSummary> list,
    TaskSelectionState selection,
  ) {
    final AppLocalizations l10n = context.l10n;

    if (!ref.read(tasksConfiguredProvider) && !tasks.isLoading) {
      return StateView(
        state: StateViewState(
          kind: StateViewKind.empty,
          title: l10n.tasksTitle,
          explanation: l10n.tasksUnavailable,
        ),
        intents: const _NoStateIntents(),
      );
    }

    // Loading with no cached projection shows a layout skeleton; a reload keeps
    // the current list visible (`UXR-STA-002`, `UXR-STA-003`).
    if (tasks.isLoading && !tasks.hasValue) {
      return StateView(
        state: StateViewState(
          kind: StateViewKind.loading,
          title: l10n.tasksLoadingTitle,
          explanation: l10n.tasksLoadingTitle,
        ),
        intents: const _NoStateIntents(),
      );
    }

    // Command-failure fallback when there is nothing cached to fall back to
    // (`UXR-STA-001`).
    if (tasks.hasError && !tasks.hasValue) {
      return StateView(
        state: StateViewState(
          kind: StateViewKind.error,
          title: l10n.tasksErrorTitle,
          explanation: l10n.tasksErrorBody,
          primaryActionLabel: l10n.actionRetry,
        ),
        intents: _StateActionIntents(
          onPrimary: () => ref.read(taskListProvider.notifier).reload(),
        ),
      );
    }

    if (list.isEmpty) {
      return _emptyState(context, view);
    }

    return _TaskList(
      view: view,
      tasks: list,
      selection: selection,
      reorderMode: _reorderMode,
      onMoved: (String announcement) =>
          setState(() => _reorderAnnouncement = announcement),
    );
  }

  /// The empty state as a prompt to act (`E3`): a forge-voice title, one line
  /// saying what the view is *for*, and the single action that fills it. Every
  /// string is localized; nothing here is assembled in code.
  Widget _emptyState(BuildContext context, TaskListView view) {
    final AppLocalizations l10n = context.l10n;
    final bool filtered = ref.read(taskFilterProvider).activeCount > 0;
    final String title = filtered
        ? l10n.tasksEmptyFilteredTitle
        : switch (view) {
            TaskListView.today => l10n.tasksEmptyTodayTitle,
            TaskListView.upcoming => l10n.tasksEmptyUpcomingTitle,
            TaskListView.inbox => l10n.tasksEmptyInboxTitle,
            TaskListView.completed => l10n.tasksEmptyCompletedTitle,
            TaskListView.trash => l10n.tasksEmptyTrashTitle,
          };
    final String explanation = filtered
        ? l10n.tasksEmptyFilteredBody
        : switch (view) {
            TaskListView.today => l10n.tasksEmptyTodayBody,
            TaskListView.upcoming => l10n.tasksEmptyUpcomingBody,
            TaskListView.inbox => l10n.tasksEmptyInboxBody,
            TaskListView.completed => l10n.tasksEmptyCompletedBody,
            TaskListView.trash => l10n.tasksEmptyTrashBody,
          };
    // Trash/Completed offer no "create first" action; the other views do.
    final bool offersCreate = !view.isTrash && view != TaskListView.completed;
    return StateView(
      state: StateViewState(
        kind: StateViewKind.empty,
        title: title,
        explanation: explanation,
        primaryActionLabel: offersCreate ? l10n.tasksEmptyCreateAction : null,
      ),
      intents: _StateActionIntents(
        onPrimary: offersCreate ? () => _openEditor(context) : null,
      ),
    );
  }

  bool _canReorder(TaskListView view) =>
      view == TaskListView.today ||
      view == TaskListView.upcoming ||
      view == TaskListView.inbox;

  void _selectAll(WidgetRef ref) {
    final List<TaskSummary> list = switch (ref.read(taskListProvider)) {
      AsyncData<List<TaskSummary>>(:final List<TaskSummary> value) => value,
      _ => const <TaskSummary>[],
    };
    ref
        .read(taskSelectionProvider.notifier)
        .selectAll(list.map((TaskSummary t) => t.id));
  }

  Future<void> _openEditor(BuildContext context) async {
    await Navigator.of(context, rootNavigator: true).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => const TaskEditorScreen(),
        fullscreenDialog: true,
      ),
    );
    if (mounted) {
      ref.read(taskListProvider.notifier).reload();
    }
  }
}

/// Localized heading title, disambiguating the Tasks "Today" view from the
/// `/today` destination (`UXR-SCR-002`).
String _headingTitle(AppLocalizations l10n, TaskListView view) =>
    switch (view) {
      TaskListView.today => l10n.tasksTodayViewTitle,
      TaskListView.upcoming => l10n.taskViewUpcoming,
      TaskListView.inbox => l10n.taskViewInbox,
      TaskListView.completed => l10n.taskViewCompleted,
      TaskListView.trash => l10n.taskViewTrash,
    };

/// The route heading + count. The heading is a semantic header and receives
/// focus on open (`UXR-SCR-001` (a)).
final class _Header extends StatelessWidget {
  const _Header({
    required this.focusNode,
    required this.view,
    required this.count,
  });

  final FocusNode focusNode;
  final TaskListView view;
  final int? count;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AppLocalizations l10n = context.l10n;
    final String title = _headingTitle(l10n, view);
    final String heading = count == null ? title : '$title ($count)';
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        ForgeSpacing.md,
        ForgeSpacing.sm,
        ForgeSpacing.md,
        0,
      ),
      child: Focus(
        focusNode: focusNode,
        child: Semantics(
          header: true,
          child: Text(heading, style: theme.textTheme.headlineSmall),
        ),
      ),
    );
  }
}

/// The primary actions row: New task, the view selector, the selection toggle,
/// select-all, and the reorder toggle. Every action is keyboard- and
/// pointer-reachable without a memorized shortcut (`UXR-SCR-001` (b)).
final class _Toolbar extends ConsumerWidget {
  const _Toolbar({
    required this.view,
    required this.selection,
    required this.reorderMode,
    required this.onNewTask,
    required this.onToggleSelection,
    required this.onSelectAll,
    required this.canReorder,
    required this.onToggleReorder,
  });

  final TaskListView view;
  final TaskSelectionState selection;
  final bool reorderMode;
  final VoidCallback onNewTask;
  final VoidCallback onToggleSelection;
  final VoidCallback onSelectAll;
  final bool canReorder;
  final VoidCallback onToggleReorder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;

    if (reorderMode) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(
          ForgeSpacing.md,
          ForgeSpacing.sm,
          ForgeSpacing.md,
          ForgeSpacing.xs,
        ),
        child: Row(
          children: <Widget>[
            const Expanded(child: _ViewSelector()),
            const SizedBox(width: ForgeSpacing.xs),
            FilledButton.icon(
              onPressed: onToggleReorder,
              icon: const Icon(Icons.check),
              label: Text(l10n.tasksReorderDone),
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(
            ForgeSpacing.md,
            ForgeSpacing.sm,
            ForgeSpacing.md,
            0,
          ),
          // Wrap so every action stays reachable without clipping at compact
          // widths and 200% text (`UXR-STA-005`, `UXR-SHL-004`).
          child: Wrap(
            spacing: ForgeSpacing.xs,
            runSpacing: ForgeSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              FilledButton.icon(
                onPressed: onNewTask,
                icon: const Icon(Icons.add),
                label: Text(l10n.taskNew),
              ),
              if (!view.isTrash)
                OutlinedButton.icon(
                  onPressed: onToggleSelection,
                  icon: Icon(selection.active ? Icons.close : Icons.checklist),
                  label: Text(
                    selection.active ? l10n.taskSelectionExit : l10n.taskSelect,
                  ),
                ),
              if (selection.active && !view.isTrash)
                TextButton.icon(
                  onPressed: onSelectAll,
                  icon: const Icon(Icons.select_all),
                  label: Text(l10n.taskSelectAll),
                ),
              if (canReorder && !selection.active)
                OutlinedButton.icon(
                  onPressed: onToggleReorder,
                  icon: const Icon(Icons.swap_vert),
                  label: Text(l10n.tasksReorder),
                ),
            ],
          ),
        ),
        const SizedBox(height: ForgeSpacing.xs),
        const _ViewSelector(),
      ],
    );
  }
}

/// The in-route view selector (Today, Upcoming, Inbox, Completed, Trash). These
/// switch views, never routes (`UXR-SCR-002`).
final class _ViewSelector extends ConsumerWidget {
  const _ViewSelector();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final TaskListView view = ref.watch(taskViewProvider);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: ForgeSpacing.md),
      child: Row(
        children: <Widget>[
          for (final TaskListView v in TaskListView.values)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: ForgeSpacing.xs),
              child: ChoiceChip(
                label: Text(TaskLabels.view(l10n, v.wire)),
                selected: view == v,
                onSelected: (_) => ref.read(taskViewProvider.notifier).set(v),
              ),
            ),
        ],
      ),
    );
  }
}

/// The Foundry [FilterBar] wired to the composable [TaskFilter]: it shows the
/// active-filter summary and the applied dimensions as removable chips, with
/// clear-one / clear-all and a tap that reopens the filter sheet (`UXR-SCR-002`).
final class _TaskFilterSummary extends ConsumerWidget {
  const _TaskFilterSummary({required this.filter});

  final TaskFilter filter;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final TaskFilterController controller = ref.read(
      taskFilterProvider.notifier,
    );

    final List<FilterChipData> dimensions = <FilterChipData>[
      if (filter.text != null && filter.text!.trim().isNotEmpty)
        FilterChipData(
          id: 'text',
          label: l10n.tasksFilterChipText(filter.text!.trim()),
        ),
      for (final String wire in filter.priorityWires)
        FilterChipData(
          id: 'priority:$wire',
          label: TaskLabels.priority(l10n, wire),
        ),
      for (final String wire in filter.statusWires)
        FilterChipData(
          id: 'status:$wire',
          label: TaskLabels.status(l10n, wire),
        ),
      if (filter.hasRecurrence != null)
        FilterChipData(id: 'recurrence', label: l10n.tasksFilterChipRecurring),
      if (filter.lifeAreaId != null)
        FilterChipData(id: 'area', label: l10n.tasksFilterChipArea),
      if (filter.tagId != null)
        FilterChipData(id: 'tag', label: l10n.tasksFilterChipTag),
      if (filter.dueFromDate != null || filter.dueToDate != null)
        FilterChipData(id: 'date', label: l10n.tasksFilterChipDate),
    ];

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        ForgeSpacing.md,
        ForgeSpacing.xs,
        ForgeSpacing.md,
        ForgeSpacing.xs,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(
            child: FilterBar(
              state: FilterBarViewState(
                kind: dimensions.isEmpty
                    ? FilterBarKind.idle
                    : FilterBarKind.active,
                summary: dimensions.isEmpty
                    ? l10n.taskFiltersNone
                    : l10n.tasksFilterSummary(filter.activeCount),
                dimensions: dimensions,
                clearAllLabel: l10n.taskFiltersClear,
              ),
              intents: _TaskFilterBarIntents(
                context: context,
                controller: controller,
              ),
            ),
          ),
          TextButton.icon(
            onPressed: () => openTaskFilterSheet(context),
            icon: const Icon(Icons.filter_list),
            label: Text(l10n.taskFilters),
          ),
        ],
      ),
    );
  }
}

/// A polite live region announcing manual-order moves plus a static hint
/// (`UXR-SCR-002`, `UXR-A11Y-002`).
final class _ManualOrderNotice extends StatelessWidget {
  const _ManualOrderNotice({required this.announcement});

  final String announcement;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: ForgeSpacing.md,
        vertical: ForgeSpacing.xs,
      ),
      child: Row(
        children: <Widget>[
          ExcludeSemantics(
            child: Icon(
              Icons.swap_vert,
              size: 18,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: ForgeSpacing.xs),
          Expanded(
            child: Text(
              context.l10n.tasksManualOrderNotice,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          // Off-screen polite region carries the latest move to AT without
          // stealing focus.
          Semantics(
            liveRegion: true,
            label: announcement,
            child: const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }
}

/// The virtualized [ActionRow] list (`UXR-SCR-002`, `UXR-STA-005`).
final class _TaskList extends ConsumerWidget {
  const _TaskList({
    required this.view,
    required this.tasks,
    required this.selection,
    required this.reorderMode,
    required this.onMoved,
  });

  final TaskListView view;
  final List<TaskSummary> tasks;
  final TaskSelectionState selection;
  final bool reorderMode;
  final ValueChanged<String> onMoved;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final List<String> orderIds = tasks
        .map((TaskSummary t) => t.id)
        .toList(growable: false);

    final _TaskRowIntents intents = _TaskRowIntents(
      context: context,
      ref: ref,
      l10n: l10n,
      view: view,
      tasks: tasks,
      orderIds: orderIds,
      selectionActive: selection.active,
      onMoved: onMoved,
    );

    return FocusTraversalGroup(
      child: ListView.builder(
        restorationId: 'content-tasks-${view.wire}',
        padding: const EdgeInsets.symmetric(
          horizontal: ForgeSpacing.xs,
          vertical: ForgeSpacing.xs,
        ),
        itemCount: tasks.length,
        itemBuilder: (BuildContext context, int index) {
          final TaskSummary task = tasks[index];
          final bool selected =
              selection.active && !view.isTrash && selection.contains(task.id);
          final ActionRowViewState state = _rowState(
            l10n,
            task,
            view: view,
            selected: selected,
          );

          final Widget row = ActionRow(
            key: ValueKey<String>('task-${task.id}'),
            state: state,
            intents: intents,
          );

          final Widget content = reorderMode
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: <Widget>[
                    Expanded(child: row),
                    _MoveButton(
                      icon: Icons.keyboard_arrow_up,
                      tooltip: l10n.taskMoveUp,
                      onPressed: index > 0
                          ? () => intents.moveRequested(
                              OpaqueRouteId(task.id),
                              -1,
                            )
                          : null,
                    ),
                    _MoveButton(
                      icon: Icons.keyboard_arrow_down,
                      tooltip: l10n.taskMoveDown,
                      onPressed: index < tasks.length - 1
                          ? () =>
                                intents.moveRequested(OpaqueRouteId(task.id), 1)
                          : null,
                    ),
                  ],
                )
              : row;

          return ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: ForgeSizes.readableContentMaxWidth,
            ),
            child: Padding(
              padding: const EdgeInsets.only(bottom: ForgeSpacing.xxs),
              child: content,
            ),
          );
        },
      ),
    );
  }

  ActionRowViewState _rowState(
    AppLocalizations l10n,
    TaskSummary task, {
    required TaskListView view,
    required bool selected,
  }) {
    final bool trashed = view.isTrash;
    final bool overdue = task.isOverdue && !task.isCompleted && !trashed;

    final RowVisualState visual = selected
        ? RowVisualState.selected
        : overdue
        ? RowVisualState.overdue
        : RowVisualState.base;

    // Metadata never encodes meaning by color: priority, due/scheduled and the
    // trash badge are always text. Inbox/No Date shows the scheduled date as
    // metadata even though the view predicate is a null due date
    // (`UXR-SCR-002`).
    final List<String> metadata = <String>[
      if (task.priorityWire != 'none')
        TaskLabels.priority(l10n, task.priorityWire),
      if (task.dueDate != null) l10n.taskDueLabel(task.dueDate!),
      if (task.dueDate == null && task.scheduledDate != null)
        l10n.taskScheduledLabel(task.scheduledDate!),
      if (trashed) l10n.taskDetailDeletedBadge,
      // When the row is selected the overdue state chip is not shown, so keep
      // the overdue signal available as text.
      if (task.isOverdue && !task.isCompleted && selected)
        l10n.taskOverdueBadge,
    ];

    return ActionRowViewState(
      id: OpaqueRouteId(task.id),
      title: task.title,
      metadata: metadata,
      state: visual,
      isCompleted: task.isCompleted && !trashed,
      canToggle: !trashed,
      canOpen: true,
      hasMenu: false,
      overdueLabel: l10n.taskOverdueBadge,
      committedLabel: l10n.actionRowDone,
      savingLabel: l10n.actionRowSaving,
      menuTooltip: l10n.actionRowMenuTooltip,
    );
  }
}

/// A keyboard-accessible move button used in the reorder mode. It invokes the
/// [ActionRow]'s `moveRequested` intent (`UXR-SCR-002`, `UXR-A11Y-002`).
final class _MoveButton extends StatelessWidget {
  const _MoveButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      icon: Icon(icon),
      tooltip: tooltip,
      constraints: const BoxConstraints(
        minWidth: ForgeSizes.minimumInteractiveDimension,
        minHeight: ForgeSizes.minimumInteractiveDimension,
      ),
      onPressed: onPressed,
    );
  }
}

/// Routes [ActionRow] intents into the tasks providers, preserving selection,
/// completion, navigation and reorder behavior (`UXR-SCR-002`).
final class _TaskRowIntents implements ActionRowIntents {
  _TaskRowIntents({
    required this.context,
    required this.ref,
    required this.l10n,
    required this.view,
    required this.tasks,
    required this.orderIds,
    required this.selectionActive,
    required this.onMoved,
  });

  final BuildContext context;
  final WidgetRef ref;
  final AppLocalizations l10n;
  final TaskListView view;
  final List<TaskSummary> tasks;
  final List<String> orderIds;
  final bool selectionActive;
  final ValueChanged<String> onMoved;

  TaskSummary? _find(String id) {
    for (final TaskSummary t in tasks) {
      if (t.id == id) {
        return t;
      }
    }
    return null;
  }

  /// Completion is a separate control from selection: toggling the checkbox
  /// always completes/reopens the task regardless of selection mode
  /// (`UXR-SCR-002`). Single-flight — resolves after the local commit.
  @override
  Future<CommitResult<OpaqueRouteId>> toggleRequested(OpaqueRouteId id) async {
    final TaskSummary? task = _find(id.value);
    if (task == null) {
      return CommitFailure<OpaqueRouteId>(l10n.errorUnexpected);
    }
    final TaskActionsController controller = ref.read(
      taskActionsProvider.notifier,
    );
    final Result<CommittedCommandResult> result = task.isCompleted
        ? await controller.reopen(id.value)
        : await controller.complete(id.value);
    return switch (result) {
      Success<CommittedCommandResult>() => CommitCommitted<OpaqueRouteId>(id),
      Failed<CommittedCommandResult>(failure: final Failure failure) =>
        CommitFailure<OpaqueRouteId>(TaskLabels.failure(l10n, failure.code)),
    };
  }

  /// In selection mode a row activation toggles selection (with the active
  /// pointer modifier); otherwise it opens the task detail. Selection never
  /// changes completion (`UXR-SCR-002`).
  @override
  void openRequested(OpaqueRouteId id) {
    if (selectionActive && !view.isTrash) {
      ref
          .read(taskSelectionProvider.notifier)
          .click(id.value, orderIds, _activeModifier());
    } else {
      unawaited(context.push('/tasks/${id.value}'));
    }
  }

  @override
  void menuRequested(OpaqueRouteId id) {
    // The migrated list exposes no per-row overflow menu (hasMenu is false);
    // bulk actions live in the selection toolbar.
  }

  /// Manual-order reorder: place the moved task between its new neighbours and
  /// announce the old→new position (`UXR-SCR-002`, `UXR-A11Y-002`).
  @override
  void moveRequested(OpaqueRouteId id, int delta) {
    final int oldIndex = orderIds.indexOf(id.value);
    if (oldIndex < 0) {
      return;
    }
    final int target = (oldIndex + delta).clamp(0, tasks.length - 1);
    if (target == oldIndex) {
      return;
    }
    final List<TaskSummary> without = <TaskSummary>[
      for (final TaskSummary t in tasks)
        if (t.id != id.value) t,
    ];
    final String? beforeRank = target - 1 >= 0
        ? without[target - 1].rank
        : null;
    final String? afterRank = target < without.length
        ? without[target].rank
        : null;

    unawaited(
      ref
          .read(taskActionsProvider.notifier)
          .reorder(
            taskId: id.value,
            beforeRank: beforeRank,
            afterRank: afterRank,
          ),
    );

    final TaskSummary? moving = _find(id.value);
    if (moving != null) {
      onMoved(
        l10n.taskMovedAnnouncement(moving.title, target + 1, tasks.length),
      );
    }
  }

  SelectionModifier _activeModifier() {
    final Set<LogicalKeyboardKey> pressed =
        HardwareKeyboard.instance.logicalKeysPressed;
    final bool shift =
        pressed.contains(LogicalKeyboardKey.shiftLeft) ||
        pressed.contains(LogicalKeyboardKey.shiftRight);
    return shift ? SelectionModifier.range : SelectionModifier.toggle;
  }
}

/// A [FilterBarIntents] adapter over the [TaskFilterController] (`UXR-SCR-002`).
final class _TaskFilterBarIntents implements FilterBarIntents {
  _TaskFilterBarIntents({required this.context, required this.controller});

  final BuildContext context;
  final TaskFilterController controller;

  @override
  void clearAll() => controller.clear();

  @override
  void clearDimension(String id) {
    if (id == 'text') {
      controller.setText(null);
    } else if (id == 'recurrence') {
      controller.setRecurrence(null);
    } else if (id == 'area') {
      controller.update((TaskFilter f) => f.copyWith(lifeAreaId: null));
    } else if (id == 'tag') {
      controller.update((TaskFilter f) => f.copyWith(tagId: null));
    } else if (id == 'date') {
      controller.update(
        (TaskFilter f) => f.copyWith(dueFromDate: null, dueToDate: null),
      );
    } else if (id.startsWith('priority:')) {
      controller.togglePriority(id.substring('priority:'.length));
    } else if (id.startsWith('status:')) {
      controller.toggleStatus(id.substring('status:'.length));
    }
  }

  @override
  void dimensionActivated(String id) => unawaited(openTaskFilterSheet(context));

  @override
  void panelDismissed() {}
}

/// A [StateViewIntents] adapter wiring the primary/secondary state actions.
final class _StateActionIntents implements StateViewIntents {
  _StateActionIntents({this.onPrimary});

  final VoidCallback? onPrimary;

  @override
  void primaryActionInvoked() => onPrimary?.call();

  @override
  void secondaryActionInvoked() {}
}

/// A no-op [StateViewIntents] for states without actions.
final class _NoStateIntents implements StateViewIntents {
  const _NoStateIntents();

  @override
  void primaryActionInvoked() {}

  @override
  void secondaryActionInvoked() {}
}

/// The contextual bulk action bar shown while multi-select is engaged. It
/// adapts to the current view: Trash offers Restore/Delete forever, other views
/// offer Complete/Cancel/Delete. Destructive actions preview an affected count
/// before running (NFR-UX-002).
final class _BulkActionBar extends ConsumerWidget {
  const _BulkActionBar({required this.view, required this.selection});

  final TaskListView view;
  final TaskSelectionState selection;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final List<String> ids = selection.ids.toList(growable: false);
    return Material(
      elevation: 2,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: ForgeSpacing.md,
            vertical: ForgeSpacing.xs,
          ),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  l10n.taskSelectionCount(selection.count),
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
              if (view.isTrash) ...<Widget>[
                TextButton.icon(
                  onPressed: () => _restore(ref, ids),
                  icon: const Icon(Icons.restore_from_trash),
                  label: Text(l10n.taskDetailRestore),
                ),
                TextButton.icon(
                  onPressed: () => _purge(context, ref, ids),
                  icon: const Icon(Icons.delete_forever),
                  label: Text(l10n.taskDetailDeleteForever),
                ),
              ] else ...<Widget>[
                TextButton.icon(
                  onPressed: () => unawaited(
                    ref.read(taskActionsProvider.notifier).completeMany(ids),
                  ),
                  icon: const Icon(Icons.check_circle_outline),
                  label: Text(l10n.taskBulkComplete),
                ),
                TextButton.icon(
                  onPressed: () => _confirmCancel(context, ref, ids),
                  icon: const Icon(Icons.cancel_outlined),
                  label: Text(l10n.taskBulkCancel),
                ),
                TextButton.icon(
                  onPressed: () => _confirmDelete(context, ref, ids),
                  icon: const Icon(Icons.delete_outline),
                  label: Text(l10n.taskBulkDelete),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _confirmDelete(
    BuildContext context,
    WidgetRef ref,
    List<String> ids,
  ) async {
    final AppLocalizations l10n = context.l10n;
    final bool ok = await showTaskConfirm(
      context: context,
      title: l10n.taskConfirmDeleteTitle,
      body: l10n.taskConfirmDeleteBody(ids.length),
      confirmLabel: l10n.taskConfirmDelete,
    );
    if (ok) {
      await ref.read(taskActionsProvider.notifier).softDeleteBulk(ids);
    }
  }

  Future<void> _confirmCancel(
    BuildContext context,
    WidgetRef ref,
    List<String> ids,
  ) async {
    final AppLocalizations l10n = context.l10n;
    final bool ok = await showTaskConfirm(
      context: context,
      title: l10n.taskConfirmCancelTitle,
      body: l10n.taskConfirmCancelBody(ids.length),
      confirmLabel: l10n.taskConfirmCancelConfirm,
    );
    if (ok) {
      await ref.read(taskActionsProvider.notifier).cancelMany(ids);
    }
  }

  void _restore(WidgetRef ref, List<String> ids) {
    final controller = ref.read(taskActionsProvider.notifier);
    for (final String id in ids) {
      unawaited(controller.restore(id));
    }
    ref.read(taskSelectionProvider.notifier).clear();
  }

  Future<void> _purge(
    BuildContext context,
    WidgetRef ref,
    List<String> ids,
  ) async {
    final AppLocalizations l10n = context.l10n;
    final PurgePreviewService? previewService = ref.read(
      tasksPurgePreviewServiceProvider,
    );
    final ProfileId? profile = ref.read(tasksProfileProvider);
    if (previewService == null || profile == null) {
      return;
    }
    final PurgePreview preview = await previewService.previewPurge(
      profile,
      ids
          .map((String id) => EntityRef(entityType: 'task', entityId: id))
          .toList(growable: false),
    );
    if (!context.mounted) {
      return;
    }
    if (preview.affectedCount == 0) {
      // "Blocked" is actionable and must be read, so it does not auto-dismiss;
      // "nothing to purge" is a plain confirmation.
      showForgeMessage(
        context,
        preview.hasBlocked
            ? l10n.taskPurgeBlocked(preview.blockedCount)
            : l10n.taskPurgeNothing,
        tier: preview.hasBlocked
            ? ForgeMessageTier.blocking
            : ForgeMessageTier.transient,
      );
      return;
    }
    final String body = preview.hasBlocked
        ? '${l10n.taskPurgeBody(preview.affectedCount)} '
              '${l10n.taskPurgeBlocked(preview.blockedCount)}'
        : l10n.taskPurgeBody(preview.affectedCount);
    final bool ok = await showTaskConfirm(
      context: context,
      title: l10n.taskPurgeTitle,
      body: body,
      confirmLabel: l10n.taskPurgeConfirm,
    );
    if (!ok) {
      return;
    }
    await ref
        .read(taskActionsProvider.notifier)
        .purge(
          taskIds: preview.purgeableRefs
              .map((EntityRef r) => r.entityId)
              .toList(growable: false),
          confirmation: preview.confirmation,
        );
    ref.read(taskSelectionProvider.notifier).clear();
  }
}
