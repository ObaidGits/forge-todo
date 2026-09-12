/// Typed remote appliers for the tasks feature (R-SYNC-002, R-SYNC-003,
/// R-SYNC-004, R-TASK-003, R-TASK-004).
///
/// ## Parent-before-child is guaranteed by causality, not by hope
///
/// `tasks` carries a composite self foreign key
/// `(profile_id, life_area_id, parent_task_id)`, so a subtask cannot be inserted
/// before its parent. Nothing here reorders a page — it does not need to. A
/// subtask can only have been created on the originating device *after* its
/// parent existed there, and the server change feed preserves that order
/// globally by `server_seq`. The same argument covers `life_area_id`: the area
/// existed before the task that references it, and the area applier is registered
/// ahead of this one.
///
/// A genuinely out-of-order feed would raise a foreign-key error and abort the
/// page. That is the correct outcome rather than a silent repair: reparenting the
/// task to top level to make the write succeed would restructure the user's data
/// to hide a server bug.
///
/// ## Recurrence columns are not touched
///
/// The task payload does not carry `recurrence_rule_id` / `recurrence_version` —
/// the recurrence engine owns them and replicates them through its own operation.
/// [TaskWriteRepository.upsertReplicated] therefore leaves them alone, so a title
/// edit arriving from another device cannot detach a recurring task from its rule.
library;

import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/tasks/domain/task.dart';
import 'package:forge/features/tasks/infrastructure/recurrence_write_repository.dart';
import 'package:forge/features/tasks/infrastructure/task_write_repository.dart';

/// Decoded `task` wire fields, matching `_taskPayload` in
/// `task_command_service_drift.dart`.
final class TaskReplicationRow {
  const TaskReplicationRow({
    required this.lifeAreaId,
    required this.parentTaskId,
    required this.title,
    required this.status,
    required this.priority,
    required this.scheduledDate,
    required this.dueDate,
    required this.dueAtUtc,
    required this.dueTimezone,
    required this.estimateMinutes,
    required this.estimateSeconds,
    required this.noteId,
    required this.rank,
    required this.completedAtUtc,
    required this.revision,
    this.recurrenceRuleId,
    this.recurrenceVersion,
  });

  final String lifeAreaId;
  final String? parentTaskId;
  final String title;
  final String status;
  final String priority;
  final String? scheduledDate;
  final String? dueDate;
  final int? dueAtUtc;
  final String? dueTimezone;
  final int? estimateMinutes;
  final int? estimateSeconds;
  final String? noteId;
  final String rank;
  final int? completedAtUtc;
  final int revision;

  /// The rule version this task currently follows, or null when the payload says
  /// nothing about recurrence (which must leave the local value untouched, not
  /// clear it).
  final String? recurrenceRuleId;
  final int? recurrenceVersion;

  /// Whether the row can be written at all. `life_area_id` is NOT NULL and
  /// foreign-keyed, so a payload without one identifies no valid row.
  bool get isWritable => lifeAreaId.isNotEmpty;
}

/// Reads and writes replicated task payloads, repairing only what the table's
/// CHECK constraints would otherwise reject.
///
/// [encode] and [from] are deliberately adjacent: they are the two halves of one
/// wire contract, and when a producer builds its own map by hand the two drift.
/// The recurrence producer used to emit a partial map with no `life_area_id`,
/// which [TaskReplicationRow.isWritable] rejects — so setting a recurrence never
/// updated the task row on any other device, and the task's new due date and its
/// link to the rule were both lost.
abstract final class TaskReplicationPayload {
  /// Status values the table admits.
  static const Set<String> statuses = <String>{
    'open',
    'in_progress',
    'completed',
    'cancelled',
  };

  /// Priority values the table admits.
  static const Set<String> priorities = <String>{
    'none',
    'low',
    'medium',
    'high',
    'urgent',
  };

  static TaskReplicationRow from(Map<String, Object?> payload) {
    final String status = _enumOr(payload['status'], statuses, 'open');
    int? completedAtUtc = _int(payload['completed_at_utc']);
    // The table pairs status and completion:
    //   completed  => completed_at_utc IS NOT NULL
    //   open/in_progress => completed_at_utc IS NULL
    // A payload that disagrees (an older producer, or a status this version
    // narrowed) would be rejected by the CHECK and abort the page, so the pair is
    // made self-consistent here. The STATUS is treated as authoritative because it
    // is what the user acted on; the instant is derived bookkeeping.
    if (status == 'completed' && completedAtUtc == null) {
      completedAtUtc = 0;
    } else if (status == 'open' || status == 'in_progress') {
      completedAtUtc = null;
    }

    // due_date XOR due_at_utc, and an instant due must carry its timezone. A
    // payload carrying both forms keeps the instant, which is the more precise
    // one.
    String? dueDate = _str(payload['due_date']);
    final int? dueAtUtc = _int(payload['due_at_utc']);
    String? dueTimezone = _str(payload['due_timezone']);
    if (dueAtUtc != null) {
      dueDate = null;
      dueTimezone ??= 'Etc/UTC';
    } else {
      dueTimezone = null;
    }

    final int? estimate = _int(payload['estimate_minutes']);
    final int? estimateSeconds = _int(payload['estimate_seconds']);

    return TaskReplicationRow(
      lifeAreaId: _str(payload['life_area_id']) ?? '',
      parentTaskId: _str(payload['parent_task_id']),
      title: _str(payload['title']) ?? '',
      status: status,
      priority: _enumOr(payload['priority'], priorities, 'none'),
      scheduledDate: _str(payload['scheduled_date']),
      dueDate: dueDate,
      dueAtUtc: dueAtUtc,
      dueTimezone: dueTimezone,
      // The column rejects a negative estimate.
      estimateMinutes: estimate == null || estimate < 0 ? null : estimate,
      estimateSeconds: estimateSeconds == null || estimateSeconds < 0
          ? (estimate == null || estimate < 0 ? null : estimate * 60)
          : estimateSeconds,
      noteId: _str(payload['note_id']),
      rank: _str(payload['rank']) ?? 'zz',
      completedAtUtc: completedAtUtc,
      // Revision is the local optimistic-concurrency counter; 1 is the value a
      // fresh row carries.
      revision: _int(payload['revision']) ?? 1,
      recurrenceRuleId: _str(payload['recurrence_rule_id']),
      recurrenceVersion: _int(payload['recurrence_version']),
    );
  }

  /// The replication payload for a task row.
  ///
  /// `recurrence_rule_id`/`recurrence_version` are included only when set. A
  /// producer that has nothing to say about recurrence omits them, and
  /// [TaskWriteRepository.upsertReplicated] then leaves the existing values
  /// alone — that is how an unrelated title edit from another device cannot
  /// detach a recurring task from its rule.
  static Map<String, Object?> encode(Task task) => <String, Object?>{
    'id': task.id.value,
    'life_area_id': task.lifeAreaId.value,
    'parent_task_id': task.parentTaskId?.value,
    'title': task.title,
    'status': task.status.wire,
    'priority': task.priority.wire,
    'scheduled_date': task.scheduledDate,
    'due_date': task.due.dueDate,
    'due_at_utc': task.due.dueAtUtc,
    'due_timezone': task.due.timezoneId,
    'estimate_minutes': task.estimateMinutes,
    'estimate_seconds': task.estimateSeconds,
    'note_id': task.noteId?.value,
    'rank': task.rank.value,
    'completed_at_utc': task.completedAtUtc,
    'revision': task.revision,
    if (task.recurrenceRuleId != null)
      'recurrence_rule_id': task.recurrenceRuleId,
    if (task.recurrenceVersion != null)
      'recurrence_version': task.recurrenceVersion,
  };

  static String _enumOr(Object? value, Set<String> allowed, String fallback) {
    final String? candidate = _str(value);
    return candidate != null && allowed.contains(candidate)
        ? candidate
        : fallback;
  }

  static String? _str(Object? value) =>
      value is String && value.isNotEmpty ? value : null;

  static int? _int(Object? value) {
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    if (value is String) {
      return int.tryParse(value);
    }
    return null;
  }
}

/// Applies replicated `task` changes.
final class TaskApplier implements RemoteApplier {
  const TaskApplier(this.profileId);

  final ProfileId profileId;

  @override
  String get entityType => 'task';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    final TaskWriteRepository repo = tx.repositories
        .resolve<TaskWriteRepository>();

    if (change.tombstone || change.kind == SyncOperationKind.delete) {
      await repo.tombstoneReplicated(
        profileId: profileId.value,
        id: change.entityId,
        deletedAtUtc: change.serverSeq.value,
      );
      return;
    }

    final TaskReplicationRow row = TaskReplicationPayload.from(change.payload);
    if (!row.isWritable) {
      // No area means no valid row. Skipped rather than thrown so one malformed
      // change cannot abort a page carrying unrelated entities.
      return;
    }
    // A task can never be its own parent (CHECK), and a payload that says so
    // would abort the page.
    final String? parentTaskId = row.parentTaskId == change.entityId
        ? null
        : row.parentTaskId;

    // `tasks` carries composite FKs onto `life_areas (profile_id, id)` and onto
    // itself via `parent_task_id`. SQLite's OR IGNORE conflict algorithm does not
    // cover foreign keys, so a row that outran either parent raised a bare
    // SqliteException and rolled the whole page back. This file's header argued
    // that was safe because "the area applier is registered ahead of this one" —
    // but `RemoteApplierRegistry.applyAll` iterates changes in `server_seq` order
    // and knows nothing of registration order, so nothing enforced it. Measured
    // on-device as `sync.bootstrap.activate.RemoteChangeApplyException.task.
    // SqliteException`, where the rollback aborted a first-device staged merge
    // permanently: the same task replayed on every retry.
    //
    // Deferring reorders nothing and repairs nothing — it lets the registry retry
    // after a sibling installs the parent, and a genuinely absent parent still
    // fails the page. That is the same guard the focus and notes appliers use.
    if (!await repo.lifeAreaExists(profileId.value, row.lifeAreaId)) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: change.entityId,
        parentDescription: 'life_area',
      );
    }
    if (parentTaskId != null &&
        !await repo.taskRowExists(profileId.value, parentTaskId)) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: change.entityId,
        parentDescription: 'parent_task',
      );
    }

    await repo.upsertReplicated(
      profileId: profileId.value,
      id: change.entityId,
      lifeAreaId: row.lifeAreaId,
      parentTaskId: parentTaskId,
      title: row.title,
      status: row.status,
      priority: row.priority,
      scheduledDate: row.scheduledDate,
      dueDate: row.dueDate,
      dueAtUtc: row.dueAtUtc,
      dueTimezone: row.dueTimezone,
      estimateMinutes: row.estimateMinutes,
      estimateSeconds: row.estimateSeconds,
      noteId: row.noteId,
      rank: row.rank,
      completedAtUtc: row.completedAtUtc,
      revision: row.revision,
      recurrenceRuleId: row.recurrenceRuleId,
      recurrenceVersion: row.recurrenceVersion,
      // The server sequence, so two devices hold identical rows and a replay
      // changes nothing.
      nowUtc: change.serverSeq.value,
    );
  }
}

/// The tasks feature's typed remote appliers.
List<RemoteApplier> taskRemoteAppliers(ProfileId profileId) => <RemoteApplier>[
  TaskApplier(profileId),
  RecurrenceRuleApplier(profileId),
  TaskOccurrenceApplier(profileId),
  TaskOccurrenceEventApplier(profileId),
];

// ---------------------------------------------------------------------------
// recurrence_rule
// ---------------------------------------------------------------------------

/// Decoded `recurrence_rule` wire fields.
final class RecurrenceRuleRow {
  const RecurrenceRuleRow({
    required this.id,
    required this.taskId,
    required this.seriesId,
    required this.version,
    required this.effectiveOccurrenceKey,
    required this.closedAtOccurrenceKey,
    required this.frequency,
    required this.interval,
    required this.startDate,
    required this.timezoneId,
    required this.byWeekdays,
    required this.byMonthDays,
    required this.timeOfDaySeconds,
    required this.countLimit,
    required this.untilDate,
    required this.predecessorId,
    required this.strategyVersion,
  });

  final String id;
  final String taskId;
  final String seriesId;
  final int version;
  final String effectiveOccurrenceKey;
  final String? closedAtOccurrenceKey;
  final String frequency;
  final int interval;
  final String startDate;
  final String timezoneId;
  final String? byWeekdays;
  final String? byMonthDays;
  final int? timeOfDaySeconds;
  final int? countLimit;
  final String? untilDate;
  final String? predecessorId;
  final int strategyVersion;
}

/// Reads and repairs replicated `recurrence_rule` payloads.
abstract final class RecurrenceRuleReplicationPayload {
  static const Set<String> _frequencies = <String>{
    'daily',
    'weekly',
    'monthly',
    'yearly',
  };

  static RecurrenceRuleRow? from(
    Map<String, Object?> payload,
    String fallbackId,
  ) {
    final String id = _str(payload['id']) ?? fallbackId;
    final String? taskId = _str(payload['task_id']);
    if (taskId == null) {
      return null;
    }
    final int version = _int(payload['version']) ?? 1;
    final String? effectiveKey = _str(payload['effective_occurrence_key']);
    if (effectiveKey == null) {
      return null;
    }
    final String frequency = _enumOr(
      payload['frequency'],
      _frequencies,
      'daily',
    );
    final int interval = _max1(_int(payload['interval']) ?? 1);
    final int? timeOfDay = _int(payload['time_of_day_seconds']);
    final int? timeOfDayClamped = timeOfDay?.clamp(0, 86399);
    final int? countLimit = _int(payload['count_limit']);
    final int? countLimitRepaired = countLimit != null && countLimit < 1
        ? null
        : countLimit;
    final String? untilDate = _str(payload['until_date']);
    // Mutual exclusion: count_limit and until_date cannot both be set.
    final bool bothSet = countLimitRepaired != null && untilDate != null;
    return RecurrenceRuleRow(
      id: id,
      taskId: taskId,
      // `series_id` is NOT NULL. The producer omits it for the first version of
      // a series (its series is identified by the version's own id), and a null
      // would be swallowed by INSERT OR IGNORE — dropping the rule silently and
      // leaving the receiving device with a recurring task that never repeats.
      seriesId: _str(payload['series_id']) ?? id,
      version: version < 1 ? 1 : version,
      effectiveOccurrenceKey: effectiveKey,
      closedAtOccurrenceKey: _str(payload['closed_at_occurrence_key']),
      frequency: frequency,
      interval: interval,
      startDate: _str(payload['start_date']) ?? effectiveKey,
      timezoneId: _str(payload['timezone_id']) ?? 'Etc/UTC',
      byWeekdays: _str(payload['by_weekdays']),
      byMonthDays: _str(payload['by_month_days']),
      timeOfDaySeconds: timeOfDayClamped,
      countLimit: bothSet ? null : countLimitRepaired,
      untilDate: bothSet ? null : untilDate,
      predecessorId: _str(payload['predecessor_id']),
      strategyVersion: _max1(_int(payload['strategy_version']) ?? 1),
    );
  }

  static String _enumOr(Object? value, Set<String> allowed, String fallback) {
    final String? c = _str(value);
    return c != null && allowed.contains(c) ? c : fallback;
  }

  static String? _str(Object? value) =>
      value is String && value.isNotEmpty ? value : null;

  static int? _int(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  static int _max1(int v) => v < 1 ? 1 : v;
}

/// Applies replicated `recurrence_rule` changes (append-only, INSERT OR IGNORE).
final class RecurrenceRuleApplier implements RemoteApplier {
  const RecurrenceRuleApplier(this.profileId);

  final ProfileId profileId;

  @override
  String get entityType => 'recurrence_rule';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    // recurrence_rule is immutable — deleted_at_utc does not exist.
    // A tombstone from the server is silently skipped.
    if (change.tombstone || change.kind == SyncOperationKind.delete) {
      return;
    }
    final RecurrenceRuleRow? row = RecurrenceRuleReplicationPayload.from(
      change.payload,
      change.entityId,
    );
    if (row == null) {
      return;
    }
    final RecurrenceWriteRepository repo = tx.repositories
        .resolve<RecurrenceWriteRepository>();
    if (!await repo.taskExists(profileId.value, row.taskId)) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: row.id,
        parentDescription: 'task',
      );
    }
    await repo.upsertReplicatedRule(
      profileId: profileId.value,
      id: row.id,
      taskId: row.taskId,
      seriesId: row.seriesId,
      version: row.version,
      effectiveOccurrenceKey: row.effectiveOccurrenceKey,
      closedAtOccurrenceKey: row.closedAtOccurrenceKey,
      frequency: row.frequency,
      interval: row.interval,
      startDate: row.startDate,
      timezoneId: row.timezoneId,
      byWeekdays: row.byWeekdays,
      byMonthDays: row.byMonthDays,
      timeOfDaySeconds: row.timeOfDaySeconds,
      countLimit: row.countLimit,
      untilDate: row.untilDate,
      predecessorId: row.predecessorId,
      strategyVersion: row.strategyVersion,
      nowUtc: change.serverSeq.value,
    );
  }
}

// ---------------------------------------------------------------------------
// task_occurrence
// ---------------------------------------------------------------------------

/// Decoded `task_occurrence` wire fields.
final class TaskOccurrenceRow {
  const TaskOccurrenceRow({
    required this.id,
    required this.taskId,
    required this.scheduleVersionId,
    required this.originalScheduleVersionId,
    required this.occurrenceKey,
    required this.status,
    required this.generatedVersion,
    required this.occurrenceDueAtUtc,
    required this.occurrenceTimezone,
  });

  final String id;
  final String taskId;
  final String scheduleVersionId;
  final String originalScheduleVersionId;
  final String occurrenceKey;
  final String status;
  final int generatedVersion;
  final int? occurrenceDueAtUtc;
  final String? occurrenceTimezone;
}

/// Reads and repairs replicated `task_occurrence` payloads.
abstract final class TaskOccurrenceReplicationPayload {
  static const Set<String> _statuses = <String>{
    'open',
    'completed',
    'skipped',
    'overridden',
    'cancelled',
  };

  static TaskOccurrenceRow? from(
    Map<String, Object?> payload,
    String fallbackId,
  ) {
    final String id = _str(payload['id']) ?? fallbackId;
    final String? taskId = _str(payload['task_id']);
    final String? scheduleVersionId = _str(payload['schedule_version_id']);
    final String? occurrenceKey = _str(payload['occurrence_key']);
    if (taskId == null || scheduleVersionId == null || occurrenceKey == null) {
      return null;
    }
    final int generatedVersion = _int(payload['generated_version']) ?? 1;
    return TaskOccurrenceRow(
      id: id,
      taskId: taskId,
      scheduleVersionId: scheduleVersionId,
      originalScheduleVersionId:
          _str(payload['original_schedule_version_id']) ?? scheduleVersionId,
      occurrenceKey: occurrenceKey,
      status: _enumOr(payload['status'], _statuses, 'open'),
      generatedVersion: generatedVersion < 1 ? 1 : generatedVersion,
      occurrenceDueAtUtc: _int(payload['occurrence_due_at_utc']),
      occurrenceTimezone: _str(payload['occurrence_timezone']),
    );
  }

  static String _enumOr(Object? value, Set<String> allowed, String fallback) {
    final String? c = _str(value);
    return c != null && allowed.contains(c) ? c : fallback;
  }

  static String? _str(Object? value) =>
      value is String && value.isNotEmpty ? value : null;

  static int? _int(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }
}

/// Applies replicated `task_occurrence` changes (append-only, INSERT OR IGNORE).
final class TaskOccurrenceApplier implements RemoteApplier {
  const TaskOccurrenceApplier(this.profileId);

  final ProfileId profileId;

  @override
  String get entityType => 'task_occurrence';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    if (change.tombstone || change.kind == SyncOperationKind.delete) {
      return;
    }
    final TaskOccurrenceRow? row = TaskOccurrenceReplicationPayload.from(
      change.payload,
      change.entityId,
    );
    if (row == null) {
      return;
    }
    final RecurrenceWriteRepository repo = tx.repositories
        .resolve<RecurrenceWriteRepository>();
    if (!await repo.taskExists(profileId.value, row.taskId)) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: row.id,
        parentDescription: 'task',
      );
    }
    if (!await repo.scheduleVersionExists(
      profileId.value,
      row.scheduleVersionId,
    )) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: row.id,
        parentDescription: 'recurrence_rule',
      );
    }
    await repo.upsertReplicatedOccurrence(
      profileId: profileId.value,
      id: row.id,
      taskId: row.taskId,
      scheduleVersionId: row.scheduleVersionId,
      originalScheduleVersionId: row.originalScheduleVersionId,
      occurrenceKey: row.occurrenceKey,
      status: row.status,
      generatedVersion: row.generatedVersion,
      occurrenceDueAtUtc: row.occurrenceDueAtUtc,
      occurrenceTimezone: row.occurrenceTimezone,
      nowUtc: change.serverSeq.value,
    );
  }
}

// ---------------------------------------------------------------------------
// task_occurrence_event
// ---------------------------------------------------------------------------

/// Decoded `task_occurrence_event` wire fields.
final class TaskOccurrenceEventRow {
  const TaskOccurrenceEventRow({
    required this.id,
    required this.occurrenceId,
    required this.eventKind,
    required this.payload,
    required this.payloadVersion,
    required this.occurredAtUtc,
    required this.supersedesId,
  });

  final String id;
  final String occurrenceId;
  final String eventKind;
  final String? payload;
  final int payloadVersion;
  final int occurredAtUtc;
  final String? supersedesId;
}

/// Reads replicated `task_occurrence_event` payloads.
abstract final class TaskOccurrenceEventReplicationPayload {
  static const Set<String> _eventKinds = <String>{
    'complete',
    'exception',
    'override',
    'correct',
    'undo',
    'split',
  };

  static TaskOccurrenceEventRow? from(
    Map<String, Object?> payload,
    String fallbackId,
  ) {
    final String id = _str(payload['id']) ?? fallbackId;
    final String? occurrenceId = _str(payload['occurrence_id']);
    if (occurrenceId == null) {
      return null;
    }
    final int occurredAtUtc = _int(payload['occurred_at_utc']) ?? 0;
    return TaskOccurrenceEventRow(
      id: id,
      occurrenceId: occurrenceId,
      eventKind: _enumOr(payload['event_kind'], _eventKinds, 'complete'),
      payload: _str(payload['payload']),
      payloadVersion: _int(payload['payload_version']) ?? 1,
      occurredAtUtc: occurredAtUtc,
      supersedesId: _str(payload['supersedes_id']),
    );
  }

  static String _enumOr(Object? value, Set<String> allowed, String fallback) {
    final String? c = _str(value);
    return c != null && allowed.contains(c) ? c : fallback;
  }

  static String? _str(Object? value) =>
      value is String && value.isNotEmpty ? value : null;

  static int? _int(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }
}

/// Applies replicated `task_occurrence_event` changes (append-only,
/// INSERT OR IGNORE).
final class TaskOccurrenceEventApplier implements RemoteApplier {
  const TaskOccurrenceEventApplier(this.profileId);

  final ProfileId profileId;

  @override
  String get entityType => 'task_occurrence_event';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    if (change.tombstone || change.kind == SyncOperationKind.delete) {
      return;
    }
    final TaskOccurrenceEventRow? row =
        TaskOccurrenceEventReplicationPayload.from(
          change.payload,
          change.entityId,
        );
    if (row == null) {
      return;
    }
    final RecurrenceWriteRepository repo = tx.repositories
        .resolve<RecurrenceWriteRepository>();
    // The composite FK onto `task_occurrences` is not covered by OR IGNORE, so
    // an event that outran its occurrence would abort the page.
    if (!await repo.occurrenceExists(profileId.value, row.occurrenceId)) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: row.id,
        parentDescription: 'task_occurrence',
      );
    }
    await repo.insertReplicatedOccurrenceEvent(
      profileId: profileId.value,
      id: row.id,
      occurrenceId: row.occurrenceId,
      eventKind: row.eventKind,
      payload: row.payload,
      payloadVersion: row.payloadVersion,
      occurredAtUtc: row.occurredAtUtc,
      supersedesId: row.supersedesId,
    );
  }
}
