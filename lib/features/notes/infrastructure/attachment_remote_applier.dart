/// The `attachment` metadata remote applier (R-NOTE-006, R-SYNC-002).
///
/// This applies the **metadata row only**. The file bytes are a separate,
/// resumable blob transfer against the `forge-attachments` Storage bucket; a
/// metadata row therefore lands first and the local file arrives afterwards. That
/// ordering is deliberate — a device needs to know a file exists, its size and its
/// hash before it can decide to fetch it — and it is why the row is published in a
/// state that says "known, not yet local".
///
/// ## The parent guard is not optional
///
/// `attachments` has a composite foreign key to `notes (profile_id, id)`. SQLite's
/// `OR IGNORE` does not cover foreign keys, so an attachment that outran its note
/// would raise a bare `SqliteException` and roll back the **entire pull page** —
/// the exact failure mode that made second-device bootstrap impossible for eleven
/// other tables until it was guarded. Deferring instead lets the registry re-run
/// this change once the note has landed.
///
/// ## The key
///
/// [AttachmentReplicationRow.dataKey] arrives in the clear and is re-wrapped under
/// **this** device's key before it is stored, so the local row keeps the same
/// shape it always had (`wrapped_dek` under the device KEK). The trade that makes
/// the key travel at all is documented on the payload codec.
library;

import 'package:forge/app/infrastructure/database/repositories/attachment_replication_repository.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/notes/application/attachment_replication_payload.dart';
import 'package:forge/features/notes/application/attachments/attachment_transfer_queue.dart';
import 'package:forge/features/sync/application/remote_applier.dart';

/// Applies replicated `attachment` metadata rows.
final class AttachmentApplier implements RemoteApplier {
  const AttachmentApplier(this.profileId, {this.rewrapper});

  final ProfileId profileId;

  /// Null in a build with no key vault: metadata still replicates, files stay
  /// unfetchable.
  final AttachmentKeyRewrapper? rewrapper;

  @override
  String get entityType => 'attachment';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    final AttachmentReplicationRow? row = AttachmentReplicationPayload.decode(
      change.payload,
      fallbackId: change.entityId,
    );
    if (row == null) {
      // Malformed or from a newer build. Skipped rather than thrown so one bad
      // attachment cannot abort a page carrying unrelated entities.
      return;
    }

    final AttachmentReplicationRepository repo = tx.repositories
        .resolve<AttachmentReplicationRepository>();

    if (row.isDeleted || change.tombstone) {
      // A deletion is applied whether or not the note is still present: the point
      // is to stop showing a file, and refusing because the parent is gone would
      // leave it visible forever.
      await repo.tombstoneReplicated(
        profileId: profileId.value,
        id: row.id,
        deletedAtUtc: row.deletedAtUtc ?? change.serverSeq.value,
      );
      return;
    }

    if (!await repo.noteExists(profileId.value, row.noteId)) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: row.id,
        parentDescription: 'note',
      );
    }

    await repo.upsertReplicated(
      profileId: profileId.value,
      id: row.id,
      noteId: row.noteId,
      displayName: row.displayName,
      declaredMime: row.declaredMime,
      detectedMime: row.detectedMime,
      byteSize: row.byteSize,
      contentHash: row.contentHash,
      // Null when the device key is unavailable. The row still lands so the user
      // can see the file exists; the transfer queue retries the wrap later.
      wrappedDek: rewrapper?.wrapForThisDevice(row.dataKey),
      cipherVersion: row.cipherVersion,
      // Server order, so two devices compute identical rows and a replay is a
      // no-op rather than a bump.
      nowUtc: change.serverSeq.value,
    );
  }
}
