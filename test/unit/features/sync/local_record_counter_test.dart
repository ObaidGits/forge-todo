import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/application/forge_replication_manifest.dart';
import 'package:forge/features/sync/application/local_record_counter.dart';

/// Guards the local-record table list that feeds the pre-merge link preview
/// (`UXR-SCR-008`, R-SYNC-001) against drifting away from the replication
/// manifest.
///
/// The count is what tells a user how much a merge would mix. If a new replicated
/// entity is added to the manifest and not to this list, the preview silently
/// under-reports — and it under-reports in the direction that makes a merge look
/// safer than it is.
void main() {
  /// Manifest entries that are not tables of their own.
  ///
  ///  * `profile_metadata` is a projection onto the existing local `profiles`
  ///    row; `profiles` itself is local-only and never counted.
  ///  * `settings_portable` is a replication *class* over rows in the shared
  ///    `settings` table, not a table.
  const Set<String> nonTableEntities = <String>{
    'profile_metadata',
    'settings_portable',
  };

  /// Maps a manifest entity type to the table name the counter uses.
  ///
  /// Everything is a straight pluralisation except the handful of entities whose
  /// table name is irregular, which is exactly where a silent mismatch would hide.
  const Map<String, String> irregularTables = <String, String>{
    'life_area': 'life_areas',
    'entity_tag': 'entity_tags',
    'entity_link': 'entity_links',
    'recurrence_rule': 'recurrence_rules',
    'task_occurrence': 'task_occurrences',
    'task_occurrence_event': 'task_occurrence_events',
    'study_session': 'study_sessions',
    'study_session_event': 'study_session_events',
    'habit_schedule': 'habit_schedules',
    'habit_occurrence': 'habit_occurrences',
    'habit_checkin': 'habit_checkins',
    'habit_pause': 'habit_pauses',
    'note_link': 'note_links',
    'planning_period': 'planning_periods',
    'planning_entry': 'planning_entries',
    'planning_close_event': 'planning_close_events',
    'planning_close_item': 'planning_close_items',
    'planning_close_adjustment': 'planning_close_adjustments',
    'focus_event': 'focus_events',
    'workout_template': 'workout_templates',
    'template_exercise': 'template_exercises',
    'workout_session': 'workout_sessions',
    'exercise_log': 'exercise_logs',
    'set_log': 'set_logs',
    'body_measurement': 'body_measurements',
    'water_event': 'water_events',
    'checklist_item': 'checklist_items',
    'roadmap_section': 'roadmap_sections',
    'roadmap_topic': 'roadmap_topics',
    'learning_item': 'learning_items',
    'milestone': 'milestones',
  };

  String tableFor(String entity) => irregularTables[entity] ?? '${entity}s';

  group('the counted table list tracks the replication manifest', () {
    test('every replicated entity with a table is counted', () {
      final Set<String> counted = kReplicatedLocalTables.toSet();
      final List<String> missing = <String>[
        for (final String entity in kReplicatedV1Entities)
          if (!nonTableEntities.contains(entity) &&
              !counted.contains(tableFor(entity)))
            entity,
      ];
      expect(
        missing,
        isEmpty,
        reason:
            'these replicated entities are not counted, so the link preview '
            'would under-report what a merge mixes: $missing',
      );
    });

    test('nothing extra is counted', () {
      final Set<String> expected = <String>{
        for (final String entity in kReplicatedV1Entities)
          if (!nonTableEntities.contains(entity)) tableFor(entity),
      };
      expect(
        kReplicatedLocalTables.toSet().difference(expected),
        isEmpty,
        reason: 'a counted table has no corresponding replicated entity',
      );
    });

    test('the list has no duplicates', () {
      // A duplicate would double-count a table and inflate the local number.
      expect(
        kReplicatedLocalTables.length,
        kReplicatedLocalTables.toSet().length,
      );
    });

    test('local-only entities are never counted', () {
      for (final String entity in kLocalOnlyV1Entities) {
        expect(
          kReplicatedLocalTables,
          isNot(contains(tableFor(entity))),
          reason: '$entity is local-only and must not count toward a merge',
        );
        expect(
          kReplicatedLocalTables,
          isNot(contains(entity)),
          reason: '$entity is local-only and must not count toward a merge',
        );
      }
    });

    test('the profiles table is not counted', () {
      // `profiles` is the installation root and local-only. Counting it would
      // add a phantom record to every device's number.
      expect(kReplicatedLocalTables, isNot(contains('profiles')));
    });
  });
}
