/// Drives attachment byte transfers after a sync pass (R-NOTE-006, R-SYNC-002).
///
/// Metadata and bytes travel on separate paths on purpose: a row is small and
/// belongs in the same transactional feed as everything else, while a file can be
/// tens of megabytes and must be resumable. The consequence is that a row arrives
/// before its file exists here, and this runner closes that gap.
///
/// ## Why it derives its work instead of storing a queue
///
/// There is no transfer-queue table. The work list is computed from state that has
/// to be true anyway:
///
/// - a row exists but no local file → **download**
/// - a local file exists but no remote object → **upload**
/// - the row is deleted → **remove the object, drop the local file**
///
/// A stored queue would be a second source of truth that can disagree with the
/// files on disk, and every disagreement is either a file that never arrives or an
/// upload that repeats forever. Deriving cannot drift: a missed item is simply
/// picked up by the next pass, and a completed one stops appearing because the
/// condition that produced it is no longer true. Every step is idempotent, so a
/// pass interrupted anywhere is safe to repeat.
library;

import 'package:forge/features/notes/application/attachments/attachment_transfer_queue.dart';
import 'package:forge/features/notes/domain/attachments/attachment.dart';

/// Supplies the attachments a pass should consider.
typedef AttachmentCandidateSource =
    Future<List<Attachment>> Function(String profileId);

final class AttachmentTransferRunner {
  AttachmentTransferRunner({
    required this.queue,
    required this.candidates,
    required this.profileId,
  });

  final AttachmentTransferQueue queue;
  final AttachmentCandidateSource candidates;
  final String profileId;

  bool _running = false;

  /// The outcome of the most recent completed pass, or null before the first one.
  ///
  /// Exposed rather than logged: counts are the only thing worth reporting here
  /// (names and hashes are content), and a caller that wants to surface progress
  /// can read them without this class depending on a logging facility.
  AttachmentTransferReport? get lastReport => _lastReport;
  AttachmentTransferReport? _lastReport;

  /// Whether the last pass left work behind, so a caller can decide to retry
  /// sooner rather than waiting for the next sync.
  bool get lastPassIncomplete => (_lastReport?.failed ?? 0) > 0;

  /// Runs one pass, or returns immediately when a pass is already running.
  ///
  /// Overlap suppression matters more than it looks: passes are triggered by sync
  /// completion, and two concurrent passes would both see the same "no local file"
  /// condition and download the same object twice.
  ///
  /// Never throws. The caller is a background trigger with nowhere to report to,
  /// and a failed transfer is not a failed sync — the metadata already landed, and
  /// the next pass retries the bytes.
  Future<AttachmentTransferReport?> runOnce() async {
    if (_running) {
      return null;
    }
    _running = true;
    try {
      final List<Attachment> rows = await candidates(profileId);
      final AttachmentTransferReport report = rows.isEmpty
          ? const AttachmentTransferReport()
          : await queue.runOnce(rows.map(_toCandidate).toList(growable: false));
      _lastReport = report;
      return report;
    } on Object {
      // Enumerating candidates failed — a database closed during shutdown is the
      // realistic case. Swallowed for the reason above; the next pass retries.
      return null;
    } finally {
      _running = false;
    }
  }

  AttachmentTransferCandidate _toCandidate(
    Attachment row,
  ) => AttachmentTransferCandidate(
    id: row.id,
    pathToken: row.pathToken,
    byteSize: row.byteSize,
    contentHash: row.contentHash,
    // The empty string is the "no key yet" sentinel: the column is NOT NULL,
    // so a row that arrived while the keystore was locked carries '' rather
    // than a key. Such a file cannot be verified, and the queue must not
    // publish anything it cannot verify.
    hasLocalKey: row.wrappedDek.isNotEmpty,
    isDeleted: row.state == AttachmentState.deleted,
  );
}
