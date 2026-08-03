import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/navigation/forge_navigation_safety.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/components/state_view.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/goals/domain/goal.dart';
import 'package:forge/features/goals/domain/goal_repository.dart';
import 'package:forge/features/goals/presentation/goal_labels.dart';
import 'package:forge/features/goals/presentation/goal_providers.dart';
import 'package:forge/features/goals/presentation/widgets/goal_feedback_listener.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// The accessible, adaptive goals list migrated to the Forge Foundry composed
/// anatomy (`UXR-SCR-006`, `UXR-SCR-009`).
///
/// Goals are unlimited and never paid gated (R-GOAL-001). One screen renders
/// the Active, Archived and Trash views, switched by view chips, under a
/// composed heading with a live count and the title-first create control. The
/// populated-absent states (empty, loading, command failure, capability
/// unavailable) fall back to the shared [StateView] so the list is never a bare
/// empty screen (`UXR-SCR-009`, `UXR-STA-001`). New goals are created
/// title-first and open straight into the detail screen. Archiving preserves
/// all history and links (R-GOAL-007) and offers immediate Undo. Content is
/// reconstructed from the local generation, so it is available offline
/// (R-GEN-001). This is deliberately a personal-goals surface: no gantt,
/// dependencies, or assignees.
final class GoalListScreen extends ConsumerWidget {
  const GoalListScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final AsyncValue<List<Goal>> goals = ref.watch(goalListProvider);
    final GoalViewKind view = ref.watch(goalViewProvider);
    final bool configured = ref.watch(goalsConfiguredProvider);
    final bool canCreate = ref.watch(goalsDefaultAreaProvider) != null;

    ref.listen<GoalFeedback>(goalActionsProvider, (_, GoalFeedback next) {
      handleGoalFeedback(
        context,
        ref,
        next,
        dismiss: () => ref.read(goalActionsProvider.notifier).dismiss(),
      );
    });

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _GoalsHeader(
          count: goals.maybeWhen(
            data: (List<Goal> list) => configured ? list.length : null,
            orElse: () => null,
          ),
          onCreate: canCreate ? () => _createGoal(context, ref) : null,
        ),
        const SizedBox(height: ForgeSpacing.xs),
        _ViewChips(view: view),
        const Divider(height: 1),
        Expanded(
          child: goals.when(
            loading: () => StateView(
              autofocus: false,
              state: StateViewState(
                kind: StateViewKind.loading,
                title: l10n.navGoals,
                explanation: l10n.goalsListLabel,
                hasLocalProjection: true,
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
                () => ref.read(goalListProvider.notifier).reload(),
              ),
            ),
            data: (List<Goal> list) => _buildData(
              context,
              ref,
              view,
              list,
              configured: configured,
              canCreate: canCreate,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildData(
    BuildContext context,
    WidgetRef ref,
    GoalViewKind view,
    List<Goal> list, {
    required bool configured,
    required bool canCreate,
  }) {
    final AppLocalizations l10n = context.l10n;
    if (!configured) {
      // The goals stack is not wired: an honest capability-unavailable state
      // (`UXR-STA-001`, `UXR-STA-004`), never a bare empty list.
      return StateView(
        autofocus: false,
        state: StateViewState(
          kind: StateViewKind.permission,
          title: l10n.navGoals,
          explanation: l10n.goalsUnavailable,
        ),
        intents: const _InertStateIntents(),
      );
    }
    if (list.isEmpty) {
      // Empty view as a prompt to act (`E3`): a forge-voice title, one line
      // saying what the view is *for*, and the create path as the single
      // primary action where one exists.
      final bool offerCreate = view == GoalViewKind.active && canCreate;
      return StateView(
        autofocus: false,
        state: StateViewState(
          kind: StateViewKind.empty,
          title: _emptyMessage(l10n, view),
          explanation: _emptyBody(l10n, view),
          primaryActionLabel: offerCreate ? l10n.goalEmptyCreateAction : null,
        ),
        intents: _RetryStateIntents(
          offerCreate ? () => _createGoal(context, ref) : () {},
        ),
      );
    }
    return _GoalList(view: view, goals: list);
  }

  Future<void> _createGoal(BuildContext context, WidgetRef ref) async {
    final LifeAreaId? area = ref.read(goalsDefaultAreaProvider);
    if (area == null) {
      return;
    }
    final String? title = await showDialog<String>(
      context: context,
      builder: (BuildContext context) => const _GoalTitlePromptDialog(),
    );
    if (title == null || title.trim().isEmpty) {
      return;
    }
    final String? id = await ref
        .read(goalActionsProvider.notifier)
        .create(title: title.trim(), lifeAreaId: area);
    if (id != null && context.mounted) {
      unawaited(context.push('/goals/$id'));
    }
  }

  String _emptyMessage(AppLocalizations l10n, GoalViewKind view) =>
      switch (view) {
        GoalViewKind.active => l10n.goalsEmptyActive,
        GoalViewKind.archived => l10n.goalsEmptyArchived,
        GoalViewKind.trash => l10n.goalsEmptyTrash,
      };

  /// The one line explaining what each view is for (`E3`).
  String _emptyBody(AppLocalizations l10n, GoalViewKind view) => switch (view) {
    GoalViewKind.active => l10n.goalsEmptyActiveBody,
    GoalViewKind.archived => l10n.goalsEmptyArchivedBody,
    GoalViewKind.trash => l10n.goalsEmptyTrashBody,
  };
}

/// The composed heading: a semantic title with a live count and the
/// title-first create control (`UXR-SCR-006`).
final class _GoalsHeader extends StatelessWidget {
  const _GoalsHeader({required this.count, required this.onCreate});

  final int? count;
  final VoidCallback? onCreate;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        ForgeSpacing.md,
        ForgeSpacing.sm,
        ForgeSpacing.md,
        0,
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            // Opening the route moves focus to its heading before its content
            // (`UXR-A11Y-003`).
            child: ForgeHeadingFocus(
              debugLabel: 'goals-heading',
              child: Text(
                count == null ? l10n.navGoals : '${l10n.navGoals} ($count)',
                style: theme.textTheme.titleLarge,
              ),
            ),
          ),
          const SizedBox(width: ForgeSpacing.sm),
          FilledButton.icon(
            onPressed: onCreate,
            icon: const Icon(Icons.add),
            label: Text(l10n.goalNew),
          ),
        ],
      ),
    );
  }
}

final class _GoalList extends StatelessWidget {
  const _GoalList({required this.view, required this.goals});

  final GoalViewKind view;
  final List<Goal> goals;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    return FocusTraversalGroup(
      child: Semantics(
        label: l10n.goalsListLabel,
        child: ListView.separated(
          restorationId: 'content-goals-${view.name}',
          padding: const EdgeInsets.symmetric(
            horizontal: ForgeSpacing.xs,
            vertical: ForgeSpacing.xs,
          ),
          itemCount: goals.length,
          separatorBuilder: (_, _) => const SizedBox(height: ForgeSpacing.xxs),
          itemBuilder: (BuildContext context, int index) {
            final Goal goal = goals[index];
            return ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: ForgeSizes.readableContentMaxWidth,
              ),
              child: _GoalTile(
                key: ValueKey<String>('goal-${goal.id.value}'),
                goal: goal,
              ),
            );
          },
        ),
      ),
    );
  }
}

final class _ViewChips extends ConsumerWidget {
  const _ViewChips({required this.view});

  final GoalViewKind view;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: ForgeSpacing.md),
      child: Row(
        children: <Widget>[
          for (final (GoalViewKind kind, String label)
              in <(GoalViewKind, String)>[
                (GoalViewKind.active, l10n.goalViewActive),
                (GoalViewKind.archived, l10n.goalViewArchived),
                (GoalViewKind.trash, l10n.goalViewTrash),
              ])
            Padding(
              padding: const EdgeInsetsDirectional.only(end: ForgeSpacing.xs),
              child: ChoiceChip(
                label: Text(label),
                selected: view == kind,
                onSelected: (_) =>
                    ref.read(goalViewProvider.notifier).set(kind),
              ),
            ),
        ],
      ),
    );
  }
}

final class _GoalTile extends ConsumerWidget {
  const _GoalTile({required this.goal, super.key});

  final Goal goal;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final GoalActionsController actions = ref.read(
      goalActionsProvider.notifier,
    );
    final List<String> badges = <String>[
      GoalLabels.status(l10n, goal.status),
      if (goal.isArchived) l10n.goalArchivedBadge,
      if (goal.targetDate != null) l10n.goalTargetShort(goal.targetDate!),
    ];
    return Card(
      margin: EdgeInsets.zero,
      child: ListTile(
        title: Text(goal.title),
        subtitle: Text(badges.join(' · ')),
        onTap: goal.isDeleted
            ? null
            : () => context.push('/goals/${goal.id.value}'),
        trailing: goal.isDeleted
            ? null
            : IconButton(
                icon: Icon(
                  goal.isArchived
                      ? Icons.unarchive_outlined
                      : Icons.archive_outlined,
                ),
                tooltip: goal.isArchived
                    ? l10n.goalUnarchive
                    : l10n.goalArchive,
                onPressed: () => unawaited(
                  actions.setArchived(
                    goal.id.value,
                    archived: !goal.isArchived,
                  ),
                ),
              ),
      ),
    );
  }
}

/// A small stateful dialog that owns its title controller so it is disposed
/// only after the dialog route is fully gone.
final class _GoalTitlePromptDialog extends StatefulWidget {
  const _GoalTitlePromptDialog();

  @override
  State<_GoalTitlePromptDialog> createState() => _GoalTitlePromptDialogState();
}

class _GoalTitlePromptDialogState extends State<_GoalTitlePromptDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.goalCreateTitle),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: InputDecoration(
          labelText: l10n.goalCreateTitleLabel,
          hintText: l10n.goalCreateTitleHint,
        ),
        onSubmitted: (String value) => Navigator.of(context).pop(value),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.dialogCancel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: Text(l10n.goalCreate),
        ),
      ],
    );
  }
}

/// A [StateViewIntents] that runs a single primary action (retry or create).
final class _RetryStateIntents implements StateViewIntents {
  const _RetryStateIntents(this.onPrimary);

  final VoidCallback onPrimary;

  @override
  void primaryActionInvoked() => onPrimary();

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
