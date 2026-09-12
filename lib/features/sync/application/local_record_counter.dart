/// Counts the live local records that a merge would bring into an account
/// (R-SYNC-001, `UXR-SCR-008`).
///
/// The link preview has to state how much is on each side before a user chooses
/// between creating a remote profile and merging into an existing one. Without a
/// number the choice is not informed, and the safety rail is decoration.
///
/// This is a narrow read port: a count and nothing else. It cannot read a row, an
/// id, or a field, so putting it in reach of the link flow does not widen what
/// that flow can touch.
library;

import 'package:forge/core/domain/id.dart';

/// The SQL tables holding replicated local records, in a stable order.
///
/// Kept as table names rather than Drift table objects so the counter is one
/// self-contained list that can be checked against [kReplicatedV1Entities] by a
/// test. Two manifest entries have no table of their own and are deliberately
/// absent:
///
///  * `profile_metadata` — a projection onto the existing local `profiles` row,
///    never an ordinary replicated insert, and `profiles` itself is local-only.
///  * `settings_portable` — a replication *class* over rows in the shared
///    `settings` table, not a table.
///
/// A new replicated entity must be added here in the same change, and
/// `local_record_counter_test.dart` fails if it is not.
const List<String> kReplicatedLocalTables = <String>[
  'life_areas',
  'tags',
  'entity_tags',
  'entity_links',
  'tasks',
  'recurrence_rules',
  'task_occurrences',
  'task_occurrence_events',
  'reminders',
  'goals',
  'milestones',
  'roadmaps',
  'roadmap_sections',
  'roadmap_topics',
  'checklist_items',
  'courses',
  'learning_items',
  'study_sessions',
  'study_session_events',
  'habits',
  'habit_schedules',
  'habit_occurrences',
  'habit_checkins',
  'habit_pauses',
  'notes',
  // Attachment METADATA rows. The files themselves move over a separate
  // transfer, but the rows are what a merge would mix, so they are counted.
  'attachments',
  'note_links',
  'planning_periods',
  'planning_entries',
  'planning_close_events',
  'planning_close_items',
  'planning_close_adjustments',
  'focus_events',
  'focus_sessions',
  'workout_templates',
  'template_exercises',
  'workout_sessions',
  'exercise_logs',
  'set_logs',
  'body_measurements',
  'water_events',
];

/// Counts live replicated records for one local profile.
abstract interface class LocalRecordCounter {
  /// Total live (non-deleted) replicated records owned by [profileId].
  ///
  /// Soft-deleted rows are excluded. A delete is a recoverable tombstone, but for
  /// "how much is on this device" the honest number is the live one — counting
  /// tombstones would tell someone who cleared their data that they still have
  /// hundreds of records to merge.
  Future<int> countLiveRecords(ProfileId profileId);
}
