/// The content-sealing port and the content key it uses (R-SYNC-007).
///
/// Sealing is a **client-side layer above the transport**, which is what keeps
/// `R-SYNC-007`'s backend neutrality intact: hosted Supabase, a self-hosted
/// instance, or any future compatible service all receive the same sealed
/// envelopes, and no domain repository changes.
///
/// Pure domain: the port and the key value only. The AES-256-GCM implementation
/// lives in infrastructure, so the domain stays free of `pointycastle`.
library;

import 'dart:typed_data';

/// A 32-byte content encryption key (CEK) plus the id that names it.
///
/// The CEK is **random**, never derived from the passphrase directly. That
/// indirection is what makes a passphrase change cheap: the passphrase wraps the
/// CEK, so changing it re-wraps 32 bytes instead of re-encrypting every row the
/// account has ever synced.
final class SyncContentKey {
  SyncContentKey({required this.keyId, required Uint8List material})
    : _material = Uint8List.fromList(material) {
    if (keyId.isEmpty) {
      throw ArgumentError.value(keyId, 'keyId', 'Must not be empty.');
    }
    if (_material.length != requiredLength) {
      throw ArgumentError.value(
        _material.length,
        'material',
        'A content key must be exactly $requiredLength bytes.',
      );
    }
  }

  /// AES-256 key length.
  static const int requiredLength = 32;

  /// Names the key inside every envelope it seals, so rotation can leave older
  /// envelopes readable rather than demanding one atomic re-seal of everything.
  final String keyId;

  final Uint8List _material;

  /// A defensive copy of the key bytes. Callers must not retain it longer than
  /// the cipher configuration needs.
  Uint8List copyBytes() => Uint8List.fromList(_material);

  /// Zeroizes the retained key material. The instance must not be used after
  /// this; it exists so a session teardown can clear the key rather than waiting
  /// for the collector.
  void wipe() {
    for (int i = 0; i < _material.length; i += 1) {
      _material[i] = 0;
    }
  }

  /// Whether the retained material has been zeroized.
  bool get isWiped => _material.every((int byte) => byte == 0);

  /// Never print key material, even accidentally through interpolation.
  @override
  String toString() => 'SyncContentKey(keyId: $keyId, material: <redacted>)';
}

/// Raised when a sealed value fails to open. Always fails closed: no plaintext
/// is returned, and the reason is deliberately coarse so it cannot be used as an
/// oracle.
final class SyncContentCipherException implements Exception {
  const SyncContentCipherException(this.reason);

  final String reason;

  @override
  String toString() => 'SyncContentCipherException: $reason';
}

/// Seals and opens individual field values under a [SyncContentKey].
///
/// Implementations MUST:
///  * use a fresh nonce for every seal — a repeat under one key breaks GCM
///    catastrophically, not gracefully;
///  * bind the supplied associated data so a value cannot be moved between
///    fields or entities; and
///  * throw [SyncContentCipherException] on any authentication failure rather
///    than returning a best-effort plaintext.
abstract interface class SyncContentCipher {
  /// Seals [plaintext], binding [associatedData], returning `(nonce, ciphertext)`
  /// where the ciphertext carries its authentication tag.
  ({Uint8List nonce, Uint8List ciphertext}) seal({
    required SyncContentKey key,
    required List<int> plaintext,
    required List<int> associatedData,
  });

  /// Opens [ciphertext], verifying [associatedData]. Throws
  /// [SyncContentCipherException] when authentication fails.
  Uint8List open({
    required SyncContentKey key,
    required List<int> nonce,
    required List<int> ciphertext,
    required List<int> associatedData,
  });
}
