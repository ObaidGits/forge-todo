/// The shared `RecurrenceEditor` component (`UXR-CMP-001`, `UXR-CMP-003`,
/// `UXR-CMP-004`, `UXR-CMP-005`).
///
/// `RecurrenceEditor` edits a recurrence rule (frequency, interval,
/// weekdays/day-of-month, end, timezone) and shows a plain-language summary and
/// an occurrence-impact preview before commit. It is presentation-only: it
/// receives an immutable [RecurrenceEditorViewState] and emits typed
/// [RecurrenceEditorIntents], and it never touches database tables, network
/// adapters, secure storage, or platform plugins (`UXR-CMP-001`).
///
/// Behavior contract (design "Shared component contracts" table):
///  * States draft, valid, invalid, and impact choice are all supported; the
///    invalid state pairs an icon with a text message and the field shape,
///    never color alone (`UXR-CMP-004`).
///  * Controls are presented in logical form order.
///  * A plain-language summary and the occurrence impact are shown **before**
///    commit; the impact-choice state offers the edit-scope choice (this vs
///    future occurrences) before applying a change.
library;

import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_tokens.dart';

/// Recurrence frequency.
enum RecurrenceFrequency {
  /// Repeat every N days.
  daily,

  /// Repeat every N weeks on selected weekdays.
  weekly,

  /// Repeat every N months on a day-of-month.
  monthly,

  /// Repeat every N years.
  yearly,
}

/// How the recurrence ends.
enum RecurrenceEndMode {
  /// Repeats indefinitely.
  never,

  /// Ends on a specific date.
  onDate,

  /// Ends after a number of occurrences.
  afterCount,
}

/// The mutually-exclusive states a [RecurrenceEditor] can present.
enum RecurrenceEditorKind {
  /// The rule is being edited and not yet valid/committed.
  draft,

  /// The rule is valid and ready to commit.
  valid,

  /// The rule is invalid.
  invalid,

  /// A change to an existing series needs an edit-scope choice before commit.
  impactChoice,
}

/// The edit-scope choice offered in the impact-choice state.
enum RecurrenceEditScope {
  /// Apply only to this occurrence.
  thisOccurrence,

  /// Apply to this and all future occurrences.
  thisAndFuture,

  /// Apply to the whole series.
  allOccurrences,
}

/// The already-localized static control labels for a [RecurrenceEditor].
///
/// The component is presentation-only and never resolves localization itself;
/// callers supply these strings from their `AppLocalizations`. English defaults
/// keep the component gallery and component-level tests stable while feature
/// surfaces pass localized values (`UXR-LOC-001`, `UXR-LOC-002`).
@immutable
final class RecurrenceEditorLabels {
  const RecurrenceEditorLabels({
    this.semanticsLabel = 'Recurrence',
    this.repeatsLabel = 'Repeats',
    this.dailyLabel = 'Daily',
    this.weeklyLabel = 'Weekly',
    this.monthlyLabel = 'Monthly',
    this.yearlyLabel = 'Yearly',
    this.everyLabel = 'Every',
    this.onDaysLabel = 'On days',
    this.dayOfMonthLabel = 'Day of month',
    this.endsLabel = 'Ends',
    this.endNeverLabel = 'Never',
    this.endOnDateLabel = 'On date',
    this.endAfterLabel = 'After',
    this.endDateLabel = 'End date',
    this.endDatePickLabel = 'Choose end date',
    this.endCountLabel = 'Occurrences',
    this.decreaseTooltip = 'Decrease',
    this.increaseTooltip = 'Increase',
    this.nextOccurrencesLabel = 'Next occurrences',
    this.editScopeThisLabel = 'This event',
    this.editScopeThisAndFutureLabel = 'This and following',
    this.editScopeAllLabel = 'All events',
    this.saveLabel = 'Save recurrence',
    this.weekdayLabels = const <String>[
      'Mon',
      'Tue',
      'Wed',
      'Thu',
      'Fri',
      'Sat',
      'Sun',
    ],
  });

  /// Accessible container label for the whole editor.
  final String semanticsLabel;

  /// Label for the frequency dropdown.
  final String repeatsLabel;

  /// Frequency option labels.
  final String dailyLabel;
  final String weeklyLabel;
  final String monthlyLabel;
  final String yearlyLabel;

  /// Label for the interval stepper.
  final String everyLabel;

  /// Label for the weekday picker (weekly frequency).
  final String onDaysLabel;

  /// Label for the day-of-month stepper (monthly frequency).
  final String dayOfMonthLabel;

  /// Label for the end-mode selector.
  final String endsLabel;

  /// End-mode option labels.
  final String endNeverLabel;
  final String endOnDateLabel;
  final String endAfterLabel;

  /// Label for the end-date value shown when [RecurrenceEndMode.onDate] is
  /// selected.
  final String endDateLabel;

  /// Label of the affordance that opens the end-date picker.
  final String endDatePickLabel;

  /// Label for the occurrence-count stepper shown when
  /// [RecurrenceEndMode.afterCount] is selected.
  final String endCountLabel;

  /// Stepper affordance tooltips.
  final String decreaseTooltip;
  final String increaseTooltip;

  /// Heading for the occurrence-impact preview.
  final String nextOccurrencesLabel;

  /// Edit-scope choice labels shown in the impact-choice state.
  final String editScopeThisLabel;
  final String editScopeThisAndFutureLabel;
  final String editScopeAllLabel;

  /// Commit button label.
  final String saveLabel;

  /// Monday-first short weekday labels (length 7).
  final List<String> weekdayLabels;
}

/// Immutable view state for a [RecurrenceEditor] (`UXR-CMP-001`).
@immutable
final class RecurrenceEditorViewState {
  const RecurrenceEditorViewState({
    required this.frequency,
    required this.interval,
    required this.summary,
    this.kind = RecurrenceEditorKind.draft,
    this.weekdays = const <int>{},
    this.monthDay,
    this.endMode = RecurrenceEndMode.never,
    this.endLabel,
    this.endDateIso,
    this.endCount,
    this.timezoneLabel,
    this.previewOccurrences = const <String>[],
    this.impactMessage,
    this.errorMessage,
    this.labels = const RecurrenceEditorLabels(),
  });

  /// The selected frequency.
  final RecurrenceFrequency frequency;

  /// The repeat interval (every N units); always ≥ 1.
  final int interval;

  /// The already-localized plain-language summary shown before commit.
  final String summary;

  /// Which state is being presented.
  final RecurrenceEditorKind kind;

  /// The selected ISO weekdays (Mon=1..Sun=7) for weekly frequency.
  final Set<int> weekdays;

  /// The selected day-of-month for monthly frequency.
  final int? monthDay;

  /// How the recurrence ends.
  final RecurrenceEndMode endMode;

  /// Already-localized end description (e.g. "until 2025-12-31" or "10 times").
  final String? endLabel;

  /// The chosen end date as `YYYY-MM-DD` when [endMode] is
  /// [RecurrenceEndMode.onDate], or null when none has been chosen yet.
  ///
  /// The editor previously exposed the "On date" option with nowhere to put the
  /// date, so callers had to discard the choice — the option looked available
  /// and silently behaved as "never".
  final String? endDateIso;

  /// The chosen occurrence count when [endMode] is
  /// [RecurrenceEndMode.afterCount]. Null falls back to the caller's default.
  final int? endCount;

  /// Already-localized timezone label the rule is anchored to.
  final String? timezoneLabel;

  /// Already-localized next occurrences shown as an impact preview.
  final List<String> previewOccurrences;

  /// Already-localized occurrence-impact message for the impact-choice state.
  final String? impactMessage;

  /// Already-localized invalid message.
  final String? errorMessage;

  /// The already-localized static control labels for the editor. Defaults to
  /// English so gallery/tests that render the component directly stay stable;
  /// feature callers pass localized values (`UXR-LOC-001`, `UXR-LOC-002`).
  final RecurrenceEditorLabels labels;

  /// Whether the rule is valid enough to commit.
  bool get canCommit =>
      kind == RecurrenceEditorKind.valid ||
      kind == RecurrenceEditorKind.impactChoice;
}

/// Typed intents a [RecurrenceEditor] emits (`UXR-CMP-001`).
abstract interface class RecurrenceEditorIntents {
  /// The user changed the frequency.
  void frequencyChanged(RecurrenceFrequency frequency);

  /// The user changed the interval.
  void intervalChanged(int interval);

  /// The user toggled a weekday (Mon=1..Sun=7).
  void weekdayToggled(int weekday);

  /// The user changed the day-of-month.
  void monthDayChanged(int day);

  /// The user changed how the recurrence ends.
  void endModeChanged(RecurrenceEndMode mode);

  /// The user chose the inclusive end date (`YYYY-MM-DD`) for
  /// [RecurrenceEndMode.onDate].
  void endDateChanged(String isoDate);

  /// The user changed the occurrence count for
  /// [RecurrenceEndMode.afterCount].
  void endCountChanged(int count);

  /// The user made the edit-scope choice in the impact-choice state.
  void editScopeChosen(RecurrenceEditScope scope);

  /// The user asked to commit the rule.
  void commitRequested();
}

/// The shared recurrence editor. See the library doc comment for the contract.
final class RecurrenceEditor extends StatelessWidget {
  const RecurrenceEditor({
    required this.state,
    required this.intents,
    super.key,
  });

  /// The immutable state to render.
  final RecurrenceEditorViewState state;

  /// Sink for typed intents.
  final RecurrenceEditorIntents intents;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final ForgeSemanticColors semantic = theme
        .extension<ForgeSemanticColors>()!;
    final bool highContrast = MediaQuery.highContrastOf(context);
    final bool invalid = state.kind == RecurrenceEditorKind.invalid;
    final bool impact = state.kind == RecurrenceEditorKind.impactChoice;
    final RecurrenceEditorLabels labels = state.labels;

    // Controls in logical form order: frequency → interval → (weekday/day) →
    // end → timezone → summary → preview → impact choice → commit.
    return Semantics(
      container: true,
      label: labels.semanticsLabel,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          _label(theme, labels.repeatsLabel),
          DropdownButton<RecurrenceFrequency>(
            value: state.frequency,
            onChanged: (RecurrenceFrequency? f) {
              if (f != null) {
                intents.frequencyChanged(f);
              }
            },
            items: <DropdownMenuItem<RecurrenceFrequency>>[
              DropdownMenuItem<RecurrenceFrequency>(
                value: RecurrenceFrequency.daily,
                child: Text(labels.dailyLabel),
              ),
              DropdownMenuItem<RecurrenceFrequency>(
                value: RecurrenceFrequency.weekly,
                child: Text(labels.weeklyLabel),
              ),
              DropdownMenuItem<RecurrenceFrequency>(
                value: RecurrenceFrequency.monthly,
                child: Text(labels.monthlyLabel),
              ),
              DropdownMenuItem<RecurrenceFrequency>(
                value: RecurrenceFrequency.yearly,
                child: Text(labels.yearlyLabel),
              ),
            ],
          ),
          const SizedBox(height: ForgeSpacing.sm),
          _label(theme, labels.everyLabel),
          _IntervalStepper(
            interval: state.interval,
            onChanged: intents.intervalChanged,
            decreaseTooltip: labels.decreaseTooltip,
            increaseTooltip: labels.increaseTooltip,
          ),
          if (state.frequency == RecurrenceFrequency.weekly) ...<Widget>[
            const SizedBox(height: ForgeSpacing.sm),
            _label(theme, labels.onDaysLabel),
            _WeekdayPicker(
              selected: state.weekdays,
              onToggle: intents.weekdayToggled,
              weekdayLabels: labels.weekdayLabels,
            ),
          ],
          if (state.frequency == RecurrenceFrequency.monthly) ...<Widget>[
            const SizedBox(height: ForgeSpacing.sm),
            _label(theme, labels.dayOfMonthLabel),
            _IntervalStepper(
              interval: state.monthDay ?? 1,
              min: 1,
              max: 31,
              onChanged: intents.monthDayChanged,
              decreaseTooltip: labels.decreaseTooltip,
              increaseTooltip: labels.increaseTooltip,
            ),
          ],
          const SizedBox(height: ForgeSpacing.sm),
          _label(theme, labels.endsLabel),
          SegmentedButton<RecurrenceEndMode>(
            segments: <ButtonSegment<RecurrenceEndMode>>[
              ButtonSegment<RecurrenceEndMode>(
                value: RecurrenceEndMode.never,
                label: Text(labels.endNeverLabel),
              ),
              ButtonSegment<RecurrenceEndMode>(
                value: RecurrenceEndMode.onDate,
                label: Text(labels.endOnDateLabel),
              ),
              ButtonSegment<RecurrenceEndMode>(
                value: RecurrenceEndMode.afterCount,
                label: Text(labels.endAfterLabel),
              ),
            ],
            selected: <RecurrenceEndMode>{state.endMode},
            onSelectionChanged: (Set<RecurrenceEndMode> value) =>
                intents.endModeChanged(value.first),
          ),
          // The selected end mode now carries its value. Each mode reveals only
          // its own control, so the form never shows a bound the rule will not
          // actually apply.
          if (state.endMode == RecurrenceEndMode.onDate) ...<Widget>[
            const SizedBox(height: ForgeSpacing.sm),
            _label(theme, labels.endDateLabel),
            _EndDateField(
              isoDate: state.endDateIso,
              pickLabel: labels.endDatePickLabel,
              onChanged: intents.endDateChanged,
            ),
          ],
          if (state.endMode == RecurrenceEndMode.afterCount) ...<Widget>[
            const SizedBox(height: ForgeSpacing.sm),
            _label(theme, labels.endCountLabel),
            _IntervalStepper(
              interval: state.endCount ?? 1,
              min: 1,
              onChanged: intents.endCountChanged,
              decreaseTooltip: labels.decreaseTooltip,
              increaseTooltip: labels.increaseTooltip,
            ),
          ],
          if (state.endLabel != null && state.endLabel!.isNotEmpty) ...<Widget>[
            const SizedBox(height: ForgeSpacing.xxs),
            Text(state.endLabel!, style: theme.textTheme.bodySmall),
          ],
          if (state.timezoneLabel != null &&
              state.timezoneLabel!.isNotEmpty) ...<Widget>[
            const SizedBox(height: ForgeSpacing.sm),
            Row(
              children: <Widget>[
                const ExcludeSemantics(
                  child: Icon(Icons.public_outlined, size: 18),
                ),
                const SizedBox(width: ForgeSpacing.xs),
                Text(state.timezoneLabel!, style: theme.textTheme.bodySmall),
              ],
            ),
          ],
          const SizedBox(height: ForgeSpacing.md),
          // Plain-language summary before commit.
          _SummaryCard(summary: state.summary),
          if (state.previewOccurrences.isNotEmpty) ...<Widget>[
            const SizedBox(height: ForgeSpacing.sm),
            _OccurrencePreview(
              occurrences: state.previewOccurrences,
              heading: labels.nextOccurrencesLabel,
            ),
          ],
          if (invalid && state.errorMessage != null) ...<Widget>[
            const SizedBox(height: ForgeSpacing.sm),
            _EditorMessage(
              icon: Icons.error_outline,
              message: state.errorMessage!,
              foreground: colors.onErrorContainer,
              background: colors.errorContainer,
              highContrast: highContrast,
            ),
          ],
          if (impact && state.impactMessage != null) ...<Widget>[
            const SizedBox(height: ForgeSpacing.sm),
            _EditorMessage(
              icon: Icons.info_outline,
              message: state.impactMessage!,
              foreground: semantic.onInfoContainer,
              background: semantic.infoContainer,
              highContrast: highContrast,
            ),
            const SizedBox(height: ForgeSpacing.sm),
            _EditScopeChoice(
              onChosen: intents.editScopeChosen,
              thisLabel: labels.editScopeThisLabel,
              thisAndFutureLabel: labels.editScopeThisAndFutureLabel,
              allLabel: labels.editScopeAllLabel,
            ),
          ],
          const SizedBox(height: ForgeSpacing.md),
          FilledButton(
            onPressed: state.canCommit ? intents.commitRequested : null,
            child: Text(labels.saveLabel),
          ),
        ],
      ),
    );
  }

  Widget _label(ThemeData theme, String text) => Padding(
    padding: const EdgeInsets.only(bottom: ForgeSpacing.xxs),
    child: Text(text, style: theme.textTheme.labelLarge),
  );
}

class _IntervalStepper extends StatelessWidget {
  const _IntervalStepper({
    required this.interval,
    required this.onChanged,
    required this.decreaseTooltip,
    required this.increaseTooltip,
    this.min = 1,
    this.max = 999,
  });

  final int interval;
  final ValueChanged<int> onChanged;
  final String decreaseTooltip;
  final String increaseTooltip;
  final int min;
  final int max;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        IconButton(
          icon: const Icon(Icons.remove),
          tooltip: decreaseTooltip,
          onPressed: interval > min ? () => onChanged(interval - 1) : null,
        ),
        Semantics(
          value: '$interval',
          child: Text(
            '$interval',
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        IconButton(
          icon: const Icon(Icons.add),
          tooltip: increaseTooltip,
          onPressed: interval < max ? () => onChanged(interval + 1) : null,
        ),
      ],
    );
  }
}

class _WeekdayPicker extends StatelessWidget {
  const _WeekdayPicker({
    required this.selected,
    required this.onToggle,
    required this.weekdayLabels,
  });

  final Set<int> selected;
  final ValueChanged<int> onToggle;
  final List<String> weekdayLabels;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: ForgeSpacing.xs,
      children: <Widget>[
        for (int weekday = 1; weekday <= 7; weekday++)
          FilterChip(
            label: Text(weekdayLabels[weekday - 1]),
            selected: selected.contains(weekday),
            onSelected: (_) => onToggle(weekday),
          ),
      ],
    );
  }
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({required this.summary});

  final String summary;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(ForgeRadii.card),
      ),
      child: Padding(
        padding: const EdgeInsets.all(ForgeSpacing.md),
        child: Row(
          children: <Widget>[
            const ExcludeSemantics(child: Icon(Icons.repeat)),
            const SizedBox(width: ForgeSpacing.sm),
            Expanded(child: Text(summary, style: theme.textTheme.bodyMedium)),
          ],
        ),
      ),
    );
  }
}

class _OccurrencePreview extends StatelessWidget {
  const _OccurrencePreview({required this.occurrences, required this.heading});

  final List<String> occurrences;
  final String heading;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Semantics(
      container: true,
      label: heading,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(heading, style: theme.textTheme.labelMedium),
          const SizedBox(height: ForgeSpacing.xxs),
          for (final String occ in occurrences)
            Padding(
              padding: const EdgeInsets.only(bottom: ForgeSpacing.xxs),
              child: Row(
                children: <Widget>[
                  const ExcludeSemantics(
                    child: Icon(Icons.event_available_outlined, size: 16),
                  ),
                  const SizedBox(width: ForgeSpacing.xs),
                  Text(occ, style: theme.textTheme.bodySmall),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _EditScopeChoice extends StatelessWidget {
  const _EditScopeChoice({
    required this.onChosen,
    required this.thisLabel,
    required this.thisAndFutureLabel,
    required this.allLabel,
  });

  final ValueChanged<RecurrenceEditScope> onChosen;
  final String thisLabel;
  final String thisAndFutureLabel;
  final String allLabel;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: ForgeSpacing.xs,
      children: <Widget>[
        OutlinedButton(
          onPressed: () => onChosen(RecurrenceEditScope.thisOccurrence),
          child: Text(thisLabel),
        ),
        OutlinedButton(
          onPressed: () => onChosen(RecurrenceEditScope.thisAndFuture),
          child: Text(thisAndFutureLabel),
        ),
        OutlinedButton(
          onPressed: () => onChosen(RecurrenceEditScope.allOccurrences),
          child: Text(allLabel),
        ),
      ],
    );
  }
}

class _EditorMessage extends StatelessWidget {
  const _EditorMessage({
    required this.icon,
    required this.message,
    required this.foreground,
    required this.background,
    required this.highContrast,
  });

  final IconData icon;
  final String message;
  final Color foreground;
  final Color background;
  final bool highContrast;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ForgeHighContrastOutline? outline = highContrast
        ? ForgeHighContrastOutline.of(theme.colorScheme)
        : null;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(ForgeNoticeTokens.radius),
        border: outline == null
            ? null
            : Border.all(color: outline.color, width: outline.width),
      ),
      child: Padding(
        padding: const EdgeInsets.all(ForgeSpacing.sm),
        child: Row(
          children: <Widget>[
            ExcludeSemantics(child: Icon(icon, color: foreground)),
            const SizedBox(width: ForgeSpacing.sm),
            Expanded(
              child: Text(
                message,
                style: theme.textTheme.bodyMedium?.copyWith(color: foreground),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The inclusive end-date value for [RecurrenceEndMode.onDate].
///
/// Presents the chosen date as text with a single affordance that opens the
/// platform date picker. It deliberately does **not** ask the user to type an ISO
/// string: a free-text date field puts the burden of a machine format on the
/// person, and a typo either blocks the save or is silently dropped.
final class _EndDateField extends StatelessWidget {
  const _EndDateField({
    required this.isoDate,
    required this.pickLabel,
    required this.onChanged,
  });

  /// The currently chosen date as `YYYY-MM-DD`, or null when unset.
  final String? isoDate;

  /// Already-localized label for the picker affordance.
  final String pickLabel;

  final void Function(String isoDate) onChanged;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final String? current = isoDate;
    return Row(
      children: <Widget>[
        Expanded(
          child: Text(
            current ?? pickLabel,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: current == null
                  ? theme.colorScheme.onSurfaceVariant
                  : theme.colorScheme.onSurface,
            ),
          ),
        ),
        IconButton(
          tooltip: pickLabel,
          icon: const Icon(Icons.event_outlined),
          constraints: const BoxConstraints(
            minWidth: ForgeSizes.minimumInteractiveDimension,
            minHeight: ForgeSizes.minimumInteractiveDimension,
          ),
          onPressed: () => _pick(context, current),
        ),
      ],
    );
  }

  Future<void> _pick(BuildContext context, String? current) async {
    final DateTime now = DateTime.now();
    final DateTime initial = _parse(current) ?? now;
    final DateTime? chosen = await showDatePicker(
      context: context,
      initialDate: initial,
      // A recurrence can only end at or after the day it is being set up, and a
      // decade of headroom covers any realistic series.
      firstDate: DateTime(now.year - 1),
      lastDate: DateTime(now.year + 10),
      helpText: pickLabel,
    );
    if (chosen == null) {
      return;
    }
    final String iso =
        '${chosen.year.toString().padLeft(4, '0')}-'
        '${chosen.month.toString().padLeft(2, '0')}-'
        '${chosen.day.toString().padLeft(2, '0')}';
    onChanged(iso);
  }

  static DateTime? _parse(String? iso) {
    if (iso == null || iso.isEmpty) {
      return null;
    }
    return DateTime.tryParse(iso);
  }
}
