/// A folder the user granted lasting access to (R-BACKUP-003).
///
/// ## The problem this solves
///
/// On Android, everything the app writes under its own directories — including the
/// app-specific *external* files dir — is deleted when the package is uninstalled.
/// A backup that cannot outlive the app is not a backup, and reinstall is exactly
/// when someone reaches for one.
///
/// The Storage Access Framework can write outside that sandbox, but a plain
/// `ACTION_CREATE_DOCUMENT` grant covers one document and one moment. Using it for
/// automatic backup would mean a chooser on every single run, which is not
/// automatic in any useful sense.
///
/// `ACTION_OPEN_DOCUMENT_TREE` plus a persistable permission fixes that: the user
/// picks a folder once and the app can read, write and delete inside it across
/// launches and reboots — with no broad storage permission.
///
/// ## Capability is reported, never assumed
///
/// The grant is durable but not permanent: the user can revoke it in system
/// settings, and the folder itself can be deleted or live on a card that is no
/// longer mounted. So [isGranted] re-checks against the live permission list rather
/// than trusting a remembered value, and every operation can fail with
/// [BackupFolderUnavailable].
///
/// The alternative — remembering "we have a folder" and reporting success — is how
/// an automatic backup silently stops happening while the app still claims it is
/// protected. That is the failure this port is shaped to prevent (the ADR-0004
/// lesson: never claim a capability you do not have).
library;

import 'dart:typed_data';

/// Thrown when the granted folder is gone or the grant was withdrawn.
///
/// Distinct from a generic I/O failure on purpose: the caller's correct response is
/// to ask the user for the folder again, not to retry.
final class BackupFolderUnavailable implements Exception {
  const BackupFolderUnavailable([this.detail = '']);

  final String detail;

  @override
  String toString() => 'BackupFolderUnavailable($detail)';
}

abstract interface class BackupFolderGrant {
  /// Whether this platform can hold a persisted folder grant at all.
  ///
  /// False on desktop, where the app writes to a real path and needs no grant.
  bool get isSupported;

  /// Whether a usable grant is currently held.
  ///
  /// Verified against the platform's live permission list, so a revoked grant
  /// reports false even though a folder was chosen earlier.
  Future<bool> isGranted();

  /// Asks the user to choose a folder, returning a label for it, or null when they
  /// cancel. Cancelling is a normal outcome, never an error.
  Future<String?> request();

  /// A short human label for the granted folder, or null when none is held. For
  /// display only — never a filesystem path.
  Future<String?> label();

  /// Releases the grant and forgets the folder. Idempotent.
  Future<void> forget();

  /// Writes [bytes] as [name], replacing any existing document of that name.
  ///
  /// Replacement rather than append matters: the platform would otherwise create
  /// "name (1)" and the caller would lose track of which archive its key belongs
  /// to.
  Future<void> write(String name, Uint8List bytes);

  /// Reads [name], or null when it does not exist.
  Future<Uint8List?> read(String name);

  /// The document names directly inside the folder.
  Future<List<String>> list();

  /// Deletes [name]. Absent counts as deleted, so a replayed delete is a no-op.
  Future<void> delete(String name);
}

/// The grant for a platform that has none.
///
/// Reports [isSupported] as false and refuses every operation rather than
/// pretending to succeed, so a caller that forgets to check gets a loud failure
/// instead of a backup that silently went nowhere.
final class UnsupportedBackupFolderGrant implements BackupFolderGrant {
  const UnsupportedBackupFolderGrant();

  @override
  bool get isSupported => false;

  @override
  Future<bool> isGranted() async => false;

  @override
  Future<String?> request() async => null;

  @override
  Future<String?> label() async => null;

  @override
  Future<void> forget() async {}

  @override
  Future<void> write(String name, Uint8List bytes) async =>
      throw const BackupFolderUnavailable('unsupported');

  @override
  Future<Uint8List?> read(String name) async =>
      throw const BackupFolderUnavailable('unsupported');

  @override
  Future<List<String>> list() async =>
      throw const BackupFolderUnavailable('unsupported');

  @override
  Future<void> delete(String name) async =>
      throw const BackupFolderUnavailable('unsupported');
}
