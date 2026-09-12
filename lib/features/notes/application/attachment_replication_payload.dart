/// The `attachment` replication payload (R-NOTE-006, R-SYNC-002).
///
/// One codec shared by the push serializer and the pull applier, for the reason
/// the sync work keeps re-learning: two hand-written shapes agree until one
/// changes, and the failure is a file that silently stops arriving.
///
/// ## The key field is the whole design decision
///
/// [AttachmentReplicationRow.dataKey] is the file's data-encryption key in the
/// clear. On disk the same key is stored *wrapped under the device key*, which the
/// receiving device does not have — so replicating the wrapped form would deliver
/// bytes nobody can open. The alternative, re-wrapping under a passphrase-derived
/// content key, is genuinely end-to-end and requires every user to set a
/// passphrase and keep a recovery code; a feature inert without that is a feature
/// almost nobody gets.
///
/// So the key travels, the receiving device re-wraps it under its own device key,
/// and the server operator is *able* to decrypt an attachment. That is already
/// true of every task title this backend stores. It is a deliberate trade, and the
/// published privacy docs must say so rather than continue to claim attachments
/// are the encrypted exception.
///
/// ## The hash is not decoration
///
/// [AttachmentReplicationRow.contentHash] is the SHA-256 of the *plaintext*,
/// pinned at publication. A downloaded blob is verified against it before the row
/// is published locally, so a corrupted transfer or a tampered object fails closed
/// instead of becoming a file that opens to garbage.
///
/// Decoding is **total**: any malformed payload yields null, because one
/// attachment written by a newer build must not abort a pull page carrying
/// unrelated entities.
library;

/// A decoded `attachment` metadata row, as replication sees it.
final class AttachmentReplicationRow {
  const AttachmentReplicationRow({
    required this.id,
    required this.noteId,
    required this.displayName,
    required this.declaredMime,
    required this.detectedMime,
    required this.byteSize,
    required this.contentHash,
    required this.dataKey,
    required this.cipherVersion,
    required this.state,
    required this.deletedAtUtc,
  });

  final String id;

  /// The owning note. An attachment is an inherited-area child, so a row whose
  /// note has not arrived yet cannot be applied.
  final String noteId;

  final String displayName;
  final String declaredMime;
  final String detectedMime;
  final int byteSize;

  /// SHA-256 of the plaintext, lowercase hex. Verified after download.
  final String contentHash;

  /// The file's data-encryption key, base64. See the library doc: this is the
  /// trade that makes promptless cross-device attachments possible.
  final String dataKey;

  final String cipherVersion;

  /// `published` or `deleted`.
  final String state;

  final int? deletedAtUtc;

  bool get isDeleted => state == 'deleted';

  /// Whether the row is complete enough to publish a file from.
  ///
  /// A deleted row is exempt from needing a key or a hash: the tombstone exists to
  /// remove a file, and demanding the material required to *open* one would make a
  /// deletion unreplicable.
  bool get isApplicable {
    if (id.isEmpty || noteId.isEmpty) {
      return false;
    }
    if (isDeleted) {
      return true;
    }
    return contentHash.isNotEmpty && dataKey.isNotEmpty && byteSize >= 0;
  }
}

/// Encodes and decodes the `attachment` payload.
abstract final class AttachmentReplicationPayload {
  static const String idField = 'id';
  static const String noteIdField = 'note_id';
  static const String displayNameField = 'display_name';
  static const String declaredMimeField = 'declared_mime';
  static const String detectedMimeField = 'detected_mime';
  static const String byteSizeField = 'byte_size';
  static const String contentHashField = 'content_hash';
  static const String dataKeyField = 'data_key';
  static const String cipherVersionField = 'cipher_version';
  static const String stateField = 'state';
  static const String deletedAtField = 'deleted_at_utc';

  /// The fields a patch declares as changed.
  ///
  /// `id` is absent because it is the entity's identity, not a field: declaring
  /// identity as changed would let per-field conflict resolution try to merge two
  /// different attachments into one row.
  static const List<String> changedFields = <String>[
    noteIdField,
    displayNameField,
    declaredMimeField,
    detectedMimeField,
    byteSizeField,
    contentHashField,
    dataKeyField,
    cipherVersionField,
    stateField,
    deletedAtField,
  ];

  static Map<String, Object?> encode(AttachmentReplicationRow row) =>
      <String, Object?>{
        idField: row.id,
        noteIdField: row.noteId,
        displayNameField: row.displayName,
        declaredMimeField: row.declaredMime,
        detectedMimeField: row.detectedMime,
        byteSizeField: row.byteSize,
        contentHashField: row.contentHash,
        dataKeyField: row.dataKey,
        cipherVersionField: row.cipherVersion,
        stateField: row.state,
        deletedAtField: row.deletedAtUtc,
      };

  /// Decodes [payload], or null when it cannot address an attachment.
  static AttachmentReplicationRow? decode(
    Map<String, Object?> payload, {
    required String fallbackId,
  }) {
    final String id = _str(payload[idField]) ?? fallbackId;
    final String? noteId = _str(payload[noteIdField]);
    if (id.isEmpty || noteId == null || noteId.isEmpty) {
      return null;
    }

    final String state = _str(payload[stateField]) ?? 'published';
    if (state != 'published' && state != 'deleted') {
      // An unknown state is not a guess worth making: publishing a row whose
      // lifecycle this build does not understand could resurrect a purged file.
      return null;
    }

    final AttachmentReplicationRow row = AttachmentReplicationRow(
      id: id,
      noteId: noteId,
      displayName: _str(payload[displayNameField]) ?? '',
      declaredMime:
          _str(payload[declaredMimeField]) ?? 'application/octet-stream',
      detectedMime:
          _str(payload[detectedMimeField]) ?? 'application/octet-stream',
      byteSize: _int(payload[byteSizeField]) ?? -1,
      contentHash: _str(payload[contentHashField]) ?? '',
      dataKey: _str(payload[dataKeyField]) ?? '',
      cipherVersion: _str(payload[cipherVersionField]) ?? '',
      state: state,
      deletedAtUtc: _int(payload[deletedAtField]),
    );
    return row.isApplicable ? row : null;
  }

  static String? _str(Object? raw) => raw is String ? raw : null;

  static int? _int(Object? raw) => switch (raw) {
    final int v => v,
    // A JSON transport can widen an integer to a double; a byte size is worth
    // accepting rather than dropping the whole attachment over a numeric type.
    final num v => v.toInt(),
    final String v => int.tryParse(v),
    _ => null,
  };
}
