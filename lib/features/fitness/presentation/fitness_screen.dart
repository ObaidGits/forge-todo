import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/navigation/forge_navigation_safety.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/components/section.dart';
import 'package:forge/core/ui/components/state_view.dart';
import 'package:forge/core/ui/forge_messenger.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/fitness/domain/body_measurement.dart';
import 'package:forge/features/fitness/domain/workout_session.dart';
import 'package:forge/features/fitness/domain/workout_template.dart';
import 'package:forge/features/fitness/presentation/fitness_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// The accessible, non-medical Fitness screen migrated to the Forge Foundry
/// composed anatomy (`UXR-SCR-008`, `UXR-SCR-009`; R-FIT-001, R-FIT-002,
/// R-FIT-004, R-FIT-005).
///
/// One calm screen renders, under a focus-managed heading, three composed
/// [Section]s: rank-ordered workout templates, recently logged workouts, and
/// body-weight measurements that preserve the exact value/unit a person
/// entered. Every record shown is the underlying factual record itself: no
/// health index, calorie estimate, or diagnostic interpretation is derived
/// (R-FIT-004, R-FIT-005). Create affordances map one-to-one onto the durable
/// command surface (create a template, log a workout, record a weight).
///
/// The populated-absent states (loading, command failure, capability
/// unavailable) fall back to the shared [StateView] so the screen is never a
/// bare spinner or error line (`UXR-SCR-009`, `UXR-STA-001`). Optional water
/// tracking is disabled by default and is intentionally omitted from this
/// screen (R-FIT-003). Content is reconstructed from the local generation, so
/// it is available offline (R-GEN-001).
///
/// Fitness has no navigation-rail tab; it is reached from the Settings hub and
/// resolves to the More destination.
final class FitnessScreen extends ConsumerWidget {
  const FitnessScreen({super.key});

  /// The mass units offered when recording a body-weight measurement. The
  /// entered unit is preserved verbatim (R-FIT-002).
  static const List<String> weightUnits = <String>['kg', 'lb', 'st', 'g'];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;

    ref.listen<FitnessFeedback>(fitnessActionsProvider, (
      _,
      FitnessFeedback next,
    ) {
      if (next is FitnessFeedbackError) {
        // Blocking: a failure must not auto-dismiss while being read.
        showForgeMessage(
          context,
          l10n.errorUnexpected,
          tier: ForgeMessageTier.blocking,
        );
        ref.read(fitnessActionsProvider.notifier).dismiss();
      }
    });

    if (!ref.watch(fitnessConfiguredProvider)) {
      // An honest capability-unavailable state (`UXR-STA-001`,
      // `UXR-STA-004`), never a bare empty screen.
      return StateView(
        autofocus: false,
        state: StateViewState(
          kind: StateViewKind.permission,
          title: l10n.fitnessTitle,
          explanation: l10n.fitnessUnavailable,
        ),
        intents: const _InertStateIntents(),
      );
    }

    final AsyncValue<FitnessOverview> overview = ref.watch(
      fitnessOverviewProvider,
    );
    return overview.when(
      loading: () => StateView(
        autofocus: false,
        state: StateViewState(
          kind: StateViewKind.loading,
          title: l10n.fitnessTitle,
          explanation: l10n.fitnessLoading,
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
          () => ref.read(fitnessOverviewProvider.notifier).reload(),
        ),
      ),
      data: (FitnessOverview data) => _OverviewView(overview: data),
    );
  }
}

final class _OverviewView extends ConsumerWidget {
  const _OverviewView({required this.overview});

  final FitnessOverview overview;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final bool canCreate = ref.watch(fitnessDefaultAreaProvider) != null;

    return FocusTraversalGroup(
      child: Semantics(
        label: l10n.fitnessListLabel,
        child: ListView(
          restorationId: 'content-fitness',
          padding: const EdgeInsets.symmetric(vertical: ForgeSpacing.sm),
          children: <Widget>[
            // Opening the route moves focus to its heading before its content
            // (`UXR-A11Y-003`).
            Padding(
              padding: const EdgeInsets.fromLTRB(
                ForgeSpacing.md,
                ForgeSpacing.sm,
                ForgeSpacing.md,
                ForgeSpacing.xs,
              ),
              child: ForgeHeadingFocus(
                debugLabel: 'fitness-heading',
                child: Text(
                  l10n.fitnessTitle,
                  style: theme.textTheme.titleLarge,
                ),
              ),
            ),
            _FitnessSection(
              title: l10n.fitnessSectionTemplates,
              count: overview.templates.length,
              actionLabel: l10n.fitnessNewTemplate,
              onAction: canCreate
                  ? () => unawaited(_createTemplate(context, ref))
                  : null,
              emptyLabel: l10n.fitnessTemplatesEmpty,
              isEmpty: overview.templates.isEmpty,
              children: <Widget>[
                for (final WorkoutTemplate template in overview.templates)
                  _TemplateTile(
                    key: ValueKey<String>(
                      'fitness-template-${template.id.value}',
                    ),
                    template: template,
                  ),
              ],
            ),
            const Divider(),
            _FitnessSection(
              title: l10n.fitnessSectionSessions,
              count: overview.sessions.length,
              actionLabel: l10n.fitnessLogWorkout,
              onAction: canCreate
                  ? () => unawaited(_logWorkout(context, ref))
                  : null,
              emptyLabel: l10n.fitnessSessionsEmpty,
              isEmpty: overview.sessions.isEmpty,
              children: <Widget>[
                for (final WorkoutSession session in overview.sessions)
                  _SessionTile(
                    key: ValueKey<String>(
                      'fitness-session-${session.id.value}',
                    ),
                    session: session,
                  ),
              ],
            ),
            const Divider(),
            _FitnessSection(
              title: l10n.fitnessSectionBodyWeight,
              count: overview.measurements.length,
              actionLabel: l10n.fitnessRecordWeight,
              onAction: canCreate
                  ? () => unawaited(_recordWeight(context, ref))
                  : null,
              emptyLabel: l10n.fitnessBodyWeightEmpty,
              isEmpty: overview.measurements.isEmpty,
              children: <Widget>[
                for (final BodyMeasurement measurement in overview.measurements)
                  _MeasurementTile(
                    key: ValueKey<String>(
                      'fitness-weight-${measurement.id.value}',
                    ),
                    measurement: measurement,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _createTemplate(BuildContext context, WidgetRef ref) async {
    final LifeAreaId? area = ref.read(fitnessDefaultAreaProvider);
    if (area == null) {
      return;
    }
    final AppLocalizations l10n = context.l10n;
    final String? title = await showDialog<String>(
      context: context,
      builder: (BuildContext context) => _TextPromptDialog(
        title: l10n.fitnessCreateTemplateTitle,
        fieldLabel: l10n.fitnessTemplateTitleLabel,
        fieldHint: l10n.fitnessTemplateTitleHint,
        confirmLabel: l10n.fitnessCreate,
      ),
    );
    if (title == null || title.trim().isEmpty) {
      return;
    }
    await ref
        .read(fitnessActionsProvider.notifier)
        .createTemplate(title: title.trim(), lifeAreaId: area);
  }

  Future<void> _logWorkout(BuildContext context, WidgetRef ref) async {
    final LifeAreaId? area = ref.read(fitnessDefaultAreaProvider);
    if (area == null) {
      return;
    }
    final AppLocalizations l10n = context.l10n;
    final String? title = await showDialog<String>(
      context: context,
      builder: (BuildContext context) => _TextPromptDialog(
        title: l10n.fitnessLogWorkoutTitle,
        fieldLabel: l10n.fitnessWorkoutTitleLabel,
        fieldHint: l10n.fitnessWorkoutTitleHint,
        confirmLabel: l10n.fitnessLogWorkout,
      ),
    );
    if (title == null || title.trim().isEmpty) {
      return;
    }
    await ref
        .read(fitnessActionsProvider.notifier)
        .logSession(title: title.trim(), lifeAreaId: area);
  }

  Future<void> _recordWeight(BuildContext context, WidgetRef ref) async {
    final LifeAreaId? area = ref.read(fitnessDefaultAreaProvider);
    if (area == null) {
      return;
    }
    final _WeightResult? result = await showDialog<_WeightResult>(
      context: context,
      builder: (BuildContext context) => const _RecordWeightDialog(),
    );
    if (result == null) {
      return;
    }
    await ref
        .read(fitnessActionsProvider.notifier)
        .recordBodyWeight(
          value: result.value,
          unit: result.unit,
          lifeAreaId: area,
          // Midday UTC for the chosen day, so a date entered in any timezone
          // lands on that calendar day rather than slipping either side of
          // midnight.
          measuredAtUtc: DateTime.utc(
            result.measuredAt.year,
            result.measuredAt.month,
            result.measuredAt.day,
            12,
          ).millisecondsSinceEpoch,
        );
  }
}

/// A titled [Section] with an optional single create action and an accessible
/// empty state, followed by its rows. Wraps the shared [Section] component so
/// the fitness screen consumes the composed anatomy (`UXR-CMP-001`) rather than
/// a bespoke section layout.
final class _FitnessSection extends StatelessWidget {
  const _FitnessSection({
    required this.title,
    required this.count,
    required this.actionLabel,
    required this.onAction,
    required this.emptyLabel,
    required this.isEmpty,
    required this.children,
  });

  final String title;
  final int count;
  final String actionLabel;
  final VoidCallback? onAction;
  final String emptyLabel;
  final bool isEmpty;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        ForgeSpacing.md,
        ForgeSpacing.xs,
        ForgeSpacing.md,
        ForgeSpacing.xs,
      ),
      child: Section(
        state: SectionViewState(
          title: title,
          kind: isEmpty ? SectionKind.empty : SectionKind.normal,
          count: isEmpty ? null : count,
          // The create action is only offered when the durable command surface
          // is reachable (a default Life Area exists).
          actionLabel: onAction == null ? null : actionLabel,
          emptyLabel: emptyLabel,
        ),
        intents: _SectionActionIntents(onAction),
        child: isEmpty
            ? null
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              ),
      ),
    );
  }
}

final class _TemplateTile extends StatelessWidget {
  const _TemplateTile({required this.template, super.key});

  final WorkoutTemplate template;

  @override
  Widget build(BuildContext context) {
    return _RowCard(
      title: template.title,
      subtitle: null,
      // Opens the plan. Previously the tile did nothing, which is what made a
      // template look like it had no purpose.
      onTap: () =>
          unawaited(context.push('/fitness/template/\${template.id.value}')),
    );
  }
}

final class _SessionTile extends StatelessWidget {
  const _SessionTile({required this.session, super.key});

  final WorkoutSession session;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    return _RowCard(
      title: session.title,
      subtitle: l10n.fitnessLoggedOn(_formatDate(session.startedAtUtc)),
      // Opens the workout. The detail screen at /fitness/<id> existed and was
      // routed, but nothing navigated to it — tapping a recent workout did
      // nothing at all, so the sets a user had logged were unreadable.
      onTap: () => unawaited(context.push('/fitness/${session.id.value}')),
    );
  }
}

final class _MeasurementTile extends StatelessWidget {
  const _MeasurementTile({required this.measurement, super.key});

  final BodyMeasurement measurement;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    // The entered value and unit are shown exactly as recorded (R-FIT-002).
    final String value =
        '${_formatValue(measurement.value.enteredValue)} '
        '${measurement.value.enteredUnit}';
    return _RowCard(
      title: value,
      subtitle: l10n.fitnessMeasuredOn(_formatDate(measurement.measuredAtUtc)),
    );
  }
}

/// A shared accessible row: a card wrapping a list tile that meets the minimum
/// touch-target height. The text carries the meaning, never colour alone
/// (NFR-A11Y-001, NFR-A11Y-003).
final class _RowCard extends StatelessWidget {
  const _RowCard({required this.title, required this.subtitle, this.onTap});

  final String title;
  final String? subtitle;

  /// Null leaves the row inert and hides the chevron, so a row only looks
  /// tappable when it actually goes somewhere.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: ForgeSpacing.xs,
        vertical: ForgeSpacing.xxs,
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: ForgeSizes.readableContentMaxWidth,
          minHeight: ForgeSizes.minimumInteractiveDimension,
        ),
        child: Card(
          margin: EdgeInsets.zero,
          child: ListTile(
            title: Text(title),
            subtitle: subtitle == null ? null : Text(subtitle!),
            onTap: onTap,
            trailing: onTap == null
                ? null
                : const Icon(Icons.chevron_right, size: 20),
          ),
        ),
      ),
    );
  }
}

/// What the record-weight dialog collected: the value, its unit, and the day it
/// was measured.
final class _WeightResult {
  const _WeightResult({
    required this.value,
    required this.unit,
    required this.measuredAt,
  });

  final num value;
  final String unit;

  /// When the weigh-in happened. Carried explicitly so a day that was missed can
  /// still be entered — catching up is the main reason a weight log survives.
  final DateTime measuredAt;
}

final class _TextPromptDialog extends StatefulWidget {
  const _TextPromptDialog({
    required this.title,
    required this.fieldLabel,
    required this.fieldHint,
    required this.confirmLabel,
  });

  final String title;
  final String fieldLabel;
  final String fieldHint;
  final String confirmLabel;

  @override
  State<_TextPromptDialog> createState() => _TextPromptDialogState();
}

class _TextPromptDialogState extends State<_TextPromptDialog> {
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
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: InputDecoration(
          labelText: widget.fieldLabel,
          hintText: widget.fieldHint,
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
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}

/// A small stateful dialog capturing a body-weight value and its unit. The
/// entered value/unit pair is preserved verbatim by the command service
/// (R-FIT-002).
final class _RecordWeightDialog extends StatefulWidget {
  const _RecordWeightDialog();

  @override
  State<_RecordWeightDialog> createState() => _RecordWeightDialogState();
}

class _RecordWeightDialogState extends State<_RecordWeightDialog> {
  final TextEditingController _controller = TextEditingController();
  String _unit = FitnessScreen.weightUnits.first;
  bool _invalid = false;
  DateTime _measuredAt = DateTime.now();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final num? value = num.tryParse(_controller.text.trim());
    if (value == null || value < 0) {
      setState(() => _invalid = true);
      return;
    }
    Navigator.of(
      context,
    ).pop(_WeightResult(value: value, unit: _unit, measuredAt: _measuredAt));
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.fitnessRecordWeightTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          TextField(
            controller: _controller,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: l10n.fitnessWeightValueLabel,
              hintText: l10n.fitnessWeightValueHint,
              errorText: _invalid ? l10n.fitnessWeightInvalid : null,
            ),
            onSubmitted: (_) => _submit(),
          ),
          const SizedBox(height: ForgeSpacing.md),
          // A future weigh-in cannot have happened, so tomorrow is not offerable.
          // The lower bound is generous rather than judgemental about how far back
          // someone may be backfilling.
          ListTile(
            key: const Key('fitness-weight-date'),
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.event_outlined),
            title: Text(l10n.fitnessWeightDateLabel),
            subtitle: Text(_formatDate(_measuredAt.millisecondsSinceEpoch)),
            onTap: () async {
              final DateTime now = DateTime.now();
              final DateTime? picked = await showDatePicker(
                context: context,
                initialDate: _measuredAt,
                firstDate: DateTime(now.year - 10),
                lastDate: now,
              );
              if (picked != null) {
                setState(() => _measuredAt = picked);
              }
            },
          ),
          const SizedBox(height: ForgeSpacing.md),
          DropdownButtonFormField<String>(
            initialValue: _unit,
            decoration: InputDecoration(labelText: l10n.fitnessWeightUnitLabel),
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
        ],
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.dialogCancel),
        ),
        FilledButton(onPressed: _submit, child: Text(l10n.fitnessSave)),
      ],
    );
  }
}

/// A [SectionIntents] that runs a single heading action. Collapse and retry are
/// inert: the fitness sections are always expanded and load with the overview,
/// so there is no per-section retry.
final class _SectionActionIntents implements SectionIntents {
  const _SectionActionIntents(this.onAction);

  final VoidCallback? onAction;

  @override
  void actionInvoked() => onAction?.call();

  @override
  void collapseToggled() {}

  @override
  void retryRequested() {}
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

/// Formats a numeric value without trailing decimals for whole numbers, so a
/// recorded `80` shows as `80` and `80.5` shows as `80.5` (R-FIT-002 preserves
/// the entered value; this only trims a redundant `.0`).
String _formatValue(num value) {
  if (value is int || value == value.roundToDouble()) {
    return value.toInt().toString();
  }
  return value.toString();
}

/// Formats a UTC-micros instant as a plain `YYYY-MM-DD` date. No medical or
/// derived interpretation is attached (R-FIT-004, R-FIT-005).
String _formatDate(int utcMicros) {
  final DateTime dt = DateTime.fromMicrosecondsSinceEpoch(
    utcMicros,
    isUtc: true,
  );
  final String month = dt.month.toString().padLeft(2, '0');
  final String day = dt.day.toString().padLeft(2, '0');
  return '${dt.year}-$month-$day';
}
