import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/notes/application/attachments/attachment_store.dart';
import 'package:forge/features/notes/domain/attachments/attachment.dart';
import 'package:forge/features/notes/domain/attachments/attachment_quota.dart';
import 'package:forge/features/notes/presentation/note_providers.dart';

// ---------------------------------------------------------------------------
// Composition seams for the note attachment UI (R-NOTE-006, R-SEC-005).
//
// The presentation layer depends only on the notes application/domain contracts
// (`AttachmentStore`, `AttachmentQuota`) and thin function seams for the two
// platform capabilities it cannot own itself: a file picker and an OS opener.
// Defaults keep the running app honest before the encrypted runtime is wired
// (the store is null and the platform seams refuse), and the composition root
// and tests override them. Reusing `notesProfileProvider`/`notesUriPolicyProvider`
// from `note_providers.dart` keeps a single source of truth for the active
// profile and the URI policy boundary.
// ---------------------------------------------------------------------------

/// The managed-attachment application service. Null until the encrypted runtime
/// wires the `StagedAttachmentStore`.
final Provider<AttachmentStore?> noteAttachmentStoreProvider =
    Provider<AttachmentStore?>((Ref ref) => null);

/// The hard storage bounds enforced before publication (R-NOTE-006). Defaults
/// to the V1 planning ceilings; overridable at the composition root.
final Provider<AttachmentQuota> noteAttachmentQuotaProvider =
    Provider<AttachmentQuota>((Ref ref) => AttachmentQuota.defaults);

/// Published-attachment accounting for one profile, used to report the
/// remaining quota when an import is rejected (R-NOTE-006, R2.6).
final class AttachmentUsage {
  const AttachmentUsage({required this.bytes, required this.count});

  final int bytes;
  final int count;
}

/// The result of picking a source file to import. Null when the user cancels.
final class AttachmentPick {
  const AttachmentPick({
    required this.sourcePath,
    required this.displayName,
    this.declaredMime = '',
  });

  /// Absolute path of the external source, opened under TOCTOU-safe discipline
  /// by the store; never used as a display value.
  final String sourcePath;

  /// User-facing name for the attachment.
  final String displayName;

  /// Optional platform-declared MIME, validated against the detected bytes.
  final String declaredMime;
}

/// Picks a source file to import, or null when the user cancels. The default
/// refuses (returns null) so the notes feature never performs arbitrary file
/// access itself; the platform composition provides a real picker and tests
/// override it to supply a deterministic path.
final Provider<Future<AttachmentPick?> Function()>
noteAttachmentPickerProvider = Provider<Future<AttachmentPick?> Function()>(
  (Ref ref) =>
      () async => null,
);

/// Hands a decrypted temp file to the platform handler for a confirmed external
/// open (R-SEC-005). Returns whether the OS accepted the request. The default
/// refuses (returns false); the platform composition overrides it and tests
/// capture the attempt.
final Provider<Future<bool> Function(String path)>
noteAttachmentOpenerProvider = Provider<Future<bool> Function(String path)>(
  (Ref ref) =>
      (String path) async => false,
);

/// Lists the published attachments of a note. The default returns an empty list
/// so an unwired app shows no attachments; the composition root wires this to
/// `AttachmentReadRepository.publishedForNote` and tests supply the harness
/// reader.
final Provider<
  Future<List<Attachment>> Function(ProfileId profileId, NoteId noteId)
>
noteAttachmentReaderProvider =
    Provider<
      Future<List<Attachment>> Function(ProfileId profileId, NoteId noteId)
    >(
      (Ref ref) =>
          (ProfileId profileId, NoteId noteId) async => <Attachment>[],
    );

/// Reports the current published usage for a profile. The default returns zero;
/// the composition root wires it to the attachment totals query.
final Provider<Future<AttachmentUsage> Function(ProfileId profileId)>
noteAttachmentUsageProvider =
    Provider<Future<AttachmentUsage> Function(ProfileId profileId)>(
      (Ref ref) =>
          (ProfileId profileId) async =>
              const AttachmentUsage(bytes: 0, count: 0),
    );

/// Produces a fresh opaque attachment id per import. Overridable so tests can
/// mint deterministic ids.
final Provider<String Function()> noteAttachmentIdFactoryProvider =
    Provider<String Function()>((Ref ref) => _defaultAttachmentId);

/// Whether the attachment UI is wired at all (store + active profile present).
final Provider<bool> noteAttachmentsConfiguredProvider = Provider<bool>((
  Ref ref,
) {
  return ref.watch(noteAttachmentStoreProvider) != null &&
      ref.watch(notesProfileProvider) != null;
});

/// Loads the published attachments for a note (R-NOTE-006). Auto-disposes with
/// the editor; the section invalidates it after an import or delete so the list
/// reflects only committed results.
final noteAttachmentListProvider = FutureProvider.autoDispose
    .family<List<Attachment>, String>((Ref ref, String noteId) async {
      final ProfileId? profile = ref.watch(notesProfileProvider);
      if (profile == null) {
        return const <Attachment>[];
      }
      final reader = ref.watch(noteAttachmentReaderProvider);
      return reader(profile, NoteId(noteId));
    });

/// Decrypts an attachment's content for a safe inline preview (R-NOTE-006).
/// Returns null when the store is unavailable. Auto-disposes with the thumbnail.
final noteAttachmentPreviewProvider = FutureProvider.autoDispose
    .family<AttachmentReadResult?, String>((
      Ref ref,
      String attachmentId,
    ) async {
      final AttachmentStore? store = ref.watch(noteAttachmentStoreProvider);
      final ProfileId? profile = ref.watch(notesProfileProvider);
      if (store == null || profile == null) {
        return null;
      }
      return store.readForPreview(
        profileId: profile.value,
        attachmentId: attachmentId,
      );
    });

final Random _random = Random();

String _defaultAttachmentId() {
  final int micros = DateTime.now().toUtc().microsecondsSinceEpoch;
  final String salt = _random.nextInt(1 << 32).toRadixString(16);
  return 'att-$micros-$salt';
}
