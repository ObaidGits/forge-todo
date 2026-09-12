/// Generates the producer/server/applier/operation/bootstrap coverage matrix
/// for every entity in `kReplicatedV1Entities` (task 3.14; R-SYNC-001,
/// R-SYNC-002, R-SYNC-003, R-SYNC-004, R-NOTE-006, NFR-MAIN-004, NFR-REL-003,
/// NFR-SEC-002).
///
/// ## Why this exists
///
/// Replication coverage used to be argued with hand-written exception sets
/// (`kReplicatedWithoutApplier`, `kReplicatedWithoutProducer`, ...). A set is
/// not proof: it records a name and asserts the name is still absent, which
/// says nothing about the cell it stands for and rots silently as the code
/// moves.
///
/// This library derives every cell from the code that actually decides the
/// round trip:
///
///  * `kReplicatedV1Entities` and [buildForgeReplicationManifestV1] — what may
///    be pushed, and which fields are stripped before the wire;
///  * `supabase/migrations/*.sql` — the server allowlist, payload validation,
///    owner/RLS derivation, field-version writes, and the accepted change-feed
///    row;
///  * the feature `RemoteApplier` factories — what a device can apply;
///  * the outbox producers in `lib/` — what a device actually sends, and with
///    which operation kinds;
///  * the `TrashRegistry` composition — which entities have a delete/restore
///    path at all;
///  * `test/` — which entity has executed deterministic evidence.
///
/// A cell is [CellStatus.proved] when the generated facts establish it,
/// [CellStatus.special] when the generated facts themselves show the entity is
/// not an ordinary replicated round trip (a projection, a parentless child, a
/// feature that cannot author a row), and [CellStatus.gap] otherwise. Only a
/// gap needs a declaration, and a declaration is checked against the facts in
/// both directions, so it cannot outlive the gap it describes.
library;

import 'dart:convert';
import 'dart:io';

import 'package:forge/app/infrastructure/database/sync/entity_link_remote_applier.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/areas/infrastructure/area_remote_appliers.dart';
import 'package:forge/features/fitness/infrastructure/fitness_remote_appliers.dart';
import 'package:forge/features/focus/infrastructure/focus_remote_appliers.dart';
import 'package:forge/features/goals/infrastructure/goal_remote_appliers.dart';
import 'package:forge/features/habits/infrastructure/habit_remote_appliers.dart';
import 'package:forge/features/learning/infrastructure/learning_remote_appliers.dart';
import 'package:forge/features/notes/infrastructure/attachment_remote_applier.dart';
import 'package:forge/features/notes/infrastructure/note_remote_appliers.dart';
import 'package:forge/features/notifications/infrastructure/reminder_remote_appliers.dart';
import 'package:forge/features/planner/infrastructure/planner_remote_appliers.dart';
import 'package:forge/features/sync/application/forge_replication_manifest.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/application/sync_inventory.dart';
import 'package:forge/features/sync/domain/replication_manifest.dart';
import 'package:forge/features/tasks/infrastructure/task_remote_appliers.dart';

/// Every feature's typed appliers, assembled exactly as the composition root
/// does. Assembling them differently here would let the matrix claim coverage
/// the app does not have, so the shape is kept deliberately identical.
Set<String> compositionRootAppliableEntityTypes() {
  final ProfileId profile = ProfileId('replication-matrix-profile');
  return <RemoteApplier>[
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
  ].map((RemoteApplier applier) => applier.entityType).toSet();
}

/// How well a single matrix cell is established by the generated facts.
enum CellStatus {
  /// The generated facts establish the cell.
  proved('proved'),

  /// The generated facts establish that the entity is deliberately not an
  /// ordinary replicated round trip for this dimension.
  special('special'),

  /// The generated facts establish that the cell is missing. Needs an explicit
  /// declaration naming status, owner task, and reason.
  gap('gap');

  const CellStatus(this.wire);

  final String wire;
}

/// The evidence status vocabulary this bugfix allows for a named gap.
enum MatrixEvidenceStatus {
  confirmed('Confirmed'),
  notReproduced('Not reproduced'),
  blocked('Blocked');

  const MatrixEvidenceStatus(this.label);

  final String label;
}

/// The dimensions the matrix emits for every replicated entity.
enum MatrixDimension {
  producer('producer'),
  serializerTransform('serializer_transform'),
  semanticGroupParentOrder('semantic_group_parent_order'),
  serverAllowlist('server_allowlist'),
  serverPayloadValidation('server_payload_validation'),
  serverOwnerRls('server_owner_rls'),
  serverFieldVersions('server_field_versions'),
  serverFeedRow('server_accepted_feed_row'),
  typedApplier('typed_applier'),
  duplicateBehavior('duplicate_behavior'),
  operationCreate('operation_create'),
  operationUpdate('operation_update'),
  operationDelete('operation_tombstone_delete'),
  operationRestore('operation_valid_restore'),
  operationConflict('operation_conflict'),
  bootstrapStagedGeneration('bootstrap_staged_generation'),
  evidenceDeterministic('evidence_deterministic'),
  evidenceLocalBackend('evidence_local_backend'),
  evidenceHostedBackend('evidence_hosted_backend');

  const MatrixDimension(this.wire);

  final String wire;
}

/// How an entity participates in replication, derived from the facts.
enum EntityClassification {
  /// Ordinary replicated round trip: a local producer and a typed applier.
  ordinary('ordinary_replicated'),

  /// The `R-SYNC-001` projection onto the existing local profile. Never an
  /// ordinary `profiles` insert or rekey.
  profileProjection('special_profile_metadata_projection'),

  /// A replication class over rows of another table, with no table of its own.
  virtualProjection('special_virtual_projection'),

  /// Appliable but never produced here: the device can be told about one and
  /// can never author one.
  receiveOnly('receive_only'),

  /// Produced but not appliable on the receiving side.
  sendOnly('send_only'),

  /// Neither produced nor appliable because the authoring feature does not
  /// exist yet, so no device can create a row.
  featureAbsent('feature_absent');

  const EntityClassification(this.wire);

  final String wire;
}

/// One declared explanation for a generated gap.
final class MatrixGapDeclaration {
  const MatrixGapDeclaration({
    required this.entityType,
    required this.dimension,
    required this.status,
    required this.ownerTask,
    required this.reason,
  });

  /// The entity this declaration covers, or `*` for every entity whose cell in
  /// [dimension] is a gap for the same shared reason.
  final String entityType;
  final MatrixDimension dimension;
  final MatrixEvidenceStatus status;

  /// The spec task that owns closing or executing this cell.
  final String ownerTask;
  final String reason;

  String get key => '$entityType/${dimension.wire}';

  Map<String, Object?> toJson() => <String, Object?>{
    'entityType': entityType,
    'dimension': dimension.wire,
    'evidenceStatus': status.label,
    'ownerTask': ownerTask,
    'reason': reason,
  };
}

/// One generated matrix cell.
final class MatrixCell {
  const MatrixCell({
    required this.entityType,
    required this.dimension,
    required this.status,
    required this.detail,
  });

  final String entityType;
  final MatrixDimension dimension;
  final CellStatus status;

  /// The generated fact behind [status]. Never user content.
  final String detail;

  String get key => '$entityType/${dimension.wire}';

  Map<String, Object?> toJson() => <String, Object?>{
    'entityType': entityType,
    'dimension': dimension.wire,
    'status': status.wire,
    'detail': detail,
  };
}

/// The generated coverage matrix plus the repository-wide facts behind it.
final class ReplicationMatrix {
  ReplicationMatrix({
    required this.entityTypes,
    required this.classifications,
    required this.cells,
    required this.facts,
    required this.declarations,
    required this.producedEntityTypes,
    required this.appliableEntityTypes,
  });

  final List<String> entityTypes;

  /// The entity types `lib/` actually enqueues on outbox drafts.
  final Set<String> producedEntityTypes;

  /// The entity types the composition root can apply on pull.
  final Set<String> appliableEntityTypes;
  final Map<String, EntityClassification> classifications;
  final List<MatrixCell> cells;

  /// Repository-wide generated facts (server contract, pull pipeline, ...).
  final Map<String, Object?> facts;
  final List<MatrixGapDeclaration> declarations;

  Iterable<MatrixCell> get gaps =>
      cells.where((MatrixCell cell) => cell.status == CellStatus.gap);

  Iterable<MatrixCell> get proved =>
      cells.where((MatrixCell cell) => cell.status == CellStatus.proved);

  Iterable<MatrixCell> get special =>
      cells.where((MatrixCell cell) => cell.status == CellStatus.special);

  MatrixCell cell(String entityType, MatrixDimension dimension) =>
      cells.firstWhere(
        (MatrixCell candidate) =>
            candidate.entityType == entityType &&
            candidate.dimension == dimension,
      );

  /// The declaration covering [cell], preferring an entity-specific one over a
  /// dimension-wide `*` declaration.
  MatrixGapDeclaration? declarationFor(MatrixCell cell) {
    for (final MatrixGapDeclaration declaration in declarations) {
      if (declaration.entityType == cell.entityType &&
          declaration.dimension == cell.dimension) {
        return declaration;
      }
    }
    for (final MatrixGapDeclaration declaration in declarations) {
      if (declaration.entityType == '*' &&
          declaration.dimension == cell.dimension) {
        return declaration;
      }
    }
    return null;
  }

  /// Cells that are a gap and carry no declaration: the failure condition.
  List<MatrixCell> get unexplainedCells => gaps
      .where((MatrixCell cell) => declarationFor(cell) == null)
      .toList(growable: false);

  /// Declarations whose cell is no longer a gap: the anti-rot condition.
  List<MatrixGapDeclaration> get staleDeclarations {
    final Set<String> gapKeys = gaps.map((MatrixCell cell) => cell.key).toSet();
    final Set<String> gapDimensions = gaps
        .map((MatrixCell cell) => cell.dimension.wire)
        .toSet();
    return declarations
        .where(
          (MatrixGapDeclaration declaration) => declaration.entityType == '*'
              ? !gapDimensions.contains(declaration.dimension.wire)
              : !gapKeys.contains(declaration.key),
        )
        .toList(growable: false);
  }

  /// Stable machine-readable evidence for the final report.
  Map<String, Object?> toJson() => <String, Object?>{
    'schema': 'forge.sync.replication-matrix.v1',
    'ownerSpecTask': '3.14',
    'entityCount': entityTypes.length,
    'cellCount': cells.length,
    'provedCells': proved.length,
    'specialCells': special.length,
    'gapCells': gaps.length,
    'unexplainedCells': unexplainedCells.length,
    'dimensions': <String>[
      for (final MatrixDimension dimension in MatrixDimension.values)
        dimension.wire,
    ],
    'facts': facts,
    'classifications': <String, String>{
      for (final String entity in entityTypes)
        entity: classifications[entity]!.wire,
    },
    'cells': <Map<String, Object?>>[
      for (final MatrixCell cell in cells) cell.toJson(),
    ],
    'declaredGaps': <Map<String, Object?>>[
      for (final MatrixGapDeclaration declaration in declarations)
        declaration.toJson(),
    ],
  };

  String toPrettyJson() =>
      '${const JsonEncoder.withIndent('  ').convert(toJson())}\n';
}

/// Generates the matrix from the manifest, the SQL server contract, the applier
/// registries, the outbox producers, and the executed test evidence.
ReplicationMatrix generateReplicationMatrix({
  Set<String>? appliableEntityTypes,
  String repoRoot = '.',
  Set<String> observedInPlaceRewriteRoundTrips = const <String>{},
  Set<String> observedLocalBackendEntities = const <String>{},
  Set<String> observedHostedBackendEntities = const <String>{},
}) {
  final Set<String> appliable =
      appliableEntityTypes ?? compositionRootAppliableEntityTypes();
  final ReplicationManifest manifest = buildForgeReplicationManifestV1();
  final List<String> entities = kReplicatedV1Entities.toList()..sort();
  final _ProducerFacts producers = _scanProducers(repoRoot);
  final _ServerFacts server = _scanServerContract(repoRoot);
  final _ApplierFacts appliers = _scanAppliers(repoRoot);
  final _PipelineFacts pipeline = _scanPipeline(repoRoot);
  final Set<String> trashable = _scanTrashableEntities(repoRoot);
  final Map<String, String> tables = _entityTables();
  final Set<String> tablesWrittenInLib = _scanTableInserts(repoRoot, tables);
  final Map<String, Set<String>> columnsEditedInLib = _scanTableUpdates(
    repoRoot,
    tables,
  );
  final Map<String, String> unsatisfiableParents = _scanUnsatisfiableParents(
    repoRoot,
    tables,
    tablesWrittenInLib,
  );
  final Map<String, int> deterministicEvidence = _scanTestEvidence(
    repoRoot,
    entities,
    tables,
  );

  final Map<String, EntityClassification> classifications =
      <String, EntityClassification>{};
  final List<MatrixCell> cells = <MatrixCell>[];

  for (final String entity in entities) {
    final Set<String> opKinds =
        producers.opKindsByEntity[entity] ?? const <String>{};
    final bool produced = producers.entities.contains(entity);
    final bool isAppliable = appliable.contains(entity);
    final bool virtual = kUncategorisedEntityTypes.contains(entity);
    final bool isProfileProjection =
        entity == ReplicationManifest.profileMetadataEntity;
    final String? table = tables[entity];
    final String? unsatisfiableParent = unsatisfiableParents[entity];
    // A row nothing can author is not authorable even when its own table is
    // written: an unresolvable foreign key rejects every insert.
    final bool tableWritten =
        table != null &&
        tablesWrittenInLib.contains(table) &&
        unsatisfiableParent == null;
    final List<String> editedColumns = _sorted(
      table == null ? const <String>{} : columnsEditedInLib[table] ?? const {},
    );
    final bool tableEdited = editedColumns.isNotEmpty;

    final EntityClassification classification = isProfileProjection
        ? EntityClassification.profileProjection
        : virtual
        ? EntityClassification.virtualProjection
        : produced && isAppliable
        ? EntityClassification.ordinary
        : isAppliable
        ? EntityClassification.receiveOnly
        : produced
        ? EntityClassification.sendOnly
        : EntityClassification.featureAbsent;
    classifications[entity] = classification;

    final bool ordinary = classification == EntityClassification.ordinary;
    final bool projection =
        classification == EntityClassification.profileProjection ||
        classification == EntityClassification.virtualProjection;

    void add(MatrixDimension dimension, CellStatus status, String detail) {
      cells.add(
        MatrixCell(
          entityType: entity,
          dimension: dimension,
          status: status,
          detail: detail,
        ),
      );
    }

    // --- producer or explicit special classification ----------------------
    if (produced) {
      add(
        MatrixDimension.producer,
        CellStatus.proved,
        'outbox producer stamps $entity with opKinds='
        '${_sorted(opKinds).join('+')}',
      );
    } else if (projection) {
      add(
        MatrixDimension.producer,
        CellStatus.special,
        'projection, not an enqueued row: lib declares $entity in '
        'kUncategorisedEntityTypes (no table of its own)',
      );
    } else if (unsatisfiableParent != null) {
      add(
        MatrixDimension.producer,
        CellStatus.special,
        'authoring feature absent: $table references $unsatisfiableParent, and '
        'lib/ never inserts a $unsatisfiableParent row, so the foreign key can '
        'never be satisfied and no device can author a replicable row',
      );
    } else if (!tableWritten) {
      add(
        MatrixDimension.producer,
        CellStatus.special,
        'authoring feature absent: no INSERT INTO ${table ?? 'unknown'} in '
        'lib/, so no device can author a row',
      );
    } else {
      add(
        MatrixDimension.producer,
        CellStatus.gap,
        'receive-only: lib writes $table but no producer enqueues $entity',
      );
    }

    // --- serializer and local-only/server-only transforms ------------------
    final List<String> localOnlyFields =
        manifest.entries
            .where(
              (ManifestEntry manifestEntry) =>
                  manifestEntry.entityType == entity &&
                  !manifestEntry.isWildcard &&
                  manifestEntry.replicationClass == ReplicationClass.localOnly,
            )
            .map((ManifestEntry manifestEntry) => manifestEntry.field)
            .toList()
          ..sort();
    final List<String> serverOnlyFields =
        manifest.entries
            .where(
              (ManifestEntry manifestEntry) =>
                  manifestEntry.entityType == entity &&
                  !manifestEntry.isWildcard &&
                  manifestEntry.replicationClass == ReplicationClass.serverOnly,
            )
            .map((ManifestEntry manifestEntry) => manifestEntry.field)
            .toList()
          ..sort();
    final Map<String, Object?> probe = <String, Object?>{
      'id': entity,
      for (final String field in localOnlyFields) field: 'excluded',
      for (final String field in serverOnlyFields) field: 'excluded',
    };
    final Map<String, Object?> projected = manifest.project(entity, probe);
    final bool transformsHold =
        manifest.isEntityReplicated(entity) &&
        projected.containsKey('id') &&
        !projected.keys.any(
          (String field) =>
              localOnlyFields.contains(field) ||
              serverOnlyFields.contains(field),
        );
    add(
      MatrixDimension.serializerTransform,
      transformsHold ? CellStatus.proved : CellStatus.gap,
      'manifest replicates $entity; localOnly=${localOnlyFields.join('+')}'
      ' serverOnly=${serverOnlyFields.join('+')} '
      'stripped=${localOnlyFields.length + serverOnlyFields.length}',
    );

    // --- semantic group and parent order ----------------------------------
    final bool defersParent = appliers.defersParent.contains(entity);
    final bool producerSendsParent = producers.parentEntities.contains(entity);
    if (defersParent && pipeline.parentRetryPasses) {
      add(
        MatrixDimension.semanticGroupParentOrder,
        CellStatus.proved,
        'applier raises DeferredParentException and the registry retries '
        'children in further ordered passes',
      );
    } else if (!producerSendsParent && !defersParent) {
      add(
        MatrixDimension.semanticGroupParentOrder,
        CellStatus.special,
        'root entity: no producer site sends parentEntityId and no applier '
        'defers a parent, so group order is trivially satisfied',
      );
    } else {
      add(
        MatrixDimension.semanticGroupParentOrder,
        CellStatus.gap,
        'producerSendsParent=$producerSendsParent defersParent=$defersParent: '
        'parent ordering is asserted on one side only',
      );
    }

    // --- server allowlist and shared server contract ----------------------
    add(
      MatrixDimension.serverAllowlist,
      server.allowlist.contains(entity) ? CellStatus.proved : CellStatus.gap,
      server.allowlist.contains(entity)
          ? 'forge.replicated_entity_types allowlists $entity'
          : 'absent from forge.replicated_entity_types: every push of $entity '
                'is rejected by the entity-type check',
    );
    add(
      MatrixDimension.serverPayloadValidation,
      server.validatesEntityType && server.validatesPayloadBytes
          ? CellStatus.proved
          : CellStatus.gap,
      'forge._apply_operation checks the entity allowlist and the '
      'max_operation_payload_bytes limit before mutation',
    );
    add(
      MatrixDimension.serverOwnerRls,
      server.derivesOwnerFromAuthUid && server.enablesRowLevelSecurity
          ? CellStatus.proved
          : CellStatus.gap,
      'forge._require_owner derives the owner from auth.uid() and every '
      'forge table enables row level security',
    );
    add(
      MatrixDimension.serverFieldVersions,
      server.writesFieldVersions ? CellStatus.proved : CellStatus.gap,
      'forge.entity_field_versions is written for every accepted field',
    );
    add(
      MatrixDimension.serverFeedRow,
      server.writesChangeFeed ? CellStatus.proved : CellStatus.gap,
      'forge.change_feed receives one ordered row per accepted operation',
    );

    // --- typed applier and duplicate behavior -----------------------------
    if (isAppliable) {
      add(
        MatrixDimension.typedApplier,
        CellStatus.proved,
        'typed RemoteApplier registered for $entity',
      );
    } else if (projection) {
      add(
        MatrixDimension.typedApplier,
        CellStatus.special,
        'projection applied by its own path, never by an ordinary applier '
        '(R-SYNC-001 forbids a profiles insert/rekey applier)',
      );
    } else if (unsatisfiableParent != null) {
      add(
        MatrixDimension.typedApplier,
        CellStatus.special,
        'authoring feature absent: an applier for $entity is unreachable while '
        'no $unsatisfiableParent row can exist locally to satisfy the foreign '
        'key',
      );
    } else if (!tableWritten) {
      add(
        MatrixDimension.typedApplier,
        CellStatus.special,
        'authoring feature absent: an applier for $entity would be dead code '
        'while no device can author a row',
      );
    } else {
      add(
        MatrixDimension.typedApplier,
        CellStatus.gap,
        'no typed applier: RemoteApplierRegistry aborts the whole page for an '
        'unregistered type',
      );
    }

    final bool idempotentUpsert = appliers.upserts.contains(entity);
    if (isAppliable && idempotentUpsert && pipeline.appliedMarkers) {
      add(
        MatrixDimension.duplicateBehavior,
        CellStatus.proved,
        'applier upserts by primary key and the coordinator records '
        'applied_operations markers, so a duplicate change is a no-op',
      );
    } else if (!isAppliable) {
      add(
        MatrixDimension.duplicateBehavior,
        CellStatus.special,
        'no ordinary applier, so no duplicate-apply path exists',
      );
    } else {
      add(
        MatrixDimension.duplicateBehavior,
        CellStatus.gap,
        'idempotentUpsert=$idempotentUpsert appliedMarkers='
        '${pipeline.appliedMarkers}',
      );
    }

    // --- operations -------------------------------------------------------
    final bool producesInsert = opKinds.contains('insert');
    final bool producesPatch = opKinds.contains('patch');
    final bool producesDelete =
        opKinds.contains('delete') || trashable.contains(entity);
    final bool appliesTombstone = appliers.tombstones.contains(entity);

    if (ordinary && producesInsert && idempotentUpsert) {
      add(
        MatrixDimension.operationCreate,
        CellStatus.proved,
        'producer enqueues insert and the typed applier upserts the row',
      );
    } else if (!ordinary) {
      add(
        MatrixDimension.operationCreate,
        CellStatus.special,
        'not an ordinary round trip (${classification.wire})',
      );
    } else {
      add(
        MatrixDimension.operationCreate,
        CellStatus.gap,
        'producesInsert=$producesInsert applierUpserts=$idempotentUpsert',
      );
    }

    if (ordinary && producesPatch && idempotentUpsert) {
      add(
        MatrixDimension.operationUpdate,
        CellStatus.proved,
        'producer enqueues patch and the typed applier upserts the row',
      );
    } else if (!ordinary) {
      add(
        MatrixDimension.operationUpdate,
        CellStatus.special,
        'not an ordinary round trip (${classification.wire})',
      );
    } else if (!tableEdited) {
      // The append-only half of the update dimension. `lib/` never rewrites a
      // user-visible column of this table: every row is written once and only
      // ever superseded by another row (a correction event) or removed with its
      // parent. There is no local edit for a patch producer to replicate, so
      // demanding one would invent an operation the domain does not have.
      add(
        MatrixDimension.operationUpdate,
        CellStatus.special,
        'append-only record: lib/ never UPDATEs a user-visible column of '
        '$table (only the deletion marker/timestamps), so no local edit exists '
        'to replicate as a patch',
      );
    } else if (observedInPlaceRewriteRoundTrips.contains(entity)) {
      // The generator derives operation KINDS, not the pairing of each in-place
      // rewrite with an enqueue, so it cannot prove this cell from source alone.
      // An executed round trip can: task 3.16's production-backed 2–5 device
      // harness runs the real command that rewrites $table, pushes the real
      // producer bytes, lets the server reconcile the whole-row upsert field by
      // field (mergesInsertOnExisting=${server.mergesInsertOnExistingEntity}),
      // applies the feed through the real typed applier, and asserts the
      // rewritten row is identical on every device. This status is only reached
      // when that observation is supplied by the executed run.
      add(
        MatrixDimension.operationUpdate,
        CellStatus.proved,
        'executed multi-device round trip observed the in-place rewrite of '
        '$table (columns ${editedColumns.join('+')}) replicating and '
        'converging on every device; the producer re-enqueues the whole row '
        'and the server reconciles an insert onto an existing entity field by '
        'field (opKinds=${_sorted(opKinds).join('+')})',
      );
    } else {
      add(
        MatrixDimension.operationUpdate,
        CellStatus.gap,
        'rewritten in place with no patch producer: lib/ UPDATEs $table columns '
        '${editedColumns.join('+')} while the producer stamps only '
        'opKinds=${_sorted(opKinds).join('+')}. An insert IS the whole-row '
        'upsert this server reconciles per field '
        '(mergesInsertOnExisting=${server.mergesInsertOnExistingEntity}), but the '
        'generator cannot derive that every in-place rewrite re-enqueues one',
      );
    }

    final bool inspectsTombstone = appliers.inspectsTombstone.contains(entity);
    if (ordinary && producesDelete && appliesTombstone) {
      add(
        MatrixDimension.operationDelete,
        CellStatus.proved,
        'delete/tombstone is produced '
        '(${trashable.contains(entity) ? 'TrashRegistry' : 'opKind delete'}) '
        'and the applier tombstones the row',
      );
    } else if (ordinary && !producesDelete && appliesTombstone) {
      add(
        MatrixDimension.operationDelete,
        CellStatus.special,
        'no independent local delete: $entity is removed with its parent, '
        'while the applier still honors an inbound tombstone',
      );
    } else if (ordinary && !producesDelete && inspectsTombstone) {
      add(
        MatrixDimension.operationDelete,
        CellStatus.special,
        'immutable record: no local delete command exists and the applier '
        'branches on an inbound tombstone as a deliberate no-op',
      );
    } else if (!ordinary) {
      add(
        MatrixDimension.operationDelete,
        CellStatus.special,
        'not an ordinary round trip (${classification.wire})',
      );
    } else {
      add(
        MatrixDimension.operationDelete,
        CellStatus.gap,
        'producesDelete=$producesDelete applierTombstones=$appliesTombstone '
        'applierInspectsTombstone=$inspectsTombstone',
      );
    }

    // A restore is an operation, not a field: the deletion kernel enqueues one
    // intent shape for every registered trashable entity, the push boundary
    // promotes it to the explicit `restore` wire kind, and the server clears a
    // tombstone for that kind and nothing else. Because the operation carries no
    // field values, the manifest classification of `deleted_at_utc` no longer
    // decides whether a restore can form.
    if (!trashable.contains(entity)) {
      add(
        MatrixDimension.operationRestore,
        CellStatus.special,
        'not in the TrashRegistry: $entity has no soft-delete/restore command, '
        'so no restore operation exists to replicate',
      );
    } else if (pipeline.replicatesExplicitRestore &&
        server.recognizesExplicitRestore &&
        idempotentUpsert) {
      add(
        MatrixDimension.operationRestore,
        CellStatus.proved,
        'the deletion kernel enqueues the restore intent, the push boundary '
        'promotes it to the explicit restore operation, the server clears the '
        'tombstone only for that kind, and the feed replays the full payload '
        'the applier upserts',
      );
    } else {
      add(
        MatrixDimension.operationRestore,
        CellStatus.gap,
        'explicit restore incomplete: kernelIntent='
        '${pipeline.deletionKernelEnqueuesRestoreIntent} pushPromotes='
        '${pipeline.pushPromotesRestoreKind} serializerSkipsProjection='
        '${pipeline.serializerSkipsRestoreProjection} serverRecognizes='
        '${server.recognizesExplicitRestore} applierUpserts=$idempotentUpsert',
      );
    }

    if (!ordinary) {
      add(
        MatrixDimension.operationConflict,
        CellStatus.special,
        'not an ordinary round trip (${classification.wire})',
      );
    } else if (server.onlyExplicitRestoreRevivesTombstone &&
        inspectsTombstone) {
      add(
        MatrixDimension.operationConflict,
        CellStatus.proved,
        'field-aware policy with durable artifacts; the server preserves an '
        'accepted tombstone across an ordinary patch and reports the resulting '
        'state on the feed, and the applier routes a tombstoned change to its '
        'tombstone branch instead of upserting, so only an explicit restore '
        'revives $entity',
      );
    } else if (!server.onlyExplicitRestoreRevivesTombstone) {
      add(
        MatrixDimension.operationConflict,
        CellStatus.gap,
        'remote-origin implicit resurrection: the effective '
        'forge._apply_operation clears the tombstone outside an explicit '
        'restore (clearsOnPatch=${server.clearsTombstoneOnPatch} '
        'recognizesRestore=${server.recognizesExplicitRestore} '
        'feedReflectsTombstone=${server.feedTombstoneReflectsEntity}), so an '
        'ordinary field patch after an accepted delete revives $entity',
      );
    } else {
      add(
        MatrixDimension.operationConflict,
        CellStatus.gap,
        'the applier never inspects an inbound tombstone, so a tombstoned '
        'change would be upserted as a live row for $entity',
      );
    }

    // --- bootstrap / staged generation -------------------------------------
    if (isAppliable && pipeline.bootstrapUsesApplierRegistry) {
      add(
        MatrixDimension.bootstrapStagedGeneration,
        CellStatus.proved,
        'staged generation applies post-watermark changes through the same '
        'RemoteApplierRegistry and rejects unsupported types',
      );
    } else if (!isAppliable) {
      add(
        MatrixDimension.bootstrapStagedGeneration,
        CellStatus.special,
        'no ordinary applier, so staged generation carries no $entity change',
      );
    } else {
      add(
        MatrixDimension.bootstrapStagedGeneration,
        CellStatus.gap,
        'bootstrapUsesApplierRegistry='
        '${pipeline.bootstrapUsesApplierRegistry}',
      );
    }

    // --- evidence ---------------------------------------------------------
    final int evidenceFiles = deterministicEvidence[entity] ?? 0;
    add(
      MatrixDimension.evidenceDeterministic,
      evidenceFiles > 0 ? CellStatus.proved : CellStatus.gap,
      '$evidenceFiles hermetic test files exercise $entity',
    );
    // The local-backend cell can only be promoted by an executed run: task 3.17
    // put the full-entity gate in the repository, but no fact in `lib/`,
    // `test/`, or the migrations can establish that a real local server ever
    // answered for this entity. The selected gate passes what it observed, so a
    // host without a local backend keeps the honest gap.
    final bool localBackendObserved = observedLocalBackendEntities.contains(
      entity,
    );
    add(
      MatrixDimension.evidenceLocalBackend,
      localBackendObserved ? CellStatus.proved : CellStatus.gap,
      localBackendObserved
          ? 'the selected local Supabase gate exercised $entity against a real '
                'local backend: real Auth/RPC/RLS, gap-free owner sequencing, '
                'the ordered change feed, persisted per-field versions, and '
                'tombstone/explicit-restore semantics'
          : 'the full-entity local Supabase gate covers $entity but is '
                'selector-gated and has not been executed on this host',
    );
    // The hosted-backend cell behaves exactly like the local one: task 3.18 put
    // the isolated hosted gate in the repository, and only an executed run can
    // promote a cell. A host with no hosted project keeps the honest gap and
    // records an explicit **Blocked** hosted evidence result instead.
    final bool hostedBackendObserved = observedHostedBackendEntities.contains(
      entity,
    );
    add(
      MatrixDimension.evidenceHostedBackend,
      hostedBackendObserved ? CellStatus.proved : CellStatus.gap,
      hostedBackendObserved
          ? 'the selected isolated hosted Supabase gate exercised $entity '
                'against a real hosted project over TLS: real Auth/RPC/RLS, the '
                'ordered change feed, persisted per-field versions, '
                'tombstone/explicit-restore semantics, and a realtime hint '
                'treated as an ordered-pull request only'
          : 'the isolated hosted Supabase gate covers $entity but is '
                'selector-gated on protected hosted configuration and has not '
                'been executed on this host',
    );
  }

  return ReplicationMatrix(
    entityTypes: entities,
    classifications: classifications,
    cells: cells,
    producedEntityTypes: producers.entities,
    appliableEntityTypes: appliable,
    facts: <String, Object?>{
      'manifestProtocolVersion': manifest.protocolVersion,
      'serverAllowlistSize': server.allowlist.length,
      'serverAllowlistMatchesManifest':
          server.allowlist.difference(entities.toSet()).isEmpty &&
          entities.toSet().difference(server.allowlist).isEmpty,
      'serverValidatesEntityType': server.validatesEntityType,
      'serverValidatesPayloadBytes': server.validatesPayloadBytes,
      'serverDerivesOwnerFromAuthUid': server.derivesOwnerFromAuthUid,
      'serverEnablesRowLevelSecurity': server.enablesRowLevelSecurity,
      'serverWritesFieldVersions': server.writesFieldVersions,
      'serverWritesChangeFeed': server.writesChangeFeed,
      'serverClearsTombstoneOnPatch': server.clearsTombstoneOnPatch,
      'serverRecognizesExplicitRestore': server.recognizesExplicitRestore,
      'serverFeedTombstoneReflectsEntity': server.feedTombstoneReflectsEntity,
      'serverRestoreFeedCarriesEntityPayload':
          server.restoreFeedCarriesEntityPayload,
      'serverRejectsPatchOnMissingEntity': server.rejectsPatchOnMissingEntity,
      'serverMergesInsertOnExistingEntity': server.mergesInsertOnExistingEntity,
      'onlyExplicitRestoreRevivesTombstone':
          server.onlyExplicitRestoreRevivesTombstone,
      'clientReplicatesExplicitRestore': pipeline.replicatesExplicitRestore,
      'localUpsertClearsDeletedAt': pipeline.clearsDeletedAtOnUpsert,
      'pullRecordsAppliedMarkers': pipeline.appliedMarkers,
      'registryRetriesDeferredChildren': pipeline.parentRetryPasses,
      'bootstrapUsesApplierRegistry': pipeline.bootstrapUsesApplierRegistry,
      'producerEntityCount': producers.entities.length,
      'applierEntityCount': appliable.length,
      'trashableReplicatedEntities': _sorted(
        trashable.intersection(entities.toSet()),
      ),
      'ordinaryProfilesEntityReplicated': manifest.isEntityReplicated(
        ReplicationManifest.ordinaryProfilesEntity,
      ),
    },
    declarations: kMatrixGapDeclarations,
  );
}

List<String> _sorted(Iterable<String> values) =>
    values.toList(growable: false)..sort();

/// The declared explanation for every generated gap.
///
/// This is not an exception list standing in for proof: each entry names a cell
/// the generator itself found missing, with the evidence status this bugfix
/// allows and the task that owns it. A declaration whose cell is no longer a
/// gap fails the matrix test, and a gap with no declaration fails it too.
final List<MatrixGapDeclaration>
kMatrixGapDeclarations = <MatrixGapDeclaration>[
  // The three whole-row upsert producers. Task 3.15 changed their wire kind from
  // `patch` to `insert` to close `operation_create`: the server rejects a patch
  // naming an entity it does not have, so the FIRST replication of every
  // occurrence and note link was rejected group-atomically. An insert onto an
  // existing entity is reconciled field by field, so the same operation still
  // carries the in-place rewrite — but "proved" would overstate what the
  // generator can derive, so the cell stays declared with that evidence.
  for (final String entity in <String>[
    'task_occurrence',
    'habit_occurrence',
    'note_link',
  ])
    MatrixGapDeclaration(
      entityType: entity,
      dimension: MatrixDimension.operationUpdate,
      status: MatrixEvidenceStatus.notReproduced,
      ownerTask: '3.16',
      reason:
          'the producer sends the complete row on every command that rewrites '
          'it, and the server reconciles an insert onto an existing entity '
          'field by field — the identical branch the previous patch kind '
          'entered — so the in-place rewrite does replicate. It is not marked '
          'proved because the generator derives kinds, not the pairing of each '
          'rewrite with an enqueue; the multi-device harness in 3.16 observes '
          'the rewrite converging.',
    ),
  MatrixGapDeclaration(
    entityType: '*',
    dimension: MatrixDimension.operationUpdate,
    status: MatrixEvidenceStatus.notReproduced,
    ownerTask: '3.16',
    reason:
        'the record has no user edit command: the only in-place rewrites of '
        'its table are convergence repair — re-pointing children at the '
        'winner of a merged duplicate parent, and recomputing the derived '
        'is_current supersession flag — and both are recomputed locally from '
        'replicated facts. No divergence has been reproduced, so 3.15 neither '
        'invented a patch producer for a repair nor claimed the cell; the '
        'multi-device harness in 3.16 exercises these rows and would surface '
        'a counterexample.',
  ),
  MatrixGapDeclaration(
    entityType: '*',
    dimension: MatrixDimension.evidenceLocalBackend,
    status: MatrixEvidenceStatus.blocked,
    ownerTask: '4.2',
    reason:
        'task 3.17 replaced the one-synthetic-entity local gate with a '
        'full-entity one: `test/sync/e2e/supabase_local_full_entity_e2e_test'
        '.dart` runs the production 2-5 device harness against a real local '
        'Supabase, covers every manifest entity, and fails rather than skips '
        'once its selector is chosen. No local backend exists on this host, so '
        'nothing may be promoted from source alone; executing the selected '
        'gate is task 4.2 and the run itself promotes every cell.',
  ),
  MatrixGapDeclaration(
    entityType: '*',
    dimension: MatrixDimension.evidenceHostedBackend,
    status: MatrixEvidenceStatus.blocked,
    ownerTask: '5.1',
    reason:
        'task 3.18 added the isolated hosted gate: '
        '`test/sync/e2e/supabase_hosted_full_entity_e2e_test.dart` runs the '
        'production 2-5 device harness against a real hosted project over TLS, '
        'covers every manifest entity, treats a realtime account hint as an '
        'ordered-pull request only, bounds and buckets its performance '
        'observation, and cleans up through a sanctioned protected endpoint. '
        'Its selector reads protected runtime configuration that does not '
        'exist on this host, so nothing may be promoted from source alone and '
        'the run records an explicit Blocked hosted evidence result at '
        '`build/sync-evidence/hosted-supabase-full-entity.v1.json`; executing '
        'the gate is task 5.1 and the run itself promotes every cell.',
  ),
];

// ---------------------------------------------------------------------------
// Generated facts
// ---------------------------------------------------------------------------

final class _ProducerFacts {
  const _ProducerFacts({
    required this.entities,
    required this.opKindsByEntity,
    required this.parentEntities,
  });

  final Set<String> entities;
  final Map<String, Set<String>> opKindsByEntity;
  final Set<String> parentEntities;
}

/// The entity types (and operation kinds) `lib/` stamps on outbox drafts.
///
/// Read from source because there is no runtime registry of producers: the
/// entity type is a literal or a private constant at each enqueue site. This
/// lives under `test/` rather than `tool/` because `/tool/` is gitignored and
/// would not run for anyone else.
_ProducerFacts _scanProducers(String repoRoot) {
  final RegExp constant = RegExp(
    r"""static const String (_\w+)\s*=\s*'([^']+)'""",
  );
  final RegExp publicConstant = RegExp(
    r"""^const String (\w+) = '([^']+)';""",
    multiLine: true,
  );
  // BOTH producer shapes. `OutboxOperationDraft` is the command-bus path every
  // ordinary entity uses. `OutboxInsert` is the repository-level enqueue, used
  // where a producer cannot be a command-bus body — the attachment store opens its
  // own transaction so a `file_journal` record exists before the bytes land, and
  // enqueues inside it. Scanning only the first shape made a real producer
  // invisible, which reported a working entity as producer-less.
  final RegExp draft = RegExp(r'(?:OutboxOperationDraft|OutboxInsert)\(');
  final RegExp entityTypeArg = RegExp(r'entityType:\s*([^,\n]+)');
  final RegExp opKindArg = RegExp(r'opKind:\s*([^,\n]+)');
  final RegExp parentArg = RegExp(r'parentEntityId:\s*([^,\n]+)');
  final RegExp literalKinds = RegExp(r"""'(insert|patch|delete)'""");
  final Set<String> entities = <String>{};
  final Map<String, Set<String>> opKinds = <String, Set<String>>{};
  final Set<String> parents = <String>{};

  for (final File file in _dartFiles(Directory('$repoRoot/lib'))) {
    final String source = file.readAsStringSync();
    final Map<String, String> constants = <String, String>{
      for (final RegExpMatch match in constant.allMatches(source))
        match.group(1)!: match.group(2)!,
      for (final RegExpMatch match in publicConstant.allMatches(source))
        match.group(1)!: match.group(2)!,
    };
    // Literals forwarded to a same-file helper that builds the draft from an
    // `entityType` parameter (the fitness service enqueues all seven of its
    // entities this way).
    final List<String> forwarded = RegExp(r"""entityType:\s*'([^']+)'""")
        .allMatches(source)
        .map((RegExpMatch match) => match.group(1)!)
        .toList(growable: false);

    for (final RegExpMatch site in draft.allMatches(source)) {
      final int end = site.end + 1200 < source.length
          ? site.end + 1200
          : source.length;
      final String window = source.substring(site.end, end);
      final RegExpMatch? named = entityTypeArg.firstMatch(window);
      if (named == null) {
        continue;
      }
      final String rawEntity = named.group(1)!.trim();
      final Set<String> siteEntities = <String>{};
      if (rawEntity.startsWith("'")) {
        siteEntities.add(rawEntity.substring(1, rawEntity.length - 1));
      } else if (constants.containsKey(rawEntity)) {
        siteEntities.add(constants[rawEntity]!);
      } else if (rawEntity.endsWith('SearchProjector.kind')) {
        siteEntities.add(_searchProjectorKinds[rawEntity] ?? rawEntity);
      } else if (rawEntity == 'entityType') {
        siteEntities.addAll(forwarded);
      } else {
        // A generic kernel site (the deletion kernel forwards `ref.entityType`);
        // its entity coverage is established by the TrashRegistry instead.
        continue;
      }

      final RegExpMatch? kindMatch = opKindArg.firstMatch(window);
      final Set<String> siteKinds = <String>{
        if (kindMatch != null)
          ...literalKinds
              .allMatches(kindMatch.group(1)!)
              .map((RegExpMatch match) => match.group(1)!),
      };
      if (siteKinds.isEmpty) {
        // The draft is built by a same-file helper that forwards an `opKind`
        // parameter, so the kinds are literals at the helper's call sites. Read
        // from the SAME file only, exactly as the entity type is.
        siteKinds.addAll(
          RegExp(
            r"""opKind:\s*'(insert|patch|delete)'""",
          ).allMatches(source).map((RegExpMatch match) => match.group(1)!),
        );
      }
      final RegExpMatch? parentMatch = parentArg.firstMatch(window);
      final bool sendsParent =
          parentMatch != null && parentMatch.group(1)!.trim() != 'null';

      for (final String entity in siteEntities) {
        entities.add(entity);
        (opKinds[entity] ??= <String>{}).addAll(siteKinds);
        if (sendsParent) {
          parents.add(entity);
        }
      }
    }
  }
  return _ProducerFacts(
    entities: entities,
    opKindsByEntity: opKinds,
    parentEntities: parents,
  );
}

const Map<String, String> _searchProjectorKinds = <String, String>{
  'NoteSearchProjector.kind': 'note',
  'GoalSearchProjector.kind': 'goal',
  'RoadmapTopicSearchProjector.kind': 'roadmap_topic',
};

final class _ServerFacts {
  const _ServerFacts({
    required this.allowlist,
    required this.validatesEntityType,
    required this.validatesPayloadBytes,
    required this.derivesOwnerFromAuthUid,
    required this.enablesRowLevelSecurity,
    required this.writesFieldVersions,
    required this.writesChangeFeed,
    required this.clearsTombstoneOnPatch,
    required this.recognizesExplicitRestore,
    required this.feedTombstoneReflectsEntity,
    required this.restoreFeedCarriesEntityPayload,
    required this.rejectsPatchOnMissingEntity,
    required this.mergesInsertOnExistingEntity,
  });

  final Set<String> allowlist;
  final bool validatesEntityType;
  final bool validatesPayloadBytes;
  final bool derivesOwnerFromAuthUid;
  final bool enablesRowLevelSecurity;
  final bool writesFieldVersions;
  final bool writesChangeFeed;

  /// True while the *effective* `forge._apply_operation` still assigns
  /// `tombstone = false` on an ordinary patch — the implicit-resurrection
  /// defect. Read from the last definition of the function across the ordered
  /// migrations, not from the concatenated text, so a later migration that
  /// repairs the body is not masked by the one that introduced it.
  final bool clearsTombstoneOnPatch;

  /// True when the effective body has an explicit `restore` operation kind and
  /// clears the tombstone only for it.
  final bool recognizesExplicitRestore;

  /// True when the appended change-feed row reports the entity's tombstone state
  /// after the operation, rather than a hardcoded `false` for a patch.
  final bool feedTombstoneReflectsEntity;

  /// True when a restore's feed row carries the entity's full server payload, so
  /// a device that only ever saw the tombstone can rebuild the row.
  final bool restoreFeedCarriesEntityPayload;

  /// True when a `patch`/`restore` naming an entity the server does not have is
  /// rejected rather than silently creating a partial row.
  final bool rejectsPatchOnMissingEntity;

  /// True when an `insert` onto an entity the server already has is reconciled
  /// field by field, exactly as a patch is. This is what makes `insert` the wire
  /// kind for a whole-row upsert: it lands the row when absent and merges it when
  /// present, so a producer that always sends the whole row replicates both the
  /// create and the in-place rewrite through one operation.
  final bool mergesInsertOnExistingEntity;

  /// The whole tombstone-authority contract requirement 2.12 asks for.
  bool get onlyExplicitRestoreRevivesTombstone =>
      !clearsTombstoneOnPatch &&
      recognizesExplicitRestore &&
      feedTombstoneReflectsEntity;
}

/// The server half of the contract, read from the reviewed SQL migrations.
_ServerFacts _scanServerContract(String repoRoot) {
  final Directory migrations = Directory('$repoRoot/supabase/migrations');
  final StringBuffer combined = StringBuffer();
  for (final File file
      in migrations
          .listSync()
          .whereType<File>()
          .where((File file) => file.path.endsWith('.sql'))
          .toList(growable: false)
        ..sort((File a, File b) => a.path.compareTo(b.path))) {
    combined.writeln(file.readAsStringSync());
  }
  final String sql = combined.toString();
  final String applyOperation = _effectiveFunctionBody(
    sql,
    'forge._apply_operation',
  );
  final Set<String> allowlist = <String>{};
  final RegExp insertBlock = RegExp(
    r'insert\s+into\s+forge\.replicated_entity_types\s*\(entity_type\)'
    r'\s*values(.*?);',
    dotAll: true,
    caseSensitive: false,
  );
  for (final RegExpMatch block in insertBlock.allMatches(sql)) {
    for (final RegExpMatch value in RegExp(
      r"'([a-z_]+)'",
    ).allMatches(block.group(1)!)) {
      allowlist.add(value.group(1)!);
    }
  }
  return _ServerFacts(
    allowlist: allowlist,
    validatesEntityType: sql.contains(
      'from forge.replicated_entity_types where entity_type = v_entity_type',
    ),
    validatesPayloadBytes: sql.contains('max_operation_payload_bytes'),
    derivesOwnerFromAuthUid:
        sql.contains('forge._require_owner') && sql.contains('auth.uid()'),
    enablesRowLevelSecurity: sql.contains('enable row level security'),
    writesFieldVersions: sql.contains(
      'insert into forge.entity_field_versions',
    ),
    writesChangeFeed: sql.contains('insert into forge.change_feed'),
    // Read from the effective definition only: 0002 introduced the defect and
    // 0010 repairs it, so the concatenated text contains both.
    clearsTombstoneOnPatch: applyOperation.contains('tombstone = false'),
    recognizesExplicitRestore:
        applyOperation.contains("= 'restore'") &&
        applyOperation.contains(
          'tombstone = case when v_restore then false else tombstone end',
        ),
    feedTombstoneReflectsEntity: applyOperation.contains(
      'v_feed_tombstone := v_tombstone',
    ),
    restoreFeedCarriesEntityPayload:
        applyOperation.contains(
          'returning server_version, tombstone, payload',
        ) &&
        applyOperation.contains('if not v_restore then'),
    rejectsPatchOnMissingEntity: applyOperation.contains(
      "if v_kind in ('patch', 'restore') and not v_exists then",
    ),
    mergesInsertOnExistingEntity:
        applyOperation.contains(
          "elsif v_kind = 'insert' and not v_exists then",
        ) &&
        applyOperation.contains(
          '-- patch, restore, or an insert whose entity already exists',
        ),
  );
}

/// The body of the LAST `create or replace function <name>` in [sql].
///
/// The migrations are concatenated in order, so a repaired function appears
/// after the one it replaces. Scanning the whole text would report both the
/// defect and its fix as present; only the final definition is what a project
/// with every migration applied actually runs.
String _effectiveFunctionBody(String sql, String name) {
  final List<RegExpMatch> definitions = RegExp(
    'create or replace function ${RegExp.escape(name)}',
    caseSensitive: false,
  ).allMatches(sql).toList(growable: false);
  if (definitions.isEmpty) {
    return '';
  }
  final int start = definitions.last.start;
  final int end = sql.indexOf('\n\$\$;', start);
  return end < 0 ? sql.substring(start) : sql.substring(start, end);
}

final class _ApplierFacts {
  const _ApplierFacts({
    required this.upserts,
    required this.tombstones,
    required this.inspectsTombstone,
    required this.defersParent,
  });

  final Set<String> upserts;
  final Set<String> tombstones;

  /// Appliers that branch on an inbound tombstone, including the ones whose
  /// correct behavior is to ignore it (an immutable child removed with its
  /// parent).
  final Set<String> inspectsTombstone;
  final Set<String> defersParent;
}

/// Per-applier behavior, read from each `RemoteApplier` class body.
_ApplierFacts _scanAppliers(String repoRoot) {
  final Set<String> upserts = <String>{};
  final Set<String> tombstones = <String>{};
  final Set<String> inspectsTombstone = <String>{};
  final Set<String> defers = <String>{};
  final RegExp entityTypeGetter = RegExp(
    r"""String get entityType => '([a-z_]+)'""",
  );
  for (final File file in _dartFiles(Directory('$repoRoot/lib'))) {
    final String source = file.readAsStringSync();
    if (!source.contains('implements RemoteApplier')) {
      continue;
    }
    final List<int> classStarts = RegExp(r'\bclass \w+')
        .allMatches(source)
        .map((RegExpMatch match) => match.start)
        .toList(growable: false);
    for (int index = 0; index < classStarts.length; index += 1) {
      final int start = classStarts[index];
      final int end = index + 1 < classStarts.length
          ? classStarts[index + 1]
          : source.length;
      final String chunk = source.substring(start, end);
      final RegExpMatch? owned = entityTypeGetter.firstMatch(chunk);
      if (owned == null) {
        continue;
      }
      final String entity = owned.group(1)!;
      // The idempotent write vocabulary every applier uses: an upsert keyed on
      // the row's primary key, or an `INSERT OR IGNORE` for an immutable
      // append-only record.
      if (RegExp(r'(?:upsert\w*|insertReplicated\w*)\(').hasMatch(chunk)) {
        upserts.add(entity);
      }
      if (RegExp(r'tombstone\w*\(').hasMatch(chunk) ||
          RegExp(r'deleteReplicated\w*\(').hasMatch(chunk)) {
        tombstones.add(entity);
      }
      if (RegExp(r'change\.tombstone|_isDelete\(').hasMatch(chunk)) {
        inspectsTombstone.add(entity);
      }
      if (chunk.contains('DeferredParentException')) {
        defers.add(entity);
      }
    }
  }
  return _ApplierFacts(
    upserts: upserts,
    tombstones: tombstones,
    inspectsTombstone: inspectsTombstone,
    defersParent: defers,
  );
}

final class _PipelineFacts {
  const _PipelineFacts({
    required this.appliedMarkers,
    required this.parentRetryPasses,
    required this.bootstrapUsesApplierRegistry,
    required this.clearsDeletedAtOnUpsert,
    required this.deletionKernelEnqueuesRestoreIntent,
    required this.pushPromotesRestoreKind,
    required this.serializerSkipsRestoreProjection,
  });

  final bool appliedMarkers;
  final bool parentRetryPasses;
  final bool bootstrapUsesApplierRegistry;
  final bool clearsDeletedAtOnUpsert;

  /// The table-driven deletion kernel enqueues the restore intent for every
  /// registered trashable entity, so one producer covers all of them.
  final bool deletionKernelEnqueuesRestoreIntent;

  /// The push boundary promotes that stored intent to the explicit `restore`
  /// wire kind, which is the only operation the server lets clear a tombstone.
  final bool pushPromotesRestoreKind;

  /// A restore carries operation intent rather than field values, so the
  /// serializer skips the manifest projection for it — which is what lets a
  /// restore replicate for an entity whose `deleted_at_utc` is local-only.
  final bool serializerSkipsRestoreProjection;

  /// The client half of the explicit-restore path.
  bool get replicatesExplicitRestore =>
      deletionKernelEnqueuesRestoreIntent &&
      pushPromotesRestoreKind &&
      serializerSkipsRestoreProjection;
}

/// Shared pull/bootstrap pipeline behavior, read from the coordinator, the
/// registry, the staged-generation adapters, and the write repositories.
_PipelineFacts _scanPipeline(String repoRoot) {
  final String coordinator = File(
    '$repoRoot/lib/app/infrastructure/database/sync/pull_apply_coordinator.dart',
  ).readAsStringSync();
  final String registry = File(
    '$repoRoot/lib/features/sync/application/remote_applier.dart',
  ).readAsStringSync();
  final String bootstrap = File(
    '$repoRoot/lib/app/infrastructure/database/sync/'
    'transactional_bootstrap_adapters.dart',
  ).readAsStringSync();
  bool clearsDeletedAt = false;
  for (final File file in _dartFiles(Directory('$repoRoot/lib'))) {
    final String source = file.readAsStringSync();
    if (!source.contains('upsertReplicated')) {
      continue;
    }
    if (RegExp(
      r'deleted_at_utc\s*=\s*NULL',
      caseSensitive: false,
    ).hasMatch(source)) {
      clearsDeletedAt = true;
      break;
    }
  }
  final String deletionService = File(
    '$repoRoot/lib/app/infrastructure/database/deletion/deletion_service.dart',
  ).readAsStringSync();
  final String pushEngine = File(
    '$repoRoot/lib/features/sync/infrastructure/supabase_sync_engine.dart',
  ).readAsStringSync();
  final String serializer = File(
    '$repoRoot/lib/features/sync/application/sync_serialization.dart',
  ).readAsStringSync();
  return _PipelineFacts(
    appliedMarkers: coordinator.contains('applied_operations'),
    parentRetryPasses:
        registry.contains('DeferredParentException') &&
        registry.contains('applyAll'),
    bootstrapUsesApplierRegistry:
        bootstrap.contains('_appliers.applyAll') &&
        bootstrap.contains('_appliers.supports'),
    clearsDeletedAtOnUpsert: clearsDeletedAt,
    deletionKernelEnqueuesRestoreIntent:
        deletionService.contains('_restoreBody') &&
        deletionService.contains(r'{"deleted_at_utc":null}') &&
        deletionService.contains("changedFields: 'deleted_at_utc'"),
    pushPromotesRestoreKind:
        pushEngine.contains('SyncRestoreIntent.isExplicitRestore') &&
        pushEngine.contains('kind = SyncOperationKind.restore'),
    serializerSkipsRestoreProjection: serializer.contains(
      'op.kind == SyncOperationKind.restore',
    ),
  );
}

/// The replicated entity types the composition root registers as soft-deletable
/// (`TrashRegistry`), which is the only path that produces a tombstone/restore
/// pair for an entity.
Set<String> _scanTrashableEntities(String repoRoot) {
  final Set<String> found = <String>{};
  final RegExp literal = RegExp(r"""entityType:\s*'([a-z_]+)'""");
  final RegExp constantRef = RegExp(r'entityType:\s*(\w+TrashableEntityType)');
  final Map<String, String> constants = <String, String>{};
  final List<File> files = _dartFiles(Directory('$repoRoot/lib'));
  for (final File file in files) {
    for (final RegExpMatch match in RegExp(
      r"""const String (\w+TrashableEntityType) = '([a-z_]+)'""",
    ).allMatches(file.readAsStringSync())) {
      constants[match.group(1)!] = match.group(2)!;
    }
  }
  for (final File file in files) {
    final String source = file.readAsStringSync();
    for (final RegExpMatch site in RegExp(
      r'TrashableEntity\(',
    ).allMatches(source)) {
      final int end = site.end + 200 < source.length
          ? site.end + 200
          : source.length;
      final String window = source.substring(site.end, end);
      final RegExpMatch? direct = literal.firstMatch(window);
      if (direct != null) {
        found.add(direct.group(1)!);
        continue;
      }
      final RegExpMatch? viaConstant = constantRef.firstMatch(window);
      if (viaConstant != null) {
        final String? resolved = constants[viaConstant.group(1)!];
        if (resolved != null) {
          found.add(resolved);
        }
      }
    }
  }
  return found;
}

/// The physical table behind each replicated entity type, taken from the
/// lib-side `kSyncCategories` inventory mapping (index-parallel lists).
Map<String, String> _entityTables() {
  final Map<String, String> tables = <String, String>{};
  for (final SyncCategory category in kSyncCategories) {
    for (int index = 0; index < category.entityTypes.length; index += 1) {
      if (index < category.tables.length) {
        tables[category.entityTypes[index]] = category.tables[index];
      }
    }
  }
  return tables;
}

/// Columns whose update is bookkeeping rather than a user edit: the soft-delete
/// marker, the row's own timestamps, and the flags the deletion kernel and its
/// maintenance hooks clear alongside a tombstone.
const Set<String> _bookkeepingUpdateColumns = <String>{
  'deleted_at_utc',
  'updated_at_utc',
};

/// The subset of [tables] whose *user-visible* columns `lib/` ever UPDATEs.
///
/// This is the fact that separates an append-only record from an editable one.
/// An entity whose table is only ever inserted into (plus the deletion kernel's
/// marker writes) has no local edit command at all, so "no update operation" is
/// a property of the domain, not a missing producer. An entity whose table is
/// rewritten in place does have local edits, and a missing patch producer for it
/// is a real gap.
Map<String, Set<String>> _scanTableUpdates(
  String repoRoot,
  Map<String, String> tables,
) {
  final Map<String, Set<String>> edited = <String, Set<String>>{};
  for (final File file in _dartFiles(Directory('$repoRoot/lib'))) {
    // Adjacent Dart string literals concatenate, so a statement is frequently
    // split across lines mid-clause. Joining the seams first lets one regex see
    // the whole `UPDATE ... SET ... WHERE`.
    final String source = file.readAsStringSync().replaceAll(
      RegExp(r"'\s*\n\s*'"),
      '',
    );
    for (final String table in tables.values) {
      for (final RegExpMatch statement in RegExp(
        'UPDATE\\s+$table\\s+SET\\s+(.*?)(?:\\bWHERE\\b|\$)',
        caseSensitive: false,
        multiLine: true,
      ).allMatches(source)) {
        final Set<String> columns = RegExp(r'(\w+)\s*=')
            .allMatches(statement.group(1)!)
            .map((RegExpMatch match) => match.group(1)!.toLowerCase())
            .toSet()
            .difference(_bookkeepingUpdateColumns);
        if (columns.isNotEmpty) {
          (edited[table] ??= <String>{}).addAll(columns);
        }
      }
    }
  }
  return edited;
}

/// Entity types whose table declares a foreign key onto a table `lib/` never
/// inserts a row into, so no device can author a satisfiable row.
///
/// This is what separates "a producer is missing" from "the authoring feature
/// does not exist": `entity_tags` is written by `attachTag`, but its
/// `(profile_id, tag_id)` reference can never resolve while nothing inserts a
/// `tags` row, so the row is unreachable rather than unreplicated.
Map<String, String> _scanUnsatisfiableParents(
  String repoRoot,
  Map<String, String> tables,
  Set<String> tablesWrittenInLib,
) {
  final String schema = File(
    '$repoRoot/lib/app/infrastructure/database/schema/'
    'forge_schema_tables.dart',
  ).readAsStringSync();
  final Map<String, String> unsatisfiable = <String, String>{};
  for (final MapEntry<String, String> entry in tables.entries) {
    final String table = entry.value;
    // The Drift table class carrying this physical table's constraints. Class
    // names are the upper-camel plural of the table name by convention, so the
    // constraint block is located by the table's own name inside the FK text.
    for (final RegExpMatch reference in RegExp(
      'FOREIGN KEY \\([a-z_, ]*\\) REFERENCES ([a-z_]+)',
      caseSensitive: false,
    ).allMatches(_driftTableBlock(schema, table))) {
      final String parent = reference.group(1)!;
      if (parent == table || tablesWrittenInLib.contains(parent)) {
        continue;
      }
      if (tables.values.contains(parent)) {
        unsatisfiable[entry.key] = parent;
      }
    }
  }
  return unsatisfiable;
}

/// The Drift table declaration whose `@DataClassName`/class body owns [table].
///
/// Drift derives the SQL table name from the class name, so the block is found
/// by matching the class whose snake_case name equals [table].
String _driftTableBlock(String schema, String table) {
  final String expected = table.replaceAll('_', '');
  for (final RegExpMatch match in RegExp(
    r'class (\w+) extends Table \{',
  ).allMatches(schema)) {
    if (match.group(1)!.toLowerCase() != expected) {
      continue;
    }
    final int start = match.start;
    final int end = schema.indexOf('\nclass ', start + 1);
    return end < 0 ? schema.substring(start) : schema.substring(start, end);
  }
  return '';
}

/// The subset of [tables] that `lib/` ever inserts a row into.
Set<String> _scanTableInserts(String repoRoot, Map<String, String> tables) {
  final Set<String> written = <String>{};
  final Map<String, RegExp> patterns = <String, RegExp>{
    for (final String table in tables.values)
      table: RegExp('INTO\\s+$table\\b', caseSensitive: false),
  };
  for (final File file in _dartFiles(Directory('$repoRoot/lib'))) {
    final String source = file.readAsStringSync();
    for (final MapEntry<String, RegExp> entry in patterns.entries) {
      if (!written.contains(entry.key) && entry.value.hasMatch(source)) {
        written.add(entry.key);
      }
    }
  }
  return written;
}

/// How many hermetic *sync* test files exercise each entity type.
///
/// Only replication-facing tests count: a file under a `sync/` directory or
/// named for convergence, replication, an applier, or a two-device round trip.
/// A file counts for an entity when it names the entity type on the wire or the
/// entity's physical table, which is how these tests assert a landed row.
Map<String, int> _scanTestEvidence(
  String repoRoot,
  List<String> entities,
  Map<String, String> tables,
) {
  final Map<String, int> counts = <String, int>{
    for (final String entity in entities) entity: 0,
  };
  final RegExp syncTest = RegExp(
    r'(?:/sync/|convergence|replication|applier|two_device|bootstrap)',
  );
  for (final File file in _dartFiles(Directory('$repoRoot/test'))) {
    if (file.path.contains('replication_matrix') ||
        file.path.contains('replication_coverage') ||
        !syncTest.hasMatch(file.path)) {
      continue;
    }
    final String source = file.readAsStringSync();
    for (final String entity in entities) {
      final String? table = tables[entity];
      final bool names =
          source.contains("'$entity'") ||
          source.contains('"$entity"') ||
          (table != null && RegExp('\\b$table\\b').hasMatch(source));
      if (names) {
        counts[entity] = counts[entity]! + 1;
      }
    }
  }
  return counts;
}

List<File> _dartFiles(Directory root) =>
    root
        .listSync(recursive: true)
        .whereType<File>()
        .where((File file) => file.path.endsWith('.dart'))
        .where((File file) => !file.path.endsWith('.g.dart'))
        .toList(growable: false)
      ..sort((File a, File b) => a.path.compareTo(b.path));
