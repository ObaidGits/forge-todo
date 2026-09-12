/// Typed remote appliers for the habits feature (R-HABIT-001..007,
/// R-SYNC-002, R-SYNC-003, R-SYNC-004).
///
/// `habit` rows are mutable and soft-deleted. `habit_schedule` and `habit_pause`
/// rows are append-only (INSERT OR IGNORE). `habit_occurrence` is a mutable
/// projection that converges on its natural key, and `habit_checkin` is an
/// immutable observation whose `is_current` flag alone is mutable. The
/// `current_schedule_version_id` column of `habits` is owned by the schedule
/// applier and is left unchanged by the habit upsert.
///
/// Each `...ReplicationPayload.encode` here is the producer half of the applier
/// directly below it. They live together so the two field-name vocabularies
/// cannot drift: a producer emitting a key the applier does not read fails
/// silently — the applier falls back to a default, the row lands, and the
/// receiving device holds quietly wrong data.
library;

import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/habits/domain/habit_schedule_version.dart';
import 'package:forge/features/habits/infrastructure/habit_mapper.dart';
import 'package:forge/features/habits/infrastructure/habit_write_repository.dart';
import 'package:forge/features/sync/application/remote_applier.dart';

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

String? _str(Object? value) =>
    value is String && value.isNotEmpty ? value : null;

int? _int(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value);
  return null;
}

bool? _bool(Object? value) {
  if (value is bool) return value;
  if (value is int) return value != 0;
  if (value is String) return value == '1' || value == 'true';
  return null;
}

double? _double(Object? value) {
  if (value is double) return value;
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value);
  return null;
}

String _enumOr(Object? value, Set<String> allowed, String fallback) {
  final String? c = _str(value);
  return c != null && allowed.contains(c) ? c : fallback;
}

int _max1(int v) => v < 1 ? 1 : v;

// ---------------------------------------------------------------------------
// habit applier
// ---------------------------------------------------------------------------

/// Applies replicated `habit` changes.
final class HabitApplier implements RemoteApplier {
  const HabitApplier(this.profileId);

  final ProfileId profileId;

  static const Set<String> _statuses = <String>{'active', 'archived'};

  @override
  String get entityType => 'habit';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    final HabitWriteRepository repo = tx.repositories
        .resolve<HabitWriteRepository>();

    if (change.tombstone || change.kind == SyncOperationKind.delete) {
      await repo.tombstoneHabit(
        profileId: profileId.value,
        id: change.entityId,
        deletedAtUtc: change.serverSeq.value,
      );
      return;
    }

    final Map<String, Object?> p = change.payload;
    final String? lifeAreaId = _str(p['life_area_id']);
    if (lifeAreaId == null) {
      return;
    }
    // Composite FK onto `life_areas (profile_id, id)`; OR IGNORE does not cover
    // foreign keys, so an unguarded write rolled the whole page back and aborted a
    // first-device staged merge permanently. Defer instead.
    if (!await repo.lifeAreaExists(profileId.value, lifeAreaId)) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: change.entityId,
        parentDescription: 'life_area',
      );
    }
    final int stamp = change.serverSeq.value;
    await repo.upsertReplicatedHabit(
      profileId: profileId.value,
      id: _str(p['id']) ?? change.entityId,
      lifeAreaId: lifeAreaId,
      title: _str(p['title']) ?? '',
      status: _enumOr(p['status'], _statuses, 'active'),
      pausedAtUtc: _int(p['paused_at_utc']),
      rank: _str(p['rank']) ?? 'zz',
      revision: _max1(_int(p['revision']) ?? 1),
      nowUtc: stamp,
    );
  }
}

// ---------------------------------------------------------------------------
// habit_schedule applier
// ---------------------------------------------------------------------------

/// The producer half of [HabitScheduleApplier].
abstract final class HabitScheduleReplicationPayload {
  /// The replication payload for one immutable schedule + target version.
  ///
  /// Every key is a COLUMN name, matching what [HabitScheduleApplier] reads. The
  /// hand-written partial map this replaced carried the command's canonical
  /// `effective` key instead of `effective_occurrence_key` and omitted the rule
  /// and target entirely, so the applier's `effectiveKey == null` guard skipped
  /// the row: no schedule version ever reached a second device, which left every
  /// habit there without the version its occurrences reference.
  static Map<String, Object?> encode(HabitScheduleVersion version) =>
      <String, Object?>{
        'id': version.id,
        'habit_id': version.habitId,
        'version': version.version,
        'predecessor_id': version.predecessorId,
        'effective_occurrence_key': version.effectiveOccurrenceKey.iso,
        'closed_at_occurrence_key': version.closedAtOccurrenceKey?.iso,
        'frequency': version.rule.frequency.wire,
        'schedule_kind': version.rule.scheduleKind.wire,
        'interval': version.rule.interval,
        'weekdays': HabitMapper.encodeDayNumbers(version.rule.weekdays),
        'month_days': HabitMapper.encodeDayNumbers(version.rule.monthDays),
        'week_start': version.rule.weekStart,
        'timezone_id': version.rule.timezoneId,
        'start_date': version.rule.start.iso,
        'target_kind': version.target.kind.wire,
        'target_value': version.target.targetValue,
        'unit': version.target.unit,
        'display_unit': version.target.displayUnit,
        'rule_version': version.ruleVersion,
      };
}

/// Applies replicated `habit_schedule` changes (append-only, INSERT OR IGNORE).
final class HabitScheduleApplier implements RemoteApplier {
  const HabitScheduleApplier(this.profileId);

  final ProfileId profileId;

  static const Set<String> _frequencies = <String>{
    'daily',
    'weekly',
    'monthly',
  };
  static const Set<String> _scheduleKinds = <String>{'dated', 'aggregate'};
  static const Set<String> _targetKinds = <String>{
    'boolean',
    'abstinence',
    'count',
    'duration',
    'quantity',
  };

  @override
  String get entityType => 'habit_schedule';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    if (change.tombstone || change.kind == SyncOperationKind.delete) {
      return;
    }
    final Map<String, Object?> p = change.payload;
    final String? habitId = _str(p['habit_id']);
    final String? effectiveKey = _str(p['effective_occurrence_key']);
    if (habitId == null || effectiveKey == null) {
      return;
    }
    final int version = _max1(_int(p['version']) ?? 1);
    final int interval = _max1(_int(p['interval']) ?? 1);
    final int ruleVersion = _max1(_int(p['rule_version']) ?? 1);
    final int weekStart = (_int(p['week_start']) ?? 1).clamp(1, 7);

    // An aggregate period is weekly or monthly only — "three times a day" is not
    // a thing the schema models. The table enforces it, and because this writer is
    // INSERT OR IGNORE a violation would not raise: the schedule version would
    // silently never arrive and the habit would generate no occurrences at all on
    // this device. Demoting to `dated` keeps the daily cadence the payload asked
    // for; changing the frequency instead would move when the habit is due.
    final String frequency = _enumOr(p['frequency'], _frequencies, 'daily');
    String scheduleKind = _enumOr(p['schedule_kind'], _scheduleKinds, 'dated');
    if (scheduleKind == 'aggregate' && frequency == 'daily') {
      scheduleKind = 'dated';
    }

    // Target-kind cross-field repair: if required fields for the declared
    // target_kind are missing, default to 'boolean' and null everything.
    String targetKind = _enumOr(p['target_kind'], _targetKinds, 'boolean');
    int? targetValue = _int(p['target_value']);
    String? unit = _str(p['unit']);
    String? displayUnit = _str(p['display_unit']);

    switch (targetKind) {
      case 'boolean':
      case 'abstinence':
        targetValue = null;
        unit = null;
        displayUnit = null;
      case 'count':
        if (targetValue == null || targetValue <= 0) {
          targetKind = 'boolean';
          targetValue = null;
          unit = null;
          displayUnit = null;
        } else {
          unit = null;
          displayUnit = null;
        }
      case 'duration':
        if (targetValue == null || targetValue <= 0 || displayUnit == null) {
          targetKind = 'boolean';
          targetValue = null;
          unit = null;
          displayUnit = null;
        } else {
          unit = null;
        }
      case 'quantity':
        if (targetValue == null || targetValue <= 0 || unit == null) {
          targetKind = 'boolean';
          targetValue = null;
          unit = null;
          displayUnit = null;
        } else {
          displayUnit = null;
        }
    }

    final HabitWriteRepository repo = tx.repositories
        .resolve<HabitWriteRepository>();
    // `habit_schedules` has a composite FK onto `habits`, which OR IGNORE does
    // not cover, so a version that outran its habit would abort the whole page.
    if (!await repo.habitExists(profileId.value, habitId)) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: _str(p['id']) ?? change.entityId,
        parentDescription: 'habit',
      );
    }
    await repo.insertReplicatedSchedule(
      profileId: profileId.value,
      id: _str(p['id']) ?? change.entityId,
      habitId: habitId,
      version: version,
      effectiveOccurrenceKey: effectiveKey,
      closedAtOccurrenceKey: _str(p['closed_at_occurrence_key']),
      frequency: frequency,
      scheduleKind: scheduleKind,
      interval: interval,
      weekdays: _str(p['weekdays']),
      monthDays: _str(p['month_days']),
      weekStart: weekStart,
      timezoneId: _str(p['timezone_id']) ?? 'Etc/UTC',
      startDate: _str(p['start_date']) ?? effectiveKey,
      targetKind: targetKind,
      targetValue: targetValue,
      unit: unit,
      displayUnit: displayUnit,
      ruleVersion: ruleVersion,
      predecessorId: _str(p['predecessor_id']),
      nowUtc: change.serverSeq.value,
    );
  }
}

// ---------------------------------------------------------------------------
// habit_occurrence applier
// ---------------------------------------------------------------------------

/// The producer half of [HabitOccurrenceApplier].
abstract final class HabitOccurrenceReplicationPayload {
  /// The replication payload for the mutable occurrence projection.
  ///
  /// `source_commit_seq` travels with the row: it names the commit whose
  /// projection this is, and leaving it out would make two converged devices
  /// disagree on a column that is part of the row.
  static Map<String, Object?> encode({
    required String id,
    required String habitId,
    required String scheduleVersionId,
    required String occurrenceKey,
    required String anchorDate,
    required String status,
    required int normalizedTotal,
    required bool isPaused,
    required int? closedAtUtc,
    required int? sourceCommitSeq,
  }) => <String, Object?>{
    'id': id,
    'habit_id': habitId,
    'schedule_version_id': scheduleVersionId,
    'occurrence_key': occurrenceKey,
    'anchor_date': anchorDate,
    'status': status,
    'normalized_total': normalizedTotal,
    'is_paused': isPaused,
    'closed_at_utc': closedAtUtc,
    'source_commit_seq': sourceCommitSeq,
  };
}

/// Applies replicated `habit_occurrence` changes (mutable projection, converging
/// on the natural key).
final class HabitOccurrenceApplier implements RemoteApplier {
  const HabitOccurrenceApplier(this.profileId);

  final ProfileId profileId;

  static const Set<String> _statuses = <String>{
    'open',
    'completed',
    'missed',
    'skipped',
  };

  @override
  String get entityType => 'habit_occurrence';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    if (change.tombstone || change.kind == SyncOperationKind.delete) {
      return;
    }
    final Map<String, Object?> p = change.payload;
    final String? habitId = _str(p['habit_id']);
    final String? scheduleVersionId = _str(p['schedule_version_id']);
    final String? occurrenceKey = _str(p['occurrence_key']);
    if (habitId == null || scheduleVersionId == null || occurrenceKey == null) {
      return;
    }
    final int normalizedTotal = _int(p['normalized_total']) ?? 0;
    final String id = _str(p['id']) ?? change.entityId;
    final HabitWriteRepository repo = tx.repositories
        .resolve<HabitWriteRepository>();
    // Two composite FKs, neither covered by OR IGNORE: an occurrence applied
    // ahead of its habit or its schedule version raises and rolls back the whole
    // pull page rather than skipping the one row.
    if (!await repo.habitExists(profileId.value, habitId)) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: id,
        parentDescription: 'habit',
      );
    }
    if (!await repo.scheduleVersionExists(profileId.value, scheduleVersionId)) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: id,
        parentDescription: 'habit_schedule',
      );
    }
    await repo.upsertReplicatedOccurrence(
      profileId: profileId.value,
      id: id,
      habitId: habitId,
      scheduleVersionId: scheduleVersionId,
      occurrenceKey: occurrenceKey,
      anchorDate: _str(p['anchor_date']) ?? occurrenceKey,
      status: _enumOr(p['status'], _statuses, 'open'),
      normalizedTotal: normalizedTotal < 0 ? 0 : normalizedTotal,
      isPaused: _bool(p['is_paused']) ?? false,
      closedAtUtc: _int(p['closed_at_utc']),
      sourceCommitSeq: _int(p['source_commit_seq']),
      nowUtc: change.serverSeq.value,
    );
  }
}

// ---------------------------------------------------------------------------
// habit_checkin applier
// ---------------------------------------------------------------------------

/// The producer half of [HabitCheckinApplier].
abstract final class HabitCheckinReplicationPayload {
  /// The replication payload for one check-in observation.
  ///
  /// `recorded_at_utc` is the originating device's observation instant, not the
  /// receiving clock: it decides which day a streak credits, so restamping it
  /// would move the observation into a different occurrence.
  static Map<String, Object?> encode({
    required String id,
    required String habitId,
    required String occurrenceId,
    required String logicalId,
    required String eventKind,
    required double? rawValue,
    required String? rawUnit,
    required int? normalizedValue,
    required String? note,
    required int recordedAtUtc,
    required int version,
    required String? supersedesId,
    required bool isCurrent,
  }) => <String, Object?>{
    'id': id,
    'habit_id': habitId,
    'occurrence_id': occurrenceId,
    'logical_id': logicalId,
    'event_kind': eventKind,
    'raw_value': rawValue,
    'raw_unit': rawUnit,
    'normalized_value': normalizedValue,
    'note': note,
    'recorded_at_utc': recordedAtUtc,
    'version': version,
    'supersedes_id': supersedesId,
    'is_current': isCurrent,
  };
}

/// Applies replicated `habit_checkin` changes (immutable observation; only
/// `is_current` is updated on conflict).
final class HabitCheckinApplier implements RemoteApplier {
  const HabitCheckinApplier(this.profileId);

  final ProfileId profileId;

  static const Set<String> _eventKinds = <String>{
    'true',
    'value',
    'violation',
    'correct',
  };

  @override
  String get entityType => 'habit_checkin';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    if (change.tombstone || change.kind == SyncOperationKind.delete) {
      return;
    }
    final Map<String, Object?> p = change.payload;
    final String? habitId = _str(p['habit_id']);
    final String? occurrenceId = _str(p['occurrence_id']);
    final String? logicalId = _str(p['logical_id']);
    if (habitId == null || occurrenceId == null || logicalId == null) {
      return;
    }
    final int version = _max1(_int(p['version']) ?? 1);
    double? rawValue = _double(p['raw_value']);
    if (rawValue != null && rawValue < 0) {
      rawValue = 0;
    }
    int? normalizedValue = _int(p['normalized_value']);
    if (normalizedValue != null && normalizedValue < 0) {
      normalizedValue = 0;
    }
    final String id = _str(p['id']) ?? change.entityId;
    final String? supersedesId = _str(p['supersedes_id']);
    final HabitWriteRepository repo = tx.repositories
        .resolve<HabitWriteRepository>();
    // Three composite FKs, none covered by OR IGNORE: the habit, the occurrence
    // the observation belongs to, and — for a correction — the record it
    // supersedes, which is another row of this same table.
    if (!await repo.habitExists(profileId.value, habitId)) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: id,
        parentDescription: 'habit',
      );
    }
    if (!await repo.occurrenceExists(profileId.value, occurrenceId)) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: id,
        parentDescription: 'habit_occurrence',
      );
    }
    if (supersedesId != null &&
        !await repo.checkinExists(profileId.value, supersedesId)) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: id,
        parentDescription: 'habit_checkin',
      );
    }
    await repo.upsertReplicatedCheckin(
      profileId: profileId.value,
      id: id,
      habitId: habitId,
      occurrenceId: occurrenceId,
      logicalId: logicalId,
      eventKind: _enumOr(p['event_kind'], _eventKinds, 'true'),
      rawValue: rawValue,
      rawUnit: _str(p['raw_unit']),
      normalizedValue: normalizedValue,
      note: _str(p['note']),
      recordedAtUtc: _int(p['recorded_at_utc']) ?? change.serverSeq.value,
      version: version,
      supersedesId: supersedesId,
      isCurrent: _bool(p['is_current']) ?? true,
      nowUtc: change.serverSeq.value,
    );
  }
}

// ---------------------------------------------------------------------------
// habit_pause applier
// ---------------------------------------------------------------------------

/// The producer half of [HabitPauseApplier].
abstract final class HabitPauseReplicationPayload {
  /// The replication payload for one pause span.
  static Map<String, Object?> encode({
    required String id,
    required String habitId,
    required String startDate,
    required String? endDate,
    required String? reason,
  }) => <String, Object?>{
    'id': id,
    'habit_id': habitId,
    'start_date': startDate,
    'end_date': endDate,
    'reason': reason,
  };
}

/// Applies replicated `habit_pause` changes (append-only, INSERT OR IGNORE).
final class HabitPauseApplier implements RemoteApplier {
  const HabitPauseApplier(this.profileId);

  final ProfileId profileId;

  @override
  String get entityType => 'habit_pause';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    if (change.tombstone || change.kind == SyncOperationKind.delete) {
      return;
    }
    final Map<String, Object?> p = change.payload;
    final String? habitId = _str(p['habit_id']);
    final String? startDate = _str(p['start_date']);
    if (habitId == null || startDate == null) {
      return;
    }
    String? endDate = _str(p['end_date']);
    // end_date >= start_date repair
    if (endDate != null && endDate.compareTo(startDate) < 0) {
      endDate = startDate;
    }
    final String id = _str(p['id']) ?? change.entityId;
    final HabitWriteRepository repo = tx.repositories
        .resolve<HabitWriteRepository>();
    // `habit_pauses` has a composite FK onto `habits`, which OR IGNORE does not
    // cover, so a span that outran its habit would abort the whole page.
    if (!await repo.habitExists(profileId.value, habitId)) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: id,
        parentDescription: 'habit',
      );
    }
    await repo.insertReplicatedPause(
      profileId: profileId.value,
      id: id,
      habitId: habitId,
      startDate: startDate,
      endDate: endDate,
      reason: _str(p['reason']),
      nowUtc: change.serverSeq.value,
    );
  }
}

/// The habits feature's typed remote appliers, in parent-before-child order.
List<RemoteApplier> habitRemoteAppliers(ProfileId profileId) => <RemoteApplier>[
  HabitApplier(profileId),
  HabitScheduleApplier(profileId),
  HabitOccurrenceApplier(profileId),
  HabitCheckinApplier(profileId),
  HabitPauseApplier(profileId),
];
