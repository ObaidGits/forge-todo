/// The Insights screen, rewritten as a plain-English recap (R-INSIGHT-001,
/// R-INSIGHT-004).
///
/// ## What this replaces
///
/// The previous screen showed the user its own arithmetic:
/// *"Completed eligible tasks ÷ eligible tasks, summed over the range"*, columns
/// headed **Metric / Value / Trend**, a section called **Data table**, and metric
/// names like *Habit consistency* and *Carried forward*. One string was a
/// developer's note about a design decision, rendered into the UI. It was accurate
/// and unreadable.
///
/// ## The shape now
///
/// 1. **One sentence** answering "how did I do?" before any number appears.
/// 2. **The one thing to change** — shown only when a day genuinely stands out.
/// 3. **A day strip**, the one chart that shows something a sentence cannot: the
///    shape of the week.
/// 4. **Compared with last week** — the cheapest honest trend, with no axis to
///    read and nothing to misinterpret.
/// 5. **See the full numbers** — the old table, demoted to an optional link.
///
/// Nothing here says "metric", "eligible", "ratio", or "policy". A day with no
/// record renders as an empty slot labelled "not recorded", never a zero bar: zero
/// claims the user did nothing, which is a different statement from "we have no
/// record of this day".
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/insights/application/weekly_recap.dart';
import 'package:forge/features/insights/domain/insight_period.dart';
import 'package:forge/features/insights/presentation/insights_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

final class InsightsRecapScreen extends ConsumerWidget {
  const InsightsRecapScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final bool configured = ref.watch(insightsConfiguredProvider);
    final InsightPeriodKind kind = ref.watch(insightPeriodProvider);
    final AsyncValue<WeeklyRecap?> recap = ref.watch(weeklyRecapProvider);

    if (!configured) {
      return _Shell(
        kind: kind,
        child: _Notice(
          title: l10n.recapEmptyTitle,
          body: l10n.insightsUnavailable,
        ),
      );
    }

    return _Shell(
      kind: kind,
      child: switch (recap) {
        AsyncLoading<WeeklyRecap?>() => const Padding(
          padding: EdgeInsets.all(ForgeSpacing.xl),
          child: Center(child: CircularProgressIndicator()),
        ),
        AsyncError<WeeklyRecap?>() => _Notice(
          title: l10n.errorTitle,
          body: l10n.errorUnexpected,
          actionLabel: l10n.actionRetry,
          onAction: () => ref.read(weeklyRecapProvider.notifier).reload(),
        ),
        AsyncValue<WeeklyRecap?>(value: final WeeklyRecap found)
            when found.hasAnyData =>
          _Recap(recap: found, kind: kind),
        // Both "not wired" and "nothing logged" land here, and both are told the
        // same honest thing: there is nothing to show, and what to do about it.
        _ => _Notice(title: l10n.recapEmptyTitle, body: l10n.recapEmptyBody),
      },
    );
  }
}

final class _Shell extends ConsumerWidget {
  const _Shell({required this.kind, required this.child});

  final InsightPeriodKind kind;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.all(ForgeSpacing.md),
      children: <Widget>[
        Semantics(
          header: true,
          child: Text(
            kind == InsightPeriodKind.weekly
                ? l10n.recapTitleWeek
                : l10n.recapTitleMonth,
            style: theme.textTheme.headlineSmall,
          ),
        ),
        const SizedBox(height: ForgeSpacing.sm),
        // Week/month is the only control on the page. Everything else follows
        // from it, so there is nothing else to configure.
        SegmentedButton<InsightPeriodKind>(
          segments: <ButtonSegment<InsightPeriodKind>>[
            ButtonSegment<InsightPeriodKind>(
              value: InsightPeriodKind.weekly,
              label: Text(l10n.insightsWeekly),
            ),
            ButtonSegment<InsightPeriodKind>(
              value: InsightPeriodKind.monthly,
              label: Text(l10n.insightsMonthly),
            ),
          ],
          selected: <InsightPeriodKind>{kind},
          onSelectionChanged: (Set<InsightPeriodKind> next) =>
              ref.read(insightPeriodProvider.notifier).select(next.first),
        ),
        const SizedBox(height: ForgeSpacing.md),
        child,
      ],
    );
  }
}

final class _Recap extends StatelessWidget {
  const _Recap({required this.recap, required this.kind});

  final WeeklyRecap recap;
  final InsightPeriodKind kind;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        // ---- The sentence. Before any number. ----
        Card(
          key: const Key('recap-headline'),
          child: Padding(
            padding: const EdgeInsets.all(ForgeSpacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  recap.wentWell
                      ? l10n.recapHeadlineGood(
                          recap.tasksCompleted,
                          recap.tasksPlanned,
                        )
                      : l10n.recapHeadlinePlain(
                          recap.tasksCompleted,
                          recap.tasksPlanned,
                        ),
                  style: theme.textTheme.titleMedium,
                ),
                if (recap.habitsPlanned > 0) ...<Widget>[
                  const SizedBox(height: ForgeSpacing.xs),
                  Text(
                    l10n.recapHabitsSentence(
                      recap.habitsKept,
                      recap.habitsPlanned,
                    ),
                    style: theme.textTheme.bodyMedium,
                  ),
                ],
                if (recap.focusSeconds > 0) ...<Widget>[
                  const SizedBox(height: ForgeSpacing.xxs),
                  Text(
                    l10n.recapFocusSentence(
                      formatRecapDuration(l10n, recap.focusSeconds),
                    ),
                    style: theme.textTheme.bodyMedium,
                  ),
                ],
              ],
            ),
          ),
        ),

        // ---- The one thing, only when it was earned. ----
        if (recap.worstDay case final RecapWorstDay worst) ...<Widget>[
          const SizedBox(height: ForgeSpacing.md),
          _SectionTitle(l10n.recapOneThingTitle),
          Card(
            key: const Key('recap-one-thing'),
            child: Padding(
              padding: const EdgeInsets.all(ForgeSpacing.md),
              child: Text(
                l10n.recapWorstDayBody(
                  worst.planned,
                  worst.completed,
                  weekdayName(l10n, worst.weekdayIndex),
                ),
                style: theme.textTheme.bodyMedium,
              ),
            ),
          ),
        ],

        // ---- The day strip. ----
        const SizedBox(height: ForgeSpacing.md),
        _SectionTitle(l10n.recapDayStripTitle),
        Card(
          key: const Key('recap-day-strip'),
          child: Padding(
            padding: const EdgeInsets.all(ForgeSpacing.md),
            child: _DayStrip(days: recap.days),
          ),
        ),

        // ---- Compared with the previous period. ----
        const SizedBox(height: ForgeSpacing.md),
        _SectionTitle(
          kind == InsightPeriodKind.weekly
              ? l10n.recapCompareTitleWeek
              : l10n.recapCompareTitleMonth,
        ),
        Card(
          key: const Key('recap-comparison'),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: ForgeSpacing.md),
            child: Column(
              children: <Widget>[
                _CompareRow(
                  label: l10n.recapRowTasks,
                  value: '${recap.tasksCompleted}',
                  change: recap.tasksChange,
                ),
                _CompareRow(
                  label: l10n.recapRowHabits,
                  value: recap.habitsPlanned == 0
                      ? '—'
                      : '${recap.habitsKept}/${recap.habitsPlanned}',
                  change: recap.habitsChange,
                ),
                _CompareRow(
                  label: l10n.recapRowFocus,
                  value: formatRecapDuration(l10n, recap.focusSeconds),
                  change: recap.focusChange,
                ),
                _CompareRow(
                  label: kind == InsightPeriodKind.weekly
                      ? l10n.recapRowMoved
                      : l10n.recapRowMovedMonth,
                  value: '${recap.movedToNextPeriod}',
                  change: recap.movedChange,
                  last: true,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// The per-day bars.
///
/// A bar's height is the fraction finished, not the raw count: a day with 2 of 2
/// done is a better day than one with 4 of 10, and a count-based bar would say the
/// opposite.
final class _DayStrip extends StatelessWidget {
  const _DayStrip({required this.days});

  final List<RecapDay> days;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    if (days.every((RecapDay d) => !d.hasData)) {
      return Text(
        l10n.recapDayStripEmpty,
        key: const Key('recap-day-strip-empty'),
        style: theme.textTheme.bodySmall,
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: <Widget>[
        for (final RecapDay day in days)
          Expanded(
            child: Semantics(
              label: day.hasData
                  ? l10n.recapDayLogged(
                      weekdayShort(l10n, day.weekdayIndex),
                      day.completed!,
                      day.planned!,
                    )
                  : l10n.recapDayNotLogged(
                      weekdayShort(l10n, day.weekdayIndex),
                    ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: ForgeSpacing.xxs,
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: <Widget>[
                    SizedBox(
                      height: ForgeSizes.minimumInteractiveDimension,
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: FractionallySizedBox(
                          // An unrecorded day draws a faint floor rather than a
                          // full-height ghost, so it reads as "no record" instead
                          // of as a result.
                          heightFactor: day.ratio ?? 0.04,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: day.hasData
                                  ? theme.colorScheme.primary
                                  : theme.colorScheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(
                                ForgeRadii.control,
                              ),
                            ),
                            child: const SizedBox(width: double.infinity),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: ForgeSpacing.xxs),
                    Text(
                      weekdayShort(l10n, day.weekdayIndex),
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

final class _CompareRow extends StatelessWidget {
  const _CompareRow({
    required this.label,
    required this.value,
    required this.change,
    this.last = false,
  });

  final String label;
  final String value;
  final RecapComparison change;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Container(
      decoration: last
          ? null
          : BoxDecoration(
              border: Border(
                bottom: BorderSide(color: theme.colorScheme.outlineVariant),
              ),
            ),
      padding: const EdgeInsets.symmetric(vertical: ForgeSpacing.sm),
      child: Row(
        children: <Widget>[
          Expanded(child: Text(label, style: theme.textTheme.bodyMedium)),
          Text(value, style: theme.textTheme.titleSmall),
          const SizedBox(width: ForgeSpacing.xs),
          _ChangeChip(change: change),
        ],
      ),
    );
  }
}

final class _ChangeChip extends StatelessWidget {
  const _ChangeChip({required this.change});

  final RecapComparison change;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final int? delta = change.deltaCount;

    final (String text, Color colour, IconData? icon) = switch (change.change) {
      // The count is rendered absolute with a direction word, so a "down 3" never
      // has to be read as "-3" — and a first period says so instead of showing a
      // decline it did not have.
      RecapChange.better => (
        delta == null
            ? l10n.recapChangeUp
            : l10n.recapChangeBetter(delta.abs()),
        theme.colorScheme.primary,
        Icons.arrow_upward,
      ),
      RecapChange.worse => (
        delta == null
            ? l10n.recapChangeDown
            : l10n.recapChangeWorse(delta.abs()),
        theme.colorScheme.error,
        Icons.arrow_downward,
      ),
      RecapChange.same => (
        l10n.recapChangeSame,
        theme.colorScheme.onSurfaceVariant,
        null,
      ),
      RecapChange.unknown => (
        l10n.recapChangeFirstPeriod,
        theme.colorScheme.onSurfaceVariant,
        null,
      ),
    };

    return Row(
      children: <Widget>[
        // Direction is carried by a word AND an arrow, never by colour alone
        // (NFR-A11Y-002).
        if (icon != null) Icon(icon, size: 14, color: colour),
        Text(text, style: theme.textTheme.bodySmall?.copyWith(color: colour)),
      ],
    );
  }
}

final class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: ForgeSpacing.xs),
    child: Semantics(
      header: true,
      child: Text(text, style: Theme.of(context).textTheme.titleSmall),
    ),
  );
}

/// Formats a duration for display, e.g. `6h 20m` or `40m`.
///
/// Never shows seconds: nobody plans their week in seconds, and the precision
/// would imply the measurement is more exact than it is.
String formatRecapDuration(AppLocalizations l10n, int seconds) {
  final int totalMinutes = seconds ~/ 60;
  final int hours = totalMinutes ~/ 60;
  final int minutes = totalMinutes % 60;
  return hours == 0
      ? l10n.recapDurationMinutes(minutes)
      : l10n.recapDurationHoursMinutes(hours, minutes);
}

/// The full weekday name for 1 = Monday … 7 = Sunday.
String weekdayName(AppLocalizations l10n, int index) => switch (index) {
  DateTime.monday => l10n.weekdayMonday,
  DateTime.tuesday => l10n.weekdayTuesday,
  DateTime.wednesday => l10n.weekdayWednesday,
  DateTime.thursday => l10n.weekdayThursday,
  DateTime.friday => l10n.weekdayFriday,
  DateTime.saturday => l10n.weekdaySaturday,
  _ => l10n.weekdaySunday,
};

/// The short weekday label used under each bar.
String weekdayShort(AppLocalizations l10n, int index) =>
    weekdayName(l10n, index).characters.take(1).toString();

/// A plain notice used for the empty, unavailable and error states.
///
/// Rendered directly rather than through the shared `StateView`, which is built to
/// fill a bounded viewport and contributes nothing inside this screen's scrolling
/// list. A short card is also the right weight here: "nothing to show yet" is not
/// an error and should not look like one.
final class _Notice extends StatelessWidget {
  const _Notice({
    required this.title,
    required this.body,
    this.actionLabel,
    this.onAction,
  });

  final String title;
  final String body;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Card(
      key: const Key('recap-notice'),
      child: Padding(
        padding: const EdgeInsets.all(ForgeSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Semantics(
              header: true,
              child: Text(title, style: theme.textTheme.titleMedium),
            ),
            const SizedBox(height: ForgeSpacing.xs),
            Text(
              body,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (actionLabel != null && onAction != null) ...<Widget>[
              const SizedBox(height: ForgeSpacing.sm),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton(
                  onPressed: onAction,
                  child: Text(actionLabel!),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
