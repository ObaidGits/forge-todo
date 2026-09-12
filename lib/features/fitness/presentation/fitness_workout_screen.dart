import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/navigation/forge_navigation_safety.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/components/state_view.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/core/ui/reachability_slots.dart';
import 'package:forge/features/fitness/domain/workout_session.dart';
import 'package:forge/features/fitness/presentation/fitness_providers.dart';
import 'package:forge/features/fitness/presentation/fitness_screen.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// A read-only detail surface for one logged workout session migrated to the
/// Forge Foundry composed anatomy (`UXR-SCR-008`, `UXR-SCR-009`; R-FIT-001,
/// R-FIT-004, R-FIT-005).
///
/// It renders the underlying records behind a `/fitness/<id>` deep link under a
/// focus-managed heading: the session's title and logged date, then each
/// performed exercise with its rank-ordered sets, showing the exact entered
/// reps/weight/distance/duration with no medical interpretation layered on top.
/// The loading, command-failure, and not-found states fall back to the shared
/// [StateView] so the surface is never a bare spinner or error line
/// (`UXR-SCR-009`, `UXR-STA-001`). Content is reconstructed from the local
/// generation, so it is available offline (R-GEN-001).
final class FitnessWorkoutScreen extends ConsumerWidget {
  const FitnessWorkoutScreen({
    required this.workoutId,
    this.remindersSlot,
    this.backlinksSlot,
    super.key,
  });

  final String workoutId;

  /// Injected by the composition root to make reminders reachable from the
  /// workout flow (R-NOTIFY-001); null in isolation.
  final ReminderEntrySlotBuilder? remindersSlot;

  /// Injected by the composition root to surface the workout's note backlinks
  /// (R-NOTE-002); null in isolation.
  final BacklinksSlotBuilder? backlinksSlot;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final AsyncValue<FitnessWorkoutDetail?> detail = ref.watch(
      fitnessWorkoutDetailProvider(workoutId),
    );

    return detail.when(
      loading: () => StateView(
        autofocus: false,
        state: StateViewState(
          kind: StateViewKind.loading,
          title: l10n.fitnessWorkoutTitle,
          explanation: l10n.fitnessLoading,
          hasLocalProjection: true,
        ),
        intents: const _InertStateIntents(),
      ),
      error: (Object error, StackTrace _) => StateView(
        autofocus: false,
        state: StateViewState(
          kind: StateViewKind.error,
          title: l10n.errorTitle,
          explanation: l10n.errorUnexpected,
          primaryActionLabel: l10n.actionRetry,
        ),
        intents: _RetryStateIntents(
          () => ref.invalidate(fitnessWorkoutDetailProvider(workoutId)),
        ),
      ),
      data: (FitnessWorkoutDetail? data) {
        if (data == null) {
          // The requested workout is gone or the stack is unwired: an honest
          // empty state (`UXR-STA-001`), never a bare error line.
          return StateView(
            autofocus: false,
            state: StateViewState(
              kind: StateViewKind.empty,
              title: l10n.fitnessWorkoutTitle,
              explanation: l10n.fitnessWorkoutNotFound,
            ),
            intents: const _InertStateIntents(),
          );
        }
        return _Detail(
          detail: data,
          remindersSlot: remindersSlot,
          backlinksSlot: backlinksSlot,
        );
      },
    );
  }
}

final class _Detail extends StatelessWidget {
  const _Detail({required this.detail, this.remindersSlot, this.backlinksSlot});

  final FitnessWorkoutDetail detail;
  final ReminderEntrySlotBuilder? remindersSlot;
  final BacklinksSlotBuilder? backlinksSlot;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);

    return FocusTraversalGroup(
      child: ListView(
        restorationId: 'content-fitness-workout-${detail.session.id.value}',
        padding: const EdgeInsets.all(ForgeSpacing.lg),
        children: <Widget>[
          ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: ForgeSizes.readableContentMaxWidth,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                // Opening the route moves focus to its heading before its
                // content (`UXR-A11Y-003`).
                ForgeHeadingFocus(
                  debugLabel: 'fitness-workout-heading',
                  child: Text(
                    detail.session.title,
                    style: theme.textTheme.headlineSmall,
                  ),
                ),
                const SizedBox(height: ForgeSpacing.xxs),
                Text(
                  l10n.fitnessLoggedOn(
                    _formatDate(detail.session.startedAtUtc),
                  ),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: ForgeSpacing.md),
                // Reminders are reachable from the workout flow (R-NOTIFY-001;
                // V1 workout reminders share the one reminder model). The
                // composition root injects the owning notifications widget.
                if (remindersSlot != null)
                  remindersSlot!.call(detail.session.id.value),
                const SizedBox(height: ForgeSpacing.lg),
                Semantics(
                  header: true,
                  child: Text(
                    l10n.fitnessWorkoutExercises,
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                const SizedBox(height: ForgeSpacing.xs),
                if (detail.exercises.isEmpty)
                  Text(
                    l10n.fitnessWorkoutNoExercises,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  )
                else
                  for (final ExerciseWithSets exercise in detail.exercises)
                    _ExerciseCard(
                      key: ValueKey<String>(
                        'workout-exercise-${exercise.exercise.id.value}',
                      ),
                      exercise: exercise,
                      sessionId: detail.session.id,
                    ),
                const SizedBox(height: ForgeSpacing.lg),
                backlinksSlot?.call(detail.session.id.value) ??
                    const SizedBox.shrink(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

final class _ExerciseCard extends ConsumerWidget {
  const _ExerciseCard({
    required this.exercise,
    required this.sessionId,
    super.key,
  });

  final ExerciseWithSets exercise;

  /// Needed to attach the set to the right workout. The command re-checks that
  /// this exercise really belongs to this session, so a stale id is refused
  /// rather than silently corrupting another workout's history.
  final WorkoutSessionId sessionId;

  Future<void> _addSet(BuildContext context, WidgetRef ref) async {
    final _SetDraft? draft = await showDialog<_SetDraft>(
      context: context,
      builder: (BuildContext ctx) => const _AddSetDialog(),
    );
    if (draft == null) {
      return;
    }
    await ref
        .read(fitnessActionsProvider.notifier)
        .logSet(
          sessionId: sessionId,
          exerciseLogId: exercise.exercise.id.value,
          reps: draft.reps,
          weightValue: draft.weight,
          weightUnit: draft.weight == null ? null : draft.unit,
        );
    ref.invalidate(fitnessWorkoutDetailProvider(sessionId.value));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.symmetric(vertical: ForgeSpacing.xxs),
      child: Padding(
        padding: const EdgeInsets.all(ForgeSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Semantics(
              header: true,
              child: Text(
                exercise.exercise.name,
                style: theme.textTheme.titleSmall,
              ),
            ),
            const SizedBox(height: ForgeSpacing.xs),
            if (exercise.sets.isEmpty)
              Text(
                l10n.fitnessWorkoutNoSets,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              )
            else
              for (int i = 0; i < exercise.sets.length; i++)
                _SetRow(number: i + 1, set: exercise.sets[i]),
            const SizedBox(height: ForgeSpacing.xs),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: Key('fitness-add-set-${exercise.exercise.id.value}'),
                onPressed: () => _addSet(context, ref),
                icon: const Icon(Icons.add),
                label: Text(l10n.fitnessAddSet),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

final class _SetRow extends StatelessWidget {
  const _SetRow({required this.number, required this.set});

  final int number;
  final SetLog set;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final String? detail = _setDetail(l10n, set);
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: ForgeSizes.minimumInteractiveDimension,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: ForgeSpacing.xxs),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SizedBox(
              width: 64,
              child: Text(
                l10n.fitnessSetNumber(number),
                style: theme.textTheme.bodyMedium,
              ),
            ),
            const SizedBox(width: ForgeSpacing.xs),
            Expanded(
              child: Text(
                detail ?? '—',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: detail == null
                      ? theme.colorScheme.onSurfaceVariant
                      : null,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Builds a plain, non-medical description of a set from the exact recorded
/// values (R-FIT-002, R-FIT-004). Returns null when the set has no measures.
String? _setDetail(AppLocalizations l10n, SetLog set) {
  final List<String> parts = <String>[];
  final int? reps = set.reps;
  if (reps != null) {
    parts.add(l10n.fitnessReps(reps));
  }
  final weight = set.weight;
  if (weight != null) {
    parts.add('${_formatValue(weight.enteredValue)} ${weight.enteredUnit}');
  }
  final distance = set.distance;
  if (distance != null) {
    parts.add('${_formatValue(distance.enteredValue)} ${distance.enteredUnit}');
  }
  final int? durationSec = set.durationSec;
  if (durationSec != null) {
    parts.add(l10n.fitnessSetDurationSec(durationSec));
  }
  return parts.isEmpty ? null : parts.join(' · ');
}

/// A [StateViewIntents] that runs a single primary action (retry).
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

String _formatValue(num value) {
  if (value is int || value == value.roundToDouble()) {
    return value.toInt().toString();
  }
  return value.toString();
}

String _formatDate(int utcMicros) {
  final DateTime dt = DateTime.fromMicrosecondsSinceEpoch(
    utcMicros,
    isUtc: true,
  );
  final String month = dt.month.toString().padLeft(2, '0');
  final String day = dt.day.toString().padLeft(2, '0');
  return '${dt.year}-$month-$day';
}

/// What the add-set dialog collected.
final class _SetDraft {
  const _SetDraft({required this.unit, this.reps, this.weight});

  final int? reps;
  final num? weight;
  final String unit;
}

/// Records one performed set.
///
/// Both fields are optional individually but not together: a set with neither
/// reps nor weight records nothing. Weight is optional on purpose — pull-ups and
/// press-ups have reps and no load, and forcing a number would mean inventing one.
final class _AddSetDialog extends StatefulWidget {
  const _AddSetDialog();

  @override
  State<_AddSetDialog> createState() => _AddSetDialogState();
}

class _AddSetDialogState extends State<_AddSetDialog> {
  final TextEditingController _reps = TextEditingController();
  final TextEditingController _weight = TextEditingController();
  String _unit = FitnessScreen.weightUnits.first;
  bool _invalid = false;

  @override
  void dispose() {
    _reps.dispose();
    _weight.dispose();
    super.dispose();
  }

  void _submit() {
    final int? reps = int.tryParse(_reps.text.trim());
    final num? weight = num.tryParse(_weight.text.trim());
    if (reps == null && weight == null) {
      setState(() => _invalid = true);
      return;
    }
    Navigator.of(
      context,
    ).pop(_SetDraft(reps: reps, weight: weight, unit: _unit));
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.fitnessAddSet),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          TextField(
            key: const Key('fitness-set-reps'),
            controller: _reps,
            autofocus: true,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: l10n.fitnessSetRepsLabel,
              errorText: _invalid ? l10n.fitnessSetEmpty : null,
            ),
          ),
          const SizedBox(height: ForgeSpacing.md),
          Row(
            children: <Widget>[
              Expanded(
                child: TextField(
                  key: const Key('fitness-set-weight'),
                  controller: _weight,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: InputDecoration(
                    labelText: l10n.fitnessSetWeightLabel,
                  ),
                  onSubmitted: (_) => _submit(),
                ),
              ),
              const SizedBox(width: ForgeSpacing.md),
              Expanded(
                child: DropdownButtonFormField<String>(
                  key: const Key('fitness-set-unit'),
                  initialValue: _unit,
                  decoration: InputDecoration(
                    labelText: l10n.fitnessWeightUnitLabel,
                  ),
                  items: <DropdownMenuItem<String>>[
                    for (final String unit in FitnessScreen.weightUnits)
                      DropdownMenuItem<String>(value: unit, child: Text(unit)),
                  ],
                  onChanged: (String? value) {
                    if (value != null) {
                      setState(() => _unit = value);
                    }
                  },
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
          key: const Key('fitness-set-save'),
          onPressed: _submit,
          child: Text(l10n.fitnessSave),
        ),
      ],
    );
  }
}
