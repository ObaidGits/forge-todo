/// The client-side push/pull engine that drives the replaceable
/// [SyncTransport] against the local outbox and the typed remote appliers
/// (R-SYNC-002, R-SYNC-003; design.md §8/§9).
///
/// * [pushPending] reads ready semantic groups from the transactional outbox,
///   reconstructs each as a wire group through the manifest/identity boundary
///   ([PushEnvelopeBuilder]), pushes it, and advances the outbox + journal via
///   the [SyncAcknowledgementService] for accepted/conflict groups. A stale
///   epoch surfaces so the host can bootstrap.
/// * [pullToHead] reads the durable cursor, pulls contiguous pages, translates
///   and applies each through the atomic [PullApplyCoordinator], and advances
///   the cursor — until the server has no more or a bootstrap is required.
///
/// The engine owns no timers/sockets; the host (or [SyncScheduler]) decides
/// when to call it. It is transport-agnostic — any protocol-v2 backend works.
library;

// Named constructor parameters bind to private fields; the initializing-formal
// form would leak underscored parameter names into the public API.
// ignore_for_file: prefer_initializing_formals

import 'dart:convert';

import 'package:forge/app/infrastructure/database/repositories/sync_write_repositories.dart';
import 'package:forge/app/infrastructure/database/sync/acknowledgement_service.dart';
import 'package:forge/app/infrastructure/database/sync/journal_maintenance.dart';
import 'package:forge/app/infrastructure/database/sync/pull_apply_coordinator.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/legacy_sync_recovery.dart';
import 'package:forge/features/sync/application/sync_serialization.dart';
import 'package:forge/features/sync/application/sync_transport.dart';
import 'package:forge/features/sync/domain/field_version.dart';
import 'package:forge/features/sync/domain/replication_manifest.dart';
import 'package:forge/features/sync/domain/semantic_group.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';
import 'package:forge/features/sync/domain/sync_restore_intent.dart';
import 'package:forge/features/sync/domain/sync_state.dart';
import 'package:forge/features/sync/infrastructure/legacy_sync_recovery_store.dart';

/// The aggregate outcome of one sync run.
/// Receives live sync progress. Called on the engine's own async turns, so an
/// implementation must be cheap and must not throw — a progress observer is not
/// allowed to break the exchange it is watching.
typedef SyncProgressSink = void Function(SyncActivity activity);

/// Injected hard limits for one engine operation.
///
/// Pull always keeps the historical 64-page ceiling, even when a caller
/// supplies a larger value. Push bounds candidate enumeration, groups sent, and
/// exact UTF-8 bytes of serialized RPC envelopes; no semantic group is split.
final class SyncEngineWorkBudget {
  factory SyncEngineWorkBudget({
    int maxPullPages = absoluteMaxPullPages,
    int maxPushGroups = 100,
    int maxSerializedPushBytes = 1 << 20,
  }) {
    if (maxPullPages <= 0) {
      throw ArgumentError.value(
        maxPullPages,
        'maxPullPages',
        'Must be positive.',
      );
    }
    if (maxPushGroups <= 0) {
      throw ArgumentError.value(
        maxPushGroups,
        'maxPushGroups',
        'Must be positive.',
      );
    }
    if (maxSerializedPushBytes <= 0) {
      throw ArgumentError.value(
        maxSerializedPushBytes,
        'maxSerializedPushBytes',
        'Must be positive.',
      );
    }
    return SyncEngineWorkBudget._(
      maxPullPages: maxPullPages,
      maxPushGroups: maxPushGroups,
      maxSerializedPushBytes: maxSerializedPushBytes,
    );
  }

  const SyncEngineWorkBudget._({
    required this.maxPullPages,
    required this.maxPushGroups,
    required this.maxSerializedPushBytes,
  });

  static const int absoluteMaxPullPages = 64;

  static const SyncEngineWorkBudget standard = SyncEngineWorkBudget._(
    maxPullPages: absoluteMaxPullPages,
    maxPushGroups: 100,
    maxSerializedPushBytes: 1 << 20,
  );

  final int maxPullPages;
  final int maxPushGroups;
  final int maxSerializedPushBytes;

  int get effectivePullPages =>
      maxPullPages < absoluteMaxPullPages ? maxPullPages : absoluteMaxPullPages;
}

final class SyncRunReport {
  SyncRunReport({
    required this.pushedGroups,
    required this.acceptedGroups,
    required this.conflictGroups,
    required this.rejectedGroups,
    required this.pulledPages,
    required this.appliedChanges,
    required this.staleEpoch,
    this.pushedSerializedBytes = 0,
    this.deferredChanges = 0,
    this.reachedHead = false,
    required this.bootstrapRequired,
    this.pullStopOutcome,
    this.pullFailureEvidence,
    List<UndeliverableGroup> undeliverable = const <UndeliverableGroup>[],
  }) : undeliverable = List<UndeliverableGroup>.unmodifiable(undeliverable);

  final int pushedGroups;
  final int acceptedGroups;
  final int conflictGroups;
  final int rejectedGroups;
  final int pulledPages;
  final int appliedChanges;

  /// Exact UTF-8 bytes sent in push RPC envelopes during this run.
  final int pushedSerializedBytes;

  /// Changes in a delivered page that rolled back and remain unapplied.
  final int deferredChanges;

  /// Whether the last processed page proved there was no later remote page.
  /// False when pull stopped at its work budget, even if every processed page
  /// committed successfully.
  final bool reachedHead;

  /// True when a push was rejected because the device epoch is stale; the host
  /// must bootstrap before syncing again.
  final bool staleEpoch;

  /// True when a pull page required a bootstrap (epoch change / gap).
  final bool bootstrapRequired;

  /// Typed reason pull stopped before a page could be fully committed.
  ///
  /// Null means pull either reached current head or exhausted its work budget;
  /// [reachedHead] distinguishes those outcomes.
  final PullApplyOutcome? pullStopOutcome;

  /// Fixed-shape redacted facts for [pullStopOutcome], propagated unchanged
  /// from the coordinator. Null when pull completed without a failed page.
  final PullFailureEvidence? pullFailureEvidence;

  /// Groups this client could not serialize, so they were not sent and remain
  /// queued. Empty in the healthy case.
  final List<UndeliverableGroup> undeliverable;

  bool get hasUndeliverable => undeliverable.isNotEmpty;

  bool get hasDeferred => deferredChanges > 0;

  bool get hasRetryableGap => pullStopOutcome == PullApplyOutcome.retryableGap;

  bool get needsBootstrap => staleEpoch || bootstrapRequired;

  bool get inboundComplete =>
      reachedHead && !hasDeferred && !needsBootstrap && pullStopOutcome == null;
}

/// Drives push and pull for one linked profile over a [SyncTransport].
final class SupabaseSyncEngine {
  SupabaseSyncEngine({
    required UnitOfWork unitOfWork,
    required SyncTransport transport,
    required PullApplyCoordinator pullApply,
    required SyncAcknowledgementService acknowledgements,
    required PushEnvelopeBuilder envelopeBuilder,
    required PullTranslator pullTranslator,
    required Clock clock,
    required ProfileId profileId,
    required DeviceId deviceId,
    SyncEngineWorkBudget workBudget = SyncEngineWorkBudget.standard,
    String backend = 'supabase',
    SyncProgressSink? onProgress,
  }) : _unitOfWork = unitOfWork,
       _transport = transport,
       _pullApply = pullApply,
       _acks = acknowledgements,
       _envelopeBuilder = envelopeBuilder,
       _pullTranslator = pullTranslator,
       _clock = clock,
       _profileId = profileId,
       _deviceId = deviceId,
       _workBudget = workBudget,
       _backend = backend,
       _onProgress = onProgress;

  final UnitOfWork _unitOfWork;
  final SyncTransport _transport;
  final PullApplyCoordinator _pullApply;
  final SyncAcknowledgementService _acks;
  final PushEnvelopeBuilder _envelopeBuilder;
  final PullTranslator _pullTranslator;
  final Clock _clock;
  final ProfileId _profileId;
  final DeviceId _deviceId;
  final SyncEngineWorkBudget _workBudget;
  final String _backend;

  /// Reports live phase/progress so a surface can show movement that corresponds
  /// to real work. Null in tests and wherever nothing observes progress.
  final SyncProgressSink? _onProgress;

  LegacySyncRecoveryCoordinator? _legacyRecovery;
  Future<void>? _legacyRecoveryInFlight;

  /// Restart recovery for rows an interrupted exchange left `in_flight`. Built
  /// from this engine's own unit of work and clock, so no composition change is
  /// required for an interrupted row to recover on its own.
  late final JournalMaintenance _interruptedWork = JournalMaintenance(
    unitOfWork: _unitOfWork,
    clock: _clock,
  );

  /// True while this engine holds a group in `in_flight` for a live send, so
  /// recovery can never re-arm a row that is genuinely being pushed right now.
  bool _pushActive = false;

  void _report(SyncActivity activity) => _onProgress?.call(activity);

  /// Enables the production legacy-recovery guard after account/bootstrap
  /// dependencies have been assembled. Configuration is one-shot so two
  /// coordinators can never race the same cursor.
  void configureLegacyRecovery({
    required LegacyRecoveryProofLoader loadProof,
    required LegacyRecoveryBootstrap bootstrap,
  }) {
    if (_legacyRecovery != null) {
      throw StateError('Legacy sync recovery is already configured.');
    }
    _legacyRecovery = LegacySyncRecoveryCoordinator(
      store: TransactionalLegacySyncRecoveryStore(
        unitOfWork: _unitOfWork,
        clock: _clock,
        profileId: _profileId.value,
        backend: _backend,
      ),
      loadProof: loadProof,
      bootstrap: bootstrap,
      clock: _clock,
      profileId: _profileId.value,
      backend: _backend,
    );
  }

  /// The historical absolute page ceiling. A configured budget may be lower,
  /// never higher.
  static const int _maxPagesPerRun = SyncEngineWorkBudget.absoluteMaxPullPages;

  /// Pushes then pulls once, returning the aggregate outcome.
  Future<SyncRunReport> syncNow() async {
    return _reportingRun<SyncRunReport>(() async {
      await _ensureLegacyRecovery();
      _report(const SyncActivity(phase: SyncPhase.preparing));
      final PushSummary push = await _pushPendingUnchecked();
      final PullSummary pull = await _pullToHeadUnchecked();
      _report(const SyncActivity(phase: SyncPhase.finishing));
      return SyncRunReport(
        pushedGroups: push.pushed,
        acceptedGroups: push.accepted,
        conflictGroups: push.conflict,
        rejectedGroups: push.rejected,
        pulledPages: pull.pages,
        appliedChanges: pull.appliedChanges,
        staleEpoch: push.staleEpoch,
        pushedSerializedBytes: push.serializedBytes,
        reachedHead: pull.reachedHead,
        bootstrapRequired: pull.bootstrapRequired,
        pullStopOutcome: pull.stopOutcome,
        pullFailureEvidence: pull.failureEvidence,
        undeliverable: push.undeliverable,
        deferredChanges: pull.deferredChanges,
      );
    });
  }

  /// Runs [body] and guarantees the surface is returned to
  /// [SyncActivity.idle] afterwards, on success and on failure alike.
  ///
  /// Every phase this engine reports is "a run is in progress"; there was no
  /// terminal report. `SyncActivity.isRunning` is `phase != idle`, so after the
  /// first run the last thing the Account & Sync screen ever heard was
  /// `finishing` — and it kept showing an indeterminate "Syncing" bar forever,
  /// with the final pull message ("Downloaded 1 changes…") frozen underneath.
  /// Pressing "Sync now" then completed quickly and left the surface in exactly
  /// the same stuck state, which is what made the progress indicator look fake:
  /// it was reporting a run that had already finished.
  ///
  /// The reset belongs in a `finally` rather than at the end of the happy path,
  /// because a throwing run is precisely when a spinner that never stops is
  /// most misleading.
  Future<T> _reportingRun<T>(Future<T> Function() body) async {
    try {
      return await body();
    } finally {
      _report(const SyncActivity.idle());
    }
  }

  /// Pushes every ready outbox group, one group per batch.
  Future<PushSummary> pushPending() async {
    return _reportingRun<PushSummary>(() async {
      await _ensureLegacyRecovery();
      return _pushPendingUnchecked();
    });
  }

  Future<PushSummary> _pushPendingUnchecked() async {
    await _recoverInterruptedWork();
    _pushActive = true;
    try {
      return await _pushReadyGroups();
    } finally {
      _pushActive = false;
    }
  }

  /// Returns rows an earlier exchange left `in_flight` to `pending` before this
  /// push reads its ready groups (bugfix clauses 1.13, 2.13).
  ///
  /// `beginSend` advances a group `pending → in_flight` before the transport is
  /// called, and `OutboxRepository.readyGroups` selects `pending` only. A
  /// process killed between those two points therefore leaves a durable row no
  /// later run can see: the device stays honest (status never claims "Up to
  /// date" while `inFlightGroupCount > 0`) but can never converge either.
  /// `JournalMaintenance.recoverInterrupted` is that repair, and this is the
  /// production path that runs it — every launch, resume, reconnect, and commit
  /// trigger reaches push through here.
  ///
  /// It is safe because no in-process send can be in flight when it runs: this
  /// engine owns the only `beginSend`, [_pushActive] marks the window in which
  /// one is active, and the runtime host allows one exchange at a time. Re-arming
  /// cannot double-apply either — the group keeps its operation ids, and the
  /// server suppresses an already-receipted operation.
  Future<void> _recoverInterruptedWork() async {
    if (_pushActive) {
      return;
    }
    await _interruptedWork.recoverInterrupted(_profileId);
  }

  Future<PushSummary> _pushReadyGroups() async {
    final int now = _clock.utcNow().microsecondsSinceEpoch;
    final List<String> groupIds = await _unitOfWork.transaction<List<String>>((
      TransactionSession session,
    ) {
      return session.repositories.resolve<OutboxRepository>().readyGroups(
        _profileId.value,
        now,
        limit: _workBudget.maxPushGroups,
      );
    });

    int pushed = 0;
    int accepted = 0;
    int conflict = 0;
    int rejected = 0;
    int serializedBytes = 0;
    bool staleEpoch = false;
    final List<UndeliverableGroup> undeliverable = <UndeliverableGroup>[];

    // The total is known up front, so upload progress can be determinate. An
    // empty queue reports zero groups, which the surface reads as "nothing to
    // upload" rather than as a bar stuck at 0%.
    _report(
      SyncActivity(phase: SyncPhase.pushing, totalGroups: groupIds.length),
    );

    for (final String groupId in groupIds) {
      final List<OutboxPushOperation> ops = await _unitOfWork
          .transaction<List<OutboxPushOperation>>((TransactionSession session) {
            return session.repositories
                .resolve<OutboxRepository>()
                .groupPushOperations(_profileId.value, groupId);
          });
      if (ops.isEmpty) {
        continue;
      }
      final int epoch = ops.first.snapshotEpoch;

      // Serialization is attempted per group and its failure is CONTAINED here.
      //
      // Rebuilding a stored row into a wire group can fail for reasons that are
      // specific to that row: an entity type the manifest does not replicate, or a
      // column that will not decode. Letting that escape aborted the entire run,
      // so one undeliverable group stopped every other group from ever syncing and
      // the surface showed a single unactionable exception name. That is a wedge,
      // not a failure.
      //
      // The row is deliberately left `pending` rather than discarded or marked
      // terminal: it is the user's data and it genuinely has not been delivered.
      // The client simply cannot serialize it yet, and will once the missing
      // manifest entry or applier exists. Re-attempting costs nothing — it fails
      // locally, before any network call.
      final PushBatch batch;
      try {
        final SemanticGroup group = _rebuildGroup(groupId, epoch, ops);
        batch = _envelopeBuilder.build(
          localProfileId: _profileId,
          deviceId: _deviceId.value,
          epoch: SnapshotEpoch(epoch),
          groups: <SemanticGroup>[group],
        );
        // Caught broadly, on purpose.
        //
        // The first version of this listed the two exception types then known —
        // `ReplicationManifestException` and `OutboxDecodeException`. That was the
        // wrong shape: an `ArgumentError` from `SyncOperation`'s own validation
        // slipped straight past it and wedged every push again, which is the exact
        // failure the containment existed to prevent. Serialization has many ways
        // to reject one row and no reason to be able to stop the others, so the
        // boundary catches everything rather than a list that has to stay in sync
        // with code it does not own.
        //
        // A network failure cannot be swallowed here: this block only wraps local
        // rebuild + envelope construction, and the transport call is outside it.
      } on Object catch (error) {
        undeliverable.add(
          UndeliverableGroup(
            groupId: groupId,
            entityTypes: ops
                .map((OutboxPushOperation o) => o.entityType)
                .toSet(),
            classification:
                UndeliverableGroupClassification.serializationFailure,
            reason: error is ReplicationManifestException
                ? error.reason
                : error.toString(),
          ),
        );
        continue;
      }

      final int envelopeBytes = serializedPushEnvelopeBytes(batch);
      if (envelopeBytes > _workBudget.maxSerializedPushBytes) {
        // A semantic group is atomic. Never split it and never weaken the hard
        // byte cap by sending an oversized singleton. Keep durable rows pending,
        // emit only redacted structural facts, and inspect later candidates
        // already inside this bounded query window.
        undeliverable.add(
          UndeliverableGroup(
            groupId: groupId,
            entityTypes: ops
                .map((OutboxPushOperation o) => o.entityType)
                .toSet(),
            classification:
                UndeliverableGroupClassification.serializedEnvelopeOverBudget,
            reason: 'serialized_envelope_exceeds_hard_cap',
          ),
        );
        continue;
      }
      if (serializedBytes + envelopeBytes >
          _workBudget.maxSerializedPushBytes) {
        // This group fits atomically on its own, but not in remaining work for
        // this run. Preserve queue order and leave it plus later groups pending
        // for a future externally driven wake.
        break;
      }

      await _acks.beginSend(_profileId, groupId);
      final PushResponse response;
      try {
        response = await _transport.push(batch);
        // Caught broadly, on purpose: the outcome of a failed transport call is
        // UNKNOWN, not failed. The server may have committed the group before
        // the response was lost, and either way this device learned nothing. The
        // group is returned to `pending` so a later run can re-send it — leaving
        // it `in_flight` stranded the row where `readyGroups` can never see it,
        // and this engine has no other owner that would settle it.
        //
        // Re-sending is safe: the operation ids are unchanged, so a server that
        // already committed them suppresses the duplicate by receipt.
      } on Object {
        await _acks.returnToPending(_profileId, groupId);
        rethrow;
      }
      pushed += 1;
      serializedBytes += envelopeBytes;
      _report(
        SyncActivity(
          phase: SyncPhase.pushing,
          pushedGroups: pushed,
          totalGroups: groupIds.length,
        ),
      );

      if (response.staleEpoch) {
        staleEpoch = true;
        // A refusal is not a loss. The server rejected the batch before any
        // mutation, so the queued intent is still valid and a bootstrap will
        // rebase it — but only if the rows are `pending`. `beginSend` already
        // moved them to `in_flight`, so returning them is what makes the
        // sentence "leave the group pending" true.
        await _acks.returnToPending(_profileId, groupId);
        continue;
      }
      for (final SemanticGroupResult result in response.results) {
        switch (result.outcome) {
          case SemanticGroupOutcome.accepted:
            accepted += 1;
            await _acks.acknowledgeAccepted(_profileId, result.groupId);
          case SemanticGroupOutcome.conflict:
            // A preserved collision is only settleable once the server names the
            // durable artifact holding this group's losing value. Without that
            // proof, acknowledging would advance the group to
            // `terminal_conflict` — dropping the user's value with nothing to
            // pull it back from. The group returns to `pending` instead and the
            // run reports it, so status cannot claim convergence either.
            if (!result.hasDurableConflictArtifact) {
              await _acks.returnToPending(_profileId, result.groupId);
              undeliverable.add(
                UndeliverableGroup(
                  groupId: result.groupId,
                  entityTypes: ops
                      .map((OutboxPushOperation o) => o.entityType)
                      .toSet(),
                  classification:
                      UndeliverableGroupClassification.conflictArtifactMissing,
                  reason: 'conflict_without_durable_artifact',
                ),
              );
              continue;
            }
            conflict += 1;
            await _acks.acknowledgeConflict(_profileId, result.groupId);
          case SemanticGroupOutcome.rejected:
            rejected += 1;
            // A rejection MUST be settled. `beginSend` moved these rows to
            // `in_flight`, and `readyGroups` selects `pending` only, so falling
            // through here left the group permanently invisible: not retried,
            // not acknowledged, not reported — the user's change simply stopped
            // existing as far as sync was concerned, while the surface kept
            // counting it as waiting.
            //
            // The rows return to `pending` rather than being marked terminal.
            // A rejected group is still the user's data and the server wrote
            // nothing, so discarding it would lose an intent that may well be
            // deliverable once its missing reference arrives. Re-sending is safe:
            // the operation ids are unchanged, so a server that later accepts
            // them still dedupes by receipt. It is reported as undeliverable in
            // the same breath, so a group that keeps being rejected is visible
            // instead of looking like a sync that succeeded.
            await _acks.returnToPending(_profileId, result.groupId);
            undeliverable.add(
              UndeliverableGroup(
                groupId: result.groupId,
                entityTypes: ops
                    .map((OutboxPushOperation o) => o.entityType)
                    .toSet(),
                classification: UndeliverableGroupClassification.serverRejected,
                reason: result.rejectionReason ?? 'server_rejected_group',
              ),
            );
          case SemanticGroupOutcome.staleEpoch:
            staleEpoch = true;
            // Same refusal, reported per group rather than for the batch.
            await _acks.returnToPending(_profileId, result.groupId);
        }
      }
    }

    return PushSummary(
      pushed: pushed,
      accepted: accepted,
      conflict: conflict,
      rejected: rejected,
      staleEpoch: staleEpoch,
      serializedBytes: serializedBytes,
      undeliverable: undeliverable,
    );
  }

  /// Serializes the exact Supabase RPC request envelope used for hard-cap byte
  /// accounting. A transport parity test binds this representation to the
  /// concrete HTTP body so future wire changes cannot silently undercount.
  static String serializePushEnvelope(PushBatch batch) =>
      jsonEncode(<String, Object?>{
        'p_remote_profile_id': batch.remoteProfileId.value,
        'p_device_id': batch.deviceId,
        'p_snapshot_epoch': batch.snapshotEpoch.value,
        'p_groups': batch.groups
            .map(_serializePushGroup)
            .toList(growable: false),
      });

  /// UTF-8 wire bytes for [serializePushEnvelope], not an operation-count or
  /// payload-length estimate.
  static int serializedPushEnvelopeBytes(PushBatch batch) =>
      utf8.encode(serializePushEnvelope(batch)).length;

  static Map<String, Object?> _serializePushGroup(SemanticGroup group) =>
      <String, Object?>{
        'group_id': group.groupId,
        'operations': group.operations
            .map(_serializePushOperation)
            .toList(growable: false),
      };

  static Map<String, Object?> _serializePushOperation(SyncOperation op) {
    final Map<String, Object?> encoded = <String, Object?>{
      'operation_id': op.operationId,
      'index': op.index,
      'entity_type': op.entityType,
      'entity_id': op.entityId,
      'kind': op.kind.wire,
      'payload': op.payload,
    };
    if (op.changedFields.isNotEmpty) {
      encoded['changed_fields'] = op.changedFields;
    }
    final String? parent = op.parentEntityId;
    if (parent != null) {
      encoded['parent_entity_id'] = parent;
    }
    final FieldVersionMap? base = op.baseFieldVersions;
    if (base != null && !base.isEmpty) {
      encoded['base_field_versions'] = <String, Object?>{
        for (final String field in base.fields) field: base[field]!.version,
      };
    }
    // The edit instant, per changed field (ADR-0010). One operation happened at
    // one moment, so every field it touched carries the same value — the shape is
    // per-field because that is the granularity the server resolves at.
    //
    // Omitted entirely when unknown, so the server sees no key and falls back to
    // arrival order rather than receiving a null it has to interpret.
    final int? editedAt = op.editedAtUtcMicros;
    if (editedAt != null && op.changedFields.isNotEmpty) {
      encoded['field_edited_at'] = <String, Object?>{
        for (final String field in op.changedFields) field: editedAt,
      };
    }
    return encoded;
  }

  /// Pulls and applies contiguous pages until the server has no more, a work
  /// bound is reached, or one page returns a typed retry/bootstrap outcome.
  Future<PullSummary> pullToHead() async {
    return _reportingRun<PullSummary>(() async {
      await _ensureLegacyRecovery();
      return _pullToHeadUnchecked();
    });
  }

  Future<PullSummary> _pullToHeadUnchecked() async {
    int pages = 0;
    int appliedChanges = 0;
    int deferredChanges = 0;
    bool bootstrapRequired = false;
    bool reachedHead = false;
    PullApplyOutcome? stopOutcome;
    PullFailureEvidence? failureEvidence;

    _report(const SyncActivity(phase: SyncPhase.pulling));

    final int pageLimit = _workBudget.maxPullPages < _maxPagesPerRun
        ? _workBudget.maxPullPages
        : _maxPagesPerRun;
    for (int i = 0; i < pageLimit; i += 1) {
      final SyncCursor cursor = await _readCursor();
      final PullPage page = await _transport.pull(cursor);
      final TranslatedPullPage translated = _pullTranslator.translate(
        page: page,
        cursor: cursor,
      );
      final PullApplyResult result = await _pullApply.applyPage(
        // The page's durable conflict artifacts are part of its unit of work:
        // they commit with the appliers, markers, and cursor, so no losing
        // value is acknowledged before it is locally recoverable (R-SYNC-004).
        PullApplyRequest(
          page: translated,
          backend: _backend,
          conflicts: page.conflicts,
        ),
      );

      if (result.outcome == PullApplyOutcome.retryableGap) {
        deferredChanges += result.deferredChangeCount;
        stopOutcome = result.outcome;
        failureEvidence = result.failureEvidence;
        break;
      }
      if (result.outcome == PullApplyOutcome.bootstrapRequired) {
        bootstrapRequired = true;
        stopOutcome = result.outcome;
        failureEvidence = result.failureEvidence;
        break;
      }

      // Applied and duplicate pages are fully processed. A failed page is never
      // counted here, so reports cannot present an intact rollback as progress.
      pages += 1;
      appliedChanges += result.appliedChangeCount;
      _report(
        SyncActivity(
          phase: SyncPhase.pulling,
          appliedChanges: appliedChanges,
          pulledPages: pages,
        ),
      );
      if (!page.hasMore) {
        reachedHead = true;
        break;
      }
    }

    // A typed non-success stop is recorded durably before the summary is
    // returned, and a pull that reached head clears it. Without this the only
    // writer of the recovery record was the pre-exchange legacy coordinator, so
    // a device whose *pull* was failing left no durable trace and the next
    // fresh convergence read proved a convergence that never happened
    // (bugfix clauses 1.7, 2.7, 2.8; tasks 3.8, 3.10).
    if (failureEvidence != null) {
      await _recordUnappliedPull(
        evidence: failureEvidence,
        state: bootstrapRequired
            ? SyncPullRecoveryState.bootstrapRequired
            : SyncPullRecoveryState.retryableGap,
      );
    } else if (reachedHead) {
      await _clearUnappliedPull();
    }

    return PullSummary(
      pages: pages,
      appliedChanges: appliedChanges,
      bootstrapRequired: bootstrapRequired,
      reachedHead: reachedHead,
      deferredChanges: deferredChanges,
      stopOutcome: stopOutcome,
      failureEvidence: failureEvidence,
    );
  }

  /// The durable reason code the pull path owns.
  static const LegacySyncRecoveryReason _unappliedPullReason =
      LegacySyncRecoveryReason.deliveredPageUnapplied;

  /// Ceiling for the durable attempt counter, so a permanently blocked device
  /// cannot overflow the record it keeps rewriting.
  static const int _maxUnappliedPullAttempts = 0x7fffffff;

  /// A payload-free fingerprint identifying one blocker.
  ///
  /// Both inputs are already sanitized by [PullFailureEvidence] — a fixed error
  /// class and an FNV-1a hash of the change id — so the fingerprint carries no
  /// payload, id, token, path, or exception text.
  static String _unappliedPullFingerprint(PullFailureEvidence evidence) =>
      'pull:${evidence.errorClass}:${evidence.changeIdFingerprint}';

  /// Writes the durable record for a page this device could not apply.
  ///
  /// The cursor written back is the one already stored, so recording the fact
  /// can never move ordered progress (Property 5). The attempt counter
  /// accumulates across restarts while the blocker is unchanged, which is what
  /// makes a repeated failure a stable reported blocker rather than a state that
  /// silently oscillates.
  Future<void> _recordUnappliedPull({
    required PullFailureEvidence evidence,
    required SyncPullRecoveryState state,
  }) {
    return _unitOfWork.transaction<void>((TransactionSession session) async {
      final SyncCursorRepository cursors = session.repositories
          .resolve<SyncCursorRepository>();
      final SyncCursor cursor =
          await cursors.read(_profileId.value, _backend) ??
          SyncCursor.initial();
      final SyncPullRecovery? prior = await _readUnappliedPull(cursors);
      final String fingerprint = _unappliedPullFingerprint(evidence);
      final bool sameBlocker =
          prior != null &&
          prior.proofFingerprint == fingerprint &&
          prior.epoch == evidence.epoch &&
          prior.firstUnappliedServerSeq == evidence.firstFailedServerSequence;
      final int attemptCount = sameBlocker
          ? (prior.attemptCount >= _maxUnappliedPullAttempts
                ? _maxUnappliedPullAttempts
                : prior.attemptCount + 1)
          : 1;
      final int now = _clock.utcNow().microsecondsSinceEpoch;
      final SyncPullRecovery record = SyncPullRecovery(
        profileId: _profileId.value,
        backend: _backend,
        epoch: evidence.epoch,
        lastSafeServerSeq: cursor.serverSeq.value,
        firstUnappliedServerSeq: evidence.firstFailedServerSequence,
        reason: _unappliedPullReason,
        redactedEntityType: evidence.entityType,
        redactedChangeFingerprint: evidence.changeIdFingerprint,
        attemptCount: attemptCount,
        state: state,
        wireVersion: kSyncProtocolVersion,
        schemaVersion: cursors.currentSchemaVersion,
        proofFingerprint: fingerprint,
        updatedAtUtcMicros: now,
      );
      await cursors.saveRecoveryMetadata(
        profileId: _profileId.value,
        backend: _backend,
        cursor: cursor,
        proofFingerprint: fingerprint,
        encodedRecord: record.encode(),
        updatedAtUtc: now,
      );
    }, origin: WriteOrigin.bootstrapRebase);
  }

  /// Clears only the record this path owns, so a legacy-recovery decision in
  /// flight is never erased by an unrelated successful pull.
  Future<void> _clearUnappliedPull() {
    return _unitOfWork.transaction<void>((TransactionSession session) async {
      final SyncCursorRepository cursors = session.repositories
          .resolve<SyncCursorRepository>();
      if (await _readUnappliedPull(cursors) == null) {
        return;
      }
      await cursors.clearRecoveryMetadata(
        profileId: _profileId.value,
        backend: _backend,
        updatedAtUtc: _clock.utcNow().microsecondsSinceEpoch,
      );
    }, origin: WriteOrigin.bootstrapRebase);
  }

  Future<SyncPullRecovery?> _readUnappliedPull(
    SyncCursorRepository cursors,
  ) async {
    final SyncCursorRecoveryMetadata? stored = await cursors
        .readRecoveryMetadata(profileId: _profileId.value, backend: _backend);
    final String? encoded = stored?.encodedRecord;
    if (encoded == null) {
      return null;
    }
    final SyncPullRecovery? decoded = SyncPullRecovery.tryDecode(encoded);
    if (decoded == null ||
        decoded.reason != _unappliedPullReason ||
        decoded.profileId != _profileId.value ||
        decoded.backend != _backend) {
      return null;
    }
    return decoded;
  }

  Future<void> _ensureLegacyRecovery() async {
    final LegacySyncRecoveryCoordinator? recovery = _legacyRecovery;
    if (recovery == null) {
      return;
    }
    final Future<void>? active = _legacyRecoveryInFlight;
    if (active != null) {
      await active;
      return;
    }

    final Future<void> run = _runLegacyRecovery(recovery);
    _legacyRecoveryInFlight = run;
    try {
      await run;
    } finally {
      if (identical(_legacyRecoveryInFlight, run)) {
        _legacyRecoveryInFlight = null;
      }
    }
  }

  Future<void> _runLegacyRecovery(
    LegacySyncRecoveryCoordinator recovery,
  ) async {
    await recovery.recoverBeforeExchange(
      pull: () async {
        final PullSummary summary = await _pullToHeadUnchecked();
        if (summary.stopOutcome != null || summary.bootstrapRequired) {
          throw const LegacySyncRecoveryException(
            'sync.recovery.rewind_pull_incomplete',
          );
        }
      },
    );
  }

  /// Forgets how far pull has progressed, so the next pull starts at the genesis
  /// epoch, sequence zero.
  ///
  /// Called when the device unlinks from an account. Every remote profile is
  /// created at snapshot epoch 0, so a cursor left over from another account does
  /// **not** present as an epoch mismatch — the server accepts the epoch and
  /// honours `server_seq > N`, silently withholding the new account's first N
  /// changes. Re-pulling from zero is idempotent (`applied_operations` dedupes
  /// and field versions are last-writer-wins), so forgetting the position is the
  /// safe direction to err in.
  Future<void> resetPullCursor() {
    return _unitOfWork.transaction<void>((TransactionSession session) async {
      await session.repositories.resolve<SyncCursorRepository>().clear(
        profileId: _profileId.value,
        backend: _backend,
      );
    });
  }

  /// Forgets every piece of per-account inbound bookkeeping, in one transaction.
  ///
  /// Used when the device unlinks from an account so a different one may link.
  /// Neither the cursor nor the applied-operation markers carry an account, so
  /// both are meaningless — and actively harmful — once the account changes: the
  /// cursor withholds the new account's history, and a colliding operation id in
  /// the new feed is skipped as already applied.
  ///
  /// One transaction so the two can never disagree; a partial reset would leave a
  /// cleared dedupe set behind a cursor that still skips the feed.
  Future<void> resetAccountBookkeeping() {
    return _unitOfWork.transaction<void>((TransactionSession session) async {
      await session.repositories.resolve<SyncCursorRepository>().clear(
        profileId: _profileId.value,
        backend: _backend,
      );
      await session.repositories
          .resolve<AppliedOperationRepository>()
          .clearForBackend(profileId: _profileId.value, backend: _backend);
    });
  }

  Future<SyncCursor> _readCursor() {
    return _unitOfWork.transaction<SyncCursor>((
      TransactionSession session,
    ) async {
      final SyncCursor? stored = await session.repositories
          .resolve<SyncCursorRepository>()
          .read(_profileId.value, _backend);
      return stored ?? SyncCursor.initial();
    });
  }

  SemanticGroup _rebuildGroup(
    String groupId,
    int epoch,
    List<OutboxPushOperation> ops,
  ) {
    final List<SyncOperation> operations = <SyncOperation>[];
    for (final OutboxPushOperation op in ops) {
      SyncOperationKind kind = SyncOperationKind.fromWire(op.opKind);
      Map<String, Object?> payload = _decodePayload(op.operationId, op.payload);
      List<String> changedFields = _decodeChangedFields(op.changedFields);
      if (SyncRestoreIntent.isExplicitRestore(
        opKind: op.opKind,
        changedFields: changedFields,
        payload: payload,
      )) {
        // Promote the deletion kernel's stored restore intent to the explicit
        // wire operation (bugfix clause 2.12). The server clears a tombstone for
        // this kind and for nothing else, and the operation carries no field
        // values — which is also what lets a restore replicate for an entity
        // whose `deleted_at_utc` is manifest local-only.
        kind = SyncOperationKind.restore;
        payload = const <String, Object?>{};
        changedFields = const <String>[];
      }
      if (kind == SyncOperationKind.patch && changedFields.isEmpty) {
        // A whole-row patch that declared no fields. Derive them from the payload
        // rather than letting `SyncOperation` reject the operation, which used to
        // surface as a bare `ArgumentError` and stop the entire push.
        changedFields = _changedFieldsFromPayload(payload);
      }
      operations.add(
        SyncOperation(
          operationId: op.operationId,
          index: op.groupIndex,
          entityType: op.entityType,
          entityId: op.entityId,
          kind: kind,
          payload: payload,
          changedFields: changedFields,
          baseRowVersion: op.baseRowVersion,
          baseFieldVersions: _decodeBaseFieldVersions(
            op.operationId,
            op.baseFieldVersions,
          ),
          // The enqueue instant is the edit instant, so the server can prefer the
          // later edit over the later arrival (ADR-0010).
          editedAtUtcMicros: op.createdAtUtc,
        ),
      );
    }
    return SemanticGroup(
      groupId: groupId,
      snapshotEpoch: epoch,
      operations: operations,
    );
  }

  static Map<String, Object?> _decodePayload(
    String operationId,
    String payload,
  ) {
    if (payload.isEmpty) {
      return <String, Object?>{};
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(payload);
    } on FormatException catch (error) {
      // A payload that will not decode is genuinely unpushable, but the failure
      // has to say which row and which column. A bare FormatException escaping to
      // `syncNow` surfaced as the error code "FormatException" — true, and useless.
      throw OutboxDecodeException(
        operationId: operationId,
        field: 'payload',
        reason: error.message,
      );
    }
    if (decoded is Map) {
      return decoded.map(
        (Object? k, Object? v) => MapEntry<String, Object?>(k.toString(), v),
      );
    }
    return <String, Object?>{};
  }

  /// Decodes the stored `changed_fields` column into field names.
  ///
  /// The stored format is a **comma-separated list**, because that is what every
  /// producer writes (`'status,completed_at_utc'` in
  /// `task_command_service_drift.dart`, `'rank'` in the roadmap service,
  /// `'deleted_at_utc'` in `deletion_service.dart`, and so on). This used to call
  /// `jsonDecode`, which throws on all of them — so every push carrying a patch
  /// failed, while inserts (whose `changed_fields` is null) went through.
  ///
  /// A JSON array is still accepted so neither shape can come back as a crash.
  /// Empty and whitespace-only segments are dropped: an empty field name is not a
  /// field, and sending one would be a protocol violation.
  /// The wire field name that carries a row's identity rather than a value.
  ///
  /// Excluded when changed fields are derived from a payload: the id is what the
  /// operation addresses, not something the operation changed.
  static const String _identityField = 'id';

  /// Derives changed field names for a patch that did not declare any.
  ///
  /// Four producers emit a whole-row patch with no `changed_fields` at all —
  /// `updateTask`, `updateNote`, `updateGoal`, and `updateRoadmap`, which are the
  /// most-used edit paths in the app. `SyncOperation` rejects a patch with an
  /// empty field list (`semantic_group.dart:47`, "A patch must change at least one
  /// field"), so every one of those edits raised `ArgumentError` and — before this
  /// — wedged the whole push.
  ///
  /// A whole-row patch genuinely changed every field it carries, so the payload's
  /// own keys are the correct answer rather than a guess. The identity field is
  /// dropped, and the result is sorted so two devices produce byte-identical
  /// envelopes for the same edit.
  static List<String> _changedFieldsFromPayload(Map<String, Object?> payload) {
    final List<String> fields = payload.keys
        .where((String key) => key != _identityField)
        .toList(growable: false);
    fields.sort();
    return fields;
  }

  static List<String> _decodeChangedFields(String? changedFields) {
    final String? raw = changedFields?.trim();
    if (raw == null || raw.isEmpty) {
      return const <String>[];
    }
    // Only a value that actually looks like a JSON array is parsed as one; a bare
    // field name like `rank` must never be handed to jsonDecode.
    if (raw.startsWith('[')) {
      try {
        final Object? decoded = jsonDecode(raw);
        if (decoded is List) {
          return decoded
              .map((Object? e) => e.toString().trim())
              .where((String e) => e.isNotEmpty)
              .toList(growable: false);
        }
      } on FormatException {
        // Fall through and treat it as the ordinary comma-separated form.
      }
    }
    return raw
        .split(',')
        .map((String field) => field.trim())
        .where((String field) => field.isNotEmpty)
        .toList(growable: false);
  }

  static FieldVersionMap? _decodeBaseFieldVersions(
    String operationId,
    String? baseFieldVersions,
  ) {
    if (baseFieldVersions == null || baseFieldVersions.isEmpty) {
      return null;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(baseFieldVersions);
    } on FormatException catch (error) {
      // Named like the payload case rather than silently returning null: base
      // field versions are what the server's disjoint-field merge decides against,
      // so dropping them would turn a corrupt row into a wrong merge instead of a
      // reported failure.
      throw OutboxDecodeException(
        operationId: operationId,
        field: 'base_field_versions',
        reason: error.message,
      );
    }
    if (decoded is! Map) {
      return null;
    }
    final Map<String, FieldVersion> versions = <String, FieldVersion>{};
    decoded.forEach((Object? field, Object? value) {
      final int version = value is int
          ? value
          : (value is Map && value['version'] is int
                ? value['version'] as int
                : int.tryParse('$value') ?? 0);
      final String lastOp = value is Map && value['last_operation_id'] is String
          ? value['last_operation_id'] as String
          : '';
      versions[field.toString()] = FieldVersion(
        version: version,
        lastOperationId: lastOp,
      );
    });
    return FieldVersionMap(versions);
  }
}

/// A stored outbox row that cannot be rebuilt into a wire operation.
///
/// Exists so a decode failure is *diagnosable*. The engine previously let a bare
/// [FormatException] escape, and `syncNow` reports `error.runtimeType`, so the
/// user's entire error message was the word "FormatException" — no row, no
/// column, no clue. This names both.
final class OutboxDecodeException implements Exception {
  const OutboxDecodeException({
    required this.operationId,
    required this.field,
    required this.reason,
  });

  /// The outbox operation that could not be decoded.
  final String operationId;

  /// The column that failed (`payload`, `base_field_versions`).
  final String field;

  /// The parser's own message. Structural only — it describes the encoding
  /// failure, never the user content the row carries.
  final String reason;

  @override
  String toString() =>
      'OutboxDecodeException($field of $operationId is unreadable: $reason)';
}

/// Stable, payload-free classification for a locally unsendable group.
enum UndeliverableGroupClassification {
  serializationFailure,
  serializedEnvelopeOverBudget,

  /// The server reported a preserved collision without naming the durable,
  /// pullable conflict artifact that holds this group's losing value, so the
  /// group was returned to `pending` instead of being acknowledged.
  conflictArtifactMissing,

  /// The server rejected the whole group (all-or-reject, R-SYNC-003) — most
  /// often an unresolved reference or a limit breach.
  ///
  /// This case used to fall through with no settlement at all: `beginSend` had
  /// already moved the rows to `in_flight`, and nothing moved them back, so the
  /// group became invisible to `readyGroups` (which selects `pending` only) and
  /// was never retried, never settled, and never reported. That is the shape of
  /// "N changes waiting to sync" that never clears.
  serverRejected,
}

/// One outbox group this client cannot currently turn into a wire group.
///
/// Not a server rejection and not a conflict: the client itself could not
/// serialize it, so nothing was sent. The group stays `pending` and is reported
/// rather than silently skipped, because "some of your changes cannot sync" is a
/// fact the user is entitled to see instead of a sync that claims success.
final class UndeliverableGroup {
  UndeliverableGroup({
    required this.groupId,
    required Set<String> entityTypes,
    required this.classification,
    required this.reason,
  }) : entityTypes = Set<String>.unmodifiable(entityTypes);

  final String groupId;

  /// The entity types the group carries — the actionable part of the diagnostic,
  /// since an unreplicated or unappliable type is the usual cause.
  final Set<String> entityTypes;

  /// Stable redacted class. In particular, over-budget never contains payload.
  final UndeliverableGroupClassification classification;

  /// A structural reason. Never carries row content.
  final String reason;
}

final class PushSummary {
  PushSummary({
    required this.pushed,
    required this.accepted,
    required this.conflict,
    required this.rejected,
    required this.staleEpoch,
    this.serializedBytes = 0,
    List<UndeliverableGroup> undeliverable = const <UndeliverableGroup>[],
  }) : undeliverable = List<UndeliverableGroup>.unmodifiable(undeliverable);

  final int pushed;
  final int accepted;
  final int conflict;
  final int rejected;
  final bool staleEpoch;

  /// Exact UTF-8 bytes of envelopes passed to the transport.
  final int serializedBytes;

  /// Groups the client could not serialize. Empty in the healthy case.
  final List<UndeliverableGroup> undeliverable;
}

final class PullSummary {
  const PullSummary({
    required this.pages,
    required this.appliedChanges,
    required this.bootstrapRequired,
    this.reachedHead = false,
    this.deferredChanges = 0,
    this.stopOutcome,
    this.failureEvidence,
  });

  /// Fully processed applied or duplicate pages. Rolled-back pages are excluded.
  final int pages;
  final int appliedChanges;
  final bool bootstrapRequired;

  /// True only when a processed page explicitly reported `hasMore == false`.
  final bool reachedHead;

  /// Eligible changes in the rolled-back page, if pull stopped retryably.
  final int deferredChanges;

  /// Typed non-success page outcome, or null when pages were valid.
  final PullApplyOutcome? stopOutcome;

  /// Fixed-shape redacted evidence for [stopOutcome], or null on healthy pull.
  final PullFailureEvidence? failureEvidence;

  bool get hasRetryableGap => stopOutcome == PullApplyOutcome.retryableGap;
}
