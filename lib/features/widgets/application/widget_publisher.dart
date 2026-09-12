/// Publishes redacted, versioned widget snapshots from the app's local state
/// (R-WIDGET-002, R-WIDGET-004).
///
/// This is the app-side driver that turns local canonical state into the
/// glanceable snapshots the native home-screen widgets render from. It runs on
/// launch, on resume, and after a committed change, so a widget reflects the app
/// without ever opening the encrypted database.
///
/// ## What was broken
///
/// Two defects made every widget except Today's tasks permanently useless:
///
///  1. **Only two of the five surfaces were ever published** — `todayTasks` with
///     real data and `habitChecklist` as a deliberately empty shell. Quick note,
///     the focus countdown and roadmap progress had **no publish path at all**,
///     so their shared-container slot stayed empty forever. A native provider
///     reading an absent snapshot falls back to its "open Forge" placeholder,
///     which is exactly what a user saw after adding a Focus widget: a titled
///     card that never showed anything and never could.
///  2. **Nothing called this class.** The only caller was the Settings "Refresh
///     widgets now" button, so even Today's tasks were blank until the user
///     found a button they had no reason to look for.
///
/// Every surface now has a real projection, and the surfaces are covered by an
/// exhaustive `switch` so a new one cannot be added without deciding what it
/// shows.
///
/// ## Trust and cost
///
/// Every publish is lock-aware: when the app-lock session is locked OR the user
/// enabled "hide widget previews", the snapshot is redacted — no titles, no
/// counts (R-WIDGET-004). Each surface reads through an exported application
/// contract, never another feature's repositories, and an unwired contract
/// publishes an honest empty surface rather than nothing at all. Every read is
/// individually guarded, so one failing projection cannot stop the others.
library;

import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/core/security/app_lock.dart';
import 'package:forge/features/goals/application/goal_progress_contract.dart';
import 'package:forge/features/habits/application/habit_query_service.dart';
import 'package:forge/features/notes/application/note_recent_read_contract.dart';
import 'package:forge/features/tasks/application/task_query_service.dart';
import 'package:forge/features/widgets/application/widget_bridge.dart';
import 'package:forge/features/widgets/application/widget_snapshot_builder.dart';
import 'package:forge/features/widgets/domain/widget_preferences.dart';
import 'package:forge/features/widgets/domain/widget_snapshot.dart';
import 'package:forge/features/widgets/domain/widget_surface.dart';

/// The minimal focus reading a countdown widget needs.
///
/// Declared here rather than importing the focus feature's Today contract so the
/// widgets feature depends on one narrow shape it fully uses.
typedef FocusCountdownReader =
    Future<WidgetFocusReading?> Function(ProfileId profileId);

/// A running or paused focus session, reduced to what a widget can render.
final class WidgetFocusReading {
  const WidgetFocusReading({
    required this.label,
    required this.remainingSeconds,
    required this.isRunning,
    this.countsDown = false,
  });

  final String label;

  /// Seconds left for an interval session, or elapsed seconds counting up when
  /// the session has no planned length. Never negative.
  final int remainingSeconds;

  final bool isRunning;

  /// Whether [remainingSeconds] runs down to zero (a timed interval) rather than
  /// up from it (an open-ended stopwatch). The native widget renders the clock
  /// itself, so it needs the direction as well as the number.
  final bool countsDown;
}

final class WidgetPublisher {
  const WidgetPublisher({
    required this.bridge,
    required this.builder,
    required this.clock,
    required this.taskQuery,
    required this.lock,
    this.habits,
    this.notes,
    this.goals,
    this.focus,
    this.preferences = WidgetPreferences.defaults,
  });

  final WidgetBridge bridge;
  final WidgetSnapshotBuilder builder;
  final Clock clock;
  final TaskQueryService taskQuery;
  final AppLockGate lock;

  /// Today's habit checklist. Null before habits are wired; the surface then
  /// publishes empty instead of being skipped.
  final HabitQueryService? habits;

  /// The most recent notes for the Quick Note surface.
  final NoteRecentReadContract? notes;

  /// Derived per-goal progress for the Roadmap Progress surface.
  final GoalProgressReadContract? goals;

  /// The open focus session for the countdown surface.
  final FocusCountdownReader? focus;

  /// Per-surface row limits. The launcher picks the widget's height, so a
  /// snapshot longer than the widget is simply clipped — the user's chosen
  /// density is applied here, at publish time, rather than hoped for.
  final WidgetPreferences preferences;

  /// Rebuilds and publishes **every** surface for [profileId].
  ///
  /// Best-effort and non-throwing: a failure to read or publish one surface is
  /// contained so a refresh never surfaces as an unhandled error, and never
  /// leaves the remaining surfaces unpublished.
  Future<Set<WidgetSurface>> publishAll(ProfileId profileId) async {
    final bool contentVisible = lock.widgetPreviewVisible();
    final Set<WidgetSurface> failures = <WidgetSurface>{};
    for (final WidgetSurface surface in WidgetSurface.values) {
      final bool published = await _publish(
        surface,
        profileId,
        contentVisible: contentVisible,
      );
      if (!published) {
        failures.add(surface);
      }
    }
    return failures;
  }

  /// Publishes one surface. Exhaustive over [WidgetSurface] so adding a surface
  /// without a projection is a compile error, not a silently blank widget.
  Future<bool> _publish(
    WidgetSurface surface,
    ProfileId profileId, {
    required bool contentVisible,
  }) async {
    List<WidgetSnapshotItem> items = const <WidgetSnapshotItem>[];
    if (contentVisible) {
      try {
        items = await switch (surface) {
          WidgetSurface.todayTasks => _todayTasks(profileId),
          WidgetSurface.habitChecklist => _habitChecklist(profileId),
          WidgetSurface.quickNote => _quickNote(profileId),
          WidgetSurface.studyFocusCountdown => _focusCountdown(profileId),
          WidgetSurface.roadmapProgress => _roadmapProgress(profileId),
        };
      } on Object {
        // An empty but valid snapshot beats no snapshot: the widget shows its
        // honest "nothing to show" state instead of the "open Forge" fallback
        // that means "Forge has never spoken to me".
        items = const <WidgetSnapshotItem>[];
      }
      final int limit = preferences.rowLimitFor(surface);
      if (items.length > limit) {
        items = items.take(limit).toList(growable: false);
      }
    }
    try {
      await bridge.publish(
        builder.build(
          surface: surface,
          profileId: profileId,
          items: items,
          contentVisible: contentVisible,
        ),
      );
      return true;
    } on Object {
      return false;
    }
  }

  Future<List<WidgetSnapshotItem>> _todayTasks(ProfileId profileId) async {
    final DateTime nowUtc = clock.utcNow().toUtc();
    final DateTime start = DateTime.utc(nowUtc.year, nowUtc.month, nowUtc.day);
    final TodayAgenda agenda = await taskQuery.todayAgenda(
      profileId: profileId,
      currentPlanningDate: _isoDate(start),
      dayStartUtcMicros: start.microsecondsSinceEpoch,
      nowUtcMicros: nowUtc.microsecondsSinceEpoch,
    );
    // Overdue first, then due today — the actionable set a glance needs.
    return <TaskSummary>[...agenda.overdue, ...agenda.dueToday]
        .map(
          (TaskSummary t) => WidgetSnapshotItem(
            id: t.id,
            title: t.title,
            subtitle: t.isOverdue ? 'Overdue' : null,
            isComplete: t.isCompleted,
          ),
        )
        .toList(growable: false);
  }

  Future<List<WidgetSnapshotItem>> _habitChecklist(ProfileId profileId) async {
    final HabitQueryService? service = habits;
    if (service == null) {
      return const <WidgetSnapshotItem>[];
    }
    final DateTime nowUtc = clock.utcNow().toUtc();
    final List<HabitTodayEntry> entries = await service.todayChecklist(
      profileId: profileId,
      onDate: LocalDate(nowUtc.year, nowUtc.month, nowUtc.day),
    );
    return entries
        .map(
          (HabitTodayEntry e) => WidgetSnapshotItem(
            id: e.habitId,
            title: e.title,
            // A paused habit is neutral, never a miss (R-HABIT-004/006).
            subtitle: e.isPaused ? 'Paused' : null,
            isComplete: e.statusWire == 'completed',
          ),
        )
        .toList(growable: false);
  }

  Future<List<WidgetSnapshotItem>> _quickNote(ProfileId profileId) async {
    final NoteRecentReadContract? service = notes;
    if (service == null) {
      return const <WidgetSnapshotItem>[];
    }
    final List<RecentNoteView> recent = await service.recentNotes(
      profileId: profileId,
    );
    return recent
        .map(
          (RecentNoteView n) => WidgetSnapshotItem(
            id: n.noteId,
            title: n.title,
            subtitle: n.preview,
          ),
        )
        .toList(growable: false);
  }

  Future<List<WidgetSnapshotItem>> _focusCountdown(ProfileId profileId) async {
    final FocusCountdownReader? reader = focus;
    if (reader == null) {
      return const <WidgetSnapshotItem>[];
    }
    final WidgetFocusReading? reading = await reader(profileId);
    if (reading == null) {
      return const <WidgetSnapshotItem>[];
    }
    return <WidgetSnapshotItem>[
      WidgetSnapshotItem(
        id: 'focus-session',
        title: reading.label,
        // The native side renders a live countdown from this, so a paused
        // session must say so rather than appear to be ticking.
        subtitle: reading.isRunning ? null : 'Paused',
        countdownRemainingSeconds: reading.remainingSeconds,
        countdownCountsDown: reading.countsDown,
      ),
    ];
  }

  Future<List<WidgetSnapshotItem>> _roadmapProgress(ProfileId profileId) async {
    final GoalProgressReadContract? service = goals;
    if (service == null) {
      return const <WidgetSnapshotItem>[];
    }
    final GoalProgressReadResult result = await service.activeGoalProgress(
      profileId,
    );
    return result.goals
        .map(
          (GoalDerivedProgress g) => WidgetSnapshotItem(
            id: g.goalId,
            title: g.title,
            subtitle: _percentLabel(g),
          ),
        )
        .toList(growable: false);
  }

  /// A plain-English share of the goal's own eligible roadmap weight. Stated as
  /// a percentage of real topics, never as an opaque score.
  static String? _percentLabel(GoalDerivedProgress goal) {
    final num eligible = goal.eligibleWeight;
    if (eligible <= 0) {
      return null;
    }
    final int percent = ((goal.completedWeight / eligible) * 100).round();
    return '$percent% done';
  }

  static String _isoDate(DateTime day) =>
      '${day.year.toString().padLeft(4, '0')}-'
      '${day.month.toString().padLeft(2, '0')}-'
      '${day.day.toString().padLeft(2, '0')}';
}
