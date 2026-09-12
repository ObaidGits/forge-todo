/// The port for moving a backup archive in and out of user-chosen storage
/// (R-BACKUP-001, R-BACKUP-003).
///
/// Everything Forge writes under its own directories — including app-specific
/// *external* storage — is removed by the OS when the package is uninstalled. A
/// backup that dies with the app is not a backup, and a reinstall is precisely
/// when someone reaches for one. This port exists so an archive can be handed to
/// storage the app does not own, and read back from there later.
///
/// It is a pure interface: bytes in, bytes out, no paths. A user-chosen document
/// is addressed by an opaque platform handle (a `content://` URI on Android),
/// which is not a filesystem path and must never be treated as one.
library;

/// Moves archive bytes to and from storage the user chooses.
///
/// Every method returns null for "the user cancelled" — a normal outcome that must
/// not be reported as a failure — and throws [DocumentTransferException] only when
/// something genuinely went wrong.
abstract interface class DocumentTransfer {
  /// Whether this build can hand documents to user-chosen storage at all.
  ///
  /// False on platforms with no such integration, so a surface can omit the
  /// affordance instead of offering a button that cannot work.
  bool get isSupported;

  /// Asks the user where to save [bytes] under the suggested [fileName], and
  /// writes them there.
  ///
  /// Returns the saved document's display name, or null when the user cancelled.
  Future<String?> save({
    required String fileName,
    required List<int> bytes,
    String mimeType = 'application/octet-stream',
  });

  /// Asks the user to pick a document and returns its bytes, or null when the
  /// user cancelled.
  Future<List<int>?> open({List<String> mimeTypes = const <String>[]});
}

/// A document transfer that did not complete.
///
/// [code] is a stable, redaction-safe reason (`write_failed`, `read_failed`,
/// `denied`, `unavailable`), never file content or a path.
final class DocumentTransferException implements Exception {
  const DocumentTransferException(this.code);

  final String code;

  @override
  String toString() => 'DocumentTransferException($code)';
}

/// The default port on platforms with no document integration.
///
/// Reports itself unsupported and refuses rather than pretending: a surface checks
/// [isSupported] and hides the affordance.
final class UnsupportedDocumentTransfer implements DocumentTransfer {
  const UnsupportedDocumentTransfer();

  @override
  bool get isSupported => false;

  @override
  Future<String?> save({
    required String fileName,
    required List<int> bytes,
    String mimeType = 'application/octet-stream',
  }) async => throw const DocumentTransferException('unavailable');

  @override
  Future<List<int>?> open({List<String> mimeTypes = const <String>[]}) async =>
      throw const DocumentTransferException('unavailable');
}
