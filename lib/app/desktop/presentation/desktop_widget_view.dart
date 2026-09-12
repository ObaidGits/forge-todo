import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/desktop/desktop_providers.dart';
import 'package:forge/app/desktop/desktop_widget_controller.dart';
import 'package:forge/app/desktop/desktop_widget_preferences.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/home/presentation/home_providers.dart';
import 'package:forge/features/notes/domain/note.dart';
import 'package:forge/features/notes/presentation/note_providers.dart';
import 'package:forge/features/tasks/application/task_query_service.dart';

/// The compact desktop "sticky widget" (task §3).
///
/// A small card with **Today | Notes | Roadmap | Focus** tabs that reuses the
/// app's existing Riverpod providers directly — it is the same process/engine,
/// so the encrypted DatabaseRuntime writer lock is never contended, no code
/// path opens the encrypted database directly (`R-WIDGET-002`), and live data
/// just works. Today/Notes are gated by [WidgetTabs] preferences; Roadmap
/// Progress and Focus Timer are always offered by the Post-V1 companion surface
/// (`R-WIDGET-005`). Header controls pin (always-on-top), lock (position),
/// expand to the full app, and hide to tray. The header is a drag handle for
/// the frameless window unless the position is locked.
final class DesktopWidgetView extends ConsumerStatefulWidget {
  const DesktopWidgetView({this.roadmapTab, this.focusTab, super.key});

  /// The Post-V1 companion Roadmap Progress tab, injected by the desktop
  /// composition root so this compact view imports no goals presentation
  /// (R-WIDGET-005). When null the tab shows an honest unavailable state.
  final Widget? roadmapTab;

  /// The Post-V1 companion Focus Timer tab, injected by the desktop composition
  /// root so this compact view imports no focus presentation (R-WIDGET-005).
  /// When null the tab shows an honest unavailable state.
  final Widget? focusTab;

  @override
  ConsumerState<DesktopWidgetView> createState() => _DesktopWidgetViewState();
}

class _DesktopWidgetViewState extends ConsumerState<DesktopWidgetView> {
  final FocusNode _addFocusNode = FocusNode();
  int _lastFocusTick = 0;

  @override
  void dispose() {
    _addFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final DesktopWidgetState widgetState = ref.watch(
      desktopWidgetControllerProvider,
    );
    final DesktopWidgetPreferences prefs = widgetState.preferences;

    // React to a tray "Quick add" intent by focusing the add field.
    if (widgetState.focusAddTick != _lastFocusTick) {
      _lastFocusTick = widgetState.focusAddTick;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _addFocusNode.requestFocus();
        }
      });
    }

    final ThemeData theme = Theme.of(context);
    final DesktopWidgetController controller = ref.read(
      desktopWidgetControllerProvider.notifier,
    );

    // Resolve the visible tabs. Today/Notes honor the preference; Roadmap
    // Progress and Focus Timer are always offered by the companion surface
    // (R-WIDGET-005).
    final List<WidgetTab> visibleTabs = _visibleTabs(prefs.tabs);
    final WidgetTab activeTab = _clampTab(widgetState.activeTab, visibleTabs);

    return Material(
      color: theme.colorScheme.surface,
      // The grip is stacked over the content so it occupies the bottom-right
      // corner without taking a row of height from the widget's actual purpose.
      child: Stack(
        children: <Widget>[
          _WidgetBody(
            state: widgetState,
            prefs: prefs,
            visibleTabs: visibleTabs,
            activeTab: activeTab,
            addFocusNode: _addFocusNode,
            roadmapTab: widget.roadmapTab,
            focusTab: widget.focusTab,
            onDragStart: () => unawaited(controller.startDragging()),
          ),
          Positioned(
            right: 0,
            bottom: 0,
            child: _ResizeGrip(
              enabled: !prefs.lockPosition,
              onResizeStart: () => unawaited(controller.startResizing()),
              onResizeEnd: () => unawaited(controller.rememberWidgetSize()),
            ),
          ),
        ],
      ),
    );
  }

  /// The ordered set of tabs to show for the given [tabs] preference. Today and
  /// Notes are gated; Roadmap and Focus are always present (R-WIDGET-005).
  static List<WidgetTab> _visibleTabs(WidgetTabs tabs) => <WidgetTab>[
    if (tabs.showsToday) WidgetTab.today,
    if (tabs.showsNotes) WidgetTab.notes,
    WidgetTab.roadmap,
    WidgetTab.focus,
  ];

  WidgetTab _clampTab(WidgetTab tab, List<WidgetTab> visible) {
    if (visible.contains(tab)) {
      return tab;
    }
    return visible.first;
  }
}

/// The widget's stacked content: header, optional notices, tabs, active tab.
///
/// Extracted from the view's `build` so the resize grip can sit above it in a
/// Stack without the whole column being re-indented.
class _WidgetBody extends ConsumerWidget {
  const _WidgetBody({
    required this.state,
    required this.prefs,
    required this.visibleTabs,
    required this.activeTab,
    required this.addFocusNode,
    required this.onDragStart,
    this.roadmapTab,
    this.focusTab,
  });

  final DesktopWidgetState state;
  final DesktopWidgetPreferences prefs;
  final List<WidgetTab> visibleTabs;
  final WidgetTab activeTab;
  final FocusNode addFocusNode;
  final VoidCallback onDragStart;
  final Widget? roadmapTab;
  final Widget? focusTab;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final DesktopWidgetController controller = ref.read(
      desktopWidgetControllerProvider.notifier,
    );
    return Column(
      children: <Widget>[
        _WidgetHeader(state: state, onDragStart: onDragStart),
        if (prefs.alwaysOnTop && !state.alwaysOnTopHonored)
          const _WaylandPinNotice(),
        if (visibleTabs.length > 1)
          _TabBar(
            tabs: visibleTabs,
            active: activeTab,
            onSelect: controller.selectTab,
          ),
        Expanded(
          child: switch (activeTab) {
            WidgetTab.today => _TodayTab(addFocusNode: addFocusNode),
            WidgetTab.notes => _NotesTab(addFocusNode: addFocusNode),
            WidgetTab.roadmap =>
              roadmapTab ??
                  _EmptyHint(
                    text: context.l10n.desktopWidgetRoadmapUnavailable,
                  ),
            WidgetTab.focus =>
              focusTab ??
                  _EmptyHint(text: context.l10n.desktopWidgetFocusUnavailable),
          },
        ),
      ],
    );
  }
}

/// The bottom-right corner grip that resizes the frameless widget window.
///
/// A frameless window has no OS resize border, so without a drawn grip the
/// window is resizable in name only — `setResizable(true)` succeeds and the user
/// still has nothing to drag. That is why dragging the widget's edge did nothing.
class _ResizeGrip extends StatelessWidget {
  const _ResizeGrip({
    required this.enabled,
    required this.onResizeStart,
    required this.onResizeEnd,
  });

  /// False when the position is locked. A locked widget that could still be
  /// resized would move its own corner, which reads as the lock not working.
  final bool enabled;
  final VoidCallback onResizeStart;
  final VoidCallback onResizeEnd;

  @override
  Widget build(BuildContext context) {
    if (!enabled) {
      return const SizedBox.shrink();
    }
    final ThemeData theme = Theme.of(context);
    return Semantics(
      label: 'Resize widget',
      child: MouseRegion(
        cursor: SystemMouseCursors.resizeDownRight,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanStart: (_) => onResizeStart(),
          onPanEnd: (_) => onResizeEnd(),
          onPanCancel: onResizeEnd,
          child: Padding(
            padding: const EdgeInsets.all(ForgeSpacing.xxs),
            child: Icon(
              Icons.open_in_full,
              size: 12,
              color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
            ),
          ),
        ),
      ),
    );
  }
}

/// The localized label for a compact-widget [tab]. Today/Notes keep their
/// established literals; the new Roadmap/Focus tabs use localized copy.
String _tabLabel(BuildContext context, WidgetTab tab) => switch (tab) {
  WidgetTab.today => 'Today',
  WidgetTab.notes => 'Notes',
  WidgetTab.roadmap => context.l10n.desktopWidgetTabRoadmap,
  WidgetTab.focus => context.l10n.desktopWidgetTabFocus,
};

/// The draggable header with pin/lock/expand/close controls.
class _WidgetHeader extends ConsumerWidget {
  const _WidgetHeader({required this.state, required this.onDragStart});

  final DesktopWidgetState state;
  final VoidCallback onDragStart;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ThemeData theme = Theme.of(context);
    final DesktopWidgetController controller = ref.read(
      desktopWidgetControllerProvider.notifier,
    );
    final DesktopWidgetPreferences prefs = state.preferences;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanStart: prefs.lockPosition ? null : (_) => onDragStart(),
      child: Container(
        height: 40,
        padding: const EdgeInsets.only(left: ForgeSpacing.sm),
        color: theme.colorScheme.surfaceContainerHighest,
        child: Row(
          children: <Widget>[
            Icon(
              Icons.push_pin_outlined,
              size: 16,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(width: ForgeSpacing.xs),
            Expanded(
              child: Text(
                'Forge',
                style: theme.textTheme.titleSmall,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            _HeaderButton(
              tooltip: prefs.alwaysOnTop
                  ? 'Unpin (allow behind other windows)'
                  : 'Pin on top',
              icon: prefs.alwaysOnTop
                  ? Icons.push_pin
                  : Icons.push_pin_outlined,
              active: prefs.alwaysOnTop,
              onPressed: () => unawaited(
                controller.updatePreferences(
                  prefs.copyWith(alwaysOnTop: !prefs.alwaysOnTop),
                ),
              ),
            ),
            _HeaderButton(
              tooltip: prefs.lockPosition ? 'Unlock position' : 'Lock position',
              icon: prefs.lockPosition ? Icons.lock : Icons.lock_open,
              active: prefs.lockPosition,
              onPressed: () => unawaited(
                controller.updatePreferences(
                  prefs.copyWith(lockPosition: !prefs.lockPosition),
                ),
              ),
            ),
            _HeaderButton(
              tooltip: 'Open full app',
              icon: Icons.open_in_full,
              onPressed: () => unawaited(controller.enterFullMode()),
            ),
            _HeaderButton(
              tooltip: 'Hide widget',
              icon: Icons.close,
              onPressed: () =>
                  unawaited(ref.read(trayControllerProvider).hideWindow()),
            ),
          ],
        ),
      ),
    );
  }
}

class _HeaderButton extends StatelessWidget {
  const _HeaderButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.active = false,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return IconButton(
      tooltip: tooltip,
      iconSize: 18,
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
      color: active ? theme.colorScheme.primary : null,
      icon: Icon(icon),
      onPressed: onPressed,
    );
  }
}

/// A quiet, non-blocking notice that always-on-top could not be honored
/// (Wayland). It never crashes the widget; the toggle simply may not fully pin.
class _WaylandPinNotice extends StatelessWidget {
  const _WaylandPinNotice();

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(
        horizontal: ForgeSpacing.sm,
        vertical: ForgeSpacing.xxs,
      ),
      color: theme.colorScheme.secondaryContainer,
      child: Text(
        'Always-on-top isn\u2019t supported by this desktop (Wayland). '
        'The widget may not stay pinned.',
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSecondaryContainer,
        ),
      ),
    );
  }
}

class _TabBar extends StatelessWidget {
  const _TabBar({
    required this.tabs,
    required this.active,
    required this.onSelect,
  });

  final List<WidgetTab> tabs;
  final WidgetTab active;
  final ValueChanged<WidgetTab> onSelect;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        for (final WidgetTab tab in tabs)
          Expanded(
            child: _TabButton(
              label: _tabLabel(context, tab),
              selected: active == tab,
              onTap: () => onSelect(tab),
            ),
          ),
      ],
    );
  }
}

class _TabButton extends StatelessWidget {
  const _TabButton({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: InkWell(
        onTap: onTap,
        child: Container(
          height: 36,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: selected
                    ? theme.colorScheme.primary
                    : theme.colorScheme.outlineVariant,
                width: selected ? 2 : 1,
              ),
            ),
          ),
          child: Text(
            label,
            style: theme.textTheme.labelLarge?.copyWith(
              color: selected
                  ? theme.colorScheme.primary
                  : theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}

/// The Today tab: overdue + due-today tasks with inline completion, plus a
/// quick-add field. Reuses the Home Today controller and quick-capture
/// controller directly (same engine).
class _TodayTab extends ConsumerWidget {
  const _TodayTab({required this.addFocusNode});

  final FocusNode addFocusNode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AsyncValue<HomeState> home = ref.watch(homeControllerProvider);
    return Column(
      children: <Widget>[
        Expanded(
          child: home.when(
            loading: () =>
                const Center(child: CircularProgressIndicator.adaptive()),
            error: (Object e, StackTrace _) =>
                const _EmptyHint(text: 'Today is unavailable right now.'),
            data: (HomeState state) {
              if (!state.configured) {
                return const _EmptyHint(
                  text: 'Sign in to Forge to see today\u2019s tasks.',
                );
              }
              final TodayAgenda agenda = state.content.agenda;
              final List<TaskSummary> actionable = <TaskSummary>[
                ...agenda.overdue,
                ...agenda.dueToday,
              ];
              if (actionable.isEmpty && agenda.completedToday.isEmpty) {
                return const _EmptyHint(
                  text: 'Nothing due today. Add a task below.',
                );
              }
              return ListView(
                padding: const EdgeInsets.symmetric(vertical: ForgeSpacing.xxs),
                children: <Widget>[
                  for (final TaskSummary task in actionable)
                    _TaskRow(task: task),
                  for (final TaskSummary task in agenda.completedToday)
                    _TaskRow(task: task),
                ],
              );
            },
          ),
        ),
        _QuickAddField(
          focusNode: addFocusNode,
          hint: 'Add a task\u2026',
          onSubmit: (String text) =>
              ref.read(quickCaptureControllerProvider.notifier).submit(text),
        ),
      ],
    );
  }
}

class _TaskRow extends ConsumerWidget {
  const _TaskRow({required this.task});

  final TaskSummary task;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ThemeData theme = Theme.of(context);
    final bool completed = task.isCompleted;
    return InkWell(
      onTap: () => unawaited(
        ref
            .read(homeControllerProvider.notifier)
            .setTaskComplete(taskId: task.id, complete: !completed),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: ForgeSpacing.xs,
          vertical: ForgeSpacing.xxs,
        ),
        child: Row(
          children: <Widget>[
            Checkbox(
              value: completed,
              onChanged: (bool? next) => unawaited(
                ref
                    .read(homeControllerProvider.notifier)
                    .setTaskComplete(taskId: task.id, complete: next ?? false),
              ),
            ),
            Expanded(
              child: Text(
                task.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  decoration: completed ? TextDecoration.lineThrough : null,
                  // Even leading keeps the strike on the text's optical centre
                  // instead of riding up towards the ascenders, which is what
                  // the role's 14/20 line height does under default
                  // proportional leading.
                  leadingDistribution: completed
                      ? TextLeadingDistribution.even
                      : null,
                  color: completed
                      ? theme.colorScheme.onSurfaceVariant
                      : task.isOverdue
                      ? theme.colorScheme.error
                      : null,
                ),
              ),
            ),
            if (task.isOverdue && !completed)
              Padding(
                padding: const EdgeInsets.only(left: ForgeSpacing.xxs),
                child: Icon(
                  Icons.schedule,
                  size: 14,
                  color: theme.colorScheme.error,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// The Notes tab: recent/pinned notes with a quick-jot field that creates a
/// note. Reuses the notes list + actions providers directly.
class _NotesTab extends ConsumerWidget {
  const _NotesTab({required this.addFocusNode});

  final FocusNode addFocusNode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AsyncValue<List<Note>> notes = ref.watch(noteListProvider);
    return Column(
      children: <Widget>[
        Expanded(
          child: notes.when(
            loading: () =>
                const Center(child: CircularProgressIndicator.adaptive()),
            error: (Object e, StackTrace _) =>
                const _EmptyHint(text: 'Notes are unavailable right now.'),
            data: (List<Note> all) {
              if (all.isEmpty) {
                return const _EmptyHint(
                  text: 'No notes yet. Jot one down below.',
                );
              }
              // Pinned first, then most-recently updated; cap for the compact
              // surface.
              final List<Note> sorted = <Note>[...all]
                ..sort((Note a, Note b) {
                  if (a.pinned != b.pinned) {
                    return a.pinned ? -1 : 1;
                  }
                  return b.updatedAtUtc.compareTo(a.updatedAtUtc);
                });
              final List<Note> shown = sorted.take(20).toList();
              return ListView(
                padding: const EdgeInsets.symmetric(vertical: ForgeSpacing.xxs),
                children: <Widget>[
                  for (final Note note in shown) _NoteRow(note: note),
                ],
              );
            },
          ),
        ),
        _QuickAddField(
          focusNode: addFocusNode,
          hint: 'Jot a note\u2026',
          onSubmit: (String text) async {
            final String? id = await ref
                .read(noteActionsProvider.notifier)
                .create(title: text);
            return id != null;
          },
        ),
      ],
    );
  }
}

class _NoteRow extends StatelessWidget {
  const _NoteRow({required this.note});

  final Note note;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: ForgeSpacing.sm,
        vertical: ForgeSpacing.xxs,
      ),
      child: Row(
        children: <Widget>[
          Icon(
            note.pinned ? Icons.push_pin : Icons.sticky_note_2_outlined,
            size: 16,
            color: note.pinned
                ? theme.colorScheme.primary
                : theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: ForgeSpacing.xs),
          Expanded(
            child: Text(
              note.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium,
            ),
          ),
        ],
      ),
    );
  }
}

/// A compact submit-on-enter text field shared by both tabs. Clears on a
/// successful submit and retains focus for rapid entry.
class _QuickAddField extends StatefulWidget {
  const _QuickAddField({
    required this.focusNode,
    required this.hint,
    required this.onSubmit,
  });

  final FocusNode focusNode;
  final String hint;
  final Future<bool> Function(String text) onSubmit;

  @override
  State<_QuickAddField> createState() => _QuickAddFieldState();
}

class _QuickAddFieldState extends State<_QuickAddField> {
  final TextEditingController _controller = TextEditingController();
  bool _submitting = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final String text = _controller.text.trim();
    if (text.isEmpty || _submitting) {
      return;
    }
    setState(() => _submitting = true);
    final bool ok = await widget.onSubmit(text);
    if (!mounted) {
      return;
    }
    setState(() => _submitting = false);
    if (ok) {
      _controller.clear();
      widget.focusNode.requestFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(ForgeSpacing.xs),
      child: TextField(
        controller: _controller,
        focusNode: widget.focusNode,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => unawaited(_submit()),
        decoration: InputDecoration(
          isDense: true,
          hintText: widget.hint,
          border: const OutlineInputBorder(),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: ForgeSpacing.sm,
            vertical: ForgeSpacing.xs,
          ),
          suffixIcon: IconButton(
            icon: _submitting
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.add),
            tooltip: 'Add',
            onPressed: _submitting ? null : () => unawaited(_submit()),
          ),
        ),
      ),
    );
  }
}

class _EmptyHint extends StatelessWidget {
  const _EmptyHint({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(ForgeSpacing.md),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}
