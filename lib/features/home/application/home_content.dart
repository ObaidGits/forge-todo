import 'package:forge/features/tasks/application/task_query_service.dart';

/// A compact progress ring derived from the user's own records (R-HOME-001).
///
/// Every ring names its metric policy version, range, and numerator/denominator
/// and defines its missing-data behaviour, so it is never an opaque score
/// (R-INSIGHT-005, ux-design Data Models). When [total] is zero the ring has no
/// computable value and the view shows "no data" rather than 0%.
final class HomeProgressRing {
  const HomeProgressRing({
    required this.id,
    required this.completed,
    required this.total,
    this.metricPolicyVersion = 'v1',
  });

  /// Stable ring id, e.g. `tasks_today`, used for keys and semantics.
  final String id;

  /// Numerator: completed eligible items.
  final int completed;

  /// Denominator: all eligible items in range.
  final int total;

  final String metricPolicyVersion;

  bool get hasData => total > 0;

  /// Completion fraction in `0..1`, or `0` when there is no data (the view must
  /// consult [hasData] to distinguish "no data" from "0% complete").
  double get fraction => total == 0 ? 0 : completed / total;
}

/// The active study recommendation surfaced on Today (R-HOME-001, R-LEARN-003).
///
/// It names the Learning Resource to resume and, when the resource still has an
/// incomplete item, the resume point resolved without mutating it (R-LEARN-003).
/// It is null when there is nothing to resume, in which case the section
/// collapses (R-HOME-002). Home fills this slot from the learning feature's
/// exported resume contract (design.md §4).
final class StudyRecommendationSlot {
  const StudyRecommendationSlot({
    required this.resourceId,
    required this.title,
    this.resumeItemId,
    this.resumeItemTitle,
    this.reason = 'in_progress',
  });

  /// The Learning Resource to resume (opaque id; opens `/learn/<id>`).
  final String resourceId;

  /// The resource's display title.
  final String title;

  /// The eligible incomplete item to resume, or null when the recommendation is
  /// the resource itself.
  final String? resumeItemId;

  /// The resume item's display title, when [resumeItemId] is set.
  final String? resumeItemTitle;

  /// Why this was chosen: `last_studied`, `first_incomplete`, or `in_progress`.
  final String reason;
}

/// The active focus session surfaced on Today (R-HOME-001, R-HOME-003).
///
/// Focus sessions are started ad hoc rather than scheduled, so there is no
/// "next" session; this slot is present only when a single open (running or
/// paused) session exists and is null otherwise, in which case the focus
/// section offers to start one (R-HOME-002, R-HOME-003). Duration is reported as
/// durable anchors only — the running segment is derived by the timer UI, never
/// stored as a ticking value (R-FOCUS-002).
final class FocusSlot {
  const FocusSlot({
    required this.sessionId,
    required this.statusWire,
    required this.modeWire,
    required this.accumulatedDurationSec,
    required this.wallAnchorUtc,
    this.plannedDurationSec,
    this.linkLabel,
  });

  /// The opaque focus session id (opens `/focus/<id>`).
  final String sessionId;

  /// Stable session status wire value: `running` or `paused`.
  final String statusWire;

  /// Stable session mode wire value: `count_up` or `interval`.
  final String modeWire;

  /// Whole seconds of work completed by previously-closed segments.
  final int accumulatedDurationSec;

  /// The wall-clock anchor (UTC micros) of the current running segment
  /// (R-FOCUS-002). Carried so Today can derive live elapsed time from durable
  /// state instead of rendering the accumulated anchor, which is zero until the
  /// first pause.
  final int wallAnchorUtc;

  /// The planned length in whole seconds for an interval session; null for a
  /// count-up session.
  final int? plannedDurationSec;

  /// A short label for the linked entity, or null when the session has no link.
  final String? linkLabel;

  bool get isRunning => statusWire == 'running';
  bool get isPaused => statusWire == 'paused';

  /// True elapsed whole seconds at wall instant [nowUtcMicros] (R-FOCUS-002).
  /// Running adds the wall time since [wallAnchorUtc]; paused reports the
  /// durable anchor. Never negative.
  int elapsedSecAt(int nowUtcMicros) {
    if (!isRunning) {
      return accumulatedDurationSec;
    }
    final int deltaSec = (nowUtcMicros - wallAnchorUtc) ~/ 1000000;
    return accumulatedDurationSec + (deltaSec < 0 ? 0 : deltaSec);
  }
}

/// A placeholder for today's quick note (R-HOME-001).
///
/// Notes land Wave 4; null in the tasks era.
final class QuickNoteSlot {
  const QuickNoteSlot({required this.noteId, required this.preview});

  final String noteId;
  final String preview;
}

/// A single habit occurrence on Today's checklist (R-HOME-001, R-HOME-003,
/// R-HABIT-003).
///
/// It carries everything the Today check-in control needs to render and act
/// without importing the habits domain: the target kind picks the control
/// (boolean toggle, numeric add, abstinence slip), the status and normalized
/// total describe progress, and the paused flag keeps a paused occurrence
/// neutral rather than a miss (R-HABIT-004, R-HABIT-006). Home fills this from
/// the habits feature's exported `todayChecklist` contract.
final class HabitOccurrenceSlot {
  const HabitOccurrenceSlot({
    required this.habitId,
    required this.title,
    required this.onDateIso,
    required this.occurrenceKey,
    required this.statusWire,
    required this.targetKindWire,
    required this.normalizedTotal,
    required this.isPaused,
    this.targetValue,
    this.unit,
    this.displayUnit,
  });

  final String habitId;
  final String title;

  /// The local date (`YYYY-MM-DD`) this occurrence applies to.
  final String onDateIso;

  /// The deterministic occurrence key (dated ISO date or `week`/`month` key).
  final String occurrenceKey;

  /// Stable occurrence status wire value: `open`, `completed`, `missed`,
  /// `skipped`.
  final String statusWire;

  /// Stable target-kind wire value used to pick the check-in control.
  final String targetKindWire;

  /// Accumulated normalized total for numeric kinds (0 otherwise).
  final int normalizedTotal;

  /// True when this occurrence's anchor is paused; shown as a neutral paused
  /// chip and never treated as a miss (R-HABIT-004).
  final bool isPaused;

  /// The numeric target (canonical seconds for duration, canonical units for
  /// quantity, positive integer for count); null for boolean/abstinence.
  final int? targetValue;

  /// The required unit for a quantity target; null otherwise.
  final String? unit;

  /// The preserved display unit for a duration target; null otherwise.
  final String? displayUnit;

  bool get isCompleted => statusWire == 'completed';
  bool get isSkipped => statusWire == 'skipped';
  bool get isNumeric =>
      targetKindWire == 'count' ||
      targetKindWire == 'duration' ||
      targetKindWire == 'quantity';
}

/// One of the four measurable dimensions of the person being forged: the
/// strength panel's Work / Habits / Study / Fitness rows.
///
/// The enum is the stable identity Home uses to pair a dimension's today
/// reading with its activity recency; the visible label is chosen by the view.
enum HomeDimension {
  work,
  habits,
  study,
  fitness;

  /// Stable wire value, used for keys and semantics.
  String get wire => name;
}

/// How recently a dimension was worked, so the strength panel can say what is
/// going cold (R-HOME-001, `UXR-FND-007`).
///
/// This is the honest inverse of heat. It reports three genuinely different
/// states and never blurs them together:
///
///  * **unavailable** — no wired data source at all ([available] false). The
///    dimension is not cold, it is simply not measured.
///  * **no data yet** — a wired source that has never recorded anything
///    ([lastActivityDateIso] null). "Nothing logged ever" is not "cold for N
///    days" and MUST NOT be rendered as one.
///  * **cooling down** — a wired source whose last activity is
///    [coolingThresholdDays] or more days before the current planning date.
///
/// [daysSinceLastActivity] is measured against the caller's current planning
/// date, never against a wall clock, so it is deterministic and reproducible.
final class DimensionActivity {
  const DimensionActivity({
    required this.dimension,
    this.available = true,
    this.lastActivityDateIso,
    this.daysSinceLastActivity,
  });

  /// A dimension with no wired data source. It reports honestly rather than
  /// implying neglect.
  const DimensionActivity.unavailable(this.dimension)
    : available = false,
      lastActivityDateIso = null,
      daysSinceLastActivity = null;

  /// The number of days without activity after which a dimension reads as
  /// cooling down. Three days is the threshold: a day off is rest, a long gap
  /// is information.
  static const int coolingThresholdDays = 3;

  final HomeDimension dimension;

  /// False when the dimension has no wired source in this build.
  final bool available;

  /// The most recent local date (`YYYY-MM-DD`) on which anything was logged for
  /// this dimension, or null when nothing ever was.
  final String? lastActivityDateIso;

  /// Whole days from [lastActivityDateIso] to the current planning date (0 when
  /// the last activity was today). Null when there is no last activity or no
  /// source.
  final int? daysSinceLastActivity;

  /// True when a wired source has recorded at least one activity.
  bool get hasEverBeenActive => available && lastActivityDateIso != null;

  /// True when a wired source has never recorded anything — "no data yet",
  /// which is a different statement from cooling down.
  bool get hasNoDataYet => available && lastActivityDateIso == null;

  /// True when the dimension has been untouched for [coolingThresholdDays] or
  /// more days. Exactly three days is cooling; two days is not.
  bool get isCoolingDown {
    final int? days = daysSinceLastActivity;
    return available && days != null && days >= coolingThresholdDays;
  }
}

/// One day of the heat streak strip: a local date and the number of forged units
/// recorded on it (R-HOME-001, `UXR-FND-007`).
///
/// The count is the honest numerator — tasks completed plus habit occurrences
/// completed plus study, focus, and workout sessions logged on that day — and it
/// is always recoverable next to the colour, never replaced by it.
final class HeatStreakDay {
  const HeatStreakDay({required this.dateIso, required this.forged});

  /// The local date (`YYYY-MM-DD`) this cell represents.
  final String dateIso;

  /// Units forged on this day. Zero is a real, recorded zero.
  final int forged;

  /// True when nothing was forged — cold steel, visually distinct from a
  /// low-but-nonzero day.
  bool get isCold => forged == 0;
}

/// The trailing window of daily forged volume behind the strength panel
/// (R-HOME-001).
///
/// Days are ordered oldest → newest and the window is self-relative: a day's
/// heat is its count over [maximum], the window's own busiest day, so the strip
/// never implies an invented target the user never set. When [maximum] is zero
/// every day is genuinely cold and the strip says so rather than shading noise.
final class HeatStreakWindow {
  const HeatStreakWindow({required this.days, this.metricPolicyVersion = 'v1'});

  const HeatStreakWindow.empty()
    : days = const <HeatStreakDay>[],
      metricPolicyVersion = 'v1';

  /// The window's days, oldest first.
  final List<HeatStreakDay> days;

  /// The named metric policy the counts were computed under (`UXR-FND-007`).
  final String metricPolicyVersion;

  /// Total units forged across the window.
  int get total => days.fold(0, (int a, HeatStreakDay d) => a + d.forged);

  /// The busiest day's count — the normalization denominator.
  int get maximum =>
      days.fold(0, (int a, HeatStreakDay d) => d.forged > a ? d.forged : a);

  /// True when at least one day in the window has activity.
  bool get hasData => maximum > 0;

  /// The self-relative heat fraction (`0..1`) for [day]: its count over the
  /// window [maximum]. Zero when the whole window is cold.
  double fractionOf(HeatStreakDay day) =>
      maximum == 0 ? 0 : (day.forged / maximum).clamp(0.0, 1.0);
}

/// Non-blocking replication status shown as a quiet indicator (R-HOME-005).
///
/// Optional sync lands Wave 8; MVP is local-only. It never blocks content and
/// never replaces cached content with an error.
enum HomeSyncStatus {
  /// No sync configured — all work is local canonical projection.
  localOnly,

  /// Local changes saved; sync pending (Wave 8+).
  pendingSync,

  /// Sync reported an error; content still shown (Wave 8+).
  syncError,
}

/// The fully reconstructed Today content (R-HOME-001).
///
/// Every field is derived from the local Drift generation, so it is available
/// immediately and offline (R-GEN-001, R-HOME-005). Slots for not-yet-shipped
/// modules are empty/null and their sections collapse (R-HOME-002).
final class HomeTodayContent {
  const HomeTodayContent({
    required this.agenda,
    required this.progressRings,
    this.habitOccurrences = const <HabitOccurrenceSlot>[],
    this.studyRecommendation,
    this.focus,
    this.quickNote,
    this.dimensionActivity = const <DimensionActivity>[],
    this.heatStreak = const HeatStreakWindow.empty(),
    this.syncStatus = HomeSyncStatus.localOnly,
  });

  const HomeTodayContent.empty()
    : agenda = const TodayAgenda.empty(),
      progressRings = const <HomeProgressRing>[],
      habitOccurrences = const <HabitOccurrenceSlot>[],
      studyRecommendation = null,
      focus = null,
      quickNote = null,
      dimensionActivity = const <DimensionActivity>[],
      heatStreak = const HeatStreakWindow.empty(),
      syncStatus = HomeSyncStatus.localOnly;

  final TodayAgenda agenda;
  final List<HomeProgressRing> progressRings;
  final List<HabitOccurrenceSlot> habitOccurrences;
  final StudyRecommendationSlot? studyRecommendation;
  final FocusSlot? focus;
  final QuickNoteSlot? quickNote;

  /// Activity recency for each forged dimension, in strength-panel order
  /// (R-HOME-001). Empty before the read stack is wired.
  final List<DimensionActivity> dimensionActivity;

  /// The trailing daily forged-volume window behind the strength panel.
  final HeatStreakWindow heatStreak;

  final HomeSyncStatus syncStatus;

  /// The activity reading for [dimension], or null when it was not projected.
  DimensionActivity? activityFor(HomeDimension dimension) {
    for (final DimensionActivity activity in dimensionActivity) {
      if (activity.dimension == dimension) {
        return activity;
      }
    }
    return null;
  }
}
