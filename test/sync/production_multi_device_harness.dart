/// Production-backed 2–5 device convergence harness (task 3.16; bugfix clauses
/// 1.10, 1.11, 1.12, 2.10, 2.11, 2.12, 3.3, 3.4, 3.12).
///
/// ## Why this exists next to the model harness
///
/// `test/sync/multi_device_convergence_property_test.dart` already generates
/// 2–5 devices over the *real* domain conflict policies, but its entities are a
/// synthetic scalar and a synthetic note: the producers, the manifest
/// transform, the push envelope, the server acceptance rules, the typed
/// appliers, the cursor store, the acknowledgement transition, and the status
/// projection are all modelled rather than executed. A model can only ever
/// prove the policy it delegates to.
///
/// This harness executes the production stack instead:
///
///  * every device is its own on-disk Drift generation over the real
///    `ForgeSchemaDatabase` DDL, so `PRAGMA foreign_keys = ON`, CHECK
///    constraints, and partial unique indexes are enforced exactly as they will
///    be behind the encrypted-store boundary — which also makes
///    [ProductionDevice.restart] a genuine close/reopen;
///  * work is authored by the real feature command services through the real
///    [ForgeCommandBus] over the merged composition-root repository factory
///    set, so the wire bytes are the producer's bytes;
///  * exchange runs through the real [SupabaseSyncEngine]: the real
///    [PushEnvelopeBuilder] manifest projection, the real restore-intent
///    promotion, the real [SyncAcknowledgementService] outbox/journal
///    transition, the real [PullTranslator] cursor classification, and the real
///    [PullApplyCoordinator] atomic page commit;
///  * [DeterministicServer] is the only modelled component, and it is a
///    transcription of `forge._apply_operation`
///    (`supabase/migrations/0010_forge_explicit_restore.sql`) rather than an
///    invention: gap-free acceptance order, per-field version arithmetic,
///    same-field contention artifacts, atomic group rejection, and the rule
///    that only an explicit `restore` revives an accepted tombstone; and
///  * convergence claims are read back through the real
///    [DriftSyncInventoryReader] durable status projection.
///
/// Nothing here asserts; the assertions live in
/// `production_multi_device_convergence_property_test.dart`.
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:drift/native.dart';
import 'package:forge/app/composition/forge_search_projectors.dart';
import 'package:forge/app/infrastructure/database/command/after_commit_dispatcher.dart';
import 'package:forge/app/infrastructure/database/command/command_bus.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/app/infrastructure/database/deletion/deletion_maintenance.dart';
import 'package:forge/app/infrastructure/database/deletion/deletion_service.dart';
import 'package:forge/app/infrastructure/database/deletion/purge_preview.dart';
import 'package:forge/app/infrastructure/database/deletion/trashable_entity.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/sync/acknowledgement_service.dart';
import 'package:forge/app/infrastructure/database/sync/entity_link_remote_applier.dart';
import 'package:forge/app/infrastructure/database/sync/pull_apply_coordinator.dart';
import 'package:forge/app/infrastructure/database/sync_inventory_reader.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/app/infrastructure/time/timezone_resolver.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/areas/infrastructure/area_remote_appliers.dart';
import 'package:forge/features/areas/infrastructure/area_repository_factories.dart';
import 'package:forge/features/fitness/infrastructure/fitness_remote_appliers.dart';
import 'package:forge/features/fitness/infrastructure/fitness_repository_factories.dart';
import 'package:forge/features/focus/application/focus_commands.dart';
import 'package:forge/features/focus/infrastructure/focus_command_service_drift.dart';
import 'package:forge/features/focus/infrastructure/focus_remote_appliers.dart';
import 'package:forge/features/focus/infrastructure/focus_repository_factories.dart';
import 'package:forge/features/goals/infrastructure/goal_remote_appliers.dart';
import 'package:forge/features/goals/infrastructure/goal_repository_factories.dart';
import 'package:forge/features/goals/infrastructure/roadmap_repository_factories.dart';
import 'package:forge/features/habits/application/habit_commands.dart';
import 'package:forge/features/habits/domain/habit_schedule.dart';
import 'package:forge/features/habits/domain/habit_target.dart';
import 'package:forge/features/habits/infrastructure/habit_command_service_drift.dart';
import 'package:forge/features/habits/infrastructure/habit_remote_appliers.dart';
import 'package:forge/features/habits/infrastructure/habit_repository_factories.dart';
import 'package:forge/features/learning/application/learning_commands.dart';
import 'package:forge/features/learning/domain/learning_resource_type.dart';
import 'package:forge/features/learning/infrastructure/learning_command_service_drift.dart';
import 'package:forge/features/learning/infrastructure/learning_remote_appliers.dart';
import 'package:forge/features/learning/infrastructure/learning_repository_factories.dart';
import 'package:forge/features/notes/application/note_commands.dart';
import 'package:forge/features/notes/infrastructure/attachment_remote_applier.dart';
import 'package:forge/features/notes/infrastructure/note_command_service_drift.dart';
import 'package:forge/features/notes/infrastructure/note_link_deletion_maintenance.dart';
import 'package:forge/features/notes/infrastructure/note_remote_appliers.dart';
import 'package:forge/features/notes/infrastructure/note_repository_factories.dart';
import 'package:forge/features/notifications/infrastructure/reminder_remote_appliers.dart';
import 'package:forge/features/notifications/infrastructure/reminder_repository_factories.dart';
import 'package:forge/features/planner/application/planner_commands.dart';
import 'package:forge/features/planner/domain/planning_period_kind.dart';
import 'package:forge/features/planner/infrastructure/planner_command_service_drift.dart';
import 'package:forge/features/planner/infrastructure/planner_remote_appliers.dart';
import 'package:forge/features/planner/infrastructure/planner_repository_factories.dart';
import 'package:forge/features/search/infrastructure/search_repository_factories.dart';
import 'package:forge/features/sync/application/forge_replication_manifest.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/application/sync_inventory.dart';
import 'package:forge/features/sync/application/sync_serialization.dart';
import 'package:forge/features/sync/application/sync_transport.dart';
import 'package:forge/features/sync/domain/conflict/conflict_artifact.dart';
import 'package:forge/features/sync/domain/field_version.dart';
import 'package:forge/features/sync/domain/semantic_group.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_engine.dart';
import 'package:forge/features/tasks/application/recurrence_commands.dart';
import 'package:forge/features/tasks/application/task_commands.dart';
import 'package:forge/features/tasks/domain/recurrence/recurrence_frequency.dart';
import 'package:forge/features/tasks/domain/recurrence/recurrence_rule.dart';
import 'package:forge/features/tasks/domain/task_priority.dart';
import 'package:forge/features/tasks/infrastructure/recurrence_command_service_drift.dart';
import 'package:forge/features/tasks/infrastructure/task_command_service_drift.dart';
import 'package:forge/features/tasks/infrastructure/task_remote_appliers.dart';
import 'package:forge/features/tasks/infrastructure/task_repository_factories.dart';

import '../database/schema/schema_test_database.dart';
import '../helpers/fake_clock.dart';
import '../helpers/fake_id_generator.dart';

/// The backend name every device and the server model agree on.
const String kHarnessBackend = 'supabase';

/// The one owner-derived remote profile every device must bind to (Property 3).
const String kHarnessRemoteProfileId = 'remote-profile-1';

/// The authenticated owner behind [kHarnessRemoteProfileId].
const String kHarnessOwnerUserId = 'owner-1';

/// The shared local profile and taxonomy every device is seeded with. Only the
/// profile row and one life area are pre-seeded; everything else must arrive by
/// replication.
const String kHarnessProfileId = 'profile-1';
const String kHarnessLifeAreaId = 'area-1';

/// Every replicated table the harness compares column by column.
///
/// Ordered parent-before-child so a divergence report names the parent first.
const List<String> kHarnessReplicatedTables = <String>[
  'tasks',
  'recurrence_rules',
  'task_occurrences',
  'task_occurrence_events',
  'notes',
  'note_links',
  'habits',
  'habit_schedules',
  'habit_occurrences',
  'habit_checkins',
  'habit_pauses',
  'courses',
  'study_sessions',
  'planning_periods',
  'focus_sessions',
  'focus_events',
];

/// Replicated entity type to local table, derived from the production
/// [kSyncCategories] registry rather than hand-listed, so a renamed table
/// cannot silently drop an entity from the tombstone assertions.
final Map<String, String> kHarnessEntityTables = <String, String>{
  for (final SyncCategory category in kSyncCategories)
    for (
      int index = 0;
      index < category.entityTypes.length && index < category.tables.length;
      index += 1
    )
      category.entityTypes[index]: category.tables[index],
};

/// Columns excluded from every convergence comparison, with the reason.
///
///  * `created_at_utc`/`updated_at_utc` are local bookkeeping stamped by the
///    receiving device's own clock (the applier stamps the server sequence), so
///    comparing them would fail on every entity while saying nothing about
///    replicated content;
///  * `content_hash` is a device-local manifest override cache the applier is
///    forbidden to write; and
///  * the focus monotonic anchor columns are deliberately device-local
///    (R-FOCUS-002). Copying another device's boot id would make the
///    elapsed-time policy measure a segment against an epoch that never existed
///    here and silently invent focus time, so the applier stores the `remote`
///    sentinel instead. This exclusion set is the same one
///    `test/database/sync/focus_convergence_test.dart` established for the
///    per-feature round trip.
const Set<String> kHarnessIgnoredColumns = <String>{
  'created_at_utc',
  'updated_at_utc',
  'content_hash',
  'wall_anchor_utc',
  'monotonic_anchor_micros',
  'wall_at_utc',
  'monotonic_micros',
  'boot_session_id',
  'command_id',
};

/// The merged composition-root repository factory set.
///
/// Assembled exactly as `lib/app/bootstrap.dart` assembles it. Assembling it
/// differently here would let a device claim a round trip the app does not
/// have, so the shape is deliberately identical.
Map<Type, RepositoryFactory> harnessRepositoryFactories() =>
    <Type, RepositoryFactory>{
      ...taskRepositoryFactories,
      ...areaRepositoryFactories,
      ...noteRepositoryFactories,
      ...habitRepositoryFactories,
      ...focusRepositoryFactories,
      ...learningRepositoryFactories,
      ...goalRepositoryFactories,
      ...roadmapRepositoryFactories,
      ...plannerRepositoryFactories,
      ...fitnessRepositoryFactories,
      ...reminderRepositoryFactories,
      ...searchRepositoryFactories,
    };

/// Every feature's typed appliers, assembled exactly as the composition root
/// does (same order, so the parent taxonomy applies first).
List<RemoteApplier> harnessRemoteAppliers(ProfileId profile) => <RemoteApplier>[
  ...areaRemoteAppliers(profile),
  EntityLinkApplier(profile),
  ...taskRemoteAppliers(profile),
  ...reminderRemoteAppliers(profile),
  ...noteRemoteAppliers(profile),
  AttachmentApplier(profile),
  ...goalRemoteAppliers(profile),
  ...habitRemoteAppliers(profile),
  ...learningRemoteAppliers(profile),
  ...plannerRemoteAppliers(profile),
  ...focusRemoteAppliers(profile),
  ...fitnessRemoteAppliers(profile),
];

// ---------------------------------------------------------------------------
// Deterministic server
// ---------------------------------------------------------------------------

/// Raised by [DeterministicServer] after a push commits but before its response
/// reaches the device, modelling a lost response.
final class LostPushResponse implements Exception {
  const LostPushResponse();

  @override
  String toString() => 'LostPushResponse';
}

final class _ServerEntity {
  _ServerEntity({required this.entityType, required this.payload});

  final String entityType;
  final Map<String, Object?> payload;
  final Map<String, int> fieldVersions = <String, int>{};
  bool tombstone = false;
  int serverVersion = 0;
}

/// A faithful Dart transcription of the accepted server contract, exposed as
/// the production [SyncTransport] port.
///
/// Only the rules a client depends on are modelled, and each is transcribed
/// from `supabase/migrations/0010_forge_explicit_restore.sql` rather than
/// invented:
///
///  * one gap-free `server_seq` per accepted operation, allocated in acceptance
///    order — the sole authority for merge order, never a client wall clock;
///  * a batch whose snapshot epoch is not the server's is refused before any
///    mutation;
///  * a group is accepted or rejected atomically; a `delete`, `patch`, or
///    `restore` naming an entity the server does not have rejects its group;
///  * `insert` onto a new entity stores the payload and sets every field
///    version to 1;
///  * `patch`, `restore`, and `insert` onto an existing entity reconcile field
///    by field: a field whose current version exceeds the pushed base is a
///    same-field contention, the pushed value wins the visible state, and the
///    prior server value is preserved in a durable pullable artifact whose id
///    the response names;
///  * only the explicit `restore` clears a tombstone, and the feed row reports
///    the resulting tombstone state, so no ordinary patch can resurrect a row;
///    and
///  * a `restore` feed row carries the entity's full server payload, while an
///    ordinary patch feed row carries exactly the fields it changed.
final class DeterministicServer implements SyncTransport {
  DeterministicServer({this.pageSize = 32});

  /// Changes per delivered page. Small values force multi-page pulls.
  final int pageSize;

  final Map<String, _ServerEntity> _entities = <String, _ServerEntity>{};
  final List<RemoteChange> _feed = <RemoteChange>[];
  final Map<int, ConflictArtifact> _artifactsBySeq = <int, ConflictArtifact>{};
  final Map<String, String> _artifactIdByOperation = <String, String>{};
  final Set<String> _receipts = <String>{};

  int _seq = 0;
  int _epoch = 0;
  int _artifactCounter = 0;
  int _acceptedRestores = 0;
  int _pushCount = 0;
  PullPage? _lastServedPage;

  /// When true the next push commits durably and then throws
  /// [LostPushResponse]; the device must retry and rely on the server's
  /// operation receipts for duplicate suppression.
  bool dropNextPushResponse = false;

  /// When true the next pull re-serves the previously served page, modelling
  /// duplicate delivery.
  bool replayNextPage = false;

  /// The current snapshot epoch. A batch stamped with any other epoch is
  /// refused before mutation.
  int get epoch => _epoch;

  /// The highest allocated server sequence.
  int get headSeq => _seq;

  /// How many push batches the server has been asked to accept.
  int get pushCount => _pushCount;

  /// Explicit restore operations accepted. Only these clear a tombstone.
  int get acceptedRestoreCount => _acceptedRestores;

  /// Every accepted change in acceptance order.
  List<RemoteChange> get feed => List<RemoteChange>.unmodifiable(_feed);

  /// Durable conflict artifacts keyed by the sequence that created them.
  Map<int, ConflictArtifact> get artifacts =>
      Map<int, ConflictArtifact>.unmodifiable(_artifactsBySeq);

  /// Entity keys (`type/id`) the server holds as accepted tombstones.
  Set<String> get tombstonedKeys => <String>{
    for (final MapEntry<String, _ServerEntity> entry in _entities.entries)
      if (entry.value.tombstone) entry.key,
  };

  /// Live entity payloads keyed `type/id`.
  Map<String, Map<String, Object?>> get liveEntities =>
      <String, Map<String, Object?>>{
        for (final MapEntry<String, _ServerEntity> entry in _entities.entries)
          if (!entry.value.tombstone)
            entry.key: Map<String, Object?>.unmodifiable(entry.value.payload),
      };

  /// Bumps the snapshot epoch, modelling a retention reset. Every device
  /// holding the old epoch must bootstrap before it can push again.
  void bumpEpoch() {
    _epoch += 1;
  }

  @override
  Future<PushResponse> push(PushBatch batch) async {
    _pushCount += 1;
    if (batch.snapshotEpoch.value != _epoch) {
      return PushResponse(
        serverEpoch: SnapshotEpoch(_epoch),
        results: <SemanticGroupResult>[
          for (final SemanticGroup group in batch.groups)
            SemanticGroupResult(
              groupId: group.groupId,
              outcome: SemanticGroupOutcome.staleEpoch,
            ),
        ],
      );
    }
    final List<SemanticGroupResult> results = <SemanticGroupResult>[];
    for (final SemanticGroup group in batch.groups) {
      results.add(_acceptGroup(group));
    }
    if (dropNextPushResponse) {
      dropNextPushResponse = false;
      throw const LostPushResponse();
    }
    return PushResponse(serverEpoch: SnapshotEpoch(_epoch), results: results);
  }

  SemanticGroupResult _acceptGroup(SemanticGroup group) {
    // Validate the whole group before mutating anything: one command is applied
    // as a unit, so a member naming an unknown entity must not leave its
    // siblings applied.
    final Set<String> knownKeys = _entities.keys.toSet();
    for (final SyncOperation operation in group.operations) {
      final String key = '${operation.entityType}/${operation.entityId}';
      if (operation.kind == SyncOperationKind.insert) {
        knownKeys.add(key);
        continue;
      }
      if (!knownKeys.contains(key)) {
        return SemanticGroupResult(
          groupId: group.groupId,
          outcome: SemanticGroupOutcome.rejected,
          rejectionReason: 'unknown_entity',
        );
      }
    }

    String? artifactId;
    for (final SyncOperation operation in group.operations) {
      if (!_receipts.add(operation.operationId)) {
        // Duplicate delivery of an operation the server already accepted is a
        // receipted no-op: no new sequence and no new feed row. The artifact it
        // originally produced is still named so a retry can settle.
        artifactId ??= _artifactIdByOperation[operation.operationId];
        continue;
      }
      final String? produced = _apply(operation);
      if (produced != null) {
        artifactId = produced;
        _artifactIdByOperation[operation.operationId] = produced;
      }
    }
    return SemanticGroupResult(
      groupId: group.groupId,
      outcome: artifactId == null
          ? SemanticGroupOutcome.accepted
          : SemanticGroupOutcome.conflict,
      conflictArtifactId: artifactId,
    );
  }

  /// Applies one operation and returns the artifact id it created, if any.
  String? _apply(SyncOperation operation) {
    _seq += 1;
    final int seq = _seq;
    final String key = '${operation.entityType}/${operation.entityId}';
    final _ServerEntity? existing = _entities[key];

    if (operation.kind == SyncOperationKind.delete) {
      final _ServerEntity entity = existing!;
      entity.tombstone = true;
      entity.serverVersion += 1;
      _appendFeed(
        operation: operation,
        seq: seq,
        entity: entity,
        feedKind: SyncOperationKind.delete,
        feedTombstone: true,
        feedPayload: const <String, Object?>{},
      );
      return null;
    }

    if (operation.kind == SyncOperationKind.insert && existing == null) {
      final _ServerEntity entity = _ServerEntity(
        entityType: operation.entityType,
        payload: Map<String, Object?>.of(operation.payload),
      );
      for (final String field in operation.payload.keys) {
        entity.fieldVersions[field] = 1;
      }
      entity.serverVersion = 1;
      _entities[key] = entity;
      _appendFeed(
        operation: operation,
        seq: seq,
        entity: entity,
        feedKind: SyncOperationKind.insert,
        feedTombstone: false,
        feedPayload: Map<String, Object?>.of(operation.payload),
      );
      return null;
    }

    // patch, restore, or an insert whose entity already exists (an upsert
    // merge). A restore reconciles nothing: it changes the tombstone only.
    final bool restore = operation.kind == SyncOperationKind.restore;
    final _ServerEntity entity = existing!;
    final List<String> fields = restore
        ? const <String>[]
        : operation.changedFields.isNotEmpty
        ? operation.changedFields
        : operation.payload.keys.toList(growable: false);
    final FieldVersionMap? bases = operation.baseFieldVersions;
    final List<String> conflictFields = <String>[];
    final Map<String, Object?> conflictBase = <String, Object?>{};
    final Map<String, Object?> conflictWinner = <String, Object?>{};
    final Map<String, Object?> conflictLoser = <String, Object?>{};
    for (final String field in fields) {
      final Object? incoming = operation.payload[field];
      final int currentVersion = entity.fieldVersions[field] ?? 0;
      final int baseVersion = bases?[field]?.version ?? 0;
      if (currentVersion > baseVersion) {
        conflictFields.add(field);
        conflictBase[field] = null;
        conflictWinner[field] = incoming;
        conflictLoser[field] = entity.payload[field];
      }
      entity.payload[field] = incoming;
      entity.fieldVersions[field] = currentVersion + 1;
    }
    entity.serverVersion += 1;
    if (restore) {
      entity.tombstone = false;
      _acceptedRestores += 1;
    }
    _appendFeed(
      operation: operation,
      seq: seq,
      entity: entity,
      feedKind: operation.kind == SyncOperationKind.insert
          ? SyncOperationKind.insert
          : SyncOperationKind.patch,
      feedTombstone: entity.tombstone,
      feedPayload: restore
          ? Map<String, Object?>.of(entity.payload)
          : Map<String, Object?>.of(operation.payload),
    );
    if (conflictFields.isEmpty) {
      return null;
    }
    _artifactCounter += 1;
    final String artifactId = 'artifact-$_artifactCounter';
    _artifactsBySeq[seq] = ConflictArtifact(
      remoteArtifactId: artifactId,
      entityType: operation.entityType,
      entityId: operation.entityId,
      policy: ConflictPolicyKind.sameFieldLaterServerWins,
      fields: List<String>.unmodifiable(conflictFields),
      createdAtUtc: seq,
      baseSnapshot: Map<String, Object?>.unmodifiable(conflictBase),
      localSnapshot: Map<String, Object?>.unmodifiable(conflictWinner),
      remoteSnapshot: Map<String, Object?>.unmodifiable(conflictLoser),
    );
    return artifactId;
  }

  void _appendFeed({
    required SyncOperation operation,
    required int seq,
    required _ServerEntity entity,
    required SyncOperationKind feedKind,
    required bool feedTombstone,
    required Map<String, Object?> feedPayload,
  }) {
    _feed.add(
      RemoteChange(
        changeId: 'chg-${operation.operationId}',
        entityType: operation.entityType,
        entityId: operation.entityId,
        kind: feedKind,
        serverSeq: ServerSeq(seq),
        serverVersion: entity.serverVersion,
        tombstone: feedTombstone,
        payload: feedPayload,
        fieldVersions: FieldVersionMap(<String, FieldVersion>{
          for (final MapEntry<String, int> version
              in entity.fieldVersions.entries)
            version.key: FieldVersion(
              version: version.value,
              lastOperationId: operation.operationId,
            ),
        }),
      ),
    );
  }

  @override
  Future<PullPage> pull(SyncCursor cursor) async {
    final PullPage? previous = _lastServedPage;
    if (replayNextPage && previous != null) {
      replayNextPage = false;
      return previous;
    }
    // A cursor from an older epoch has no valid position in the current feed;
    // the client must classify it and bootstrap rather than silently resume.
    final int from = cursor.epoch.value == _epoch ? cursor.serverSeq.value : 0;
    final List<RemoteChange> window = <RemoteChange>[
      for (final RemoteChange change in _feed)
        if (change.serverSeq.value > from) change,
    ];
    final List<RemoteChange> changes = window.length <= pageSize
        ? window
        : window.sublist(0, pageSize);
    final int toSeq = changes.isEmpty ? from : changes.last.serverSeq.value;
    // Durable artifacts created inside this page's range travel with the page,
    // exactly as `forge.pull` returns them, so a losing value is recoverable on
    // every device that pulls the page (R-SYNC-004).
    final List<ConflictArtifact> conflicts =
        <ConflictArtifact>[
          for (final MapEntry<int, ConflictArtifact> entry
              in _artifactsBySeq.entries)
            if (entry.key > from && entry.key <= toSeq) entry.value,
        ]..sort(
          (ConflictArtifact a, ConflictArtifact b) =>
              a.createdAtUtc.compareTo(b.createdAtUtc),
        );
    final PullPage page = PullPage(
      remoteProfileId: RemoteProfileId(kHarnessRemoteProfileId),
      epoch: SnapshotEpoch(_epoch),
      fromSeq: ServerSeq(from),
      toSeq: ServerSeq(toSeq),
      changes: changes,
      conflicts: conflicts,
      nextCursor: SyncCursor(
        epoch: SnapshotEpoch(_epoch),
        serverSeq: ServerSeq(toSeq),
        opaqueToken: 'next-$_epoch-$toSeq',
      ),
      hasMore: changes.length < window.length,
    );
    _lastServedPage = page;
    return page;
  }
}

// ---------------------------------------------------------------------------
// Production device
// ---------------------------------------------------------------------------

/// One production-backed device: an independent Drift generation with the real
/// command producers, the real sync engine, and the real typed appliers.
final class ProductionDevice {
  ProductionDevice._({
    required this.index,
    required this.file,
    required this.transport,
    required this.remoteProfileId,
    required this.ownerUserId,
    required this.deviceId,
    required this.clock,
    required this.ids,
    required this.onProgress,
  });

  /// Opens device [index] with its own on-disk generation under [directory].
  ///
  /// The store is on disk rather than in memory so [restart] can genuinely
  /// close the connection and reopen a brand-new stack over the same bytes.
  ///
  /// [transport] is the only seam between the deterministic transcription of the
  /// server contract ([DeterministicServer]) and a real backend: the local
  /// Supabase gate (task 3.17) passes a real `SupabaseSyncTransport` and its own
  /// owner-derived [remoteProfileId]/[ownerUserId]/[deviceId], which a real
  /// server requires to be UUIDs. Everything else — the generation, the command
  /// producers, the engine, the appliers, the status projection — is identical,
  /// so the two gates compare like for like.
  static Future<ProductionDevice> open({
    required int index,
    required Directory directory,
    required SyncTransport transport,
    String remoteProfileId = kHarnessRemoteProfileId,
    String ownerUserId = kHarnessOwnerUserId,
    String? deviceId,
    int? idSequenceStart,
    Duration clockSkew = Duration.zero,
    SyncProgressSink? onProgress,
  }) async {
    final File file = File(
      '${directory.path}${Platform.pathSeparator}device-$index.sqlite',
    );
    final ProductionDevice device = ProductionDevice._(
      index: index,
      file: file,
      transport: transport,
      remoteProfileId: remoteProfileId,
      ownerUserId: ownerUserId,
      deviceId: deviceId ?? 'device-$index',
      // Arbitrary client clock skew, including a device a day behind or ahead.
      // Authority must come from server acceptance order alone, so a skewed
      // clock must not win anything by it.
      clock: FakeClock(initialUtc: DateTime.utc(2024, 6, 3, 9).add(clockSkew)),
      // Disjoint per-device id ranges: two devices must never mint the same
      // entity id, or a reference-preservation failure would look like a
      // convergence success.
      ids: FakeIdGenerator.sequential(
        start: idSequenceStart ?? (1 + index * 100000),
      ),
      onProgress: onProgress,
    );
    await device._openStack(seed: true);
    return device;
  }

  final int index;
  final File file;
  final SyncTransport transport;

  /// The one owner-derived remote profile this device binds its unchanged local
  /// profile to.
  final String remoteProfileId;

  /// The authenticated owner behind [remoteProfileId].
  final String ownerUserId;

  /// This device's wire device id.
  final String deviceId;
  final FakeClock clock;
  final FakeIdGenerator ids;

  /// The engine's own progress reports, when a caller wants to observe what a
  /// run would surface. The local-backend gate (task 3.17) scans them to prove
  /// no payload, token, or content reaches an observable channel.
  final SyncProgressSink? onProgress;

  late ForgeSchemaDatabase db;
  late DriftUnitOfWork unitOfWork;
  late ForgeCommandBus bus;
  late RemoteApplierRegistry appliers;
  late DriftSyncInventoryReader inventoryReader;
  late SupabaseSyncEngine engine;

  late DriftTaskCommandService tasks;
  late DriftRecurrenceCommandService recurrence;
  late DriftNoteCommandService notes;
  late DriftHabitCommandService habits;
  late DriftLearningCommandService learning;
  late DriftPlannerCommandService planner;
  late DriftFocusCommandService focus;
  late DeletionService deletion;

  /// A pull-phase fault the next exchange injects, or null. Production never
  /// passes one; the harness uses it to prove the page rolls back whole.
  PullApplyPhase? pullFaultPhase;

  int _commandCounter = 0;

  ProfileId get profileId => ProfileId(kHarnessProfileId);

  LifeAreaId get lifeAreaId => LifeAreaId(kHarnessLifeAreaId);

  /// A command id unique across devices and across restarts.
  CommandId nextCommandId(String seed) {
    _commandCounter += 1;
    return CommandId('cmd-d$index-$_commandCounter-$seed');
  }

  Future<void> _openStack({required bool seed}) async {
    db = ForgeSchemaDatabase(NativeDatabase(file));
    if (seed) {
      await insertProfile(db, id: kHarnessProfileId);
      await _insertLifeArea(db);
      await _bindRemoteProfile(db);
    }
    unitOfWork = DriftUnitOfWork(
      db,
      activeProfileResolver: () => kHarnessProfileId,
      repositoryFactories: harnessRepositoryFactories(),
    );
    bus = ForgeCommandBus(
      unitOfWork: unitOfWork,
      clock: clock,
      afterCommit: AfterCommitDispatcher(),
      searchCoordinator: buildForgeSearchRegistry(),
    );
    appliers = RemoteApplierRegistry(harnessRemoteAppliers(profileId));
    inventoryReader = DriftSyncInventoryReader(db);
    final SyncIdentityTranslator identity = SyncIdentityTranslator(
      SyncProfileLink(
        localProfileId: profileId,
        backend: kHarnessBackend,
        ownerUserId: OwnerUserId(ownerUserId),
        remoteProfileId: RemoteProfileId(remoteProfileId),
        state: SyncLinkState.linked,
      ),
    );
    engine = SupabaseSyncEngine(
      unitOfWork: unitOfWork,
      transport: transport,
      pullApply: PullApplyCoordinator(
        unitOfWork: unitOfWork,
        appliers: appliers,
        clock: clock,
        fault: (PullApplyPhase phase) async {
          if (pullFaultPhase == phase) {
            pullFaultPhase = null;
            throw StateError('injected crash at ${phase.name}');
          }
        },
      ),
      acknowledgements: SyncAcknowledgementService(
        unitOfWork: unitOfWork,
        clock: clock,
      ),
      envelopeBuilder: PushEnvelopeBuilder(
        translator: identity,
        manifest: buildForgeReplicationManifestV1(),
      ),
      pullTranslator: PullTranslator(identity),
      clock: clock,
      profileId: profileId,
      deviceId: DeviceId(deviceId),
      backend: kHarnessBackend,
      onProgress: onProgress,
    );
    tasks = DriftTaskCommandService(bus: bus, clock: clock, idGenerator: ids);
    recurrence = DriftRecurrenceCommandService(
      bus: bus,
      clock: clock,
      idGenerator: ids,
      timeZoneResolver: TimezonePackageResolver.initialized(),
    );
    notes = DriftNoteCommandService(bus: bus, clock: clock, idGenerator: ids);
    habits = DriftHabitCommandService(bus: bus, clock: clock, idGenerator: ids);
    learning = DriftLearningCommandService(
      bus: bus,
      clock: clock,
      idGenerator: ids,
    );
    planner = DriftPlannerCommandService(
      bus: bus,
      clock: clock,
      idGenerator: ids,
    );
    focus = DriftFocusCommandService(
      bus: bus,
      clock: clock,
      monotonic: FakeMonotonicClock(bootId: 'boot-$index'),
      idGenerator: ids,
    );
    deletion = DeletionService(
      bus: bus,
      registry: TrashRegistry(<TrashableEntity>[
        TrashableEntity(entityType: 'task', tableName: 'tasks'),
        TrashableEntity(
          entityType: noteTrashableEntityType,
          tableName: 'notes',
        ),
      ]),
      clock: clock,
      idGenerator: ids,
      maintenanceHooks: const <String, DeletionMaintenanceHook>{
        noteTrashableEntityType: NoteLinkDeletionMaintenance(),
      },
    );
  }

  /// A hard kill and relaunch: the connection closes and a completely new
  /// command/engine/applier stack opens over the same bytes. Nothing in memory
  /// may be the source of truth.
  Future<void> restart() async {
    await db.close();
    await _openStack(seed: false);
  }

  Future<void> close() => db.close();

  Future<void> _insertLifeArea(ForgeSchemaDatabase target) =>
      target.customStatement(
        'INSERT INTO life_areas '
        '(id, profile_id, name, normalized_name, rank, is_default, '
        'created_at_utc, updated_at_utc) VALUES (?, ?, ?, ?, ?, 1, 0, 0)',
        <Object?>[
          kHarnessLifeAreaId,
          kHarnessProfileId,
          'Career',
          'career',
          'm',
        ],
      );

  /// Binds this device's unchanged local profile to the one owner-derived
  /// remote profile (Property 3). The local `profile_id` is never rekeyed.
  Future<void> _bindRemoteProfile(ForgeSchemaDatabase target) =>
      target.customStatement(
        'INSERT INTO sync_profile_links '
        '(local_profile_id, backend, owner_user_id, remote_profile_id, state, '
        'updated_at_utc) VALUES (?, ?, ?, ?, ?, 0)',
        <Object?>[
          kHarnessProfileId,
          kHarnessBackend,
          ownerUserId,
          remoteProfileId,
          SyncLinkState.linked.name,
        ],
      );

  // --- exchange -----------------------------------------------------------

  /// One bounded production exchange: push, acknowledge, then pull to head.
  Future<SyncRunReport> syncNow() => engine.syncNow();

  /// Forgets how far pull has progressed and which operations were applied, so
  /// the next pull rebuilds from the new epoch's genesis.
  ///
  /// This is the production engine's own reset (`resetAccountBookkeeping`), the
  /// durable effect a verified bootstrap leaves behind. Re-applying the feed is
  /// idempotent, so a device that resets converges to the same state.
  Future<void> resetPullProgress() => engine.resetAccountBookkeeping();

  /// The durable state a verified bootstrap onto [epoch] leaves behind: pull
  /// progress forgotten, queued intent rebased, and the cursor sitting at the
  /// new epoch's genesis so the next page is contiguous rather than a
  /// generation mismatch.
  ///
  /// `SyncBootstrapCoordinator` owns the real staged-generation flow and has its
  /// own tests (task 3.10); reproducing its full ceremony here would prove
  /// nothing extra about multi-device convergence.
  Future<void> bootstrapOntoEpoch(int epoch) async {
    await resetPullProgress();
    await rebaseQueuedEpoch(epoch);
    await db.customStatement(
      'INSERT INTO sync_cursors '
      '(profile_id, backend, epoch, server_seq, updated_at_utc) '
      'VALUES (?, ?, ?, 0, 0) '
      'ON CONFLICT(profile_id, backend) DO UPDATE SET epoch = excluded.epoch, '
      'server_seq = 0, cursor = NULL',
      <Object?>[kHarnessProfileId, kHarnessBackend, epoch],
    );
  }

  /// Distinct outbox groups still waiting to be sent.
  Future<int> pendingGroupCount() => countRows(
    'SELECT COUNT(DISTINCT group_id) FROM outbox_mutations '
    "WHERE profile_id = ? AND state = 'pending'",
    <Object?>[kHarnessProfileId],
  );

  /// Distinct outbox groups currently stuck in the `in_flight` state.
  Future<int> inFlightGroupCount() => countRows(
    'SELECT COUNT(DISTINCT group_id) FROM outbox_mutations '
    "WHERE profile_id = ? AND state = 'in_flight'",
    <Object?>[kHarnessProfileId],
  );

  /// Journal entries currently stuck in the `in_flight` state.
  Future<int> inFlightJournalCount() => countRows(
    'SELECT COUNT(*) FROM pending_command_journal '
    "WHERE profile_id = ? AND state = 'in_flight'",
    <Object?>[kHarnessProfileId],
  );

  /// The exact durable state a process kill between
  /// `SyncAcknowledgementService.beginSend` and the transport response leaves
  /// behind: every queued row and its journal entry sits in `in_flight` with no
  /// live sender anywhere.
  ///
  /// A kill cannot be emulated in process — the whole point is that no Dart
  /// code runs afterwards — so the harness writes the durable rows the killed
  /// process would have left and then [restart]s over them.
  Future<void> strandQueuedWorkAsInFlight() async {
    await db.customStatement(
      "UPDATE outbox_mutations SET state = 'in_flight' "
      "WHERE profile_id = ? AND state = 'pending'",
      <Object?>[kHarnessProfileId],
    );
    await db.customStatement(
      "UPDATE pending_command_journal SET state = 'in_flight' "
      "WHERE profile_id = ? AND state = 'pending' "
      'AND sync_group_id IS NOT NULL',
      <Object?>[kHarnessProfileId],
    );
  }

  /// Pulls to head without pushing, for a device that is only receiving.
  Future<PullSummary> pullToHead() => engine.pullToHead();

  // --- durable reads ------------------------------------------------------

  Future<SyncCursor> readCursor() async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT epoch, server_seq, cursor FROM sync_cursors '
          'WHERE profile_id = ? AND backend = ?',
          variables: <Variable<Object>>[
            Variable<String>(kHarnessProfileId),
            Variable<String>(kHarnessBackend),
          ],
        )
        .get();
    if (rows.isEmpty) {
      return SyncCursor.initial();
    }
    final Map<String, Object?> row = rows.single.data;
    return SyncCursor(
      epoch: SnapshotEpoch(row['epoch']! as int),
      serverSeq: ServerSeq((row['server_seq'] as int?) ?? 0),
      opaqueToken: row['cursor'] as String?,
    );
  }

  Future<int> countRows(
    String sql, [
    List<Object?> args = const <Object?>[],
  ]) async {
    final List<QueryRow> rows = await db
        .customSelect(
          sql,
          variables: <Variable<Object>>[
            for (final Object? value in args) Variable<Object>(value!),
          ],
        )
        .get();
    return rows.single.data.values.first! as int;
  }

  /// Every replicated table as ordered column maps, for divergence reporting.
  Future<Map<String, List<Map<String, Object?>>>> replicatedSnapshot() async {
    final Map<String, List<Map<String, Object?>>> snapshot =
        <String, List<Map<String, Object?>>>{};
    for (final String table in kHarnessReplicatedTables) {
      snapshot[table] = await tableRows(table);
    }
    return snapshot;
  }

  Future<List<Map<String, Object?>>> tableRows(String table) async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT * FROM $table WHERE profile_id = ? ORDER BY id',
          variables: <Variable<Object>>[Variable<String>(kHarnessProfileId)],
        )
        .get();
    return rows
        .map((QueryRow row) {
          final Map<String, Object?> copy = Map<String, Object?>.of(row.data);
          copy.removeWhere(
            (String column, Object? _) =>
                kHarnessIgnoredColumns.contains(column),
          );
          return copy;
        })
        .toList(growable: false);
  }

  /// Counts live local rows for [entityType]/[entityId].
  ///
  /// "Live" adapts to the table: a soft-deletable table is live when its
  /// deletion marker is null, and a hard-deleted table (`note_links`) is live
  /// only when the row is present at all. Both must be zero once the server
  /// holds an accepted tombstone.
  Future<int> countLiveEntityRows(String entityType, String entityId) async {
    final String? table = kHarnessEntityTables[entityType];
    if (table == null) {
      throw StateError('No replicated table registered for $entityType.');
    }
    final List<QueryRow> columns = await db
        .customSelect(
          'SELECT name FROM pragma_table_info(?)',
          variables: <Variable<Object>>[Variable<String>(table)],
        )
        .get();
    final bool softDeletable = columns.any(
      (QueryRow row) => row.data['name'] == 'deleted_at_utc',
    );
    final String where = softDeletable
        ? 'WHERE profile_id = ? AND id = ? AND deleted_at_utc IS NULL'
        : 'WHERE profile_id = ? AND id = ?';
    return countRows('SELECT COUNT(*) FROM $table $where', <Object?>[
      kHarnessProfileId,
      entityId,
    ]);
  }

  /// The real durable convergence projection this device would render.
  Future<SyncConvergenceSnapshot> readConvergence() => inventoryReader
      .readConvergenceSnapshot(profileId, backend: kHarnessBackend);

  /// The remote profile this device is durably bound to, or null.
  Future<String?> boundRemoteProfileId() async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT remote_profile_id FROM sync_profile_links '
          'WHERE local_profile_id = ? AND backend = ?',
          variables: <Variable<Object>>[
            Variable<String>(kHarnessProfileId),
            Variable<String>(kHarnessBackend),
          ],
        )
        .get();
    return rows.isEmpty
        ? null
        : rows.single.data['remote_profile_id'] as String?;
  }

  /// Re-stamps every queued operation at [epoch].
  ///
  /// A verified bootstrap rebases queued intent onto the new snapshot epoch;
  /// this is the same durable effect without running the whole bootstrap
  /// coordinator, which task 3.10 covers on its own.
  Future<void> rebaseQueuedEpoch(int epoch) => db.customStatement(
    'UPDATE outbox_mutations SET snapshot_epoch = ? WHERE profile_id = ?',
    <Object?>[epoch, kHarnessProfileId],
  );

  // --- real command producers --------------------------------------------

  Future<String> createTask(String title, {String seed = 'task'}) async {
    final Result<CommittedCommandResult> result = await tasks.create(
      commandId: nextCommandId(seed),
      profileId: profileId,
      input: CreateTaskInput(lifeAreaId: lifeAreaId, title: title),
    );
    return _idOf(result);
  }

  Future<void> renameTask(String taskId, String title) async {
    await tasks.update(
      commandId: nextCommandId('rename'),
      profileId: profileId,
      taskId: TaskId(taskId),
      input: UpdateTaskInput(title: title),
    );
  }

  /// Edits a task field disjoint from its title, so two devices can race
  /// different fields of the same row.
  Future<void> setTaskPriority(String taskId, TaskPriority priority) async {
    await tasks.update(
      commandId: nextCommandId('priority'),
      profileId: profileId,
      taskId: TaskId(taskId),
      input: UpdateTaskInput(priority: priority),
    );
  }

  Future<void> deleteTask(String taskId) async {
    await deletion.softDelete(
      command: DurableCommand(
        profileId: profileId,
        commandId: nextCommandId('task-delete'),
        commandType: 'task.delete',
        schemaVersion: 1,
        requestHash: 'h-del-$taskId-$index',
        canonicalPayload: '{"task_id":"$taskId"}',
      ),
      ref: EntityRef(entityType: 'task', entityId: taskId),
    );
  }

  Future<void> restoreTask(String taskId) async {
    await deletion.restore(
      command: DurableCommand(
        profileId: profileId,
        commandId: nextCommandId('task-restore'),
        commandType: 'task.restore',
        schemaVersion: 1,
        requestHash: 'h-res-$taskId-$index',
        canonicalPayload: '{"task_id":"$taskId"}',
      ),
      ref: EntityRef(entityType: 'task', entityId: taskId),
    );
  }

  /// Sets a recurrence, which enqueues the rule and materializes the first
  /// occurrence: the parent-child family behind `task_occurrence` and
  /// `task_occurrence_event`.
  Future<void> setRecurrence(String taskId) async {
    await recurrence.setRecurrence(
      commandId: nextCommandId('recur'),
      profileId: profileId,
      taskId: TaskId(taskId),
      input: SetRecurrenceInput(
        rule: RecurrenceRule(
          frequency: RecurrenceFrequency.daily,
          start: LocalDate(2024, 6, 3),
          timezoneId: 'UTC',
        ),
      ),
    );
  }

  /// Completes the open occurrence: an in-place rewrite of the existing
  /// `task_occurrences` row plus a new `task_occurrence_events` row.
  Future<void> completeOccurrence(String taskId) async {
    await recurrence.completeOccurrence(
      commandId: nextCommandId('complete'),
      profileId: profileId,
      taskId: TaskId(taskId),
    );
  }

  /// Undoes the last occurrence change, which rewrites the occurrence row and
  /// its event lineage in place.
  Future<void> undoOccurrence(String taskId) async {
    await recurrence.undoLastOccurrenceChange(
      commandId: nextCommandId('undo'),
      profileId: profileId,
      taskId: TaskId(taskId),
    );
  }

  Future<String> createNote(
    String title, {
    String body = '',
    String seed = 'note',
  }) async {
    final Result<CommittedCommandResult> result = await notes.create(
      commandId: nextCommandId(seed),
      profileId: profileId,
      input: CreateNoteInput(lifeAreaId: lifeAreaId, title: title, body: body),
    );
    return _idOf(result);
  }

  /// Rewrites a note body, which re-derives every `note_links` row in place.
  Future<void> editNoteBody(String noteId, String body) async {
    await notes.update(
      commandId: nextCommandId('note-body'),
      profileId: profileId,
      noteId: NoteId(noteId),
      input: UpdateNoteInput(body: body),
    );
  }

  Future<void> deleteNote(String noteId) async {
    await deletion.softDelete(
      command: DurableCommand(
        profileId: profileId,
        commandId: nextCommandId('note-delete'),
        commandType: 'note.delete',
        schemaVersion: 1,
        requestHash: 'h-ndel-$noteId-$index',
        canonicalPayload: '{"note_id":"$noteId"}',
      ),
      ref: EntityRef(entityType: noteTrashableEntityType, entityId: noteId),
    );
  }

  Future<void> restoreNote(String noteId) async {
    await deletion.restore(
      command: DurableCommand(
        profileId: profileId,
        commandId: nextCommandId('note-restore'),
        commandType: 'note.restore',
        schemaVersion: 1,
        requestHash: 'h-nres-$noteId-$index',
        canonicalPayload: '{"note_id":"$noteId"}',
      ),
      ref: EntityRef(entityType: noteTrashableEntityType, entityId: noteId),
    );
  }

  Future<String> createHabit(String title, {String seed = 'habit'}) async {
    // Minted from [ids] like every other entity in this harness, and never
    // hand-rolled from [seed]. A real backend stores `forge.entities.entity_id`
    // as `uuid`, so a readable non-UUID id is refused at the wire boundary: the
    // habit group is rejected while its accepted `habit_occurrence` and
    // `habit_checkin` children stay in the feed, which leaves the ordered feed
    // permanently unappliable on every other device with
    // `sync.pull.missing_parent`. Production habit ids are UUIDv7, so the
    // readable id was an artefact of the harness, not of the client.
    final String habitId = ids.uuidV7();
    await habits.createHabit(
      commandId: nextCommandId(seed),
      profileId: profileId,
      habitId: HabitId(habitId),
      input: CreateHabitInput(
        lifeAreaId: kHarnessLifeAreaId,
        title: title,
        rank: 'm',
        rule: HabitScheduleRule(
          frequency: HabitFrequency.daily,
          scheduleKind: HabitScheduleKind.dated,
          start: LocalDate(2024, 6, 3),
          timezoneId: 'UTC',
        ),
        target: HabitTarget.boolean(),
      ),
    );
    return habitId;
  }

  /// Checks a habit in, which rewrites the `habit_occurrences` projection in
  /// place and inserts the current `habit_checkins` observation.
  Future<void> checkInHabit(String habitId, {int day = 3}) async {
    await habits.checkIn(
      commandId: nextCommandId('checkin-$day'),
      profileId: profileId,
      habitId: HabitId(habitId),
      input: CheckInInput(
        onDate: LocalDate(2024, 6, day),
        kind: ObservationInputKind.booleanTrue,
      ),
    );
  }

  /// Corrects an observation, which supersedes the prior `habit_checkins` row:
  /// the `is_current` rewrite the coverage matrix could not derive.
  Future<void> correctHabitObservation(String habitId, String logicalId) async {
    await habits.correctObservation(
      commandId: nextCommandId('correct'),
      profileId: profileId,
      habitId: HabitId(habitId),
      input: CorrectObservationInput(
        logicalId: logicalId,
        kind: ObservationInputKind.booleanTrue,
      ),
    );
  }

  Future<void> pauseHabit(String habitId) async {
    await habits.pauseHabit(
      commandId: nextCommandId('pause'),
      profileId: profileId,
      habitId: HabitId(habitId),
      input: PauseHabitInput(
        startDate: LocalDate(2024, 6, 10),
        endDate: LocalDate(2024, 6, 12),
      ),
    );
  }

  Future<String> createCourse(String title, {String seed = 'course'}) async {
    final Result<CommittedCommandResult> result = await learning.createResource(
      commandId: nextCommandId(seed),
      profileId: profileId,
      input: CreateResourceInput(
        lifeAreaId: kHarnessLifeAreaId,
        title: title,
        type: LearningResourceType.course,
      ),
    );
    return _idOf(result, key: 'resource_id');
  }

  Future<void> logStudySession(String resourceId) async {
    final int start = clock.utcNow().microsecondsSinceEpoch;
    await learning.logStudySession(
      commandId: nextCommandId('study'),
      profileId: profileId,
      input: LogStudySessionInput(
        resourceId: resourceId,
        startedAtUtc: start,
        endedAtUtc: start + 1800 * 1000000,
      ),
    );
  }

  /// Corrects a study session, which supersedes the prior row by rewriting its
  /// `is_current` flag: the second cell this harness observes.
  Future<void> correctStudySession(String logicalId) async {
    final int start = clock.utcNow().microsecondsSinceEpoch;
    await learning.correctStudySession(
      commandId: nextCommandId('study-correct'),
      profileId: profileId,
      input: CorrectStudySessionInput(
        logicalId: logicalId,
        startedAtUtc: start,
        endedAtUtc: start + 900 * 1000000,
      ),
    );
  }

  Future<void> savePlanningRecord(String periodKey) async {
    await planner.savePlanningRecord(
      commandId: nextCommandId('plan-$periodKey'),
      profileId: profileId,
      input: SavePlanningRecordInput(
        lifeAreaId: kHarnessLifeAreaId,
        kind: PlanningPeriodKind.week,
        periodKey: periodKey,
      ),
    );
  }

  Future<void> startFocusSession() async {
    await focus.start(
      commandId: nextCommandId('focus'),
      profileId: profileId,
      input: StartFocusSessionInput.countUp(lifeAreaId: kHarnessLifeAreaId),
    );
  }

  static String _idOf(
    Result<CommittedCommandResult> result, {
    String key = 'id',
  }) {
    if (result is! Success<CommittedCommandResult>) {
      throw StateError('Command failed: $result');
    }
    final Map<String, Object?> payload =
        jsonDecode(result.value.resultPayload!) as Map<String, Object?>;
    final Object? id = payload[key];
    if (id is! String) {
      throw StateError('Command result carried no $key: $payload');
    }
    return id;
  }
}

// ---------------------------------------------------------------------------
// Divergence reporting
// ---------------------------------------------------------------------------

/// The per-table difference between two device snapshots, as a readable report.
///
/// Empty when the two agree. A non-empty result names the table, the row, and
/// the column that diverged, so a counterexample says what is wrong rather than
/// dumping two large maps.
String describeSnapshotDivergence(
  String leftLabel,
  Map<String, List<Map<String, Object?>>> left,
  String rightLabel,
  Map<String, List<Map<String, Object?>>> right,
) {
  final List<String> problems = <String>[];
  for (final String table in kHarnessReplicatedTables) {
    final List<Map<String, Object?>> a =
        left[table] ?? const <Map<String, Object?>>[];
    final List<Map<String, Object?>> b =
        right[table] ?? const <Map<String, Object?>>[];
    if (a.length != b.length) {
      problems.add(
        '$table: $leftLabel has ${a.length} row(s) ${_ids(a)}, '
        '$rightLabel has ${b.length} ${_ids(b)}',
      );
      continue;
    }
    for (int i = 0; i < a.length; i += 1) {
      for (final String column in a[i].keys) {
        if (a[i][column] != b[i][column]) {
          problems.add(
            '$table[${a[i]['id']}].$column: $leftLabel=${a[i][column]} '
            '$rightLabel=${b[i][column]}',
          );
        }
      }
    }
  }
  return problems.join('\n');
}

List<Object?> _ids(List<Map<String, Object?>> rows) =>
    rows.map((Map<String, Object?> row) => row['id']).toList(growable: false);
