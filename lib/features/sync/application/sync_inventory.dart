/// Durable local inventory and convergence-read contracts (R-SYNC-005).
///
/// Local totals and waiting-to-upload counts are always available. A synced
/// count or ratio is exposed only after inbound completeness has been proved;
/// outbound arithmetic alone never claims whole-device convergence.
library;

import 'package:flutter/foundation.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/domain/sync_state.dart';

/// One user-facing grouping of replicated tables and their manifest entity types.
@immutable
final class SyncCategory {
  const SyncCategory({
    required this.id,
    required this.label,
    required this.tables,
    required this.entityTypes,
  });

  final String id;
  final String label;
  final List<String> tables;
  final List<String> entityTypes;
}

/// Every replicated table and entity type, grouped the way the UI presents them.
const List<SyncCategory> kSyncCategories = <SyncCategory>[
  SyncCategory(
    id: 'areas',
    label: 'Areas & tags',
    tables: <String>['life_areas', 'tags', 'entity_tags', 'entity_links'],
    entityTypes: <String>['life_area', 'tag', 'entity_tag', 'entity_link'],
  ),
  SyncCategory(
    id: 'tasks',
    label: 'Tasks',
    tables: <String>[
      'tasks',
      'recurrence_rules',
      'task_occurrences',
      'task_occurrence_events',
    ],
    entityTypes: <String>[
      'task',
      'recurrence_rule',
      'task_occurrence',
      'task_occurrence_event',
    ],
  ),
  SyncCategory(
    id: 'reminders',
    label: 'Reminders',
    tables: <String>['reminders'],
    entityTypes: <String>['reminder'],
  ),
  SyncCategory(
    id: 'notes',
    label: 'Notes',
    tables: <String>['notes', 'note_links', 'attachments'],
    // Attachments are reported under Notes rather than as their own category:
    // they only exist attached to a note, and a separate row would invite the
    // reading that they sync independently of one.
    entityTypes: <String>['note', 'note_link', 'attachment'],
  ),
  SyncCategory(
    id: 'goals',
    label: 'Goals & roadmaps',
    tables: <String>[
      'goals',
      'milestones',
      'roadmaps',
      'roadmap_sections',
      'roadmap_topics',
      'checklist_items',
    ],
    entityTypes: <String>[
      'goal',
      'milestone',
      'roadmap',
      'roadmap_section',
      'roadmap_topic',
      'checklist_item',
    ],
  ),
  SyncCategory(
    id: 'learning',
    label: 'Learning',
    tables: <String>[
      'courses',
      'learning_items',
      'study_sessions',
      'study_session_events',
    ],
    entityTypes: <String>[
      'course',
      'learning_item',
      'study_session',
      'study_session_event',
    ],
  ),
  SyncCategory(
    id: 'habits',
    label: 'Habits',
    tables: <String>[
      'habits',
      'habit_schedules',
      'habit_occurrences',
      'habit_checkins',
      'habit_pauses',
    ],
    entityTypes: <String>[
      'habit',
      'habit_schedule',
      'habit_occurrence',
      'habit_checkin',
      'habit_pause',
    ],
  ),
  SyncCategory(
    id: 'planner',
    label: 'Planner',
    tables: <String>[
      'planning_periods',
      'planning_entries',
      'planning_close_events',
      'planning_close_items',
      'planning_close_adjustments',
    ],
    entityTypes: <String>[
      'planning_period',
      'planning_entry',
      'planning_close_event',
      'planning_close_item',
      'planning_close_adjustment',
    ],
  ),
  SyncCategory(
    id: 'focus',
    label: 'Focus',
    tables: <String>['focus_sessions', 'focus_events'],
    entityTypes: <String>['focus_session', 'focus_event'],
  ),
  SyncCategory(
    id: 'fitness',
    label: 'Fitness',
    tables: <String>[
      'workout_templates',
      'template_exercises',
      'workout_sessions',
      'exercise_logs',
      'set_logs',
      'body_measurements',
      'water_events',
    ],
    entityTypes: <String>[
      'workout_template',
      'template_exercise',
      'workout_session',
      'exercise_log',
      'set_log',
      'body_measurement',
      'water_event',
    ],
  ),
];

/// Replicated entity types no category claims, with the reason.
///
/// `profile_metadata` is a projection onto the local `profiles` row and
/// `settings_portable` is a replication class over rows in `settings`; neither
/// has a user-countable table of its own.
const Set<String> kUncategorisedEntityTypes = <String>{
  'profile_metadata',
  'settings_portable',
};

/// One category's local inventory contribution.
@immutable
final class SyncInventoryEntry {
  const SyncInventoryEntry({
    required this.categoryId,
    required this.label,
    required this.totalCount,
    required this.pendingCount,
  });

  final String categoryId;
  final String label;

  /// Live (non-deleted) local records in this category.
  final int totalCount;

  /// Distinct records with at least one pending or in-flight operation.
  final int pendingCount;

  /// Local records whose outbound operations are acknowledged.
  ///
  /// This is deliberately not named `syncedCount`: it says nothing about
  /// inbound gaps or remote rows not present on this device.
  int get acknowledgedLocalCount {
    final int acknowledged = totalCount - pendingCount;
    return acknowledged < 0 ? 0 : acknowledged;
  }

  bool get hasNoWaitingUploads => pendingCount == 0;

  bool get isEmpty => totalCount == 0 && pendingCount == 0;
}

/// A whole-device inventory snapshot plus its remote-head proof state.
@immutable
final class SyncInventory {
  const SyncInventory({
    required this.entries,
    this.inboundCompleteness = SyncInboundCompleteness.unknown,
  });

  const SyncInventory.empty()
    : entries = const <SyncInventoryEntry>[],
      inboundCompleteness = SyncInboundCompleteness.unknown;

  final List<SyncInventoryEntry> entries;
  final SyncInboundCompleteness inboundCompleteness;

  List<SyncInventoryEntry> get populated => entries
      .where((SyncInventoryEntry entry) => !entry.isEmpty)
      .toList(growable: false);

  int get totalCount => entries.fold(
    0,
    (int sum, SyncInventoryEntry entry) => sum + entry.totalCount,
  );

  int get pendingCount => entries.fold(
    0,
    (int sum, SyncInventoryEntry entry) => sum + entry.pendingCount,
  );

  int get acknowledgedLocalCount => entries.fold(
    0,
    (int sum, SyncInventoryEntry entry) => sum + entry.acknowledgedLocalCount,
  );

  bool get isEmpty => totalCount == 0 && pendingCount == 0;

  bool get hasCompleteRatio =>
      inboundCompleteness == SyncInboundCompleteness.complete;

  /// Whole-device synced count, available only with remote-head proof.
  int? get syncedCount => hasCompleteRatio ? acknowledgedLocalCount : null;

  bool get isFullySynced => hasCompleteRatio && pendingCount == 0;

  double? get syncedFraction {
    final int? synced = syncedCount;
    if (synced == null || totalCount == 0) {
      return null;
    }
    return (synced / totalCount).clamp(0.0, 1.0);
  }

  SyncInventory withInboundCompleteness(SyncInboundCompleteness completeness) =>
      SyncInventory(entries: entries, inboundCompleteness: completeness);
}

/// Inventory and all local durable blockers read from one database snapshot.
@immutable
final class SyncConvergenceSnapshot {
  const SyncConvergenceSnapshot({required this.inventory, required this.facts});

  final SyncInventory inventory;
  final SyncDurableConvergenceFacts facts;
}

/// Reads per-category inventory and one atomic convergence snapshot.
abstract interface class SyncInventoryReader {
  Future<SyncInventory> readInventory(ProfileId profileId);

  Future<SyncConvergenceSnapshot> readConvergenceSnapshot(
    ProfileId profileId, {
    required String backend,
  });
}
