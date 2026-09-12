/// The Forge V1 protocol-v2 replication manifest (R-SYNC-002, data-model.md §3).
///
/// This is the client-side authority that classifies every entity as
/// replicated, local-only, or server-only. It is entity-granular with explicit
/// per-field overrides where a replicated entity carries a local-only column.
/// The manifest deliberately does NOT replicate the ordinary `profiles` table:
/// remote profile metadata is a special projection onto the existing local
/// profile (`profile_metadata`).
///
/// Wave 8 registered the MVP domain entities. Wave 11 (task 12.1) joins the
/// fitness records to replication by adding the workout template/exercise,
/// workout session/exercise-log/set-log, body-measurement, and water-event
/// entities with per-field overrides preserving entered units and keeping the
/// derived canonical amounts device-local.
library;

import 'package:forge/features/sync/domain/replication_manifest.dart';

/// The entity types replicated at protocol v2 in V1 (data-model.md §3
/// "Replicated V1 domain entities").
const List<String> kReplicatedV1Entities = <String>[
  'profile_metadata',
  'life_area',
  'tag',
  'entity_tag',
  'entity_link',
  'task',
  'recurrence_rule',
  'task_occurrence',
  'task_occurrence_event',
  'reminder',
  'goal',
  'milestone',
  'roadmap',
  'roadmap_section',
  'roadmap_topic',
  'checklist_item',
  'course',
  'learning_item',
  'study_session',
  'study_session_event',
  'habit',
  'habit_schedule',
  'habit_occurrence',
  'habit_checkin',
  'habit_pause',
  'note',
  'note_link',
  'planning_period',
  'planning_entry',
  'planning_close_event',
  'planning_close_item',
  'planning_close_adjustment',
  'focus_event',
  // The focus SESSION row itself (R-FOCUS-001, R-FOCUS-003). It was missing
  // while `focus_event` was present, so the producer's session payload had no
  // valid type: pushing it as `focus_session` failed the manifest check on every
  // attempt and pinned the account screen to "needs attention", and restamping
  // it `focus_event` only moved the failure — that applier requires
  // `session_id`, which a session row does not carry, so the receiving device
  // dropped every session instead.
  'focus_session',
  // Fitness records joined to replication in Wave 11 (task 12.1; R-FIT-001,
  // R-FIT-002, R-FIT-003; data-model.md §3 "fitness records"). The workout
  // template→exercise and session→exercise-log→set-log hierarchies replicate
  // parent-before-child; body measurements and water events are top-level
  // direct-area owners. Water EVENTS replicate as ordinary fitness records —
  // only the disabled-by-default water-tracking enable preference stays
  // device-local (settings_device_private), per R-FIT-003.
  'workout_template',
  'template_exercise',
  'workout_session',
  'exercise_log',
  'set_log',
  'body_measurement',
  'water_event',
  'settings_portable',
  'attachment',
];

/// Entities that never leave the device (data-model.md §3 "Local-only
/// fields/entities"). Serializing any of these is a manifest violation.
const List<String> kLocalOnlyV1Entities = <String>[
  'profiles',
  'devices',
  'note_draft',
  // `attachment` METADATA replicates (ADR-0008 as amended): the row travels so a
  // second device knows the file exists, and the bytes follow over a separate
  // resumable transfer. `file_journal` stays local — it is this device's record of
  // its own in-flight file operations.
  'file_journal',
  'widget_snapshot',
  'key_metadata',
  'settings_device_private',
  'command_receipt',
  'pending_command_journal',
  'aggregate_cache',
  'search_document',
  'fts_rowid',
  'projection_dirty',
  'schema_metadata',
  'sync_profile_link',
];

/// Server-only entities: sequence/epoch/field-version/RLS data owned by the
/// server and never authored by the client.
const List<String> kServerOnlyV1Entities = <String>[
  'server_change_feed',
  'server_field_version',
];

/// Builds the immutable Forge V1 replication manifest.
ReplicationManifest buildForgeReplicationManifestV1() {
  final List<ManifestEntry> entries = <ManifestEntry>[
    for (final String entity in kReplicatedV1Entities)
      ManifestEntry(
        entityType: entity,
        field: kManifestFieldWildcard,
        replicationClass: ReplicationClass.replicated,
        introducedVersion: 2,
      ),
    for (final String entity in kLocalOnlyV1Entities)
      ManifestEntry(
        entityType: entity,
        field: kManifestFieldWildcard,
        replicationClass: ReplicationClass.localOnly,
        introducedVersion: 2,
      ),
    for (final String entity in kServerOnlyV1Entities)
      ManifestEntry(
        entityType: entity,
        field: kManifestFieldWildcard,
        replicationClass: ReplicationClass.serverOnly,
        introducedVersion: 2,
      ),
    // Per-field overrides: replicated entities that carry a local-only column.
    // A note's reconstructable content hash and any device-local scheduler
    // token never cross the wire even though the owning entity is replicated.
    ManifestEntry(
      entityType: 'note',
      field: 'content_hash',
      replicationClass: ReplicationClass.localOnly,
      introducedVersion: 2,
    ),
    ManifestEntry(
      entityType: 'reminder',
      field: 'delivery_token',
      replicationClass: ReplicationClass.localOnly,
      introducedVersion: 2,
    ),
    // Server-assigned authority fields present on replicated rows.
    ManifestEntry(
      entityType: 'task',
      field: 'server_version',
      replicationClass: ReplicationClass.serverOnly,
      introducedVersion: 2,
    ),
    // Fitness per-field overrides (task 12.1; R-FIT-002, R-FIT-003).
    //
    // Unit preservation: the ENTERED value/unit are authoritative and cross the
    // wire, while the canonical `*_scaled` integer amount is a purely derived
    // column recomputed deterministically from the entered value/unit by the
    // typed applier. Replicating only the entered pair keeps the entered value
    // from drifting through rounding and avoids shipping a redundant derived
    // field (data-model.md §3 "Local-only fields").
    ManifestEntry(
      entityType: 'set_log',
      field: 'weight_scaled',
      replicationClass: ReplicationClass.localOnly,
      introducedVersion: 2,
    ),
    ManifestEntry(
      entityType: 'set_log',
      field: 'distance_scaled',
      replicationClass: ReplicationClass.localOnly,
      introducedVersion: 2,
    ),
    ManifestEntry(
      entityType: 'body_measurement',
      field: 'value_scaled',
      replicationClass: ReplicationClass.localOnly,
      introducedVersion: 2,
    ),
    ManifestEntry(
      entityType: 'water_event',
      field: 'amount_scaled',
      replicationClass: ReplicationClass.localOnly,
      introducedVersion: 2,
    ),
    // A focus EVENT's clock stamps and its originating command id are local for
    // the same reason as the session's anchors: the monotonic reading and boot id
    // belong to another device's boot, and `command_id` references a command
    // receipt that exists only there. The durable fact — kind, when it happened,
    // and what it supersedes — replicates.
    for (final String field in <String>[
      'wall_at_utc',
      'monotonic_micros',
      'boot_session_id',
      'command_id',
    ])
      ManifestEntry(
        entityType: 'focus_event',
        field: field,
        replicationClass: ReplicationClass.localOnly,
        introducedVersion: 2,
      ),
    // A focus session's timer truth is anchored to THIS device's monotonic clock
    // and boot. `monotonic_anchor_micros` counts from a boot that only exists
    // here, and `boot_session_id` names it, so another device's values would make
    // the elapsed-time policy compute a segment against an epoch it never had.
    // The durable facts (`started_at_utc`, `accumulated_duration_sec`, `status`)
    // replicate; the anchors are re-derived locally, which also makes the resume
    // reconciler correctly treat a session from elsewhere as a foreign boot and
    // fall back to wall clock (R-FOCUS-002).
    for (final String field in <String>[
      'wall_anchor_utc',
      'monotonic_anchor_micros',
      'boot_session_id',
    ])
      ManifestEntry(
        entityType: 'focus_session',
        field: field,
        replicationClass: ReplicationClass.localOnly,
        introducedVersion: 2,
      ),
    // The local soft-delete marker is device-local; a replicated delete is a
    // tombstone operation, not a mirrored `deleted_at_utc` column.
    for (final String entity in <String>[
      'workout_template',
      'workout_session',
      'body_measurement',
      'water_event',
      'focus_session',
    ])
      ManifestEntry(
        entityType: entity,
        field: 'deleted_at_utc',
        replicationClass: ReplicationClass.localOnly,
        introducedVersion: 2,
      ),
  ];
  return ReplicationManifest(entries, protocolVersion: 2);
}
