/// Transactional production adapters for same-account staged adoption.
///
/// Runtime/provider rebinding is not safe while Forge's current database
/// runtime is open. These adapters therefore build a logical, unexposed stage
/// in memory, verify it, then activate its remote base and rebased outbox epochs
/// in one shared [UnitOfWork] transaction. Existing typed remote appliers remain
/// the only merge engine; the live database is never replaced or upload-first
/// mutated (R-SYNC-003, R-SYNC-004, R-SYNC-006; tasks 3.4, 9.3, 9.5, 9.8).
library;

// Public named constructor parameters intentionally differ from private fields.
// ignore_for_file: prefer_initializing_formals

import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/repositories/sync_write_repositories.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/bootstrap/bootstrap_ports.dart';
import 'package:forge/features/sync/application/local_record_counter.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/domain/bootstrap/link_preview.dart';
import 'package:forge/features/sync/domain/bootstrap/local_inventory.dart';
import 'package:forge/features/sync/domain/conflict/conflict_artifact.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';

/// Immutable remote base captured before [StagedGenerationBuilder.build].
final class TransactionalBootstrapSeed {
  TransactionalBootstrapSeed({
    required Iterable<RemoteChange> changes,
    required this.cursor,
  }) : changes = List<RemoteChange>.unmodifiable(changes);

  final List<RemoteChange> changes;
  final SyncCursor cursor;
}

/// Supplies the owner-bound ordered remote snapshot prepared by the gateway.
typedef TransactionalBootstrapSeedSource =
    TransactionalBootstrapSeed Function();

/// Reads bootstrap preservation facts at one local transaction snapshot.
///
/// Local-only rows stay in the same live store, so compact table-count sentinels
/// are enough to verify they were present at staging; activation never deletes
/// or replaces those tables. Receipts and pending journal intent are inventoried
/// in full because the coordinator verifies each stable result and rebase.
final class TransactionalLocalGenerationInventory
    implements LocalGenerationInventory {
  TransactionalLocalGenerationInventory({
    required ForgeSchemaDatabase database,
    required UnitOfWork unitOfWork,
  }) : _database = database,
       _unitOfWork = unitOfWork;

  final ForgeSchemaDatabase _database;
  final UnitOfWork _unitOfWork;

  static const Map<String, LocalOnlyKind> _localOnlyTables =
      <String, LocalOnlyKind>{
        'note_drafts': LocalOnlyKind.draft,
        'file_journal': LocalOnlyKind.attachmentMetadata,
        'settings': LocalOnlyKind.privateSetting,
        'aggregate_cache': LocalOnlyKind.cache,
        'projection_dirty': LocalOnlyKind.cache,
        'sync_conflicts': LocalOnlyKind.generationMetadata,
      };

  @override
  Future<LocalInventory> inventory(ProfileId profile) {
    return _unitOfWork.transaction<LocalInventory>((
      TransactionSession _,
    ) async {
      final int commitSeq = await _maxCommitSeq(profile);
      final List<ReceiptRecord> receipts = await _receipts(profile);
      final List<PendingCommandRecord> pending = await _pending(profile);
      final List<LocalOnlyItem> localOnly = await _localOnly(profile);
      return LocalInventory(
        commitSeq: commitSeq,
        localOnly: localOnly,
        receipts: receipts,
        pendingCommands: pending,
      );
    }, origin: WriteOrigin.bootstrapRebase);
  }

  Future<int> _maxCommitSeq(ProfileId profile) async {
    final QueryRow row = await _database
        .customSelect(
          'SELECT COALESCE(MAX(commit_seq), 0) AS value FROM commit_log '
          'WHERE profile_id = ?',
          variables: <Variable<Object>>[Variable<String>(profile.value)],
        )
        .getSingle();
    return row.read<int>('value');
  }

  Future<List<ReceiptRecord>> _receipts(ProfileId profile) async {
    final List<QueryRow> rows = await _database
        .customSelect(
          'SELECT command_id, request_hash, result_code, result_payload, '
          'payload_version, commit_seq FROM command_receipts '
          'WHERE profile_id = ? ORDER BY commit_seq, command_id',
          variables: <Variable<Object>>[Variable<String>(profile.value)],
        )
        .get();
    return <ReceiptRecord>[
      for (final QueryRow row in rows)
        ReceiptRecord(
          commandId: row.read<String>('command_id'),
          requestHash: row.read<String>('request_hash'),
          resultCode: row.read<String>('result_code'),
          resultPayload: row.readNullable<String>('result_payload'),
          payloadVersion: row.read<int>('payload_version'),
          commitSeq: row.read<int>('commit_seq'),
        ),
    ];
  }

  Future<List<PendingCommandRecord>> _pending(ProfileId profile) async {
    final List<QueryRow> rows = await _database
        .customSelect(
          'SELECT j.command_id, j.commit_seq, j.command_type, '
          'j.canonical_payload, j.original_result_code, '
          'j.original_payload_version, j.sync_group_id, o.entity_type, '
          'o.entity_id, o.base_row_version FROM pending_command_journal j '
          'LEFT JOIN outbox_mutations o ON o.profile_id = j.profile_id '
          'AND o.group_id = j.sync_group_id AND o.group_index = 0 '
          "WHERE j.profile_id = ? AND j.state IN ('pending', 'in_flight') "
          'ORDER BY j.commit_seq, j.command_id',
          variables: <Variable<Object>>[Variable<String>(profile.value)],
        )
        .get();

    final List<PendingCommandRecord> result = <PendingCommandRecord>[];
    for (final QueryRow row in rows) {
      final String? entityType = row.readNullable<String>('entity_type');
      final String? entityId = row.readNullable<String>('entity_id');
      if (entityType == null || entityId == null) {
        throw StateError(
          'Pending journal intent has no ordered outbox operation.',
        );
      }
      result.add(
        PendingCommandRecord(
          commandId: row.read<String>('command_id'),
          commitSeq: row.read<int>('commit_seq'),
          commandType: row.read<String>('command_type'),
          entityType: entityType,
          entityId: entityId,
          canonicalPayload: row.read<String>('canonical_payload'),
          originalResultCode: row.read<String>('original_result_code'),
          originalPayloadVersion: row.read<int>('original_payload_version'),
          baseRowVersion: row.readNullable<int>('base_row_version'),
          syncGroupId: row.readNullable<String>('sync_group_id'),
        ),
      );
    }
    return result;
  }

  Future<List<LocalOnlyItem>> _localOnly(ProfileId profile) async {
    final List<LocalOnlyItem> result = <LocalOnlyItem>[];
    for (final MapEntry<String, LocalOnlyKind> table
        in _localOnlyTables.entries) {
      final QueryRow row = await _database
          .customSelect(
            'SELECT COUNT(*) AS value FROM ${table.key} WHERE profile_id = ?',
            variables: <Variable<Object>>[Variable<String>(profile.value)],
          )
          .getSingle();
      final int count = row.read<int>('value');
      result.add(
        LocalOnlyItem(
          kind: table.value,
          id: 'table:${table.key}',
          contentHash: _fnv1a('${table.key}:$count'),
          payload: <String, Object?>{'table': table.key, 'rowCount': count},
        ),
      );
    }
    return result;
  }
}

/// Builds a verified logical stage whose activation is one local transaction.
final class TransactionalStagedGenerationBuilder
    implements StagedGenerationBuilder {
  TransactionalStagedGenerationBuilder({
    required ForgeSchemaDatabase database,
    required UnitOfWork unitOfWork,
    required RemoteApplierRegistry appliers,
    required Clock clock,
    required String backend,
    required TransactionalBootstrapSeedSource seedSource,
  }) : _database = database,
       _unitOfWork = unitOfWork,
       _appliers = appliers,
       _clock = clock,
       _backend = backend,
       _seedSource = seedSource;

  final ForgeSchemaDatabase _database;
  final UnitOfWork _unitOfWork;
  final RemoteApplierRegistry _appliers;
  final Clock _clock;
  final String _backend;
  final TransactionalBootstrapSeedSource _seedSource;

  @override
  Future<StagedGeneration> build({
    required ProfileId profile,
    required int baseEpoch,
    required int watermark,
  }) async {
    final TransactionalBootstrapSeed seed = _seedSource();
    if (seed.cursor.epoch.value != baseEpoch ||
        seed.cursor.serverSeq.value != watermark) {
      throw StateError(
        'Remote stage seed does not match the bootstrap epoch/watermark.',
      );
    }
    return TransactionalStagedGeneration._(
      database: _database,
      unitOfWork: _unitOfWork,
      appliers: _appliers,
      clock: _clock,
      backend: _backend,
      profile: profile,
      epoch: baseEpoch,
      seedChanges: seed.changes,
      finalCursor: seed.cursor,
    );
  }
}

/// Logical stage used by [TransactionalStagedGenerationBuilder].
///
/// Public only so the verifier can type-check the production stage; callers use
/// it through [StagedGeneration].
final class TransactionalStagedGeneration implements StagedGeneration {
  TransactionalStagedGeneration._({
    required ForgeSchemaDatabase database,
    required UnitOfWork unitOfWork,
    required RemoteApplierRegistry appliers,
    required Clock clock,
    required String backend,
    required ProfileId profile,
    required this.epoch,
    required List<RemoteChange> seedChanges,
    required SyncCursor finalCursor,
  }) : _database = database,
       _unitOfWork = unitOfWork,
       _appliers = appliers,
       _clock = clock,
       _backend = backend,
       _profile = profile,
       _changes = List<RemoteChange>.of(seedChanges),
       _finalCursor = finalCursor {
    for (final RemoteChange change in seedChanges) {
      _versions[_entityKey(change.entityType, change.entityId)] =
          change.serverVersion;
    }
  }

  final ForgeSchemaDatabase _database;
  final UnitOfWork _unitOfWork;
  final RemoteApplierRegistry _appliers;
  final Clock _clock;
  final String _backend;
  final ProfileId _profile;

  @override
  final int epoch;

  final List<RemoteChange> _changes;
  final Map<String, int> _versions = <String, int>{};
  final List<LocalOnlyItem> _localOnly = <LocalOnlyItem>[];
  final List<ReceiptRecord> _receipts = <ReceiptRecord>[];
  final List<StagedGroupDraft> _groups = <StagedGroupDraft>[];
  final List<StagedConflictDraft> _conflicts = <StagedConflictDraft>[];
  SyncCursor _finalCursor;
  bool _activated = false;
  bool _discarded = false;

  @override
  Future<int?> stagedVersionOf(String entityType, String entityId) async =>
      _versions[_entityKey(entityType, entityId)];

  @override
  Future<void> copyLocalOnly(LocalOnlyItem item) async {
    _requireOpen();
    _localOnly.add(item);
  }

  @override
  Future<void> importReceipt(ReceiptRecord receipt) async {
    _requireOpen();
    _receipts.add(receipt);
  }

  @override
  Future<void> recordNewEpochGroup(StagedGroupDraft group) async {
    _requireOpen();
    _groups.add(group);
    _versions[_entityKey(group.entityType, group.entityId)] =
        group.newRowVersion;
  }

  @override
  Future<void> recordDurableConflict(StagedConflictDraft conflict) async {
    _requireOpen();
    _conflicts.add(conflict);
  }

  @override
  Future<void> applyPulledChange(RemoteChange change) async {
    _requireOpen();
    _changes.add(change);
    _versions[_entityKey(change.entityType, change.entityId)] =
        change.serverVersion;
    if (change.serverSeq.value > _finalCursor.serverSeq.value) {
      _finalCursor = SyncCursor(
        epoch: SnapshotEpoch(epoch),
        serverSeq: change.serverSeq,
      );
    }
  }

  static const Duration _conflictRetention = Duration(days: 180);

  @override
  Future<void> activate() async {
    _requireOpen();
    final int now = _clock.utcNow().microsecondsSinceEpoch;
    await _unitOfWork.transaction<void>((TransactionSession session) async {
      final List<RemoteChange> deferred = await _appliers.applyAll(
        session,
        _changes,
      );
      // Unresolvable remote rows are PRESERVED, not fatal, and not dropped.
      //
      // `applyAll` returns rows whose strict parent never appeared. In an
      // ordinary pull that is a windowing artefact and the page is retried, but
      // the bootstrap seed is the complete history from sequence 0: a parent
      // missing here was never accepted by the server, so no later pull can
      // supply it. Throwing therefore made adoption fail identically on every
      // attempt — the measured `sync.bootstrap.activate.StateError` — and
      // applying the child would violate a foreign key. Preserving each row as a
      // durable artifact keeps the data recoverable while letting the rest of the
      // account converge, which is the only outcome that is both non-destructive
      // and convergent.
      if (deferred.isNotEmpty) {
        await _preserveUnresolved(
          session: session,
          deferred: deferred,
          now: now,
        );
      }

      final AppliedOperationRepository applied = session.repositories
          .resolve<AppliedOperationRepository>();
      for (final RemoteChange change in _changes) {
        await applied.record(
          profileId: _profile.value,
          backend: _backend,
          operationId: change.changeId,
          changeId: change.changeId,
          checksum: _changeChecksum(change),
          appliedAtUtc: now,
          epoch: epoch,
        );
      }

      final OutboxRepository outbox = session.repositories
          .resolve<OutboxRepository>();
      final PendingCommandJournalRepository journal = session.repositories
          .resolve<PendingCommandJournalRepository>();
      await outbox.resetInterrupted(_profile.value, now);
      await journal.resetInterrupted(_profile.value);

      for (final StagedGroupDraft group in _groups) {
        final int changed = await _database.customUpdate(
          'UPDATE outbox_mutations SET snapshot_epoch = ?, '
          "state = CASE WHEN state = 'in_flight' THEN 'pending' ELSE state END, "
          'next_attempt_utc = ?, updated_at_utc = ? '
          'WHERE profile_id = ? AND group_id = ?',
          variables: <Variable<Object>>[
            Variable<int>(group.epoch),
            Variable<int>(now),
            Variable<int>(now),
            Variable<String>(_profile.value),
            Variable<String>(group.groupId),
          ],
          updates: <TableInfo<Table, Object?>>{_database.outboxMutations},
        );
        if (changed == 0) {
          throw const BootstrapActivationException('rebased_group_missing');
        }
      }

      for (final StagedConflictDraft conflict in _conflicts) {
        await _persistConflict(
          session: session,
          outbox: outbox,
          journal: journal,
          conflict: conflict,
          now: now,
        );
      }

      await session.repositories.resolve<SyncCursorRepository>().save(
        profileId: _profile.value,
        backend: _backend,
        cursor: _finalCursor,
        updatedAtUtc: now,
      );
    }, origin: WriteOrigin.bootstrapRebase);
    _activated = true;
  }

  /// Preserves every remote change whose strict parent is absent from the whole
  /// remote history as an open durable conflict artifact.
  ///
  /// The row is recorded in `applied_operations` by the caller like any other
  /// staged change, so it is not pulled and re-preserved forever; its payload
  /// lives on in the artifact, which is what makes this preservation rather than
  /// a silent drop.
  Future<void> _preserveUnresolved({
    required TransactionSession session,
    required List<RemoteChange> deferred,
    required int now,
  }) async {
    final SyncConflictRepository conflicts = session.repositories
        .resolve<SyncConflictRepository>();
    final int retainedUntil = now + _conflictRetention.inMicroseconds;
    for (final RemoteChange change in deferred) {
      final String artifactId = 'bootstrap-orphan-${change.changeId}';
      await conflicts.upsertArtifact(
        profileId: _profile.value,
        id: artifactId,
        artifact: ConflictArtifact(
          remoteArtifactId: artifactId,
          entityType: change.entityType,
          entityId: change.entityId,
          policy: ConflictPolicyKind.unresolvedParentPreserved,
          fields: const <String>['parent_reference'],
          createdAtUtc: now,
          retainedUntilUtc: retainedUntil,
          remoteSnapshot: <String, Object?>{
            'server_seq': change.serverSeq.value,
            'server_version': change.serverVersion,
            'payload': change.payload,
          },
          // Settled, because there is no decision to offer: the parent is absent
          // from the whole history, so no choice the user could make would apply
          // this row. Leaving it `open` would pin a permanent "needs attention"
          // banner on a condition nobody can clear.
        ).autoResolved(now),
      );
    }
  }

  Future<void> _persistConflict({
    required TransactionSession session,
    required OutboxRepository outbox,
    required PendingCommandJournalRepository journal,
    required StagedConflictDraft conflict,
    required int now,
  }) async {
    const String prefix = 'rebase-conflict-';
    if (!conflict.artifactId.startsWith(prefix)) {
      throw const BootstrapActivationException('conflict_journal_identity');
    }
    final String commandId = conflict.artifactId.substring(prefix.length);
    final List<QueryRow> rows = await _database
        .customSelect(
          'SELECT j.canonical_payload, j.sync_group_id, o.changed_fields '
          'FROM pending_command_journal j '
          'LEFT JOIN outbox_mutations o ON o.profile_id = j.profile_id '
          'AND o.group_id = j.sync_group_id AND o.group_index = 0 '
          'WHERE j.profile_id = ? AND j.command_id = ?',
          variables: <Variable<Object>>[
            Variable<String>(_profile.value),
            Variable<String>(commandId),
          ],
        )
        .get();
    if (rows.length != 1) {
      throw const BootstrapActivationException('conflict_journal_intent');
    }

    final QueryRow row = rows.single;
    final String? groupId = row.readNullable<String>('sync_group_id');
    if (groupId == null) {
      throw const BootstrapActivationException('conflict_group_missing');
    }
    final List<String> fields =
        (row.readNullable<String>('changed_fields') ?? '')
            .split(',')
            .map((String field) => field.trim())
            .where((String field) => field.isNotEmpty)
            .toList();
    if (fields.isEmpty) {
      fields.add('journal_intent');
    }
    final int retainedUntil = now + _conflictRetention.inMicroseconds;
    final ConflictArtifact artifact = ConflictArtifact(
      remoteArtifactId: conflict.artifactId,
      entityType: conflict.entityType,
      entityId: conflict.entityId,
      policy: ConflictPolicyKind.sameFieldLaterServerWins,
      fields: fields,
      createdAtUtc: now,
      retainedUntilUtc: retainedUntil,
      baseSnapshot: <String, Object?>{'row_version': conflict.baseRowVersion},
      localSnapshot: <String, Object?>{
        'canonical_payload': row.read<String>('canonical_payload'),
      },
      remoteSnapshot: <String, Object?>{
        'row_version': conflict.stagedRowVersion,
      },
    );
    // Settled by policy. The staged base already decided the visible value, so
    // there is no question left for the user; the journaled intent survives on
    // the artifact as the losing value.
    await session.repositories.resolve<SyncConflictRepository>().upsertArtifact(
      profileId: _profile.value,
      id: conflict.artifactId,
      artifact: artifact.autoResolved(now),
    );
    final int changed = await outbox.advanceGroup(
      profileId: _profile.value,
      groupId: groupId,
      state: SyncWriteState.terminalConflict,
      nowUtc: now,
    );
    if (changed == 0) {
      throw const BootstrapActivationException('conflict_outbox_missing');
    }
    await journal.markTerminalConflict(
      profileId: _profile.value,
      syncGroupId: groupId,
      retainedUntilUtc: retainedUntil,
    );
  }

  @override
  Future<void> discard() async {
    if (_activated) {
      throw StateError('Cannot discard an activated staged generation.');
    }
    _discarded = true;
  }

  ManifestVerification verifyAgainst(LocalInventory inventory) {
    if (_discarded || _activated) {
      return ManifestVerification.failed(
        'Stage is already resolved.',
        code: 'stage_resolved',
      );
    }
    if (_finalCursor.epoch.value != epoch) {
      return ManifestVerification.failed(
        'Stage cursor epoch differs.',
        code: 'cursor_epoch',
      );
    }
    if (_changes.any(
      (RemoteChange change) => !_appliers.supports(change.entityType),
    )) {
      return ManifestVerification.failed(
        'Stage contains a change without a typed remote applier.',
        code: 'missing_applier',
      );
    }
    if (_groups.any((StagedGroupDraft group) => group.epoch != epoch)) {
      return ManifestVerification.failed(
        'Rebased group epoch differs.',
        code: 'group_epoch',
      );
    }
    if (_groups.length + _conflicts.length !=
        inventory.pendingCommands.length) {
      return ManifestVerification.failed(
        'Pending journal effects do not match the inventory.',
        code: 'journal_effects',
      );
    }

    final Set<String> expectedLocalOnly = inventory.localOnly
        .map((LocalOnlyItem item) => '${item.id}:${item.contentHash}')
        .toSet();
    final Set<String> stagedLocalOnly = _localOnly
        .map((LocalOnlyItem item) => '${item.id}:${item.contentHash}')
        .toSet();
    if (!expectedLocalOnly.containsAll(stagedLocalOnly) ||
        !stagedLocalOnly.containsAll(expectedLocalOnly)) {
      return ManifestVerification.failed(
        'Preserved local-only inventory differs from the snapshot.',
        code: 'local_only_drift',
      );
    }

    final Set<String> expectedReceipts = inventory.receipts
        .map(_receiptFingerprint)
        .toSet();
    final Set<String> stagedReceipts = _receipts
        .map(_receiptFingerprint)
        .toSet();
    if (!expectedReceipts.containsAll(stagedReceipts) ||
        !stagedReceipts.containsAll(expectedReceipts)) {
      return ManifestVerification.failed(
        'Stable receipt inventory differs from the snapshot.',
        code: 'receipt_drift',
      );
    }

    final Map<String, String> changeFingerprints = <String, String>{};
    for (final RemoteChange change in _changes) {
      final String fingerprint = _changeChecksum(change);
      final String? prior = changeFingerprints[change.changeId];
      if (prior != null && prior != fingerprint) {
        return ManifestVerification.failed(
          'One remote change id has two different staged values.',
          code: 'change_id_collision',
        );
      }
      changeFingerprints[change.changeId] = fingerprint;
    }
    return ManifestVerification.passed();
  }

  void _requireOpen() {
    if (_activated || _discarded) {
      throw StateError('Staged generation is already resolved.');
    }
  }
}

/// Verifies preservation and typed-applier coverage before activation.
final class TransactionalBootstrapManifestVerifier
    implements BootstrapManifestVerifier {
  const TransactionalBootstrapManifestVerifier();

  @override
  Future<ManifestVerification> verify({
    required StagedGeneration staged,
    required LocalInventory inventory,
  }) async {
    if (staged is! TransactionalStagedGeneration) {
      return ManifestVerification.failed(
        'Unexpected staged-generation implementation.',
        code: 'stage_type',
      );
    }
    return staged.verifyAgainst(inventory);
  }
}

/// Count-backed local digest used only by the existing adoption service port.
/// Automatic adoption does not expose a preview, but the service retains this
/// deterministic source for stale-epoch and explicit recovery compatibility.
final class TransactionalLocalManifestDigestSource
    implements LocalManifestDigestSource {
  const TransactionalLocalManifestDigestSource(this._counter);

  final LocalRecordCounter _counter;

  @override
  Future<ManifestDigest> localDigest(ProfileId profile) async {
    final int count = await _counter.countLiveRecords(profile);
    return ManifestDigest(
      protocolVersion: kSyncProtocolVersion,
      entityCount: count,
      rootHash: _fnv1a('${profile.value}:$count'),
    );
  }
}

/// Preserves an activation failure across the outer transaction boundary so it
/// is not misclassified as a durable-link write/commit failure.
final class _LocalActivationFailure implements Exception {
  const _LocalActivationFailure(this.error, this.stackTrace);

  final Object error;
  final StackTrace stackTrace;
}

/// Link store whose mutations use the same shared [UnitOfWork].
final class TransactionalSyncProfileLinkStore
    implements AtomicSyncProfileLinkStore {
  const TransactionalSyncProfileLinkStore({
    required ForgeSchemaDatabase database,
    required UnitOfWork unitOfWork,
    required Clock clock,
    required String backend,
  }) : _database = database,
       _unitOfWork = unitOfWork,
       _clock = clock,
       _backend = backend;

  final ForgeSchemaDatabase _database;
  final UnitOfWork _unitOfWork;
  final Clock _clock;
  final String _backend;

  @override
  Future<SyncProfileLink?> read(ProfileId localProfile) async {
    final List<QueryRow> rows = await _database
        .customSelect(
          'SELECT owner_user_id, remote_profile_id, state, account_fingerprint '
          'FROM sync_profile_links WHERE local_profile_id = ? AND backend = ?',
          variables: <Variable<Object>>[
            Variable<String>(localProfile.value),
            Variable<String>(_backend),
          ],
        )
        .get();
    if (rows.isEmpty) {
      return null;
    }
    final QueryRow row = rows.first;
    return SyncProfileLink(
      localProfileId: localProfile,
      backend: _backend,
      ownerUserId: OwnerUserId(row.read<String>('owner_user_id')),
      remoteProfileId: RemoteProfileId(row.read<String>('remote_profile_id')),
      state: _stateFrom(row.read<String>('state')),
      accountFingerprint: row.readNullable<String>('account_fingerprint'),
    );
  }

  @override
  Future<void> save(SyncProfileLink link) {
    final int now = _clock.utcNow().microsecondsSinceEpoch;
    return _unitOfWork.transaction<void>((TransactionSession _) async {
      await _write(link, now);
    }, origin: WriteOrigin.bootstrapRebase);
  }

  @override
  Future<T> saveWithLocalActivation<T>({
    required SyncProfileLink link,
    required Future<T> Function() activate,
  }) async {
    final int now = _clock.utcNow().microsecondsSinceEpoch;
    try {
      return await _unitOfWork.transaction<T>((TransactionSession _) async {
        // Write first so a link constraint/storage fault cannot activate staged
        // data. The activation joins this same shared transaction; any later
        // activation or commit fault rolls the link write back with every staged
        // effect.
        await _write(link, now);
        try {
          return await activate();
        } on Object catch (error, stackTrace) {
          throw _LocalActivationFailure(error, stackTrace);
        }
      }, origin: WriteOrigin.bootstrapRebase);
    } on _LocalActivationFailure catch (failure) {
      Error.throwWithStackTrace(failure.error, failure.stackTrace);
    } on Object {
      throw const SyncProfileLinkSaveException();
    }
  }

  Future<void> _write(SyncProfileLink link, int now) async {
    await _database.customUpdate(
      'INSERT INTO sync_profile_links '
      '(local_profile_id, backend, owner_user_id, remote_profile_id, state, '
      'account_fingerprint, linked_at_utc, updated_at_utc) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?) '
      'ON CONFLICT(local_profile_id, backend) DO UPDATE SET '
      'owner_user_id = excluded.owner_user_id, '
      'remote_profile_id = excluded.remote_profile_id, '
      'state = excluded.state, '
      'account_fingerprint = excluded.account_fingerprint, '
      'updated_at_utc = excluded.updated_at_utc',
      variables: <Variable<Object>>[
        Variable<String>(link.localProfileId.value),
        Variable<String>(link.backend),
        Variable<String>(link.ownerUserId.value),
        Variable<String>(link.remoteProfileId.value),
        Variable<String>(link.state.name),
        Variable<String>(link.accountFingerprint),
        Variable<int>(now),
        Variable<int>(now),
      ],
      updates: <TableInfo<Table, Object?>>{_database.syncProfileLinks},
    );
  }

  @override
  Future<void> delete(ProfileId localProfile) {
    return _unitOfWork.transaction<void>((TransactionSession _) async {
      await _database.customUpdate(
        'DELETE FROM sync_profile_links '
        'WHERE local_profile_id = ? AND backend = ?',
        variables: <Variable<Object>>[
          Variable<String>(localProfile.value),
          Variable<String>(_backend),
        ],
        updates: <TableInfo<Table, Object?>>{_database.syncProfileLinks},
      );
    }, origin: WriteOrigin.bootstrapRebase);
  }

  static SyncLinkState _stateFrom(String name) =>
      SyncLinkState.values.firstWhere(
        (SyncLinkState state) => state.name == name,
        orElse: () => SyncLinkState.linked,
      );
}

String _entityKey(String entityType, String entityId) =>
    '$entityType:$entityId';

String _receiptFingerprint(ReceiptRecord receipt) =>
    jsonEncode(<String, Object?>{
      'commandId': receipt.commandId,
      'requestHash': receipt.requestHash,
      'resultCode': receipt.resultCode,
      'resultPayload': receipt.resultPayload,
      'payloadVersion': receipt.payloadVersion,
      'commitSeq': receipt.commitSeq,
    });

String _changeChecksum(RemoteChange change) => _fnv1a(
  jsonEncode(<String, Object?>{
    'entityType': change.entityType,
    'entityId': change.entityId,
    'kind': change.kind.wire,
    'serverVersion': change.serverVersion,
    'tombstone': change.tombstone,
    'payload': change.payload,
  }),
);

String _fnv1a(String input) {
  const int offsetBasis = 0xcbf29ce484222325;
  const int prime = 0x100000001b3;
  int hash = offsetBasis;
  for (final int unit in utf8.encode(input)) {
    hash ^= unit;
    hash = (hash * prime) & 0xFFFFFFFFFFFFFFFF;
  }
  return hash.toRadixString(16).padLeft(16, '0');
}
