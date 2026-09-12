import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/capture/quick_capture_field.dart';
import 'package:forge/app/navigation/forge_navigation_safety.dart';
import 'package:forge/app/routing/canonical_route.dart';
import 'package:forge/core/ui/components/progress_view.dart';
import 'package:forge/core/ui/components/save_sync_status.dart';
import 'package:forge/core/ui/components/section.dart';
import 'package:forge/core/ui/components/status_indicator.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_empty_state.dart';
import 'package:forge/core/ui/forge_messenger.dart';
import 'package:forge/core/ui/forge_surfaces.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/forge_typography.dart';
import 'package:forge/core/ui/icons/forge_icon.dart';
import 'package:forge/core/ui/icons/forge_icon_token.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/home/application/home_content.dart';
import 'package:forge/features/home/domain/home_layout.dart';
import 'package:forge/features/home/domain/home_section.dart';
import 'package:forge/features/home/presentation/home_providers.dart';
import 'package:forge/features/home/presentation/widgets/focus_slot_card.dart';
import 'package:forge/features/home/presentation/widgets/forge_heat_strip.dart';
import 'package:forge/features/home/presentation/widgets/forge_hero.dart';
import 'package:forge/features/home/presentation/widgets/habit_action_row.dart';
import 'package:forge/features/home/presentation/widgets/task_action_row.dart';
import 'package:forge/features/home/presentation/widgets/theme_mode_toggle_button.dart';
import 'package:forge/features/tasks/application/task_query_service.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// The most items a bounded Today task section shows before it defers the rest
/// to "Show all (N)" (`UXR-TDY-003`). The full list stays virtualized on the
/// route the action opens.
const int _maxItemsPerSection = 7;

/// Identifies the bounded "Today at a glance" panel so its content can be
/// asserted as a unit (`UXR-TDY-005`).
const Key todayGlanceKey = ValueKey<String>('today-glance');

/// The Today screen: one calm view of what matters now (R-HOME-001..005),
/// rendered on the Forge Foundry `Section`/`ProgressView` contracts.
///
/// The canonical section order (`UXR-TDY-001`) is task-first and always ends
/// with the Daily Summary/reflection branch (`UXR-TDY-002`) followed by the
/// collapsed Completed group (`UXR-TDY-004`). Each task section is bounded to
/// [_maxItemsPerSection] items with a "Show all (N)" action (`UXR-TDY-003`),
/// progress shows at most [maxRingsOnToday] explainable rings with a text/table
/// alternative (`UXR-TDY-006`, `UXR-FND-007`), and a dedicated reorder mode
/// replaces per-card move controls (`UXR-TDY-004`). At `expanded`/`large`
/// widths a bounded "Today at a glance" summary joins the stream, but Today
/// never opens an inspector by default (`UXR-TDY-005`, `UXR-FND-003`).
final class TodayScreen extends ConsumerStatefulWidget {
  const TodayScreen({super.key});

  @override
  ConsumerState<TodayScreen> createState() => _TodayScreenState();
}

class _TodayScreenState extends ConsumerState<TodayScreen> {
  bool _reorderMode = false;

  /// The task currently promoted to the Anvil, if any. It is filtered out of
  /// the ordinary task sections below so the same item never appears twice on
  /// one screen — the Anvil replaces its row rather than duplicating it.
  String? _anvilTaskId;

  // The Completed group starts collapsed (`UXR-TDY-004`); the user can expand
  // it in place without leaving Today.
  bool _completedCollapsed = true;

  @override
  Widget build(BuildContext context) {
    final AsyncValue<HomeState> home = ref.watch(homeControllerProvider);
    final HomeState? state = home.value;

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool isExpanded =
            constraints.maxWidth >= ForgeBreakpoints.expanded;
        return ListView(
          restorationId: 'content-today',
          padding: const EdgeInsets.all(ForgeSpacing.lg),
          children: <Widget>[
            _adaptiveBody(context, state, isExpanded: isExpanded),
          ],
        );
      },
    );
  }

  /// Compact is a single stream; expanded/large places the stream beside a
  /// bounded contextual summary when there is something to summarize
  /// (`UXR-TDY-005`, `UXR-FND-003`).
  Widget _adaptiveBody(
    BuildContext context,
    HomeState? state, {
    required bool isExpanded,
  }) {
    final Widget stream = ConstrainedBox(
      constraints: const BoxConstraints(
        maxWidth: ForgeSizes.readableContentMaxWidth,
      ),
      child: _stream(context, state),
    );

    final Widget? glance = isExpanded && state != null && state.configured
        ? _TodayGlance(key: todayGlanceKey, content: state.content)
        : null;
    if (glance == null) {
      return stream;
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Expanded(child: stream),
        const SizedBox(width: ForgeSpacing.xl),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320),
          child: glance,
        ),
      ],
    );
  }

  /// Maps the available Today content onto the four forged dimensions.
  ///
  /// Work and Habits have wired sources today. Study reads as scheduled only
  /// when the learning feature offers a resume slot. Fitness has no scheduled
  /// set at all — workouts are logged, never planned onto the day — so its
  /// denominator is a real `0` and its reading is "nothing scheduled"; an
  /// invented target would be exactly the misleading 0% this panel refuses
  /// (`UXR-FND-007`: no opaque score, no misleading 0%). The cooling-down
  /// reading carries the real fitness signal: how long since the last workout.
  ///
  /// Each dimension also carries its cooling-down reading: a wired source with
  /// no activity for three or more days drops to the cold end of the ramp and
  /// says how long it has been cold, while a wired source that has never
  /// recorded anything says "no data yet" instead. Those are different
  /// statements and are never merged.
  List<ForgeDimension> _dimensions(BuildContext context, HomeTodayContent c) {
    final AppLocalizations l10n = context.l10n;
    final TodayAgenda agenda = c.agenda;
    final int habitsDone = c.habitOccurrences
        .where((HabitOccurrenceSlot slot) => slot.isCompleted)
        .length;
    return <ForgeDimension>[
      _dimension(
        context,
        c,
        HomeDimension.work,
        label: l10n.homeDimensionWork,
        done: agenda.completedToday.length,
        total: agenda.plannedTotal,
      ),
      _dimension(
        context,
        c,
        HomeDimension.habits,
        label: l10n.homeDimensionHabits,
        done: habitsDone,
        total: c.habitOccurrences.length,
      ),
      _dimension(
        context,
        c,
        HomeDimension.study,
        label: l10n.homeDimensionStudy,
        done: 0,
        total: c.studyRecommendation == null ? 0 : 1,
      ),
      // Fitness is logged, not scheduled: there is no honest "planned today"
      // denominator for a workout, so `total` stays 0 and the row reads
      // "nothing scheduled". The days-since-last-workout note is the signal.
      _dimension(
        context,
        c,
        HomeDimension.fitness,
        label: l10n.homeDimensionFitness,
        done: 0,
        total: 0,
      ),
    ];
  }

  /// The honest, already-localized reading for a dimension. The three
  /// statements — a real numerator/denominator, "nothing scheduled" for a zero
  /// denominator, and "not tracked" for an unwired source — stay distinct and
  /// never collapse into a misleading 0 (`UXR-FND-007`).
  static String _dimensionReading(
    AppLocalizations l10n, {
    required bool available,
    required int done,
    required int total,
  }) {
    if (!available) {
      return l10n.homeDimensionNotTracked;
    }
    if (total == 0) {
      return l10n.homeDimensionNothingScheduled;
    }
    return l10n.homeDimensionReading(done, total);
  }

  /// Builds one strength-panel dimension, attaching its localized cooling-down
  /// or no-data-yet micro-label when the application layer projected one.
  ForgeDimension _dimension(
    BuildContext context,
    HomeTodayContent content,
    HomeDimension dimension, {
    required String label,
    required int done,
    required int total,
  }) {
    final AppLocalizations l10n = context.l10n;
    final DimensionActivity? activity = content.activityFor(dimension);
    if (activity == null || !activity.available) {
      return ForgeDimension.unavailable(
        label,
        reading: l10n.homeDimensionNotTracked,
      );
    }
    // Cooling down is always worth saying: "cold for N days" is information the
    // reading (`0 / 2`) does not carry. "No data yet" is only worth saying when
    // there is no denominator today — beside a real `0 / 2` the two read as a
    // contradiction, even though both are true (`A5`). This is a presentation
    // choice; `DimensionActivity` still computes exactly what it computed.
    final String? note = activity.isCoolingDown
        ? l10n.homeDimensionCoolingDown(activity.daysSinceLastActivity!)
        : (activity.hasNoDataYet && total == 0
              ? l10n.homeDimensionNoDataYet
              : null);
    return ForgeDimension(
      label: label,
      reading: _dimensionReading(
        l10n,
        available: true,
        done: done,
        total: total,
      ),
      done: done,
      total: total,
      cooling: activity.isCoolingDown,
      note: note,
    );
  }

  /// Maps the daily forged-volume window onto the heat strip, giving every cell
  /// a semantics label that names its date and its actual count so the strip is
  /// explainable and never colour-only (`UXR-FND-007`, `NFR-A11Y-003`).
  Widget? _heatStrip(BuildContext context, HomeTodayContent content) {
    final HeatStreakWindow window = content.heatStreak;
    if (window.days.isEmpty) {
      return null; // nothing projected yet: the strip collapses
    }
    final AppLocalizations l10n = context.l10n;
    final MaterialLocalizations material = context.materialL10n;
    final int days = window.days.length;
    return ForgeHeatStrip(
      title: l10n.homeHeatStripTitle,
      rangeLabel: l10n.homeHeatStripRange(days),
      summaryLabel: window.hasData
          ? l10n.homeHeatStripSummary(window.total, days, window.maximum)
          : l10n.homeHeatStripEmptySummary(days),
      days: <ForgeHeatStreakDay>[
        for (final HeatStreakDay day in window.days)
          ForgeHeatStreakDay(
            forged: day.forged,
            semanticsLabel: day.isCold
                ? l10n.homeHeatStripDayEmpty(_dayLabel(material, day.dateIso))
                : l10n.homeHeatStripDay(
                    _dayLabel(material, day.dateIso),
                    day.forged,
                  ),
          ),
      ],
    );
  }

  /// A locale-formatted medium date for a strip cell's label, falling back to
  /// the stored ISO date if it cannot be parsed (never fabricated).
  static String _dayLabel(MaterialLocalizations material, String dateIso) {
    final DateTime? parsed = DateTime.tryParse(dateIso);
    return parsed == null ? dateIso : material.formatMediumDate(parsed);
  }

  /// The minimum actionable load before promoting one item to the Anvil.
  ///
  /// The Anvil exists to cut through a crowded day. With only one or two things
  /// on the plate the ordinary list is already focused, and promoting an item
  /// would hollow the list out to show the same task twice as big. Urgency is
  /// not lost below the threshold: an overdue row still carries its hot heat
  /// spine and its overdue chip.
  static const int _anvilThreshold = 3;

  /// The one item that earns the Anvil: the most overdue, else the next due.
  /// Returns null when the day is light enough not to need a hero.
  TaskSummary? _anvilItem(HomeTodayContent content) {
    final TodayAgenda agenda = content.agenda;
    final int actionable = agenda.overdue.length + agenda.dueToday.length;
    if (actionable < _anvilThreshold) {
      return null;
    }
    if (agenda.overdue.isNotEmpty) {
      return agenda.overdue.first;
    }
    return agenda.dueToday.isEmpty ? null : agenda.dueToday.first;
  }

  Widget _stream(BuildContext context, HomeState? state) {
    final HomeTodayContent? content = state?.configured ?? false
        ? state!.content
        : null;
    final TaskSummary? anvil = content == null ? null : _anvilItem(content);
    final Widget? strip = content == null ? null : _heatStrip(context, content);
    // Record the promoted id so the task sections built later in this same
    // build can drop its duplicate row.
    _anvilTaskId = _reorderMode ? null : anvil?.id;
    final HomeController? controller = state == null
        ? null
        : ref.read(homeControllerProvider.notifier);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _Header(
          layout: state?.layout,
          reorderMode: _reorderMode,
          forged: content?.agenda.completedToday.length ?? 0,
          planned: content?.agenda.plannedTotal ?? 0,
          onToggleReorder: state == null
              ? null
              : () => setState(() => _reorderMode = !_reorderMode),
        ),
        // The hero is its own zone and gets the most air on the screen, so it
        // reads as the surface's identity rather than the first row of a list
        // (`C11`, `ForgeHomeRhythmTokens`).
        const SizedBox(height: ForgeHomeRhythmTokens.heroZoneGap),
        if (!_reorderMode && content != null) ...<Widget>[
          ForgeStrengthPanel(
            title: context.l10n.homeStrengthTitle,
            dimensions: _dimensions(context, content),
          ),
          if (strip != null) ...<Widget>[
            // The strength panel and the heat strip are two readings of the same
            // thing, so they sit tight together and read as one instrument
            // cluster rather than two unrelated panels.
            const SizedBox(height: ForgeHomeRhythmTokens.clusterGap),
            strip,
          ],
          // The cluster has ended: the Anvil is a distinct beat.
          const SizedBox(height: ForgeHomeRhythmTokens.zoneGap),
          if (anvil != null) ...<Widget>[
            ForgeAnvilCard(
              title: anvil.title,
              meta: anvil.isOverdue ? context.l10n.taskOverdueBadge : '',
              eyebrow: anvil.isOverdue
                  ? context.l10n.homeAnvilEyebrowOverdue
                  : context.l10n.homeAnvilEyebrow,
              // The completion control keeps the plain, conventional label a
              // screen reader user needs — never a metaphor.
              completeLabel: context.l10n.taskMarkComplete,
              isOverdue: anvil.isOverdue,
              onOpen: () => context.push('/tasks/${anvil.id}'),
              onComplete: () =>
                  controller?.setTaskComplete(taskId: anvil.id, complete: true),
            ),
            // The Anvil beat has ended; the capture field is the next zone.
            const SizedBox(height: ForgeHomeRhythmTokens.zoneGap),
          ],
        ],
        if (_reorderMode && state != null)
          _ReorderPanel(
            layout: state.layout,
            onDone: () => setState(() => _reorderMode = false),
          )
        else ...<Widget>[
          // Capture is its own zone: the one thing on this screen that writes.
          const QuickCaptureField(),
          const SizedBox(height: ForgeHomeRhythmTokens.zoneGap),
          if (state == null)
            const _TodaySkeleton()
          else
            ..._buildSections(context, state),
          if (state != null && state.configured)
            _SyncStatusLabel(status: state.content.syncStatus),
        ],
      ],
    );
  }

  List<Widget> _buildSections(BuildContext context, HomeState state) {
    final HomeLayout layout = state.layout;
    final HomeTodayContent content = state.content;
    final List<Widget> sections = <Widget>[];

    // Quick Note and Daily Summary are always-available branches, not
    // actionable content; when only they render, Today still shows its calm
    // zero-configuration empty state inviting the first capture (`UXR-FND-003`).
    bool hasContent = false;

    // Render every visible section except Completed in the user's order, then
    // always append Completed last — it can never be reordered ahead of the
    // Daily Summary branch (`UXR-TDY-001`).
    for (final HomeSectionKind kind in layout.visibleOrder) {
      if (kind == HomeSectionKind.completed) {
        continue;
      }
      final Widget? section = _sectionFor(context, kind, content);
      if (section != null) {
        sections.add(_spaced(section));
        if (kind != HomeSectionKind.quickNote &&
            kind != HomeSectionKind.dailySummary) {
          hasContent = true;
        }
      }
    }
    if (!layout.isHidden(HomeSectionKind.completed)) {
      final Widget? completed = _completedSection(context, content);
      if (completed != null) {
        sections.add(_spaced(completed));
        hasContent = true;
      }
    }

    if (!hasContent) {
      sections.insert(0, _spaced(const _EmptyToday()));
    }
    return sections;
  }

  /// The section list has a rhythm of its own, deliberately tighter than the
  /// gaps between the zones above it: eight sections should read as one list,
  /// not as eight zones (`C11`, `ForgeHomeRhythmTokens.sectionGap`).
  Widget _spaced(Widget section) => Padding(
    padding: const EdgeInsets.only(bottom: ForgeHomeRhythmTokens.sectionGap),
    child: section,
  );

  Widget? _sectionFor(
    BuildContext context,
    HomeSectionKind kind,
    HomeTodayContent content,
  ) {
    switch (kind) {
      case HomeSectionKind.overdue:
        return _taskSection(
          context,
          context.l10n.homeSectionOverdue,
          content.agenda.overdue,
          HomeSectionKind.overdue,
        );
      case HomeSectionKind.todayTasks:
        return _taskSection(
          context,
          context.l10n.homeSectionToday,
          content.agenda.dueToday,
          HomeSectionKind.todayTasks,
        );
      case HomeSectionKind.habits:
        return _habitsSection(context, content);
      case HomeSectionKind.resumeLearning:
        return _resumeLearningSection(context, content);
      case HomeSectionKind.focus:
        return _focusSection(context, content);
      case HomeSectionKind.quickNote:
        return _quickNoteSection(context, content);
      case HomeSectionKind.progress:
        return _progressSection(context, content);
      case HomeSectionKind.dailySummary:
        return _dailySummarySection(context, content);
      case HomeSectionKind.completed:
        // Completed is rendered separately so it always stays last.
        return null;
    }
  }

  // --- Task sections (bounded 7 + Show all(N), `UXR-TDY-003`) --------------

  Widget? _taskSection(
    BuildContext context,
    String title,
    List<TaskSummary> tasks,
    HomeSectionKind kind,
  ) {
    // The Anvil already presents its item as the screen's hero, so its row is
    // dropped here rather than repeating the same task twice.
    final List<TaskSummary> visible = _anvilTaskId == null
        ? tasks
        : tasks
              .where((TaskSummary t) => t.id != _anvilTaskId)
              .toList(growable: false);
    if (visible.isEmpty) {
      return null; // empty optional section collapses (`UXR-TDY-001`)
    }
    final HomeController controller = ref.read(homeControllerProvider.notifier);
    final List<TaskSummary> shown = visible
        .take(_maxItemsPerSection)
        .toList(growable: false);
    final bool overflow = visible.length > _maxItemsPerSection;
    final String? route = _showAllRoute(kind);

    return Section(
      state: SectionViewState(
        title: title,
        count: visible.length,
        actionLabel: overflow && route != null
            ? context.l10n.homeShowAll(visible.length)
            : null,
        // Today stacks many sections; the task groups take the metal panel so
        // they read as distinct regions instead of one flat wall of headings.
        // `TaskActionRow` is flat, so the panel is the only tonal level here
        // (`UXR-MTF-004`).
        surface: SectionSurface.panel,
      ),
      intents: _SectionIntentsAdapter(
        onAction: route == null ? null : () => context.push(route),
      ),
      child: Column(
        children: <Widget>[
          for (final TaskSummary task in shown)
            TaskActionRow(
              key: ValueKey<String>('task-${task.id}'),
              task: task,
              onToggleComplete: (bool complete) => controller.setTaskComplete(
                taskId: task.id,
                complete: complete,
              ),
            ),
        ],
      ),
    );
  }

  /// The collapsed Completed group (`UXR-TDY-004`). It stays visible (collapsed)
  /// so an Undo remains reachable, and it is bounded like every task section.
  Widget? _completedSection(BuildContext context, HomeTodayContent content) {
    final List<TaskSummary> completed = content.agenda.completedToday;
    if (completed.isEmpty) {
      return null;
    }
    final HomeController controller = ref.read(homeControllerProvider.notifier);
    final List<TaskSummary> shown = completed
        .take(_maxItemsPerSection)
        .toList(growable: false);

    return Section(
      state: SectionViewState(
        title: context.l10n.homeSectionCompleted,
        count: completed.length,
        collapsible: true,
        kind: _completedCollapsed ? SectionKind.collapsed : SectionKind.normal,
      ),
      intents: _SectionIntentsAdapter(
        onCollapse: () =>
            setState(() => _completedCollapsed = !_completedCollapsed),
      ),
      child: Column(
        children: <Widget>[
          for (final TaskSummary task in shown)
            TaskActionRow(
              key: ValueKey<String>('completed-task-${task.id}'),
              task: task,
              onToggleComplete: (bool complete) => controller.setTaskComplete(
                taskId: task.id,
                complete: complete,
              ),
            ),
        ],
      ),
    );
  }

  String? _showAllRoute(HomeSectionKind kind) => switch (kind) {
    HomeSectionKind.overdue => '/tasks/today',
    HomeSectionKind.todayTasks => '/tasks/today',
    HomeSectionKind.completed => '/tasks/completed',
    _ => null,
  };

  // --- Habits / Focus / Learning ------------------------------------------

  Widget? _habitsSection(BuildContext context, HomeTodayContent content) {
    final List<HabitOccurrenceSlot> habits = content.habitOccurrences;
    if (habits.isEmpty) {
      return null;
    }
    final List<HabitOccurrenceSlot> shown = habits
        .take(_maxItemsPerSection)
        .toList(growable: false);
    final bool overflow = habits.length > _maxItemsPerSection;
    return Section(
      state: SectionViewState(
        title: context.l10n.homeSectionHabits,
        count: habits.length,
        actionLabel: overflow ? context.l10n.homeShowAll(habits.length) : null,
        // The habit rows were flattened to plain list tiles so this panel is the
        // section's only tonal level (`UXR-MTF-004`).
        surface: SectionSurface.panel,
      ),
      intents: _SectionIntentsAdapter(
        onAction: overflow ? () => context.push('/habits') : null,
      ),
      child: Column(
        children: <Widget>[
          for (final HabitOccurrenceSlot slot in shown)
            HabitActionRow(
              key: ValueKey<String>('home-habit-row-${slot.habitId}'),
              slot: slot,
            ),
        ],
      ),
    );
  }

  Widget? _focusSection(BuildContext context, HomeTodayContent content) {
    final bool focusWired = ref.watch(homeFocusCommandServiceProvider) != null;
    if (!focusWired && content.focus == null) {
      return null;
    }
    return Section(
      // The focus section stays flat because `FocusSlotCard` is itself a metal
      // card; a panel here would stack a second level (`UXR-MTF-004`).
      state: SectionViewState(title: context.l10n.homeSectionFocus),
      intents: const _SectionIntentsAdapter(),
      child: FocusSlotCard(focus: content.focus),
    );
  }

  Widget? _resumeLearningSection(
    BuildContext context,
    HomeTodayContent content,
  ) {
    final StudyRecommendationSlot? study = content.studyRecommendation;
    if (study == null) {
      return null;
    }
    final String subtitle = study.resumeItemTitle != null
        ? context.l10n.homeResumeLearningItem(study.resumeItemTitle!)
        : context.l10n.homeResumeLearningResource;
    final String? route = CanonicalRoute.forEntity(
      CanonicalEntityType.learningResource,
      study.resourceId,
    );
    return Section(
      // The section stays flat: its single tile is the metal card, so the tile
      // is the only tonal level (`UXR-MTF-004`).
      state: SectionViewState(title: context.l10n.homeSectionResumeLearning),
      intents: const _SectionIntentsAdapter(),
      child: ForgeMetalCardBody(
        child: ListTile(
          key: const ValueKey<String>('resume-learning-tile'),
          leading: const Icon(Icons.play_circle_outline),
          title: Text(study.title),
          subtitle: Text(subtitle),
          trailing: const Icon(Icons.chevron_right),
          onTap: route == null ? null : () => context.push(route),
        ),
      ),
    );
  }

  // --- Quick note (`UXR-TDY-002`, closes `BASE-013`) ----------------------

  Widget _quickNoteSection(BuildContext context, HomeTodayContent content) {
    final QuickNoteSlot? note = content.quickNote;
    return Section(
      // Flat section, metal tile — one tonal level (`UXR-MTF-004`).
      state: SectionViewState(title: context.l10n.homeSectionQuickNote),
      intents: const _SectionIntentsAdapter(),
      child: ForgeMetalCardBody(
        child: ListTile(
          key: const ValueKey<String>('quick-note-tile'),
          leading: const ForgeIcon.decorative(ForgeIconToken.notes),
          title: Text(note?.preview ?? context.l10n.homeQuickNotePrompt),
          subtitle: Text(context.l10n.homeQuickNoteHint),
          trailing: const Icon(Icons.chevron_right),
          onTap: () =>
              context.push(note == null ? '/notes' : '/notes/${note.noteId}'),
        ),
      ),
    );
  }

  // --- Progress (≤4 rings + table alternative, `UXR-TDY-006`) -------------

  Widget? _progressSection(BuildContext context, HomeTodayContent content) {
    final List<HomeProgressRing> withData = content.progressRings
        .where((HomeProgressRing r) => r.hasData)
        .take(maxRingsOnToday)
        .toList(growable: false);
    if (withData.isEmpty) {
      return null; // collapse when there is no computable metric
    }
    final AppLocalizations l10n = context.l10n;
    return Section(
      state: SectionViewState(title: l10n.homeSectionProgress),
      intents: const _SectionIntentsAdapter(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          for (final HomeProgressRing ring in withData) ...<Widget>[
            ProgressView(
              key: ValueKey<String>('progress-ring-${ring.id}'),
              state: _ringState(l10n, ring),
              intents: _ProgressIntentsAdapter(
                () => _showProgressDetail(context, ring),
              ),
            ),
            const SizedBox(height: ForgeSpacing.md),
          ],
        ],
      ),
    );
  }

  ProgressViewState _ringState(AppLocalizations l10n, HomeProgressRing ring) {
    final int remaining = (ring.total - ring.completed).clamp(0, ring.total);
    final String label = switch (ring.id) {
      'tasks_today' => l10n.progressRingTasks,
      'habits_today' => l10n.progressRingHabits,
      _ => l10n.homeSectionProgress,
    };
    final String formula = switch (ring.id) {
      'habits_today' => l10n.progressHabitsLabel(ring.completed, ring.total),
      _ => l10n.progressTasksLabel(ring.completed, ring.total),
    };
    final int percent = ring.total == 0
        ? 0
        : ((ring.completed / ring.total) * 100).round();
    return ProgressViewState(
      label: label,
      value: ring.fraction,
      numerator: ring.completed,
      denominator: ring.total,
      valueLabel: '$percent%',
      formulaLabel: formula,
      detailLabel: l10n.progressViewDetails,
      tableRows: <ProgressTableRow>[
        ProgressTableRow(
          label: l10n.progressCompleted,
          value: '${ring.completed}',
        ),
        ProgressTableRow(label: l10n.progressRemaining, value: '$remaining'),
        ProgressTableRow(label: l10n.progressTotal, value: '${ring.total}'),
      ],
    );
  }

  void _showProgressDetail(BuildContext context, HomeProgressRing ring) {
    final AppLocalizations l10n = context.l10n;
    final ProgressViewState state = _ringState(l10n, ring);
    unawaited(
      showDialog<void>(
        context: context,
        builder: (BuildContext context) => AlertDialog(
          title: Text(state.label),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(state.formulaLabel ?? ''),
              const SizedBox(height: ForgeSpacing.sm),
              for (final ProgressTableRow row in state.tableRows)
                Padding(
                  padding: const EdgeInsets.only(bottom: ForgeSpacing.xxs),
                  child: Text('${row.label}: ${row.value}'),
                ),
            ],
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(l10n.homeReorderDone),
            ),
          ],
        ),
      ),
    );
  }

  // --- Daily Summary / reflection (`UXR-TDY-002`, R-HOME-004) -------------

  Widget? _dailySummarySection(BuildContext context, HomeTodayContent content) {
    final AppLocalizations l10n = context.l10n;
    final TodayAgenda agenda = content.agenda;
    final int done = agenda.completedToday.length;
    final int total = agenda.plannedTotal;
    final int overdue = agenda.overdue.length;
    final bool hasActivity = total > 0 || content.habitOccurrences.isNotEmpty;
    if (!hasActivity) {
      // The reflection branch is a late-in-the-day recap; with no activity to
      // reflect on it collapses like any other optional section (`UXR-TDY-001`).
      return null;
    }

    final List<Widget> facts = <Widget>[
      if (total > 0)
        _summaryFact(
          context,
          Icons.check_circle_outline,
          l10n.homeSummaryTasksDone(done, total),
        ),
      if (overdue > 0)
        _summaryFact(
          context,
          Icons.schedule_outlined,
          l10n.homeSummaryOverdue(overdue),
        ),
    ];

    return Section(
      state: SectionViewState(title: context.l10n.homeSectionDailySummary),
      intents: const _SectionIntentsAdapter(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            l10n.homeSummaryHeadline,
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: ForgeSpacing.xs),
          ...facts,
          const SizedBox(height: ForgeSpacing.xs),
          Text(
            l10n.homeSummaryReflectionPrompt,
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ],
      ),
    );
  }

  Widget _summaryFact(BuildContext context, IconData icon, String text) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: ForgeSpacing.xxs),
      child: Row(
        children: <Widget>[
          ExcludeSemantics(
            child: Icon(
              icon,
              size: 18,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: ForgeSpacing.xs),
          Expanded(child: Text(text, style: theme.textTheme.bodyMedium)),
        ],
      ),
    );
  }
}

/// The Today heading, the one-tap theme switch, the dashboard shortcut, and the
/// dedicated reorder toggle.
final class _Header extends StatelessWidget {
  const _Header({
    required this.reorderMode,
    required this.onToggleReorder,
    this.layout,
    this.forged = 0,
    this.planned = 0,
  });

  final HomeLayout? layout;

  /// Items completed within the planning day, shown as the hero metric.
  final int forged;

  /// The eligible-today set size (the hero metric's denominator).
  final int planned;
  final bool reorderMode;
  final VoidCallback? onToggleReorder;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              // Opening the route moves focus to its heading before its
              // content (`UXR-A11Y-003`, `UXR-SCR-001` (a)); the design focus
              // order for Today is Heading → capture → ordered sections.
              //
              // The heading is the Forge hero: the wordmark, the day as a
              // blueprint micro-label, and the hero "forged today" metric.
              ForgeHeadingFocus(
                debugLabel: 'today-heading',
                child: ForgeHeroHeader(
                  dateLabel: context.materialL10n.formatFullDate(
                    DateTime.now(),
                  ),
                  // The brand name in natural case: shouted for display,
                  // announced as the product name.
                  wordmark: context.l10n.appName,
                  // The metric is a numerator/separator/denominator structure,
                  // so the localized copy is only the micro-label that names
                  // what it counts, the accessible sentence, and the honest
                  // zero-denominator statement — never a sentence with a number
                  // in the middle that the view would have to split (`C12`).
                  metricLabel: context.l10n.homeHeroMetricLabel,
                  metricSemanticsLabel: context.l10n.homeHeroMetricSemantics(
                    forged,
                    planned,
                  ),
                  nothingPlannedLabel: context.l10n.homeHeroNothingPlanned,
                  forged: forged,
                  planned: planned,
                ),
              ),
            ],
          ),
        ),
        if (!reorderMode) ...<Widget>[
          // The one-tap light/dark switch, so the theme is reachable from the
          // home surface and not only from Settings (`G1`). Settings keeps the
          // full three-option control including System.
          const ThemeModeToggleButton(),
          IconButton(
            tooltip: context.l10n.settingsDashboard,
            icon: const ForgeIcon.decorative(ForgeIconToken.dashboard),
            onPressed: () => context.push('/dashboard'),
          ),
          IconButton(
            tooltip: context.l10n.homeReorderSections,
            icon: const Icon(Icons.reorder),
            onPressed: onToggleReorder,
          ),
        ] else
          TextButton(
            onPressed: onToggleReorder,
            child: Text(context.l10n.homeReorderDone),
          ),
      ],
    );
  }
}

/// The dedicated reorder mode (`UXR-TDY-004`): keyboard-accessible move
/// up/down buttons and drag, per-section show/hide, plus Reset. The Completed
/// group is intentionally excluded — it always stays last. Each move updates a
/// polite live region announcing the section's old→new position.
final class _ReorderPanel extends ConsumerStatefulWidget {
  const _ReorderPanel({required this.layout, required this.onDone});

  final HomeLayout layout;
  final VoidCallback onDone;

  @override
  ConsumerState<_ReorderPanel> createState() => _ReorderPanelState();
}

class _ReorderPanelState extends ConsumerState<_ReorderPanel> {
  String _announcement = '';

  @override
  Widget build(BuildContext context) {
    final HomeController controller = ref.read(homeControllerProvider.notifier);
    final AppLocalizations l10n = context.l10n;
    final HomeLayout layout = widget.layout;
    final List<HomeSectionKind> kinds = layout.order
        .where((HomeSectionKind k) => k != HomeSectionKind.completed)
        .toList(growable: false);

    void announceMove(HomeSectionKind kind, int newIndex) {
      final String announcement = l10n.homeSectionMoved(
        _titleFor(context, kind),
        newIndex.clamp(0, kinds.length - 1) + 1,
        kinds.length,
      );
      setState(() => _announcement = announcement);
      // The same confirmation, visibly. Previously the only feedback was the
      // polite live region below, so a sighted user got no acknowledgement that
      // the new order had been saved — which is why a working, durably persisted
      // feature read as a placeholder. The messenger keeps one message at a
      // time, so a run of moves does not stack toasts.
      showForgeMessage(context, announcement);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Semantics(
          header: true,
          child: Text(
            l10n.homeReorderModeTitle,
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        const SizedBox(height: ForgeSpacing.xs),
        Text(
          l10n.homeReorderHint,
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        // A polite live region that carries the latest move announcement to
        // assistive technology without stealing focus (`UXR-TDY-004`).
        Semantics(
          liveRegion: true,
          label: _announcement,
          child: const SizedBox.shrink(),
        ),
        const SizedBox(height: ForgeSpacing.md),
        ReorderableListView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          buildDefaultDragHandles: false,
          itemCount: kinds.length,
          onReorderItem: (int oldIndex, int newIndex) {
            final HomeSectionKind moving = kinds[oldIndex];
            final List<HomeSectionKind> without = List<HomeSectionKind>.of(
              kinds,
            )..removeAt(oldIndex);
            final HomeSectionKind before = newIndex >= without.length
                ? HomeSectionKind.completed
                : without[newIndex];
            unawaited(controller.moveSectionBefore(moving, before));
            announceMove(moving, newIndex);
          },
          itemBuilder: (BuildContext context, int index) {
            final HomeSectionKind kind = kinds[index];
            final bool hidden = layout.isHidden(kind);
            return _ReorderRow(
              key: ValueKey<String>('reorder-${kind.wire}'),
              index: index,
              kind: kind,
              title: _titleFor(context, kind),
              hidden: hidden,
              canMoveUp: index > 0,
              canMoveDown: index < kinds.length - 1,
              onMoveUp: () {
                unawaited(controller.moveSectionUp(kind));
                announceMove(kind, index - 1);
              },
              onMoveDown: () {
                unawaited(controller.moveSectionDown(kind));
                announceMove(kind, index + 1);
              },
              onToggleVisibility: () => unawaited(
                hidden
                    ? controller.showSection(kind)
                    : controller.hideSection(kind),
              ),
            );
          },
        ),
        const SizedBox(height: ForgeSpacing.md),
        Row(
          children: <Widget>[
            TextButton.icon(
              onPressed: layout.isDefault
                  ? null
                  : () => unawaited(controller.resetLayout()),
              icon: const Icon(Icons.restart_alt),
              label: Text(l10n.homeResetLayout),
            ),
            const Spacer(),
            FilledButton(
              onPressed: widget.onDone,
              child: Text(l10n.homeReorderDone),
            ),
          ],
        ),
      ],
    );
  }

  static String _titleFor(BuildContext context, HomeSectionKind kind) {
    final AppLocalizations l10n = context.l10n;
    return switch (kind) {
      HomeSectionKind.overdue => l10n.homeSectionOverdue,
      HomeSectionKind.todayTasks => l10n.homeSectionToday,
      HomeSectionKind.habits => l10n.homeSectionHabits,
      HomeSectionKind.resumeLearning => l10n.homeSectionResumeLearning,
      HomeSectionKind.focus => l10n.homeSectionFocus,
      HomeSectionKind.quickNote => l10n.homeSectionQuickNote,
      HomeSectionKind.progress => l10n.homeSectionProgress,
      HomeSectionKind.dailySummary => l10n.homeSectionDailySummary,
      HomeSectionKind.completed => l10n.homeSectionCompleted,
    };
  }
}

final class _ReorderRow extends StatelessWidget {
  const _ReorderRow({
    required this.index,
    required this.kind,
    required this.title,
    required this.hidden,
    required this.canMoveUp,
    required this.canMoveDown,
    required this.onMoveUp,
    required this.onMoveDown,
    required this.onToggleVisibility,
    super.key,
  });

  final int index;
  final HomeSectionKind kind;
  final String title;
  final bool hidden;
  final bool canMoveUp;
  final bool canMoveDown;
  final VoidCallback onMoveUp;
  final VoidCallback onMoveDown;
  final VoidCallback onToggleVisibility;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: ForgeSpacing.xxs),
      child: Row(
        children: <Widget>[
          // The handle is a plain, fully-opaque icon inside the drag listener —
          // NOT a disabled IconButton. As a button with `onPressed: null` it
          // rendered at the disabled opacity and did nothing when tapped, so the
          // whole reorder mode read as unimplemented even though dragging worked
          // and persisted. Keyboard and screen-reader users move sections with
          // the explicit up/down buttons beside it, so the handle itself is
          // legitimately drag-only; it keeps its 48 dp target and its tooltip.
          ReorderableDragStartListener(
            index: index,
            child: Tooltip(
              message: l10n.homeReorderDragHandle(title),
              child: const SizedBox(
                width: ForgeSizes.minimumInteractiveDimension,
                height: ForgeSizes.minimumInteractiveDimension,
                child: Center(child: Icon(Icons.drag_handle)),
              ),
            ),
          ),
          Expanded(
            child: Text(
              title,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                color: hidden
                    ? Theme.of(context).colorScheme.onSurfaceVariant
                    : null,
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.keyboard_arrow_up),
            tooltip: l10n.homeMoveSectionUp,
            onPressed: canMoveUp ? onMoveUp : null,
          ),
          IconButton(
            icon: const Icon(Icons.keyboard_arrow_down),
            tooltip: l10n.homeMoveSectionDown,
            onPressed: canMoveDown ? onMoveDown : null,
          ),
          IconButton(
            icon: Icon(hidden ? Icons.visibility_off : Icons.visibility),
            tooltip: hidden ? l10n.homeShowSection : l10n.homeHideSection,
            onPressed: onToggleVisibility,
          ),
        ],
      ),
    );
  }
}

/// One line of the glance: a decorative icon and an already-localized fact.
///
/// The text carries the whole meaning — the icon is a redundant cue and every
/// line is drawn in the same foreground role, so nothing here is carried by
/// colour or by a glyph alone (`NFR-A11Y-003`).
@immutable
final class _GlanceFact {
  const _GlanceFact({required this.icon, required this.text});

  final IconData icon;
  final String text;
}

/// The bounded contextual summary shown beside the stream at `expanded`/`large`
/// widths (`UXR-TDY-005`). It never opens an inspector and never mutates data.
///
/// ## It says what the hero cannot (`C10`)
///
/// The glance used to open with "0 of 2 tasks done today" while the hero
/// directly to its left said "0 of 2 forged today" — the same fact twice on one
/// screen. The tasks-done line is gone: the hero owns that number. What is left
/// is only what the hero has no way to say, in priority order:
///
///  1. **which dimensions are going cold**, and for how long — the most valuable
///     reading on the surface and the one the hero is silent about;
///  2. how many items are **overdue**;
///  3. how many **habits** due today are done;
///  4. whether a **focus** session is open;
///  5. how much has been forged across the **trailing heat window**.
///
/// It stays a summary rather than becoming a second dashboard: at most
/// [_maxFacts] lines ever render, at most [_maxCoolingFacts] of them cooling
/// dimensions, and a line whose data is absent simply does not render. Nothing
/// is invented — every line reads a field that is actually populated.
final class _TodayGlance extends StatelessWidget {
  const _TodayGlance({required this.content, super.key});

  final HomeTodayContent content;

  /// The most facts the glance ever shows. This is a *bounded* contextual
  /// summary (`UXR-TDY-005`): past four short lines a sidebar stops being read
  /// at a glance and starts being a dashboard.
  static const int _maxFacts = 4;

  /// The most cooling dimensions named individually. Three of the four
  /// dimensions can be cooling at once; naming two keeps the leading fact from
  /// filling the whole panel.
  static const int _maxCoolingFacts = 2;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final bool highContrast = MediaQuery.highContrastOf(context);
    // The same non-dominant ember micro-label heading every other instrument
    // panel uses — ember normally, `onSurface` under high contrast — so the
    // glance reads as part of the same set (`UXR-MTF-003`, `UXR-TKN-009`).
    // Measured on the panel base: 6.91:1 (dark), 4.58:1 (light).
    final Color headingAccent = ForgeSectionTokens.accent(
      colors,
      theme.extension<ForgeSemanticColors>(),
      highContrast: highContrast,
    );
    final List<_GlanceFact> facts = _facts(l10n);

    return Semantics(
      container: true,
      label: l10n.homeTodayGlance,
      // The glance was the only panel left on the home surface still rendering
      // as a flat `Card`, which is why it looked like it belonged to another
      // app. It is now worked metal like the strength panel and the heat strip
      // it sits beside — one metal level, with flat text rows inside, so the
      // two-level nesting cap holds (`A4`, `UXR-MTF-004`).
      child: ForgeMetalSurface(
        padding: const EdgeInsets.all(ForgeSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              ForgeTypography.microLabelText(l10n.homeTodayGlance),
              style: ForgeTypography.microLabel(
                theme.textTheme,
              ).copyWith(color: headingAccent),
            ),
            const SizedBox(height: ForgeSpacing.sm),
            if (facts.isEmpty)
              // Nothing measurable yet. The panel says so plainly rather than
              // rendering an empty frame or a fabricated zero.
              Text(
                l10n.homeSummaryNothingYet,
                style: theme.textTheme.bodyMedium,
              )
            else
              for (int i = 0; i < facts.length; i += 1) ...<Widget>[
                if (i > 0) const SizedBox(height: ForgeSpacing.xs),
                _GlanceRow(fact: facts[i]),
              ],
          ],
        ),
      ),
    );
  }

  /// The glance's facts in priority order, bounded to [_maxFacts]. Each entry is
  /// built only when the field behind it is genuinely populated.
  List<_GlanceFact> _facts(AppLocalizations l10n) {
    final TodayAgenda agenda = content.agenda;
    final List<_GlanceFact> facts = <_GlanceFact>[];

    // 1. Cooling dimensions lead: "which part of me is going cold?" is the
    //    question the hero metric cannot answer at all. Longest cold first.
    final List<DimensionActivity> cooling =
        content.dimensionActivity
            .where((DimensionActivity a) => a.isCoolingDown)
            .toList()
          ..sort(
            (DimensionActivity a, DimensionActivity b) =>
                b.daysSinceLastActivity!.compareTo(a.daysSinceLastActivity!),
          );
    for (final DimensionActivity activity in cooling.take(_maxCoolingFacts)) {
      facts.add(
        _GlanceFact(
          icon: Icons.ac_unit,
          text: l10n.homeGlanceCooling(
            _dimensionLabel(l10n, activity.dimension),
            activity.daysSinceLastActivity!,
          ),
        ),
      );
    }

    // 2. Overdue load — a count the hero's forged/planned ratio hides.
    if (agenda.overdue.isNotEmpty) {
      facts.add(
        _GlanceFact(
          icon: Icons.schedule_outlined,
          text: l10n.homeSummaryOverdue(agenda.overdue.length),
        ),
      );
    }

    // 3. Habits due versus done. The hero counts tasks only.
    final List<HabitOccurrenceSlot> habits = content.habitOccurrences;
    if (habits.isNotEmpty) {
      facts.add(
        _GlanceFact(
          icon: Icons.event_repeat_outlined,
          text: l10n.progressHabitsLabel(
            habits.where((HabitOccurrenceSlot h) => h.isCompleted).length,
            habits.length,
          ),
        ),
      );
    }

    // 4. An open focus session, running or paused — two distinct states.
    final FocusSlot? focus = content.focus;
    if (focus != null) {
      facts.add(
        _GlanceFact(
          icon: Icons.timer_outlined,
          text: focus.isRunning ? l10n.homeFocusRunning : l10n.homeFocusPaused,
        ),
      );
    }

    // 5. The trailing window's total. The strip beside it carries this only in
    //    its semantics label, so stating it here makes it readable as a number
    //    rather than as colour (`UXR-FND-007`).
    final HeatStreakWindow window = content.heatStreak;
    if (window.hasData) {
      facts.add(
        _GlanceFact(
          icon: Icons.local_fire_department_outlined,
          text: l10n.homeGlanceHeatTrail(window.total, window.days.length),
        ),
      );
    }

    return facts.take(_maxFacts).toList(growable: false);
  }

  /// The already-localized name of a forged dimension, shared with the strength
  /// panel so one dimension is never named two ways on one screen.
  static String _dimensionLabel(
    AppLocalizations l10n,
    HomeDimension dimension,
  ) => switch (dimension) {
    HomeDimension.work => l10n.homeDimensionWork,
    HomeDimension.habits => l10n.homeDimensionHabits,
    HomeDimension.study => l10n.homeDimensionStudy,
    HomeDimension.fitness => l10n.homeDimensionFitness,
  };
}

/// One glance line. Flat by construction: the panel above it is the only tonal
/// level (`UXR-MTF-004`).
final class _GlanceRow extends StatelessWidget {
  const _GlanceRow({required this.fact});

  final _GlanceFact fact;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        ExcludeSemantics(
          child: Icon(
            fact.icon,
            size: ForgeSpacing.md,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(width: ForgeSpacing.xs),
        // The fact wraps rather than being clipped or shrunk, including at 200%
        // text scale (`UXR-TKN-005`).
        Expanded(child: Text(fact.text, style: theme.textTheme.bodyMedium)),
      ],
    );
  }
}

/// A lightweight [SectionIntents] adapter over optional callbacks. Today's
/// sections never enter the error state, so retry is a no-op.
final class _SectionIntentsAdapter implements SectionIntents {
  const _SectionIntentsAdapter({this.onAction, this.onCollapse});

  final VoidCallback? onAction;
  final VoidCallback? onCollapse;

  @override
  void actionInvoked() => onAction?.call();

  @override
  void collapseToggled() => onCollapse?.call();

  @override
  void retryRequested() {}
}

/// A [ProgressViewIntents] adapter that surfaces the explainable-metric detail.
final class _ProgressIntentsAdapter implements ProgressViewIntents {
  const _ProgressIntentsAdapter(this.onDetail);

  final VoidCallback onDetail;

  @override
  void detailRequested() => onDetail();
}

final class _SyncStatusLabel extends StatelessWidget {
  const _SyncStatusLabel({required this.status});

  final HomeSyncStatus status;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    // Today surfaces the *remote* sync state through the shared save/sync
    // contract, kept textually distinct from local truth ("Saved on this
    // device …") so a failed sync never implies lost local work
    // (`UXR-FBK-002`). Local-only and pending are routine and stay silent;
    // only a sync error announces once (`UXR-FBK-001`, `UXR-A11Y-005`).
    final RemoteSyncState remote = switch (status) {
      HomeSyncStatus.localOnly => RemoteSyncState.localOnly,
      HomeSyncStatus.pendingSync => RemoteSyncState.pending,
      HomeSyncStatus.syncError => RemoteSyncState.error,
    };
    return Padding(
      padding: const EdgeInsets.only(top: ForgeSpacing.sm),
      child: Align(
        alignment: Alignment.centerLeft,
        child: StatusIndicator(
          state: remoteSyncStatusViewState(
            remote,
            RemoteSyncStatusStrings(
              localOnly: l10n.homeSyncLocalOnly,
              pending: l10n.homeSyncPending,
              synced: l10n.homeSyncLocalOnly,
              error: l10n.homeSyncError,
              conflict: l10n.homeSyncError,
            ),
          ),
          intents: const CallbackStatusIndicatorIntents(),
        ),
      ),
    );
  }
}

final class _EmptyToday extends StatelessWidget {
  const _EmptyToday();

  @override
  Widget build(BuildContext context) {
    // An empty Today is an unlit forge, not a failure: it names the surface,
    // says what it is for, and points at the one action that lights it (`E3`).
    // The action itself stays the inline capture field above, which is the
    // primary control on this screen, so no competing button is added here.
    return ForgeEmptyState(
      compact: true,
      eyebrow: context.l10n.todayHeading,
      title: context.l10n.homeEmptyTitle,
      body: context.l10n.homeEmptyBody,
    );
  }
}

final class _TodaySkeleton extends StatelessWidget {
  const _TodaySkeleton();

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: context.l10n.todayHeading,
      child: const Padding(
        padding: EdgeInsets.symmetric(vertical: ForgeSpacing.xl),
        child: Center(child: CircularProgressIndicator()),
      ),
    );
  }
}
