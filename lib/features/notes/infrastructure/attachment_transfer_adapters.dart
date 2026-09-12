/// Adapters that let the attachment transfer queue touch real files and real keys
/// (R-NOTE-006, R-SEC-002).
///
/// Three narrow implementations, each doing one thing the queue is not allowed to
/// do itself:
///
///  * [ManagedFileAttachmentBlobStore] — the local ciphertext, over the existing
///    `ManagedFileSystem` so a downloaded file is staged, fsynced and published
///    atomically rather than written in place.
///  * [KeyVaultAttachmentKeyRewrapper] — turns a replicated raw key into the
///    device-wrapped form the `attachments` row holds.
///  * [CryptoAttachmentIntegrityVerifier] — decrypts a downloaded blob and checks
///    its plaintext hash BEFORE anything is published.
///
/// All three treat a locked keystore as "not now", never as an error. On this
/// developer's own Linux desktop the keyring is locked, so that path is not
/// hypothetical: a transfer that threw there would turn one unavailable key into a
/// failed sync run.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:forge/core/security/key_vault.dart';
import 'package:forge/features/notes/application/attachments/attachment_crypto.dart';
import 'package:forge/features/notes/application/attachments/attachment_transfer_queue.dart';
import 'package:forge/features/notes/application/attachments/managed_file_system.dart';

/// The local managed ciphertext for one attachment.
final class ManagedFileAttachmentBlobStore implements AttachmentBlobStore {
  const ManagedFileAttachmentBlobStore(this.files);

  final ManagedFileSystem files;

  @override
  Future<bool> hasLocal(String pathToken) => files.managedExists(pathToken);

  @override
  Future<Uint8List> readLocal(String pathToken) => files.readManaged(pathToken);

  @override
  Future<void> writeLocal(String pathToken, Uint8List ciphertext) async {
    // Staged, fsynced, then published — the same pipeline a local import uses. A
    // direct write would leave a torn file readable after a crash, and a torn
    // attachment is indistinguishable from a corrupt one.
    final StagedFile staged = await files.beginStaging(pathToken);
    try {
      await staged.write(ciphertext);
      await staged.sync();
      await staged.publish();
    } on Object {
      await staged.discard();
      rethrow;
    }
  }

  @override
  Future<void> deleteLocal(String pathToken) => files.deleteManaged(pathToken);
}

/// Wraps a replicated raw data key under this device's key.
final class KeyVaultAttachmentKeyRewrapper implements AttachmentKeyRewrapper {
  const KeyVaultAttachmentKeyRewrapper({
    required this.keyVault,
    required this.crypto,
  });

  final KeyVault keyVault;
  final AttachmentCrypto crypto;

  /// The most recently released device key, if any.
  ///
  /// The port is synchronous because it is called from inside the pull
  /// transaction, where awaiting a keystore release would hold a write lock across
  /// a platform channel. So the key is primed by [prime] outside the transaction
  /// and read from memory here.
  static Uint8List? _primedKek;

  /// Releases the device key and caches it for the next apply pass.
  ///
  /// Returns false when the keystore is unavailable — a locked keyring, or a
  /// platform with no secret store. Metadata still replicates in that case; only
  /// the key rewrap waits.
  Future<bool> prime() async {
    try {
      final KeyLease lease = await keyVault.release();
      try {
        _primedKek = Uint8List.fromList(lease.copyBytes());
        return true;
      } finally {
        await lease.dispose();
      }
    } on Object {
      _primedKek = null;
      return false;
    }
  }

  /// Forgets the cached device key.
  ///
  /// Called on sign-out and on dispose so key material does not outlive the
  /// session that needed it.
  static void forget() {
    final Uint8List? kek = _primedKek;
    if (kek != null) {
      kek.fillRange(0, kek.length, 0);
    }
    _primedKek = null;
  }

  @override
  String? wrapForThisDevice(String dataKey) {
    final Uint8List? kek = _primedKek;
    if (kek == null) {
      // No key available. Null means "store the metadata, leave the file
      // unfetchable", which the applier handles and the next pass retries.
      return null;
    }
    final Uint8List raw = _decodeKey(dataKey);
    if (raw.isEmpty) {
      return null;
    }
    try {
      return crypto.wrapDek(dek: raw, kek: kek);
    } on Object {
      return null;
    } finally {
      crypto.wipe(raw);
    }
  }

  static Uint8List _decodeKey(String base64Key) {
    try {
      return Uint8List.fromList(base64Decode(base64Key));
    } on FormatException {
      return Uint8List(0);
    }
  }
}

/// Verifies a downloaded blob against the hash pinned at publication.
final class CryptoAttachmentIntegrityVerifier
    implements AttachmentIntegrityVerifier {
  const CryptoAttachmentIntegrityVerifier({
    required this.keyVault,
    required this.crypto,
    required this.wrappedDekFor,
  });

  final KeyVault keyVault;
  final AttachmentCrypto crypto;

  /// Reads the device-wrapped key for one attachment, or null when the row has
  /// none yet.
  final Future<String?> Function(String attachmentId) wrappedDekFor;

  @override
  Future<bool> verify({
    required String attachmentId,
    required Uint8List ciphertext,
    required String expectedContentHash,
  }) async {
    final String? wrapped = await wrappedDekFor(attachmentId);
    if (wrapped == null || wrapped.isEmpty) {
      // Cannot check yet. Reported as "do not publish" rather than "corrupt":
      // publishing an unverified blob is how a bad file becomes a permanent one.
      return false;
    }

    final KeyLease lease;
    try {
      lease = await keyVault.release();
    } on Object {
      // Locked keystore. Same reading as above.
      return false;
    }

    Uint8List? dek;
    Uint8List? plaintext;
    try {
      dek = crypto.unwrapDek(wrappedDek: wrapped, kek: lease.copyBytes());
      plaintext = crypto.openContent(ciphertext: ciphertext, dek: dek);
      return crypto.contentHashHex(plaintext) == expectedContentHash;
    } on Object {
      // An inauthentic envelope or ciphertext fails closed. Indistinguishable
      // from a truncated transfer from here, and both mean "do not publish".
      return false;
    } finally {
      if (dek != null) {
        crypto.wipe(dek);
      }
      if (plaintext != null) {
        crypto.wipe(plaintext);
      }
      await lease.dispose();
    }
  }
}
