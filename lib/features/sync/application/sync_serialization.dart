/// The wire boundary that ties identity translation and the replication
/// manifest together for push and pull (R-SYNC-001, R-SYNC-002, design.md §8).
///
/// * [PushEnvelopeBuilder] translates the local `profile_id` to the wire
///   `remote_profile_id` and projects every operation payload through the
///   manifest so local-only/server-only fields never serialize.
/// * [PullTranslator] validates a page's `remote_profile_id` against the active
///   link (rejecting a forged/foreign reference), translates it back to the
///   existing local `profile_id`, and classifies the page against the cursor.
library;

import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/content_sealing_gate.dart';
import 'package:forge/features/sync/application/sync_content_sealer.dart';
import 'package:forge/features/sync/application/sync_transport.dart';
import 'package:forge/features/sync/domain/remote_change.dart';
import 'package:forge/features/sync/domain/replication_manifest.dart';
import 'package:forge/features/sync/domain/semantic_group.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';

/// Raised when the account seals content but the content key is not unlocked.
///
/// This is deliberately an exception rather than a silent no-op or a cleartext
/// fallback. The two wrong answers are "push it in the clear" (downgrades an
/// account the user believes is protected) and "drop it silently" (loses the
/// change). Failing loudly surfaces as a blocked sync the user can resolve by
/// unlocking, which is the only outcome that keeps both promises.
final class ContentSealingLockedException implements Exception {
  const ContentSealingLockedException(this.reason);

  final String reason;

  @override
  String toString() => 'ContentSealingLockedException: $reason';
}

/// Builds a protocol-v2 [PushBatch] from local groups under the active link.
final class PushEnvelopeBuilder {
  const PushEnvelopeBuilder({
    required this.translator,
    required this.manifest,
    this.sealing,
  });

  final SyncIdentityTranslator translator;
  final ReplicationManifest manifest;

  /// The live sealing state for this session (R-SYNC-007).
  ///
  /// A **gate** rather than a sealer, because sealing cannot be decided once at
  /// composition time: the content key only becomes available when the user
  /// unlocks it, which may happen long after bootstrap. The gate also keeps
  /// "sealing is off" distinct from "sealing is on but locked" — collapsing those
  /// would let a locked session upload cleartext for an account that believes it
  /// is sealed.
  ///
  /// Null means the account syncs in the transport-only trust model and the wire
  /// is byte-for-byte what it was before sealing existed.
  final ContentSealingGate? sealing;

  /// Whether this builder is sealing content right now.
  bool get sealsContent => sealing?.isSealing ?? false;

  /// Whether the account is sealed but the key is not unlocked, so pushing would
  /// downgrade it.
  bool get blockedByLockedKey => sealing?.blocksPush ?? false;

  /// Serializes [groups] for [localProfileId] and [deviceId] at [epoch]. The
  /// local profile is translated to the remote profile ID; each operation's
  /// payload is projected through the manifest so only replicated fields cross
  /// the wire. An operation whose entity type is not replicated is rejected —
  /// only manifest-allowlisted entities enqueue outbox work (R-SYNC-002).
  ///
  /// Projection runs **before** sealing, in that order for a reason: a local-only
  /// field must be dropped outright, not sealed. Sealing first would ship
  /// ciphertext for a field the manifest says never crosses the wire at all,
  /// leaking its existence and its size.
  /// Throws [ContentSealingLockedException] when the account is sealed but the key
  /// is not unlocked, rather than quietly pushing cleartext.
  PushBatch build({
    required ProfileId localProfileId,
    required String deviceId,
    required SnapshotEpoch epoch,
    required List<SemanticGroup> groups,
  }) {
    if (blockedByLockedKey) {
      throw const ContentSealingLockedException(
        'This account seals synced content, but the content key is not '
        'unlocked. Refusing to push cleartext.',
      );
    }
    final RemoteProfileId remote = translator.localToRemote(localProfileId);
    final List<SemanticGroup> projected = groups
        .map((SemanticGroup group) => _projectGroup(group))
        .toList(growable: false);
    return PushBatch(
      remoteProfileId: remote,
      deviceId: deviceId,
      snapshotEpoch: epoch,
      groups: projected,
    );
  }

  SemanticGroup _projectGroup(SemanticGroup group) {
    final List<SyncOperation> operations = group.operations
        .map(_projectOperation)
        .toList(growable: false);
    final SemanticGroup projected = SemanticGroup(
      groupId: group.groupId,
      snapshotEpoch: group.snapshotEpoch,
      operations: operations,
    );
    final SyncContentSealer? contentSealer = sealing?.sealer;
    return contentSealer == null
        ? projected
        : contentSealer.sealGroup(projected);
  }

  SyncOperation _projectOperation(SyncOperation op) {
    if (!manifest.isEntityReplicated(op.entityType)) {
      throw ReplicationManifestException(
        'Refusing to serialize a non-replicated entity type: ${op.entityType}.',
      );
    }
    // A delete and a restore both carry operation intent rather than field
    // values, so there is nothing to project. This is what lets a restore
    // replicate for an entity whose `deleted_at_utc` is manifest local-only: the
    // tombstone state is a server column, never a mirrored field.
    if (op.kind == SyncOperationKind.delete ||
        op.kind == SyncOperationKind.restore) {
      return op;
    }
    final Map<String, Object?> projected = manifest.project(
      op.entityType,
      op.payload,
    );
    // Field-name exclusion: `changedFields` is a wire field too. Filtering it
    // through the manifest for EVERY non-delete kind (not only patches) ensures
    // a local-only field NAME never leaks on an insert whose caller listed one
    // (e.g. a note insert enumerating `content_hash`). The payload projection
    // already drops the value; this closes the metadata-name gap so nothing a
    // local-only field carries — value or name — ever crosses the wire.
    final List<String> changed = manifest.replicatedFields(
      op.entityType,
      op.changedFields,
    );
    return SyncOperation(
      operationId: op.operationId,
      index: op.index,
      entityType: op.entityType,
      entityId: op.entityId,
      kind: op.kind,
      payload: projected,
      parentEntityId: op.parentEntityId,
      baseRowVersion: op.baseRowVersion,
      baseFieldVersions: op.baseFieldVersions,
      changedFields: changed,
      clientRevision: op.clientRevision,
    );
  }
}

/// A page whose remote identity has been validated and translated to the local
/// profile, with the cursor's apply/duplicate/bootstrap decision resolved.
final class TranslatedPullPage {
  const TranslatedPullPage({
    required this.localProfileId,
    required this.decision,
    required this.changes,
    required this.page,
    this.previousCursor,
  });

  final ProfileId localProfileId;
  final CursorAdvanceDecision decision;
  final List<RemoteChange> changes;
  final PullPage page;

  /// Exact durable cursor used to classify [page], including its opaque token.
  ///
  /// Optional only for source compatibility with direct test constructors.
  /// Production pages created by [PullTranslator] always carry this value. A
  /// direct constructor that exercises a non-applied outcome should supply it.
  final SyncCursor? previousCursor;

  /// Cursor to retain when this page does not commit.
  ///
  /// [PullTranslator] always supplies the exact value. Legacy direct
  /// constructors remain source-compatible for clean apply tests, but any path
  /// that can return a non-applied result must provide [previousCursor]; a page
  /// cannot reconstruct a prior opaque token safely.
  SyncCursor get cursorBeforePage {
    final SyncCursor? cursor = previousCursor;
    if (cursor == null) {
      throw StateError(
        'An exact previousCursor is required for a non-applied pull result.',
      );
    }
    return cursor;
  }
}

/// Translates and classifies an inbound [PullPage] before it is applied.
final class PullTranslator {
  const PullTranslator(this.translator, {this.sealing});

  final SyncIdentityTranslator translator;

  /// The live sealing state for this session (R-SYNC-007).
  ///
  /// Null keeps the pre-sealing behaviour exactly. When sealing is live, a sealed
  /// value that fails to open **throws** rather than passing through: writing a
  /// JSON envelope into a typed domain field would corrupt the local database,
  /// which is strictly worse than refusing the page and surfacing the failure.
  final ContentSealingGate? sealing;

  /// Whether this translator is opening sealed content right now.
  bool get opensSealedContent => sealing?.isSealing ?? false;

  /// Validates the page's remote profile against the active link, translates it
  /// to the existing local profile, and decides how the page relates to
  /// [cursor]. Throws [SyncIdentityException] for a forged/foreign remote
  /// profile reference.
  TranslatedPullPage translate({
    required PullPage page,
    required SyncCursor cursor,
  }) {
    final ProfileId local = translator.remoteToLocal(page.remoteProfileId);
    final CursorAdvanceDecision decision = cursor.decide(
      pageEpoch: page.epoch,
      fromSeq: page.fromSeq,
      toSeq: page.toSeq,
    );
    return TranslatedPullPage(
      localProfileId: local,
      decision: decision,
      changes: page.changes,
      page: page,
      previousCursor: cursor,
    );
  }

  /// Opens the sealed values in [group] so typed appliers receive plaintext.
  ///
  /// Separate from [translate] because a page's changes are opened per group as
  /// they are applied, inside the same transaction, rather than eagerly for the
  /// whole page — the plaintext should exist for as short a window as possible.
  SemanticGroup openGroup(SemanticGroup group) {
    if (sealing?.blocksPush ?? false) {
      throw const ContentSealingLockedException(
        'This account seals synced content, but the content key is not '
        'unlocked. Refusing to apply a page that cannot be opened.',
      );
    }
    final SyncContentSealer? contentSealer = sealing?.sealer;
    return contentSealer == null ? group : contentSealer.openGroup(group);
  }
}
