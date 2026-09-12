/// One workout plan and the exercises it prescribes (R-FIT-001).
///
/// ## Why this screen exists
///
/// A template was previously a title and nothing else. Creating one asked for a
/// name, and then nothing could be done with it: no exercise could be added, and
/// no workout could be started from it. Its `TemplateExercise` children and the
/// session's `templateId` link were modelled, stored and replicated — but no
/// surface wrote or read them, so the feature looked broken rather than unfinished.
///
/// The screen is deliberately two things and no more: the list of planned
/// exercises, and the one action that uses the plan.
///
/// ## Plan versus record
///
/// Everything here is a *plan* — what you intend to do. Nothing on this screen is
/// a measurement. Weights, reps actually performed and dates belong to a workout
/// session, because a plan that stored last week's weights would quietly become a
/// diary with no history.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/fitness/domain/workout_template.dart';
import 'package:forge/features/fitness/presentation/fitness_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

final class FitnessTemplateScreen extends ConsumerWidget {
  const FitnessTemplateScreen({required this.templateId, super.key});

  final String templateId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final AsyncValue<FitnessTemplateDetail?> detail = ref.watch(
      fitnessTemplateDetailProvider(templateId),
    );

    return Scaffold(
      appBar: AppBar(title: Text(l10n.fitnessTemplateTitle)),
      body: SafeArea(
        child: switch (detail) {
          AsyncLoading<FitnessTemplateDetail?>() => const Center(
            child: CircularProgressIndicator(),
          ),
          AsyncError<FitnessTemplateDetail?>() => Center(
            child: Text(l10n.fitnessUnavailable),
          ),
          AsyncValue<FitnessTemplateDetail?>(value: null) => Center(
            child: Text(l10n.fitnessUnavailable),
          ),
          AsyncValue<FitnessTemplateDetail?>(
            value: final FitnessTemplateDetail found,
          ) =>
            _PlanView(detail: found),
        },
      ),
    );
  }
}

final class _PlanView extends ConsumerWidget {
  const _PlanView({required this.detail});

  final FitnessTemplateDetail detail;

  Future<void> _addExercise(BuildContext context, WidgetRef ref) async {
    final _ExerciseDraft? draft = await showDialog<_ExerciseDraft>(
      context: context,
      builder: (BuildContext ctx) => const _AddExerciseDialog(),
    );
    if (draft == null) {
      return;
    }
    await ref
        .read(fitnessActionsProvider.notifier)
        .addTemplateExercise(
          templateId: detail.template.id,
          name: draft.name,
          targetSets: draft.sets,
          targetReps: draft.reps,
        );
    // Re-read rather than mutating a local list: the write went through the
    // command bus, so the query is the only thing that knows what was committed.
    ref.invalidate(fitnessTemplateDetailProvider(detail.template.id.value));
  }

  Future<void> _start(BuildContext context, WidgetRef ref) async {
    final String? sessionId = await ref
        .read(fitnessActionsProvider.notifier)
        .startWorkoutFromTemplate(
          template: detail.template,
          exercises: detail.exercises,
        );
    if (sessionId == null || !context.mounted) {
      return;
    }
    // Straight into the workout: the point of starting from a plan is to begin
    // logging, not to land back on a list and hunt for what was just created.
    unawaited(context.push('/fitness/\$sessionId'));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final bool empty = detail.exercises.isEmpty;

    return ListView(
      padding: const EdgeInsets.all(ForgeSpacing.md),
      children: <Widget>[
        Text(detail.template.title, style: theme.textTheme.titleLarge),
        const SizedBox(height: ForgeSpacing.md),
        if (empty)
          Text(
            l10n.fitnessTemplateEmpty,
            key: const Key('fitness-template-empty'),
            style: theme.textTheme.bodyMedium,
          )
        else
          for (final TemplateExercise exercise in detail.exercises)
            Card(
              key: Key('fitness-plan-exercise-${exercise.id.value}'),
              child: ListTile(
                title: Text(exercise.name),
                subtitle: Text(_target(l10n, exercise)),
              ),
            ),
        const SizedBox(height: ForgeSpacing.md),
        OutlinedButton.icon(
          key: const Key('fitness-add-exercise'),
          onPressed: () => _addExercise(context, ref),
          icon: const Icon(Icons.add),
          label: Text(l10n.fitnessAddExercise),
        ),
        const SizedBox(height: ForgeSpacing.xs),
        FilledButton.icon(
          key: const Key('fitness-start-workout'),
          // Disabled on an empty plan: starting one would produce a workout with
          // nothing in it, which is exactly the dead end this screen fixes.
          onPressed: empty ? null : () => _start(context, ref),
          icon: const Icon(Icons.play_arrow),
          label: Text(l10n.fitnessStartWorkout),
        ),
        if (empty)
          Padding(
            padding: const EdgeInsets.only(top: ForgeSpacing.xs),
            child: Text(
              l10n.fitnessStartWorkoutNeedsExercise,
              style: theme.textTheme.bodySmall,
            ),
          ),
      ],
    );
  }

  String _target(AppLocalizations l10n, TemplateExercise exercise) {
    final int? sets = exercise.targetSets;
    final int? reps = exercise.targetReps;
    // Both or neither: "3 sets × null reps" is not a target a person can act on.
    if (sets == null || reps == null) {
      return l10n.fitnessPlanNoTarget;
    }
    return l10n.fitnessPlanTarget(sets, reps);
  }
}

/// What the add-exercise dialog collected.
final class _ExerciseDraft {
  const _ExerciseDraft({required this.name, this.sets, this.reps});

  final String name;
  final int? sets;
  final int? reps;
}

final class _AddExerciseDialog extends StatefulWidget {
  const _AddExerciseDialog();

  @override
  State<_AddExerciseDialog> createState() => _AddExerciseDialogState();
}

class _AddExerciseDialogState extends State<_AddExerciseDialog> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _sets = TextEditingController();
  final TextEditingController _reps = TextEditingController();
  bool _invalid = false;

  @override
  void dispose() {
    _name.dispose();
    _sets.dispose();
    _reps.dispose();
    super.dispose();
  }

  void _submit() {
    final String name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _invalid = true);
      return;
    }
    Navigator.of(context).pop(
      _ExerciseDraft(
        name: name,
        // Blank stays null rather than becoming 0: "no target" and "a target of
        // zero" are different statements, and only one of them is true here.
        sets: int.tryParse(_sets.text.trim()),
        reps: int.tryParse(_reps.text.trim()),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.fitnessAddExercise),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          TextField(
            key: const Key('fitness-exercise-name'),
            controller: _name,
            autofocus: true,
            decoration: InputDecoration(
              labelText: l10n.fitnessExerciseNameLabel,
              hintText: l10n.fitnessExerciseNameHint,
              errorText: _invalid ? l10n.fitnessExerciseNameRequired : null,
            ),
            onSubmitted: (_) => _submit(),
          ),
          const SizedBox(height: ForgeSpacing.md),
          Row(
            children: <Widget>[
              Expanded(
                child: TextField(
                  key: const Key('fitness-exercise-sets'),
                  controller: _sets,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: l10n.fitnessTargetSetsLabel,
                  ),
                ),
              ),
              const SizedBox(width: ForgeSpacing.md),
              Expanded(
                child: TextField(
                  key: const Key('fitness-exercise-reps'),
                  controller: _reps,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: l10n.fitnessTargetRepsLabel,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.dialogCancel),
        ),
        FilledButton(
          key: const Key('fitness-exercise-save'),
          onPressed: _submit,
          child: Text(l10n.fitnessSave),
        ),
      ],
    );
  }
}
