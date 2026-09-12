import 'package:forge/core/application/daily_activity.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/features/fitness/application/fitness_activity_contract.dart';
import 'package:forge/features/focus/application/focus_activity_contract.dart';
import 'package:forge/features/focus/application/focus_today_contract.dart';
import 'package:forge/features/habits/application/habit_query_service.dart';
import 'package:forge/features/home/application/home_content.dart';
import 'package:forge/features/learning/application/learning_activity_contract.dart';
import 'package:forge/features/learning/application/learning_resume_contract.dart';
import 'package:forge/features/tasks/application/task_query_service.dart';

/// Composes the Today content from feature application contracts (R-HOME-001).
///
/// It depends only on other features' *application* contracts ([TaskQueryService],
/// [LearningResumeContract], [HabitQueryService], [FocusTodayContract], and
/// [FitnessActivityContract]),
/// never their domain or infrastructure (design.md §4). Progressive slots are
/// wired here as their features ship; a slot whose contract is not provided is
/// empty/null and its section collapses (R-HOME-002). Everything is
/// reconstructed from Drift and therefore available offline (R-GEN-001,
/// R-HOME-005).
final class HomeQueryService {
  const HomeQueryService(
    this._tasks, {
    this.learning,
    this.habits,
    this.focus,
    this.learningActivity,
    this.focusActivity,
    this.fitnessActivity,
  });

  /// The number of days the heat streak strip covers, ending on the current
  /// planning date. Thirty days is long enough to show a rhythm and short
  /// enough that every day stays legible in one compact strip.
  static const int heatStreakDays = 30;

  final TaskQueryService _tasks;

  /// The learning feature's exported resume contract, or null before learning
  /// is wired. When present, Today surfaces the active study recommendation
  /// without mutating the resource (R-HOME-001, R-LEARN-003).
  final LearningResumeContract? learning;

  /// The habits feature's exported read contract, or null before habits are
  /// wired. When present, Today surfaces today's habit checklist and a habit
  /// consistency ring (R-HOME-001, R-HABIT-003, R-HABIT-007).
  final HabitQueryService? habits;

  /// The focus feature's exported Today contract, or null before focus is
  /// wired. When present, Today surfaces the active focus session
  /// (R-HOME-001, R-FOCUS-001..003).
  final FocusTodayContract? focus;

  /// The learning feature's exported per-day study-activity contract, or null
  /// before learning is wired. When present it feeds the Study dimension's
  /// cooling-down reading and contributes study sessions to the heat streak
  /// strip (R-HOME-001).
  final LearningActivityContract? learningActivity;

  /// The focus feature's exported per-day activity contract, or null before
  /// focus is wired. When present its logged sessions contribute to the heat
  /// streak strip (R-HOME-001).
  final FocusActivityContract? focusActivity;

  /// The fitness feature's exported per-day activity contract, or null before
  /// fitness is wired. When present it feeds the Fitness dimension's
  /// cooling-down reading and contributes logged workout sessions to the heat
  /// streak strip (R-HOME-001, R-FIT-001).
  final FitnessActivityContract? fitnessActivity;

  Future<HomeTodayContent> today({
    required ProfileId profileId,
    required String currentPlanningDate,
    required int dayStartUtcMicros,
    required int nowUtcMicros,
    LifeAreaId? lifeAreaId,
  }) async {
    final TodayAgenda agenda = await _tasks.todayAgenda(
      profileId: profileId,
      currentPlanningDate: currentPlanningDate,
      dayStartUtcMicros: dayStartUtcMicros,
      nowUtcMicros: nowUtcMicros,
      lifeAreaId: lifeAreaId,
    );

    final List<HabitOccurrenceSlot> habitSlots = await _habitOccurrences(
      profileId,
      currentPlanningDate,
    );

    // One planning-day grid shared by every per-day projection, built from the
    // caller's planning date and day boundary — never from `DateTime.now()`.
    final ActivityWindow window = ActivityWindow.endingAt(
      lastDateIso: currentPlanningDate,
      lastDayStartUtcMicros: dayStartUtcMicros,
      dayCount: heatStreakDays,
    );

    // One query per wired feature over the whole window (never one per day).
    final DailyActivity taskActivity = await _tasks.dailyActivity(
      profileId: profileId,
      window: window,
      lifeAreaId: lifeAreaId,
    );
    final DailyActivity? habitActivity = await habits?.dailyActivity(
      profileId: profileId,
      window: window,
    );
    final DailyActivity? studyActivity = await learningActivity?.dailyActivity(
      profileId,
      window: window,
      lifeAreaId: lifeAreaId,
    );
    final DailyActivity? sessionActivity = await focusActivity?.dailyActivity(
      profileId,
      window: window,
      lifeAreaId: lifeAreaId,
    );
    final DailyActivity? workoutActivity = await fitnessActivity?.dailyActivity(
      profileId,
      window: window,
      lifeAreaId: lifeAreaId,
    );

    return HomeTodayContent(
      agenda: agenda,
      progressRings: <HomeProgressRing>[
        _tasksTodayRing(agenda),
        if (habitSlots.isNotEmpty) _habitsTodayRing(habitSlots),
      ],
      habitOccurrences: habitSlots,
      studyRecommendation: await _studyRecommendation(profileId, lifeAreaId),
      focus: await _focusSlot(profileId, lifeAreaId),
      dimensionActivity: <DimensionActivity>[
        _activity(HomeDimension.work, taskActivity, currentPlanningDate),
        _activity(HomeDimension.habits, habitActivity, currentPlanningDate),
        _activity(HomeDimension.study, studyActivity, currentPlanningDate),
        // Fitness reads from logged workout sessions when wired, and still
        // reports unavailable rather than cold when it is not, so the panel
        // never implies neglected effort that was never measurable
        // (`UXR-FND-007`).
        _activity(HomeDimension.fitness, workoutActivity, currentPlanningDate),
      ],
      heatStreak: _heatStreak(<DailyActivity?>[
        taskActivity,
        habitActivity,
        studyActivity,
        sessionActivity,
        workoutActivity,
      ]),
    );
  }

  /// Maps a feature's per-day projection onto a dimension's activity reading.
  ///
  /// A null [activity] means the dimension has no wired source, which is
  /// reported as unavailable — never as a cold dimension. "Days since" is
  /// measured from the last activity date to [currentPlanningDate], so the
  /// reading is deterministic and never consults a wall clock.
  DimensionActivity _activity(
    HomeDimension dimension,
    DailyActivity? activity,
    String currentPlanningDate,
  ) {
    if (activity == null) {
      return DimensionActivity.unavailable(dimension);
    }
    final String? last = activity.lastActiveDateIso;
    return DimensionActivity(
      dimension: dimension,
      lastActivityDateIso: last,
      daysSinceLastActivity: last == null
          ? null
          : _daysBetween(
              LocalDate.parse(last),
              LocalDate.parse(currentPlanningDate),
            ).clamp(0, 1 << 30),
    );
  }

  /// Sums every wired feature's per-day counts into the cross-app strip: tasks
  /// completed + habit occurrences completed + study, focus, and workout
  /// sessions logged, day by day. Unwired features simply contribute nothing.
  HeatStreakWindow _heatStreak(List<DailyActivity?> sources) {
    DailyActivity? merged;
    for (final DailyActivity? source in sources) {
      if (source == null) {
        continue;
      }
      merged = merged == null ? source : merged.mergedWith(source);
    }
    if (merged == null) {
      return const HeatStreakWindow.empty();
    }
    final DailyActivity totals = merged;
    return HeatStreakWindow(
      days: <HeatStreakDay>[
        for (int i = 0; i < totals.window.length; i += 1)
          HeatStreakDay(
            dateIso: totals.window.days[i].dateIso,
            forged: totals.counts[i],
          ),
      ],
    );
  }

  /// Whole days from [from] to [to] on the proleptic-Gregorian calendar.
  static int _daysBetween(LocalDate from, LocalDate to) => DateTime.utc(
    to.year,
    to.month,
    to.day,
  ).difference(DateTime.utc(from.year, from.month, from.day)).inDays;

  /// Resolves the Today active-study recommendation from the learning resume
  /// contract, mapping it onto the forward-compatible slot. Null when learning
  /// is not wired or there is nothing to resume (R-HOME-001, R-LEARN-003).
  Future<StudyRecommendationSlot?> _studyRecommendation(
    ProfileId profileId,
    LifeAreaId? lifeAreaId,
  ) async {
    final LearningResumeContract? resume = learning;
    if (resume == null) {
      return null;
    }
    final StudyRecommendation? recommendation = await resume
        .activeStudyRecommendation(profileId, lifeAreaId: lifeAreaId);
    if (recommendation == null) {
      return null;
    }
    return StudyRecommendationSlot(
      resourceId: recommendation.resourceId,
      title: recommendation.resourceTitle,
      resumeItemId: recommendation.resumeItemId,
      resumeItemTitle: recommendation.resumeItemTitle,
      reason: recommendation.reason,
    );
  }

  /// Today's habit occurrences from the habits read contract, mapped onto the
  /// forward-compatible slots. Empty when habits are not wired or nothing is
  /// scheduled today, in which case the section collapses (R-HOME-002).
  Future<List<HabitOccurrenceSlot>> _habitOccurrences(
    ProfileId profileId,
    String currentPlanningDate,
  ) async {
    final HabitQueryService? query = habits;
    if (query == null) {
      return const <HabitOccurrenceSlot>[];
    }
    final List<HabitTodayEntry> entries = await query.todayChecklist(
      profileId: profileId,
      onDate: LocalDate.parse(currentPlanningDate),
    );
    return entries
        .map(
          (HabitTodayEntry e) => HabitOccurrenceSlot(
            habitId: e.habitId,
            title: e.title,
            onDateIso: e.onDateIso,
            occurrenceKey: e.occurrenceKey,
            statusWire: e.statusWire,
            targetKindWire: e.targetKindWire,
            normalizedTotal: e.normalizedTotal,
            isPaused: e.isPaused,
            targetValue: e.targetValue,
            unit: e.unit,
            displayUnit: e.displayUnit,
          ),
        )
        .toList(growable: false);
  }

  /// The active focus session from the focus Today contract, mapped onto the
  /// slot. Null when focus is not wired or no session is open (R-HOME-001,
  /// R-FOCUS-003).
  Future<FocusSlot?> _focusSlot(
    ProfileId profileId,
    LifeAreaId? lifeAreaId,
  ) async {
    final FocusTodayContract? contract = focus;
    if (contract == null) {
      return null;
    }
    final FocusTodaySnapshot? snapshot = await contract.activeSession(
      profileId,
      lifeAreaId: lifeAreaId,
    );
    if (snapshot == null) {
      return null;
    }
    return FocusSlot(
      sessionId: snapshot.sessionId,
      statusWire: snapshot.statusWire,
      modeWire: snapshot.modeWire,
      accumulatedDurationSec: snapshot.accumulatedDurationSec,
      wallAnchorUtc: snapshot.wallAnchorUtc,
      plannedDurationSec: snapshot.plannedDurationSec,
      linkLabel: snapshot.linkLabel,
    );
  }

  /// Tasks-completed-today ring under metric policy v1: numerator is the tasks
  /// completed within the planning day, denominator is the eligible-today set
  /// (overdue + due today + completed today). Zero denominator ⇒ no data.
  HomeProgressRing _tasksTodayRing(TodayAgenda agenda) {
    return HomeProgressRing(
      id: 'tasks_today',
      completed: agenda.completedToday.length,
      total: agenda.plannedTotal,
    );
  }

  /// Habits-completed-today ring under metric policy v1: numerator is completed
  /// eligible occurrences, denominator is all eligible (non-paused) scheduled
  /// occurrences today. Paused occurrences are excluded (R-HABIT-004,
  /// R-HABIT-007). Zero denominator ⇒ no data.
  HomeProgressRing _habitsTodayRing(List<HabitOccurrenceSlot> slots) {
    final Iterable<HabitOccurrenceSlot> eligible = slots.where(
      (HabitOccurrenceSlot s) => !s.isPaused,
    );
    final int total = eligible.length;
    final int completed = eligible
        .where((HabitOccurrenceSlot s) => s.isCompleted)
        .length;
    return HomeProgressRing(
      id: 'habits_today',
      completed: completed,
      total: total,
    );
  }
}
