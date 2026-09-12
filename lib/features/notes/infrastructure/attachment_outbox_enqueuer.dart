/// Enqueues the `attachment` replication operation for a publish or a delete
/// (R-NOTE-006, R-SYNC-002).
///
/// ## Why this is not a command-bus body
///
/// Every other replicated entity is written through `ForgeCommandBus`, which
/// attaches the outbox group to the `SemanticWrite` it returns. The attachment
/// store cannot: publishing a file is journal-first (a `file_journal` record has
/// to exist *before* the bytes land, so a crash leaves a restart-safe cleanup
/// record), and it opens its own `unitOfWork.transaction` to keep that ordering.
///
/// Atomicity is satisfied anyway, which is the property that matters: the outbox
/// row is inserted **inside that same transaction** as the metadata write. A crash
/// between them is impossible, so there is no state where a file is published
/// locally but nothing will ever upload it, or where an upload is queued for a row
/// that rolled back.
///
/// ## The key travels here
///
/// The payload carries the file's data key in the clear, unwrapped from the
/// device-wrapped form the row holds. That is the trade documented on
/// `AttachmentReplicationPayload`: without it the receiving device gets bytes it
/// cannot open, and the alternative makes the whole feature depend on the user
/// setting a passphrase.
///
/// When the key cannot be unwrapped — a locked keystore — **nothing is enqueued**.
/// A metadata row with no key would tell the other device a file exists and leave
/// it permanently unopenable, which is worse than the row arriving later.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:forge/app/infrastructure/database/repositories/portable_settings_write_repository.dart';
import 'package:forge/app/infrastructure/database/repositories/sync_write_repositories.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/notes/application/attachment_replication_payload.dart';

/// Builds and inserts the outbox operation for one attachment change.
final class AttachmentOutboxEnqueuer {
  const AttachmentOutboxEnqueuer({
    required this.idGenerator,
    required this.unwrapDataKey,
  });

  final IdGenerator idGenerator;

  /// Unwraps the device-wrapped key into raw bytes, or null when unavailable.
  ///
  /// Injected rather than reached for: this runs inside a write transaction, and
  /// the key vault is a plugin-backed adapter. The caller has already released the
  /// key by the time the transaction opens.
  final Uint8List? Function(String wrappedDek) unwrapDataKey;

  /// Enqueues a published attachment, or does nothing when its key is unavailable.
  ///
  /// Returns true when an operation was enqueued.
  Future<bool> enqueuePublished({
    required TransactionSession tx,
    required String profileId,
    required String id,
    required String noteId,
    required String displayName,
    required String declaredMime,
    required String detectedMime,
    required int byteSize,
    required String contentHash,
    required String wrappedDek,
    required String cipherVersion,
    required int nowUtc,
  }) async {
    final Uint8List? raw = unwrapDataKey(wrappedDek);
    if (raw == null || raw.isEmpty) {
      // No key, so no useful metadata. Silently skipped rather than enqueued: a
      // row the other device cannot open is worse than one that arrives later.
      return false;
    }

    await _enqueue(
      tx: tx,
      profileId: profileId,
      id: id,
      nowUtc: nowUtc,
      opKind: 'insert',
      row: AttachmentReplicationRow(
        id: id,
        noteId: noteId,
        displayName: displayName,
        declaredMime: declaredMime,
        detectedMime: detectedMime,
        byteSize: byteSize,
        contentHash: contentHash,
        dataKey: base64Encode(raw),
        cipherVersion: cipherVersion,
        state: 'published',
        deletedAtUtc: null,
      ),
    );
    return true;
  }

  /// Enqueues a deletion.
  ///
  /// Needs no key: a tombstone exists to stop showing a file, and demanding the
  /// material required to open one would make a deletion unreplicable.
  Future<void> enqueueDeleted({
    required TransactionSession tx,
    required String profileId,
    required String id,
    required String noteId,
    required int deletedAtUtc,
  }) => _enqueue(
    tx: tx,
    profileId: profileId,
    id: id,
    nowUtc: deletedAtUtc,
    opKind: 'delete',
    row: AttachmentReplicationRow(
      id: id,
      noteId: noteId,
      displayName: '',
      declaredMime: '',
      detectedMime: '',
      byteSize: 0,
      contentHash: '',
      dataKey: '',
      cipherVersion: '',
      state: 'deleted',
      deletedAtUtc: deletedAtUtc,
    ),
  );

  Future<void> _enqueue({
    required TransactionSession tx,
    required String profileId,
    required String id,
    required int nowUtc,
    required AttachmentReplicationRow row,
    required String opKind,
  }) async {
    // The same epoch source every other producer reads, so an attachment group is
    // stamped identically to a task group committed in the same session.
    final int epoch = await tx.repositories
        .resolve<PortableSettingsWriteRepository>()
        .currentEpoch(profileId);
    await tx.repositories.resolve<OutboxRepository>().enqueueGroup(
      profileId: profileId,
      groupId: idGenerator.uuidV7(),
      snapshotEpoch: epoch,
      nowUtc: nowUtc,
      operations: <OutboxInsert>[
        OutboxInsert(
          operationId: idGenerator.uuidV7(),
          entityType: 'attachment',
          // The attachment id is the entity id, so two devices editing the same
          // attachment collide on one entity rather than creating two rows.
          entityId: id,
          // An attachment id is minted per import and never reused, so a publish
          // genuinely IS a create and a removal genuinely IS a delete. Using
          // `patch` for both would have left the create path unproved and the
          // tombstone dependent on a payload field rather than on wire semantics.
          opKind: opKind,
          payload: jsonEncode(AttachmentReplicationPayload.encode(row)),
          changedFields: jsonEncode(AttachmentReplicationPayload.changedFields),
        ),
      ],
    );
  }
}
