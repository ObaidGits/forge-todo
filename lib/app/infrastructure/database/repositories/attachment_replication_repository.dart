/// Transaction-scoped write access to `attachments` for replicated changes
/// (R-NOTE-006, R-SYNC-002).
///
/// Lives in app infrastructure beside the other replication repositories: it is
/// reached only from the pull transaction, and keeping it here leaves the notes
/// feature's own validated local write path (the staged-publish pipeline with its
/// `file_journal` entry) untouched.
///
/// ## A replicated row is metadata-only, and says so
///
/// The file bytes arrive later over a separate resumable transfer. So a row
/// published here has its metadata but no local file yet, and `path_token` is the
/// column that records the difference: a replicated row gets a deterministic token
/// derived from the attachment id, and the transfer queue writes the file at that
/// token once it has fetched and hash-verified it. Deriving rather than inventing
/// matters because `(profile_id, path_token)` is unique — two devices must compute
/// the same token for the same attachment or a re-pull would collide.
library;

import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/transaction_scope.dart';

/// Applies replicated `attachments` rows.
final class AttachmentReplicationRepository {
  AttachmentReplicationRepository(this.db, this.scope);

  final ForgeSchemaDatabase db;
  final TransactionScope scope;

  /// Whether the owning note exists. The composite FK requires it, and SQLite's
  /// `OR IGNORE` does not cover foreign keys, so the caller checks first and
  /// defers rather than letting a bare exception roll back the page.
  Future<bool> noteExists(String profileId, String noteId) async {
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT 1 FROM notes WHERE profile_id = ? AND id = ? LIMIT 1',
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            Variable<String>(noteId),
          ],
        )
        .get();
    return rows.isNotEmpty;
  }

  /// The path token a replicated row uses before its file has been fetched.
  ///
  /// Deterministic from the attachment id, because `(profile_id, path_token)` is
  /// unique: two devices applying the same attachment must compute the same token,
  /// or the second would violate the constraint and abort the page.
  static String replicatedPathToken(String attachmentId) =>
      'remote/$attachmentId';

  /// Inserts or updates a replicated attachment row.
  ///
  /// [wrappedDek] may be null when the device key was unavailable at apply time.
  /// The row still lands — the user can see the file exists — and the transfer
  /// queue supplies the wrap when it fetches the bytes.
  ///
  /// `attachments.wrapped_dek` is NOT NULL, so "no key yet" is stored as the empty
  /// string rather than null. The sentinel is deliberate: an existing non-empty
  /// wrap is never replaced by an empty one, because erasing a key this device
  /// already holds would make an already-fetched file permanently unopenable.
  Future<void> upsertReplicated({
    required String profileId,
    required String id,
    required String noteId,
    required String displayName,
    required String declaredMime,
    required String detectedMime,
    required int byteSize,
    required String contentHash,
    required String? wrappedDek,
    required String cipherVersion,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    await db.customUpdate(
      'INSERT INTO attachments '
      '(id, profile_id, note_id, display_name, declared_mime, detected_mime, '
      'byte_size, content_hash, wrapped_dek, cipher_version, path_token, '
      'state, created_at_utc, updated_at_utc, deleted_at_utc) '
      "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'published', ?, ?, NULL) "
      'ON CONFLICT(id) DO UPDATE SET '
      'note_id = excluded.note_id, '
      'display_name = excluded.display_name, '
      'declared_mime = excluded.declared_mime, '
      'detected_mime = excluded.detected_mime, '
      'byte_size = excluded.byte_size, '
      'content_hash = excluded.content_hash, '
      // NULLIF + COALESCE keeps a key this device already holds: a later metadata
      // patch that arrived while the keystore was locked carries the empty
      // sentinel and must not erase a usable wrap.
      "wrapped_dek = COALESCE(NULLIF(excluded.wrapped_dek, ''), "
      'attachments.wrapped_dek), '
      'cipher_version = excluded.cipher_version, '
      'updated_at_utc = excluded.updated_at_utc',
      variables: <Variable<Object>>[
        Variable<String>(id),
        Variable<String>(profileId),
        Variable<String>(noteId),
        Variable<String>(displayName),
        Variable<String>(declaredMime),
        Variable<String>(detectedMime),
        Variable<int>(byteSize),
        Variable<String>(contentHash),
        Variable<String>(wrappedDek ?? ''),
        Variable<String>(cipherVersion),
        Variable<String>(replicatedPathToken(id)),
        Variable<int>(nowUtc),
        Variable<int>(nowUtc),
      ],
      updates: <TableInfo<Table, Object?>>{db.attachments},
    );
  }

  /// Writes the tombstone for a replicated attachment, keeping its metadata.
  ///
  /// The row is retained rather than removed so the durable deletion journal can
  /// reconcile file cleanup and a purged file can never resurrect — the same rule
  /// the local delete path follows.
  Future<void> tombstoneReplicated({
    required String profileId,
    required String id,
    required int deletedAtUtc,
  }) async {
    scope.ensureActive();
    await db.customUpdate(
      "UPDATE attachments SET state = 'deleted', deleted_at_utc = ?, "
      'updated_at_utc = ? WHERE profile_id = ? AND id = ?',
      variables: <Variable<Object>>[
        Variable<int>(deletedAtUtc),
        Variable<int>(deletedAtUtc),
        Variable<String>(profileId),
        Variable<String>(id),
      ],
      updates: <TableInfo<Table, Object?>>{db.attachments},
    );
  }
}
