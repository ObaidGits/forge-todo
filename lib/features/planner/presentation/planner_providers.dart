import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/planner/application/planner_command_service.dart';
import 'package:forge/features/planner/application/planner_commands.dart';
import 'package:forge/features/planner/domain/planner_repository.dart';
import 'package:forge/features/planner/domain/planning_entry.dart';
import 'package:forge/features/planner/domain/planning_entry_role.dart';
import 'package:forge/features/planner/domain/planning_period.dart';
import 'package:forge/features/planner/domain/planning_period_kind.dart';
import 'package:forge/features/planner/domain/planning_reference_type.dart';

// ---------------------------------------------------------------------------
// Composition seams. Defaults keep the running app honest before the encrypted
// runtime is wired; the composition root and tests override them. The planner
// feature owns its own seams so its presentation never imports another
// feature's presentation nor its own infrastructure (design.md §4/§16). It
// depends only on the domain [PlannerRepository] read contract and the
// [PlannerCommandService] write contract, never a concrete repository.
// ---------------------------------------------------------------------------

/// The active local profile, or null when no generation is open yet.
final Provider<ProfileId?> plannerProfileProvider = Provider<ProfileId?>(
  (Ref ref) => null,
);

/// The planner read contract (domain repository). Null until wired.
final Provider<PlannerRepository?> plannerRepositoryProvider =
    Provider<PlannerRepository?>((Ref ref) => null);

/// Resolves a planning reference to the title users know it by. The planner
/// stores only a polymorphic id, so resolution stays an explicit composition
/// seam rather than coupling this feature to task, goal, habit, or note reads.
typedef PlannerReferenceTitleResolver =
    Future<String?> Function(PlanningReferenceType type, String entityId);

final Provider<PlannerReferenceTitleResolver?> plannerReferenceTitleProvider =
    Provider<PlannerReferenceTitleResolver?>((Ref ref) => null);

/// Title for a `(reference type, entity id)` pair. Null means the target was
/// deleted, is unavailable, or the resolver is not wired.
final plannerReferenceTitleFamily = FutureProvider.autoDispose
    .family<String?, String>((Ref ref, String key) async {
      final PlannerReferenceTitleResolver? resolve = ref.watch(
        plannerReferenceTitleProvider,
      );
      if (resolve == null) {
        return null;
      }
      final int separator = key.indexOf('|');
      if (separator <= 0) {
        return null;
      }
      final PlanningReferenceType? type = _referenceTypeFromWire(
        key.substring(0, separator),
      );
      if (type == null) {
        return null;
      }
      return resolve(type, key.substring(separator + 1));
    });

/// The durable planner command contract. Null until wired.
final Provider<PlannerCommandService?> plannerCommandServiceProvider =
    Provider<PlannerCommandService?>((Ref ref) => null);

/// Trusted UTC clock used to compute the current planning day (R-GEN-004).
final Provider<Clock> plannerClockProvider = Provider<Clock>(
  (Ref ref) => const _SystemUtcClock(),
);

/// The default (quick-capture) Life Area whose daily planning record the tab
/// edits (R-GEN-002, R-PLAN-001). Null when unavailable, in which case the
/// planner surface is unavailable.
final Provider<LifeAreaId?> plannerDefaultAreaProvider = Provider<LifeAreaId?>(
  (Ref ref) => null,
);

/// Produces a fresh unique [CommandId] per durable command (R-GEN-005).
final Provider<CommandId Function()> plannerCommandIdFactoryProvider =
    Provider<CommandId Function()>((Ref ref) => _defaultCommandId);

/// The ISO `YYYY-MM-DD` key of the current planning day, derived from the
/// trusted clock's calendar day (R-PLAN-001, R-GEN-004). The tasks-era planner
/// uses the UTC calendar day; a user-configurable day boundary lands later.
final Provider<String> plannerCurrentDayProvider = Provider<String>((Ref ref) {
  final DateTime now = ref.watch(plannerClockProvider).utcNow();
  return LocalDate(now.year, now.month, now.day).iso;
});

/// Session-local date-navigation state for the Planner tab: the ISO
/// `YYYY-MM-DD` day the user has navigated to, or null to follow the current
/// planning day (R-PLAN-005). It is presentation-only — no record is mutated by
/// moving between days.
final class PlannerSelectedDayController extends Notifier<String?> {
  @override
  String? build() => null;

  /// Selects [day] (an ISO `YYYY-MM-DD` key), or clears the selection when null
  /// so the tab follows the current planning day again.
  void select(String? day) => state = day;
}

/// The date-navigation override for the Planner tab, or null to follow the
/// current planning day (R-PLAN-005). Moving between days changes this session-
/// local selection only.
final NotifierProvider<PlannerSelectedDayController, String?>
plannerSelectedDayProvider =
    NotifierProvider<PlannerSelectedDayController, String?>(
      PlannerSelectedDayController.new,
    );

/// The ISO `YYYY-MM-DD` planning day the Planner tab is currently showing: the
/// user's date-navigation selection when set, otherwise the current planning
/// day. This is the single source of truth the daily record and agenda read, so
/// date navigation moves both together (R-PLAN-005).
final Provider<String> plannerActiveDayProvider = Provider<String>((Ref ref) {
  return ref.watch(plannerSelectedDayProvider) ??
      ref.watch(plannerCurrentDayProvider);
});

/// Whether the planner read + write stack is wired at all (drives the calm
/// empty/unavailable distinction in the UI).
final Provider<bool> plannerConfiguredProvider = Provider<bool>((Ref ref) {
  return ref.watch(plannerProfileProvider) != null &&
      ref.watch(plannerRepositoryProvider) != null &&
      ref.watch(plannerCommandServiceProvider) != null;
});

// ---------------------------------------------------------------------------
// Daily planning record view (R-PLAN-001, R-PLAN-004).
// ---------------------------------------------------------------------------

/// The editable projection of the current planning day's single area-scoped
/// record: its three named daily sections plus the composite key needed to
/// save them (R-PLAN-001, R-PLAN-004). When no record exists yet the sections
/// are empty and [record] is null; saving any section creates the record.
final class PlannerDailyView {
  const PlannerDailyView({
    required this.lifeAreaId,
    required this.periodKey,
    required this.record,
  });

  final LifeAreaId lifeAreaId;

  /// The ISO `YYYY-MM-DD` planning-day key this view edits.
  final String periodKey;

  /// The persisted record, or null when the day has no record yet.
  final PlanningPeriod? record;

  /// The `morning_plan` section body, empty when unset (R-PLAN-004).
  String get morningPlanMd => record?.morningPlanMd ?? '';

  /// The `daily_plan` section body, empty when unset.
  String get dailyPlanMd => record?.dailyPlanMd ?? '';

  /// The private `evening_reflection` section body, empty when unset.
  String get eveningReflectionMd => record?.eveningReflectionMd ?? '';

  /// Whether the day already has a persisted record.
  bool get exists => record != null;
}

/// Loads the current planning day's daily record for the default Life Area.
/// Reads run against the active local generation so the record is available
/// offline (R-GEN-001). Returns null when the stack is not wired.
final class PlannerDailyController extends AsyncNotifier<PlannerDailyView?> {
  @override
  Future<PlannerDailyView?> build() async {
    final ProfileId? profile = ref.watch(plannerProfileProvider);
    final PlannerRepository? repo = ref.watch(plannerRepositoryProvider);
    final LifeAreaId? area = ref.watch(plannerDefaultAreaProvider);
    if (profile == null || repo == null || area == null) {
      return null;
    }
    final String periodKey = ref.watch(plannerActiveDayProvider);
    final PlanningPeriod? record = await repo.findByKey(
      profile,
      lifeAreaId: area,
      kind: PlanningPeriodKind.day,
      periodKey: periodKey,
    );
    return PlannerDailyView(
      lifeAreaId: area,
      periodKey: periodKey,
      record: record,
    );
  }

  void reload() => ref.invalidateSelf();
}

final AsyncNotifierProvider<PlannerDailyController, PlannerDailyView?>
plannerDailyProvider =
    AsyncNotifierProvider<PlannerDailyController, PlannerDailyView?>(
      PlannerDailyController.new,
    );

// ---------------------------------------------------------------------------
// Agenda (linked work) for the active day (R-PLAN-002, R-PLAN-005).
// ---------------------------------------------------------------------------

/// A single agenda item: an immutable projection of a [PlanningEntry] reference
/// the active day's record links to (R-PLAN-002). It carries the reference kind
/// and opaque entity id — the planner presentation references work rather than
/// cloning it and never resolves another feature's title across the boundary.
final class PlannerAgendaItem {
  const PlannerAgendaItem({required this.entry});

  final PlanningEntry entry;

  String get entryId => entry.id;
  PlanningReferenceType get referenceType => entry.referenceType;
  String get entityId => entry.entityId;

  /// Whether this item was carried forward from an earlier period, so the UI
  /// can label the carried subset without double-counting it (R-PLAN-003).
  bool get isCarried => entry.role == PlanningEntryRole.carry;
}

PlanningReferenceType? _referenceTypeFromWire(String wire) {
  for (final PlanningReferenceType type in PlanningReferenceType.values) {
    if (type.wire == wire) {
      return type;
    }
  }
  return null;
}

/// The active day's agenda: the ordered references its record links to, or an
/// empty list when the day has no record yet. Agenda-first presentation reads
/// this on every shell class (R-PLAN-005). Auto-disposes with the route.
final plannerAgendaProvider =
    FutureProvider.autoDispose<List<PlannerAgendaItem>>((Ref ref) async {
      final ProfileId? profile = ref.watch(plannerProfileProvider);
      final PlannerRepository? repo = ref.watch(plannerRepositoryProvider);
      if (profile == null || repo == null) {
        return const <PlannerAgendaItem>[];
      }
      // Reads the active day's record so the agenda tracks date navigation.
      final PlannerDailyView? view = await ref.watch(
        plannerDailyProvider.future,
      );
      final PlanningPeriod? record = view?.record;
      if (record == null) {
        return const <PlannerAgendaItem>[];
      }
      final List<PlanningEntry> entries = await repo.entriesOf(
        profile,
        record.id,
      );
      return entries
          .map((PlanningEntry e) => PlannerAgendaItem(entry: e))
          .toList(growable: false);
    });

// ---------------------------------------------------------------------------
// Carry-forward preview (R-PLAN-003).
// ---------------------------------------------------------------------------

/// The carry-forward preview for the active day: the previous day's incomplete
/// references eligible to carry forward, and the source/target keys needed to
/// apply the carry. Carry-forward records the carry relation and never alters
/// task due dates (R-PLAN-003), so this preview is purely a selection surface.
final class PlannerCarryForwardPreview {
  const PlannerCarryForwardPreview({
    required this.sourceDay,
    required this.sourcePeriodId,
    required this.candidates,
  });

  /// The empty preview shown when there is no previous-day record or the
  /// planner stack is not wired: nothing is eligible to carry forward.
  const PlannerCarryForwardPreview.empty({required this.sourceDay})
    : sourcePeriodId = null,
      candidates = const <CarryForwardCandidate>[];

  /// The ISO `YYYY-MM-DD` day the candidates come from (the day before the
  /// active day).
  final String sourceDay;

  /// The source record's opaque id, or null when the previous day has no
  /// record.
  final PlanningPeriodId? sourcePeriodId;

  /// The previous day's incomplete references eligible to carry forward.
  final List<CarryForwardCandidate> candidates;

  bool get hasCandidates => sourcePeriodId != null && candidates.isNotEmpty;
}

/// Previews the incomplete references from the day before the active day. The
/// planner presentation cannot determine another feature's completion across
/// the boundary, so it treats every planned/carried reference in the source day
/// as an eligible incomplete candidate (`completeEntityIds` empty); the user
/// selects the subset to carry. Auto-disposes with the preview surface.
final plannerCarryForwardPreviewProvider =
    FutureProvider.autoDispose<PlannerCarryForwardPreview>((Ref ref) async {
      final String activeDay = ref.watch(plannerActiveDayProvider);
      final String sourceDay = LocalDate.parse(activeDay).addDays(-1).iso;

      final ProfileId? profile = ref.watch(plannerProfileProvider);
      final PlannerRepository? repo = ref.watch(plannerRepositoryProvider);
      final LifeAreaId? area = ref.watch(plannerDefaultAreaProvider);
      if (profile == null || repo == null || area == null) {
        return PlannerCarryForwardPreview.empty(sourceDay: sourceDay);
      }

      final PlanningPeriod? source = await repo.findByKey(
        profile,
        lifeAreaId: area,
        kind: PlanningPeriodKind.day,
        periodKey: sourceDay,
      );
      if (source == null) {
        return PlannerCarryForwardPreview.empty(sourceDay: sourceDay);
      }
      final List<CarryForwardCandidate> candidates = await repo
          .previewCarryForward(
            profile,
            source.id,
            completeEntityIds: const <String>{},
          );
      return PlannerCarryForwardPreview(
        sourceDay: sourceDay,
        sourcePeriodId: source.id,
        candidates: candidates,
      );
    });

// ---------------------------------------------------------------------------
// Single planning-record deep link (R-PLAN-001, R-PLAN-004).
// ---------------------------------------------------------------------------

/// Loads a single planning record by its opaque id for the `/planner/<id>`
/// deep link. A record may be a day, week, or month record; the editor renders
/// only the named sections applicable to its kind. Auto-disposes when the route
/// is popped. Returns null when the stack is not wired or the id is unknown.
final plannerRecordProvider = FutureProvider.autoDispose
    .family<PlanningPeriod?, String>((Ref ref, String periodId) async {
      final ProfileId? profile = ref.watch(plannerProfileProvider);
      final PlannerRepository? repo = ref.watch(plannerRepositoryProvider);
      if (profile == null || repo == null) {
        return null;
      }
      return repo.findById(profile, PlanningPeriodId(periodId));
    });

// ---------------------------------------------------------------------------
// Transient feedback + actions controller (R-PLAN-001, R-PLAN-004).
// ---------------------------------------------------------------------------

/// Transient feedback from the most recent planner action.
sealed class PlannerFeedback {
  const PlannerFeedback();
}

final class PlannerFeedbackNone extends PlannerFeedback {
  const PlannerFeedbackNone();
}

final class PlannerFeedbackSaved extends PlannerFeedback {
  const PlannerFeedbackSaved();
}

final class PlannerFeedbackError extends PlannerFeedback {
  const PlannerFeedbackError(this.failure);
  final Failure failure;
}

const Failure _unavailableFailure = Failure(
  kind: FailureKind.unavailableCapability,
  code: 'planner.unavailable',
  safeMessageKey: 'error.capability',
  retryable: false,
);

/// Orchestrates the daily planning-record save over the durable command
/// contract. It holds no business rules; it maps the editor's save intent to a
/// [SavePlanningRecordInput] (create-or-update the single record), awaits the
/// committed result, refreshes the daily record, and exposes transient
/// feedback. It only edits the record's own free-text sections; it never
/// touches task due dates or carry-forward relations (R-PLAN-004).
final class PlannerActionsController extends Notifier<PlannerFeedback> {
  @override
  PlannerFeedback build() => const PlannerFeedbackNone();

  void dismiss() => state = const PlannerFeedbackNone();

  CommandId _id() => ref.read(plannerCommandIdFactoryProvider)();
  ProfileId? get _profile => ref.read(plannerProfileProvider);
  PlannerCommandService? get _commands =>
      ref.read(plannerCommandServiceProvider);

  bool get _wired => _commands != null && _profile != null;

  /// Creates or updates the current day's daily record, setting each named
  /// section to its edited text or clearing it when empty (sections are
  /// optional/skippable per R-PLAN-004).
  Future<bool> saveDaily({
    required LifeAreaId lifeAreaId,
    required String periodKey,
    required String morningPlanMd,
    required String dailyPlanMd,
    required String eveningReflectionMd,
  }) async {
    if (!_wired) {
      state = const PlannerFeedbackError(_unavailableFailure);
      return false;
    }
    final Result<CommittedCommandResult> result = await _commands!
        .savePlanningRecord(
          commandId: _id(),
          profileId: _profile!,
          input: SavePlanningRecordInput(
            lifeAreaId: lifeAreaId.value,
            kind: PlanningPeriodKind.day,
            periodKey: periodKey,
            morningPlanMd: _edit(morningPlanMd),
            dailyPlanMd: _edit(dailyPlanMd),
            eveningReflectionMd: _edit(eveningReflectionMd),
          ),
        );
    switch (result) {
      case Success<CommittedCommandResult>():
        ref.invalidate(plannerDailyProvider);
        state = const PlannerFeedbackSaved();
        return true;
      case Failed<CommittedCommandResult>(failure: final Failure failure):
        state = PlannerFeedbackError(failure);
        return false;
    }
  }

  /// Creates or updates any area-scoped record addressed by its composite key,
  /// setting only the named sections applicable to [kind] (R-PLAN-001,
  /// R-PLAN-004). Backs the `/planner/<id>` deep-link editor, which may target a
  /// day, week, or month record. Unspecified sections are left unchanged.
  Future<bool> saveRecord({
    required LifeAreaId lifeAreaId,
    required PlanningPeriodKind kind,
    required String periodKey,
    String? morningPlanMd,
    String? dailyPlanMd,
    String? eveningReflectionMd,
    String? planIntentionMd,
    String? reflectionMd,
  }) async {
    if (!_wired) {
      state = const PlannerFeedbackError(_unavailableFailure);
      return false;
    }
    final Result<CommittedCommandResult> result = await _commands!
        .savePlanningRecord(
          commandId: _id(),
          profileId: _profile!,
          input: SavePlanningRecordInput(
            lifeAreaId: lifeAreaId.value,
            kind: kind,
            periodKey: periodKey,
            morningPlanMd: _editOrUnchanged(morningPlanMd),
            dailyPlanMd: _editOrUnchanged(dailyPlanMd),
            eveningReflectionMd: _editOrUnchanged(eveningReflectionMd),
            planIntentionMd: _editOrUnchanged(planIntentionMd),
            reflectionMd: _editOrUnchanged(reflectionMd),
          ),
        );
    switch (result) {
      case Success<CommittedCommandResult>():
        ref.invalidate(plannerDailyProvider);
        state = const PlannerFeedbackSaved();
        return true;
      case Failed<CommittedCommandResult>(failure: final Failure failure):
        state = PlannerFeedbackError(failure);
        return false;
    }
  }

  /// Carries the selected incomplete references from a source day into the
  /// active day, recording the carry-forward relation without altering any task
  /// due dates (R-PLAN-003). Ensures the active day's record exists first (so
  /// the carried entries have a target), then applies the carry and refreshes
  /// the agenda. Returns the number of items carried, or -1 on failure.
  Future<int> carryForward({
    required LifeAreaId lifeAreaId,
    required String targetPeriodKey,
    required PlanningPeriodId sourcePeriodId,
    required List<String> sourceEntryIds,
  }) async {
    if (!_wired || sourceEntryIds.isEmpty) {
      state = const PlannerFeedbackError(_unavailableFailure);
      return -1;
    }
    final PlannerRepository? repo = ref.read(plannerRepositoryProvider);
    if (repo == null) {
      state = const PlannerFeedbackError(_unavailableFailure);
      return -1;
    }

    // The carried entries need a persisted target record. Creating an empty
    // record is a no-op edit when one already exists (R-PLAN-001), and it never
    // touches task due dates.
    PlanningPeriod? target = await repo.findByKey(
      _profile!,
      lifeAreaId: lifeAreaId,
      kind: PlanningPeriodKind.day,
      periodKey: targetPeriodKey,
    );
    if (target == null) {
      final Result<CommittedCommandResult> created = await _commands!
          .savePlanningRecord(
            commandId: _id(),
            profileId: _profile!,
            input: SavePlanningRecordInput(
              lifeAreaId: lifeAreaId.value,
              kind: PlanningPeriodKind.day,
              periodKey: targetPeriodKey,
            ),
          );
      if (created is Failed<CommittedCommandResult>) {
        state = PlannerFeedbackError(created.failure);
        return -1;
      }
      target = await repo.findByKey(
        _profile!,
        lifeAreaId: lifeAreaId,
        kind: PlanningPeriodKind.day,
        periodKey: targetPeriodKey,
      );
      if (target == null) {
        state = const PlannerFeedbackError(_unavailableFailure);
        return -1;
      }
    }

    final Result<CommittedCommandResult> result = await _commands!
        .applyCarryForward(
          commandId: _id(),
          profileId: _profile!,
          input: CarryForwardInput(
            sourcePeriodId: sourcePeriodId.value,
            targetPeriodId: target.id.value,
            sourceEntryIds: sourceEntryIds,
          ),
        );
    switch (result) {
      case Success<CommittedCommandResult>():
        ref.invalidate(plannerDailyProvider);
        ref.invalidate(plannerAgendaProvider);
        ref.invalidate(plannerCarryForwardPreviewProvider);
        state = const PlannerFeedbackSaved();
        return sourceEntryIds.length;
      case Failed<CommittedCommandResult>(failure: final Failure failure):
        state = PlannerFeedbackError(failure);
        return -1;
    }
  }

  /// An empty section is cleared; a non-empty one is set to its exact text so
  /// the canonical Markdown body round-trips (R-PLAN-004).
  SectionEdit _edit(String value) =>
      value.isEmpty ? SectionEdit.clear : SectionEdit.set(value);

  /// Maps a nullable edited section to a [SectionEdit]: a null value leaves the
  /// section unchanged (it does not apply to this record's kind), while any
  /// provided value is cleared when empty or set otherwise.
  SectionEdit _editOrUnchanged(String? value) =>
      value == null ? SectionEdit.unchanged : _edit(value);
}

final NotifierProvider<PlannerActionsController, PlannerFeedback>
plannerActionsProvider =
    NotifierProvider<PlannerActionsController, PlannerFeedback>(
      PlannerActionsController.new,
    );

// ---------------------------------------------------------------------------
// Helpers.
// ---------------------------------------------------------------------------

final Random _random = Random();

CommandId _defaultCommandId() {
  final int micros = DateTime.now().toUtc().microsecondsSinceEpoch;
  final String salt = _random.nextInt(1 << 32).toRadixString(16);
  return CommandId('cmd-$micros-$salt');
}

final class _SystemUtcClock implements Clock {
  const _SystemUtcClock();

  @override
  DateTime utcNow() => DateTime.now().toUtc();

  @override
  String timezoneId() => 'UTC';
}
