/// Moving attachment bytes between this device and the account's object store
/// (R-NOTE-006, R-SYNC-002, ADR-0008 as amended).
///
/// ## The queue has no table, on purpose
///
/// A durable queue table would be a second source of truth about what has been
/// transferred, and the two can disagree: a row saying "uploaded" survives the
/// object being deleted server-side, and a row saying "pending" survives a
/// successful upload whose acknowledgement was lost. Both leave a user staring at
/// a file that is not where they were told it is.
///
/// So the work list is **derived** from state that cannot drift:
///
///  * **Download** — the metadata row exists and the local file does not
///    ([ManagedFileSystem.managedExists] is false).
///  * **Upload** — the local file exists and the object does not
///    ([AttachmentBlobTransport.exists] is false).
///
/// Each answer comes from the party that owns it, so a crash, a lost
/// acknowledgement, or a server-side deletion self-corrects on the next pass
/// instead of needing reconciliation. The cost is one HEAD per candidate upload,
/// which is the price of not having a second truth.
///
/// ## What crosses the wire
///
/// The blob is uploaded **verbatim** — it is already ciphertext under its own
/// data-encryption key, so nothing is re-encrypted and no plaintext is ever
/// serialized. The key itself travels separately, in the replicated metadata row;
/// see `AttachmentReplicationPayload` for why, and what that costs.
///
/// ## Integrity is checked before publication, not after
///
/// A downloaded blob is decrypted and hashed, and the hash must equal the
/// `content_hash` pinned at publication, before the file is published locally. A
/// truncated transfer or a tampered object therefore becomes a retry, never a file
/// that opens to garbage.
library;

import 'dart:typed_data';

/// Why one transfer did not complete. Every reason is redaction-safe.
enum AttachmentTransferFailure {
  /// The object store was unreachable or refused the request. Retryable.
  network,

  /// The blob exceeded the per-object ceiling. Never retried: the file cannot
  /// become smaller, so retrying is a loop that burns bandwidth forever.
  tooLarge,

  /// The downloaded bytes did not match the pinned content hash. Retryable once,
  /// because a truncated transfer is transient while a tampered object is not —
  /// and the two are indistinguishable from here.
  integrity,

  /// The row cannot be transferred at all: no key, no hash, or no local file
  /// where one was expected. Not retryable without new metadata.
  unusable,
}

/// Raised when a transfer fails.
final class AttachmentTransferException implements Exception {
  const AttachmentTransferException(this.reason);

  final AttachmentTransferFailure reason;

  bool get isRetryable =>
      reason == AttachmentTransferFailure.network ||
      reason == AttachmentTransferFailure.integrity;

  @override
  String toString() => 'AttachmentTransferException(${reason.name})';
}

/// Moves opaque attachment bytes to and from the account's object store.
///
/// A port: the only implementation talks HTTP to Supabase Storage, and the queue
/// must stay testable without a network.
abstract interface class AttachmentBlobTransport {
  /// The per-object ceiling the store enforces, in bytes.
  ///
  /// Checked locally before an upload so an oversized file fails immediately with
  /// a nameable reason, rather than after transferring most of it and receiving a
  /// server error the user cannot act on.
  int get maxObjectBytes;

  /// Whether the object for [attachmentId] is already present.
  Future<bool> exists(String attachmentId);

  /// Uploads [ciphertext] for [attachmentId], replacing any existing object.
  Future<void> upload(String attachmentId, Uint8List ciphertext);

  /// Downloads the object for [attachmentId], or null when absent.
  Future<Uint8List?> download(String attachmentId);

  /// Removes the object for [attachmentId]. Absent is success.
  Future<void> remove(String attachmentId);
}

/// One attachment as the queue needs to see it.
final class AttachmentTransferCandidate {
  const AttachmentTransferCandidate({
    required this.id,
    required this.pathToken,
    required this.byteSize,
    required this.contentHash,
    required this.hasLocalKey,
    required this.isDeleted,
  });

  final String id;

  /// Where the managed file lives locally.
  final String pathToken;

  final int byteSize;

  /// SHA-256 of the plaintext, pinned at publication.
  final String contentHash;

  /// Whether this device holds a usable wrapped key. False means the metadata
  /// arrived while the keystore was locked: the bytes are worth fetching but
  /// cannot be verified or opened yet.
  final bool hasLocalKey;

  final bool isDeleted;
}

/// What one pass of the queue did. Counts only, never identifiers.
final class AttachmentTransferReport {
  const AttachmentTransferReport({
    this.uploaded = 0,
    this.downloaded = 0,
    this.removed = 0,
    this.skipped = 0,
    this.failed = 0,
  });

  final int uploaded;
  final int downloaded;
  final int removed;

  /// Candidates that were not attempted: already in place, or not yet usable.
  final int skipped;

  final int failed;

  bool get didWork => uploaded > 0 || downloaded > 0 || removed > 0;

  AttachmentTransferReport _plus({
    int uploaded = 0,
    int downloaded = 0,
    int removed = 0,
    int skipped = 0,
    int failed = 0,
  }) => AttachmentTransferReport(
    uploaded: this.uploaded + uploaded,
    downloaded: this.downloaded + downloaded,
    removed: this.removed + removed,
    skipped: this.skipped + skipped,
    failed: this.failed + failed,
  );
}

/// Reads and writes the local managed blob for one attachment.
///
/// Narrower than the full `ManagedFileSystem` so the queue depends only on what it
/// uses, and so a test needs three methods rather than nine.
abstract interface class AttachmentBlobStore {
  Future<bool> hasLocal(String pathToken);

  Future<Uint8List> readLocal(String pathToken);

  /// Writes [ciphertext] at [pathToken] atomically: staged, fsynced, published.
  Future<void> writeLocal(String pathToken, Uint8List ciphertext);

  Future<void> deleteLocal(String pathToken);
}

/// Wraps a replicated data key under this device's key.
///
/// A port because the wrap requires the device key, which lives behind a
/// plugin-backed adapter the applier must not reach from inside the pull
/// transaction. The composition root supplies an implementation that has already
/// released the key.
abstract interface class AttachmentKeyRewrapper {
  /// Returns [dataKey] (base64) wrapped under the local device key, in the form
  /// the `attachments.wrapped_dek` column holds.
  ///
  /// Returns null when the device key is unavailable — a locked keystore, or a
  /// build with no vault. Null means "store the metadata, leave the file
  /// unfetchable", which is recoverable, rather than throwing and aborting a page
  /// carrying unrelated entities.
  String? wrapForThisDevice(String dataKey);
}

/// Verifies that downloaded ciphertext matches its pinned plaintext hash.
///
/// A port because the check requires the device key and the attachment cipher,
/// both of which live behind adapters the queue must not reach directly.
abstract interface class AttachmentIntegrityVerifier {
  /// Returns true when [ciphertext] decrypts under this device's key for
  /// [attachmentId] and its plaintext hashes to [expectedContentHash].
  ///
  /// Returns false for a mismatch AND for "cannot check yet" (no key). The caller
  /// treats both as "do not publish", which is the only safe reading: publishing
  /// an unverified blob is how a corrupted file becomes a permanent one.
  Future<bool> verify({
    required String attachmentId,
    required Uint8List ciphertext,
    required String expectedContentHash,
  });
}

/// Moves attachment bytes so that every device holding metadata also holds the
/// file.
final class AttachmentTransferQueue {
  AttachmentTransferQueue({
    required this.transport,
    required this.blobs,
    required this.verifier,
  });

  final AttachmentBlobTransport transport;
  final AttachmentBlobStore blobs;
  final AttachmentIntegrityVerifier verifier;

  /// Runs one pass over [candidates].
  ///
  /// Never throws. A single attachment's failure is counted and the pass
  /// continues: one unreachable object must not stop every other file from
  /// arriving, and the derived work list means anything missed is simply retried
  /// on the next pass.
  Future<AttachmentTransferReport> runOnce(
    List<AttachmentTransferCandidate> candidates,
  ) async {
    AttachmentTransferReport report = const AttachmentTransferReport();
    for (final AttachmentTransferCandidate candidate in candidates) {
      try {
        report = await _transferOne(candidate, report);
      } on Object {
        // Includes AttachmentTransferException and anything the adapters throw.
        // Counted, never propagated: the caller is a background pass.
        report = report._plus(failed: 1);
      }
    }
    return report;
  }

  Future<AttachmentTransferReport> _transferOne(
    AttachmentTransferCandidate candidate,
    AttachmentTransferReport report,
  ) async {
    if (candidate.isDeleted) {
      // A deleted attachment's object is removed and its local file dropped. Both
      // are idempotent, so a replayed pass is a no-op.
      await transport.remove(candidate.id);
      await blobs.deleteLocal(candidate.pathToken);
      return report._plus(removed: 1);
    }

    final bool hasLocal = await blobs.hasLocal(candidate.pathToken);

    if (hasLocal) {
      if (candidate.byteSize > transport.maxObjectBytes) {
        // Never retried: the file cannot become smaller, so a retry is a loop.
        throw const AttachmentTransferException(
          AttachmentTransferFailure.tooLarge,
        );
      }
      if (await transport.exists(candidate.id)) {
        return report._plus(skipped: 1);
      }
      await transport.upload(
        candidate.id,
        await blobs.readLocal(candidate.pathToken),
      );
      return report._plus(uploaded: 1);
    }

    // No local file: fetch it.
    if (!candidate.hasLocalKey) {
      // The bytes would be unverifiable and unopenable. Skipped rather than
      // downloaded, so a locked keystore does not spend the user's bandwidth on
      // files it cannot use — the next pass retries once the key is available.
      return report._plus(skipped: 1);
    }

    final Uint8List? ciphertext = await transport.download(candidate.id);
    if (ciphertext == null) {
      // The other device has metadata but has not uploaded yet. Not a failure:
      // this is the normal window between a metadata row and its bytes.
      return report._plus(skipped: 1);
    }

    final bool intact = await verifier.verify(
      attachmentId: candidate.id,
      ciphertext: ciphertext,
      expectedContentHash: candidate.contentHash,
    );
    if (!intact) {
      // Verified BEFORE publishing, so a truncated or tampered blob becomes a
      // retry rather than a local file that opens to garbage.
      throw const AttachmentTransferException(
        AttachmentTransferFailure.integrity,
      );
    }

    await blobs.writeLocal(candidate.pathToken, ciphertext);
    return report._plus(downloaded: 1);
  }
}
