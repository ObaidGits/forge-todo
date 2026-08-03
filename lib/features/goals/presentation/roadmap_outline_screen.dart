import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/navigation/forge_navigation_safety.dart';
import 'package:forge/core/ui/components/state_view.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/goals/domain/checklist_item.dart';
import 'package:forge/features/goals/domain/roadmap_section.dart';
import 'package:forge/features/goals/domain/roadmap_topic.dart';
import 'package:forge/features/goals/domain/roadmap_topic_status.dart';
import 'package:forge/features/goals/presentation/goal_labels.dart';
import 'package:forge/features/goals/presentation/goal_providers.dart';
import 'package:forge/features/goals/presentation/widgets/goal_feedback_listener.dart';
import 'package:forge/features/goals/presentation/widgets/goal_inspector_scaffold.dart';
import 'package:forge/features/goals/presentation/widgets/goal_progress_card.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// The accessible, adaptive roadmap outline migrated to the Forge Foundry
/// composed anatomy (`UXR-SCR-006`, `UXR-FND-007`, `UXR-SCR-009`).
///
/// Renders the goal's single roadmap as a weighted-work tree — ordered
/// sections → topics → checklist items — composed on the Foundry tokens and
/// tree semantics (header/expanded/position). The whole outline is a
/// keyboard-navigable tree: Arrow
/// Up/Down move between visible nodes, Arrow Right/Left expand/collapse a
/// section or step out to its parent, and Home/End jump to the ends
/// (`UXR-SCR-006`). Reordering is never drag-only: every section and topic
/// exposes explicit Move up / Move down controls with announcements, plus a
/// per-collection Rebalance affordance (R-GOAL-005). Progress is explained
/// through the shared [GoalProgressCard]/`ProgressView`: the roadmap total is
/// shown once with its transparent formula, eligible-topic count, and
/// completed/total weight, and each section shows a presentation-only
/// aggregation of its eligible descendant topic weights (R-GOAL-004,
/// `UXR-FND-007`). At the `large` shell class a relationship inspector surfaces
/// the parent goal and roadmap progress beside the tree (`UXR-SHL-005`). This
/// is deliberately not a project-management tool: no gantt, dependencies, or
/// assignees.
final class RoadmapOutlineScreen extends ConsumerStatefulWidget {
  const RoadmapOutlineScreen({required this.goalId, super.key});

  final String goalId;

  @override
  ConsumerState<RoadmapOutlineScreen> createState() =>
      _RoadmapOutlineScreenState();
}

class _RoadmapOutlineScreenState extends ConsumerState<RoadmapOutlineScreen> {
  /// Section ids the user has collapsed (a device-local tree-view preference).
  final Set<String> _collapsed = <String>{};

  /// Roving focus nodes keyed by tree-node id (section/topic), created lazily
  /// and disposed with the screen so tree navigation keeps a stable focus map.
  final Map<String, FocusNode> _focusNodes = <String, FocusNode>{};

  /// The current top-to-bottom order of visible node ids, recomputed on build.
  List<String> _order = const <String>[];

  @override
  void dispose() {
    for (final FocusNode node in _focusNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  FocusNode _focusFor(String id) =>
      _focusNodes.putIfAbsent(id, () => FocusNode(debugLabel: 'roadmap-$id'));

  void _focusId(String id) {
    final FocusNode? node = _focusNodes[id];
    if (node != null) {
      node.requestFocus();
    }
  }

  void _focusDelta(String fromId, int delta) {
    final int index = _order.indexOf(fromId);
    if (index < 0) {
      return;
    }
    final int next = (index + delta).clamp(0, _order.length - 1);
    _focusId(_order[next]);
  }

  void _setCollapsed(String sectionId, {required bool collapsed}) {
    setState(() {
      if (collapsed) {
        _collapsed.add(sectionId);
      } else {
        _collapsed.remove(sectionId);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final AsyncValue<RoadmapOutline?> outline = ref.watch(
      roadmapOutlineProvider(widget.goalId),
    );

    ref.listen<GoalFeedback>(roadmapActionsProvider, (_, GoalFeedback next) {
      handleGoalFeedback(
        context,
        ref,
        next,
        dismiss: () => ref.read(roadmapActionsProvider.notifier).dismiss(),
      );
    });

    return outline.when(
      loading: () => StateView(
        autofocus: false,
        state: StateViewState(
          kind: StateViewKind.loading,
          title: l10n.goalRoadmapTitle,
          explanation: l10n.goalOutlineTreeLabel,
        ),
        intents: const _InertStateIntents(),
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
          () => ref.invalidate(roadmapOutlineProvider(widget.goalId)),
        ),
      ),
      data: (RoadmapOutline? data) {
        if (data == null) {
          return _NotFound(message: l10n.goalDetailNotFound);
        }
        if (!data.hasRoadmap) {
          return _NoRoadmap(goalId: widget.goalId, goalTitle: data.goal.title);
        }
        return GoalInspectorScaffold(
          selectedId: widget.goalId,
          inspectorLabel: l10n.goalRelationshipsInspector,
          inspector: (BuildContext context) =>
              _RelationshipInspector(goalId: widget.goalId, outline: data),
          content: (BuildContext context, bool inspectorVisible) =>
              _buildOutline(context, data),
        );
      },
    );
  }

  Widget _buildOutline(BuildContext context, RoadmapOutline outline) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final RoadmapActionsController actions = ref.read(
      roadmapActionsProvider.notifier,
    );
    final List<RoadmapSection> orderedSections = outline.sections
        .map((RoadmapSectionView s) => s.section)
        .toList(growable: false);

    // Recompute the visible tree order for keyboard navigation.
    final List<String> order = <String>[];
    for (final RoadmapSectionView view in outline.sections) {
      final String sectionId = view.section.id.value;
      order.add('section-$sectionId');
      if (!_collapsed.contains(sectionId)) {
        for (final RoadmapTopicView topic in view.topics) {
          order.add('topic-${topic.topic.id.value}');
        }
      }
    }
    _order = order;

    return ListView(
      restorationId: 'content-roadmap-outline',
      padding: const EdgeInsets.all(ForgeSpacing.lg),
      children: <Widget>[
        ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: ForgeSizes.readableContentMaxWidth,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              ForgeHeadingFocus(
                debugLabel: 'roadmap-heading',
                child: Text(
                  outline.roadmap!.title,
                  style: theme.textTheme.headlineSmall,
                ),
              ),
              const SizedBox(height: ForgeSpacing.md),
              GoalProgressCard(progress: outline.progress),
              const SizedBox(height: ForgeSpacing.md),
              Wrap(
                spacing: ForgeSpacing.xs,
                runSpacing: ForgeSpacing.xs,
                children: <Widget>[
                  FilledButton.icon(
                    onPressed: () => _addSection(context, outline),
                    icon: const Icon(Icons.add),
                    label: Text(l10n.goalSectionAdd),
                  ),
                  if (orderedSections.length > 1)
                    OutlinedButton.icon(
                      onPressed: () => unawaited(
                        actions.rebalanceSections(
                          widget.goalId,
                          outline.roadmap!.id.value,
                        ),
                      ),
                      icon: const Icon(Icons.balance),
                      label: Text(l10n.goalRebalanceSections),
                    ),
                ],
              ),
              const SizedBox(height: ForgeSpacing.md),
              if (outline.sections.isEmpty)
                Text(l10n.goalSectionsEmpty, style: theme.textTheme.bodyMedium)
              else
                Semantics(
                  container: true,
                  explicitChildNodes: true,
                  label: l10n.goalOutlineTreeLabel,
                  child: FocusTraversalGroup(
                    child: Column(
                      children: <Widget>[
                        for (int i = 0; i < outline.sections.length; i += 1)
                          _SectionNode(
                            key: ValueKey<String>(
                              'section-${outline.sections[i].section.id.value}',
                            ),
                            goalId: widget.goalId,
                            view: outline.sections[i],
                            index: i,
                            orderedSections: orderedSections,
                            collapsed: _collapsed.contains(
                              outline.sections[i].section.id.value,
                            ),
                            focusNode: _focusFor(
                              'section-${outline.sections[i].section.id.value}',
                            ),
                            focusFor: _focusFor,
                            onKey: _onNodeKey,
                            onToggleCollapse: (bool collapsed) => _setCollapsed(
                              outline.sections[i].section.id.value,
                              collapsed: collapsed,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  /// Shared tree key handler for a section or topic node (`UXR-SCR-006`).
  KeyEventResult _onNodeKey(
    KeyEvent event, {
    required String id,
    required bool isSection,
    bool collapsed = false,
    String? parentSectionId,
    String? firstChildId,
  }) {
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
        _focusDelta(id, 1);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowUp:
        _focusDelta(id, -1);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowRight:
        if (isSection) {
          if (collapsed) {
            _setCollapsed(id.replaceFirst('section-', ''), collapsed: false);
          } else if (firstChildId != null) {
            _focusId(firstChildId);
          }
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      case LogicalKeyboardKey.arrowLeft:
        if (isSection) {
          if (!collapsed) {
            _setCollapsed(id.replaceFirst('section-', ''), collapsed: true);
          }
          return KeyEventResult.handled;
        }
        if (parentSectionId != null) {
          _focusId(parentSectionId);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      case LogicalKeyboardKey.home:
        if (_order.isNotEmpty) {
          _focusId(_order.first);
        }
        return KeyEventResult.handled;
      case LogicalKeyboardKey.end:
        if (_order.isNotEmpty) {
          _focusId(_order.last);
        }
        return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Future<void> _addSection(BuildContext context, RoadmapOutline outline) async {
    final AppLocalizations l10n = context.l10n;
    final String? title = await _promptText(
      context,
      title: l10n.goalSectionAdd,
      label: l10n.goalSectionTitleLabel,
    );
    if (title == null || title.trim().isEmpty) {
      return;
    }
    await ref
        .read(roadmapActionsProvider.notifier)
        .addSection(
          widget.goalId,
          outline.roadmap!.id.value,
          title: title.trim(),
        );
  }
}

/// A callback matching [_RoadmapOutlineScreenState._onNodeKey].
typedef _NodeKeyHandler =
    KeyEventResult Function(
      KeyEvent event, {
      required String id,
      required bool isSection,
      bool collapsed,
      String? parentSectionId,
      String? firstChildId,
    });

/// One section of the roadmap tree, composed on the shared [Section] component
/// with an explicit collapse (tree expand/collapse), a presentation-only
/// aggregation chip, keyboard move alternatives, and its topic children.
final class _SectionNode extends ConsumerWidget {
  const _SectionNode({
    required this.goalId,
    required this.view,
    required this.index,
    required this.orderedSections,
    required this.collapsed,
    required this.focusNode,
    required this.focusFor,
    required this.onKey,
    required this.onToggleCollapse,
    super.key,
  });

  final String goalId;
  final RoadmapSectionView view;
  final int index;
  final List<RoadmapSection> orderedSections;
  final bool collapsed;
  final FocusNode focusNode;
  final FocusNode Function(String id) focusFor;
  final _NodeKeyHandler onKey;
  final ValueChanged<bool> onToggleCollapse;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final RoadmapActionsController actions = ref.read(
      roadmapActionsProvider.notifier,
    );
    final List<RoadmapTopic> orderedTopics = view.topics
        .map((RoadmapTopicView t) => t.topic)
        .toList(growable: false);
    final String sectionNodeId = 'section-${view.section.id.value}';
    final String? firstChildId = view.topics.isEmpty
        ? null
        : 'topic-${view.topics.first.topic.id.value}';

    final Widget header = Focus(
      focusNode: focusNode,
      onKeyEvent: (FocusNode node, KeyEvent event) => onKey(
        event,
        id: sectionNodeId,
        isSection: true,
        collapsed: collapsed,
        firstChildId: firstChildId,
      ),
      child: Semantics(
        expanded: !collapsed,
        child: InkWell(
          onTap: () => onToggleCollapse(!collapsed),
          borderRadius: BorderRadius.circular(ForgeRadii.control),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: ForgeSpacing.xxs),
            child: Row(
              children: <Widget>[
                ExcludeSemantics(
                  child: Icon(
                    collapsed ? Icons.chevron_right : Icons.expand_more,
                  ),
                ),
                const SizedBox(width: ForgeSpacing.xs),
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      view.section.title,
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                ),
                const SizedBox(width: ForgeSpacing.xs),
                SectionAggregationChip(aggregation: view.aggregation),
                _ReorderControls(
                  label: view.section.title,
                  canMoveUp: index > 0,
                  canMoveDown: index < orderedSections.length - 1,
                  onMoveUp: () => unawaited(
                    actions.moveSectionUp(goalId, orderedSections, index),
                  ),
                  onMoveDown: () => unawaited(
                    actions.moveSectionDown(goalId, orderedSections, index),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    return Card(
      margin: const EdgeInsets.only(bottom: ForgeSpacing.sm),
      child: Padding(
        padding: const EdgeInsets.all(ForgeSpacing.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            header,
            if (!collapsed) ...<Widget>[
              const SizedBox(height: ForgeSpacing.xs),
              if (view.topics.isEmpty)
                Text(l10n.goalTopicsEmpty, style: theme.textTheme.bodySmall)
              else
                for (int i = 0; i < view.topics.length; i += 1)
                  _TopicNode(
                    key: ValueKey<String>(
                      'topic-${view.topics[i].topic.id.value}',
                    ),
                    goalId: goalId,
                    view: view.topics[i],
                    index: i,
                    orderedTopics: orderedTopics,
                    parentSectionId: sectionNodeId,
                    focusNode: focusFor(
                      'topic-${view.topics[i].topic.id.value}',
                    ),
                    onKey: onKey,
                  ),
              const SizedBox(height: ForgeSpacing.xs),
              Wrap(
                spacing: ForgeSpacing.xs,
                children: <Widget>[
                  TextButton.icon(
                    onPressed: () => _addTopic(context, ref),
                    icon: const Icon(Icons.add),
                    label: Text(l10n.goalTopicAdd),
                  ),
                  if (view.topics.length > 1)
                    TextButton.icon(
                      onPressed: () => unawaited(
                        actions.rebalanceTopics(goalId, view.section.id.value),
                      ),
                      icon: const Icon(Icons.balance),
                      label: Text(l10n.goalRebalanceTopics),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _addTopic(BuildContext context, WidgetRef ref) async {
    final AppLocalizations l10n = context.l10n;
    final String? title = await _promptText(
      context,
      title: l10n.goalTopicAdd,
      label: l10n.goalTopicTitleLabel,
    );
    if (title == null || title.trim().isEmpty) {
      return;
    }
    await ref
        .read(roadmapActionsProvider.notifier)
        .addTopic(goalId, view.section.id.value, title: title.trim());
  }
}

/// One topic within a section: a keyboard tree node with a completion toggle,
/// weighted-work metadata, keyboard move alternatives, and its checklist.
final class _TopicNode extends ConsumerWidget {
  const _TopicNode({
    required this.goalId,
    required this.view,
    required this.index,
    required this.orderedTopics,
    required this.parentSectionId,
    required this.focusNode,
    required this.onKey,
    super.key,
  });

  final String goalId;
  final RoadmapTopicView view;
  final int index;
  final List<RoadmapTopic> orderedTopics;
  final String parentSectionId;
  final FocusNode focusNode;
  final _NodeKeyHandler onKey;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final RoadmapActionsController actions = ref.read(
      roadmapActionsProvider.notifier,
    );
    final RoadmapTopic topic = view.topic;
    final String topicNodeId = 'topic-${topic.id.value}';

    final Widget row = Focus(
      focusNode: focusNode,
      onKeyEvent: (FocusNode node, KeyEvent event) => onKey(
        event,
        id: topicNodeId,
        isSection: false,
        parentSectionId: parentSectionId,
      ),
      child: Row(
        children: <Widget>[
          Semantics(
            label: l10n.goalTopicToggle(topic.title),
            child: Checkbox(
              value: topic.isCompleted,
              onChanged: (bool? value) => unawaited(
                actions.setTopicStatus(
                  goalId,
                  topic.id.value,
                  (value ?? false)
                      ? RoadmapTopicStatus.completed
                      : RoadmapTopicStatus.open,
                ),
              ),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(topic.title, style: theme.textTheme.bodyLarge),
                Text(
                  l10n.goalTopicMeta(
                    GoalLabels.topicStatus(l10n, topic.status),
                    _weightText(l10n, topic.weight),
                  ),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          _ReorderControls(
            label: topic.title,
            canMoveUp: index > 0,
            canMoveDown: index < orderedTopics.length - 1,
            onMoveUp: () =>
                unawaited(actions.moveTopicUp(goalId, orderedTopics, index)),
            onMoveDown: () =>
                unawaited(actions.moveTopicDown(goalId, orderedTopics, index)),
          ),
        ],
      ),
    );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: ForgeSpacing.xxs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          row,
          if (view.checklist.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: ForgeSpacing.xl),
              child: Column(
                children: <Widget>[
                  for (final ChecklistItem item in view.checklist)
                    _ChecklistTile(goalId: goalId, item: item),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(left: ForgeSpacing.xl),
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => _addChecklistItem(context, ref),
                icon: const Icon(Icons.add, size: 18),
                label: Text(l10n.goalChecklistAdd),
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _weightText(AppLocalizations l10n, num? weight) {
    if (weight == null) {
      return l10n.goalTopicWeightDefault;
    }
    final String value = weight == weight.roundToDouble()
        ? weight.toInt().toString()
        : weight.toStringAsFixed(2);
    return l10n.goalTopicWeight(value);
  }

  Future<void> _addChecklistItem(BuildContext context, WidgetRef ref) async {
    final AppLocalizations l10n = context.l10n;
    final String? text = await _promptText(
      context,
      title: l10n.goalChecklistAdd,
      label: l10n.goalChecklistTextLabel,
    );
    if (text == null || text.trim().isEmpty) {
      return;
    }
    await ref
        .read(roadmapActionsProvider.notifier)
        .addChecklistItem(goalId, view.topic.id.value, text: text.trim());
  }
}

final class _ChecklistTile extends ConsumerWidget {
  const _ChecklistTile({required this.goalId, required this.item});

  final String goalId;
  final ChecklistItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final RoadmapActionsController actions = ref.read(
      roadmapActionsProvider.notifier,
    );
    return CheckboxListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      controlAffinity: ListTileControlAffinity.leading,
      value: item.isChecked,
      onChanged: (bool? value) => unawaited(
        actions.setChecklistChecked(
          goalId,
          item.id.value,
          checked: value ?? false,
        ),
      ),
      title: Text(item.text),
    );
  }
}

/// The relationship inspector shown beside the roadmap at `large`
/// (`UXR-SCR-006`, `UXR-SHL-005`): the parent goal and the roadmap's
/// explainable progress, each reachable.
final class _RelationshipInspector extends StatelessWidget {
  const _RelationshipInspector({required this.goalId, required this.outline});

  final String goalId;
  final RoadmapOutline outline;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Semantics(
          header: true,
          child: Text(
            l10n.goalRelationshipGoalHeading,
            style: theme.textTheme.titleSmall,
          ),
        ),
        const SizedBox(height: ForgeSpacing.xs),
        Card(
          margin: EdgeInsets.zero,
          child: ListTile(
            leading: const Icon(Icons.flag_outlined),
            title: Text(outline.goal.title),
            subtitle: Text(l10n.goalRelationshipOpenGoal),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/goals/$goalId'),
          ),
        ),
      ],
    );
  }
}

/// The explicit keyboard/pointer reorder controls that replace drag
/// (R-GOAL-005; ux-design §4). Each button has a descriptive tooltip/semantic
/// label naming the item so a screen-reader user knows what will move.
final class _ReorderControls extends StatelessWidget {
  const _ReorderControls({
    required this.label,
    required this.canMoveUp,
    required this.canMoveDown,
    required this.onMoveUp,
    required this.onMoveDown,
  });

  final String label;
  final bool canMoveUp;
  final bool canMoveDown;
  final VoidCallback onMoveUp;
  final VoidCallback onMoveDown;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        IconButton(
          icon: const Icon(Icons.arrow_upward),
          tooltip: l10n.goalMoveUp(label),
          onPressed: canMoveUp ? onMoveUp : null,
        ),
        IconButton(
          icon: const Icon(Icons.arrow_downward),
          tooltip: l10n.goalMoveDown(label),
          onPressed: canMoveDown ? onMoveDown : null,
        ),
      ],
    );
  }
}

final class _NoRoadmap extends ConsumerWidget {
  const _NoRoadmap({required this.goalId, required this.goalTitle});

  final String goalId;
  final String goalTitle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(ForgeSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              l10n.goalRoadmapNoneBody,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyLarge,
            ),
            const SizedBox(height: ForgeSpacing.md),
            FilledButton.icon(
              onPressed: () => _createRoadmap(context, ref),
              icon: const Icon(Icons.add),
              label: Text(l10n.goalRoadmapCreate),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _createRoadmap(BuildContext context, WidgetRef ref) async {
    final AppLocalizations l10n = context.l10n;
    final String? title = await _promptText(
      context,
      title: l10n.goalRoadmapCreate,
      label: l10n.goalRoadmapTitleLabel,
      initial: goalTitle,
    );
    if (title == null || title.trim().isEmpty) {
      return;
    }
    await ref
        .read(roadmapActionsProvider.notifier)
        .createRoadmap(goalId, title: title.trim());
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
        child: Text(message, textAlign: TextAlign.center),
      ),
    );
  }
}

/// Shared single-field prompt used to add sections, topics, checklist items,
/// and the roadmap itself. Keeps its controller alive until the route is gone.
Future<String?> _promptText(
  BuildContext context, {
  required String title,
  required String label,
  String? initial,
}) {
  return showDialog<String>(
    context: context,
    builder: (BuildContext context) =>
        _TextPromptDialog(title: title, label: label, initial: initial),
  );
}

final class _TextPromptDialog extends StatefulWidget {
  const _TextPromptDialog({
    required this.title,
    required this.label,
    this.initial,
  });

  final String title;
  final String label;
  final String? initial;

  @override
  State<_TextPromptDialog> createState() => _TextPromptDialogState();
}

class _TextPromptDialogState extends State<_TextPromptDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: InputDecoration(labelText: widget.label),
        onSubmitted: (String value) => Navigator.of(context).pop(value),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.dialogCancel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: Text(l10n.goalDialogAdd),
        ),
      ],
    );
  }
}

/// A [StateViewIntents] that retries loading the outline.
final class _RetryStateIntents implements StateViewIntents {
  const _RetryStateIntents(this.onRetry);

  final VoidCallback onRetry;

  @override
  void primaryActionInvoked() => onRetry();

  @override
  void secondaryActionInvoked() {}
}

/// An inert [StateViewIntents] for states that offer no action.
final class _InertStateIntents implements StateViewIntents {
  const _InertStateIntents();

  @override
  void primaryActionInvoked() {}

  @override
  void secondaryActionInvoked() {}
}
