/// Production [ContentKeyWrapper]: Argon2id KEK + AES-256-GCM key wrap
/// (R-SYNC-007, R-SEC-004).
///
/// Built on `pointycastle`, reusing the exact primitives and cost parameters the
/// FBC1 backup container already uses (`PointyCastleBackupCrypto`). That is a
/// deliberate choice rather than convenience: the product now has two
/// passphrase-protected artifacts, and they should resist an offline attack
/// *equally* instead of one quietly being the weaker one.
///
/// ## Why a wrong passphrase is detected by the tag, not a verifier
///
/// Nothing derived from the passphrase is stored alongside the wrap. A wrong
/// secret produces a wrong KEK, the GCM tag fails, and the unwrap is refused. The
/// alternative — storing a hash of the passphrase to check first — would hand an
/// attacker something to test guesses against far more cheaply than the full
/// Argon2id derivation, which is the entire cost the scheme is built on.
///
/// ## Each path gets its own salt
///
/// The passphrase wrap and the recovery-code wrap use independent random salts.
/// Sharing one salt would let an attacker reuse a single Argon2id grind against
/// both wraps; with separate salts the two paths cost the attacker separately.
library;

import 'dart:math';
import 'dart:typed_data';

import 'package:forge/features/sync/domain/crypto/content_key_wrap.dart';
import 'package:forge/features/sync/domain/crypto/sync_content_cipher.dart';
import 'package:forge/features/sync/domain/crypto/sync_key_recovery.dart';
import 'package:pointycastle/export.dart' as pc;

final class PointyCastleContentKeyWrapper implements ContentKeyWrapper {
  PointyCastleContentKeyWrapper({Random? random})
    : _random = random ?? Random.secure();

  final Random _random;

  /// AES-GCM standard nonce length (96 bits).
  static const int nonceLength = 12;

  /// GCM authentication tag length in bits.
  static const int tagBits = 128;

  /// Argon2id salt length.
  static const int saltLength = 16;

  /// The derived KEK is an AES-256 key.
  static const int kekLength = 32;

  @override
  WrappedContentKey wrap({
    required SyncContentKey key,
    required List<int> secret,
    required ContentKeyUnwrapPath path,
    ContentKeyKdfParameters? kdf,
  }) {
    final ContentKeyKdfParameters parameters =
        kdf ?? ContentKeyKdfParameters(salt: randomBytes(saltLength));
    final Uint8List kek = _deriveKek(secret, parameters);
    final Uint8List nonce = Uint8List.fromList(randomBytes(nonceLength));
    final Uint8List keyBytes = key.copyBytes();
    try {
      final pc.GCMBlockCipher cipher = _gcm(
        kek,
        nonce,
        _associatedData(path),
        forEncryption: true,
      );
      return WrappedContentKey(
        path: path,
        kdf: parameters,
        nonce: nonce,
        ciphertext: cipher.process(keyBytes),
      );
    } finally {
      _wipe(kek);
      _wipe(keyBytes);
    }
  }

  @override
  SyncContentKey unwrap({
    required WrappedContentKey wrapped,
    required List<int> secret,
    required String keyId,
  }) {
    final Uint8List kek = _deriveKek(secret, wrapped.kdf);
    try {
      final pc.GCMBlockCipher cipher = _gcm(
        kek,
        Uint8List.fromList(wrapped.nonce),
        _associatedData(wrapped.path),
        forEncryption: false,
      );
      final Uint8List material = cipher.process(
        Uint8List.fromList(wrapped.ciphertext),
      );
      if (material.length != SyncContentKey.requiredLength) {
        throw const ContentKeyWrapException(
          'Unwrapped material is not a content key.',
        );
      }
      return SyncContentKey(keyId: keyId, material: material);
    } on pc.InvalidCipherTextException {
      // The secret was wrong, or the blob was tampered with. Deliberately not
      // distinguished: telling them apart would be an oracle.
      throw const ContentKeyWrapException(
        'Could not unwrap the content key with the supplied secret.',
      );
    } finally {
      _wipe(kek);
    }
  }

  @override
  List<int> randomBytes(int length) {
    final Uint8List out = Uint8List(length);
    for (int i = 0; i < length; i += 1) {
      out[i] = _random.nextInt(256);
    }
    return out;
  }

  /// Binds the unwrap path into the wrap's authenticated data, so a wrap issued
  /// for the recovery path cannot be presented as the passphrase wrap. Without
  /// this the two blobs are interchangeable ciphertexts and a stored set could be
  /// rearranged to force a derivation against the wrong salt.
  static Uint8List _associatedData(ContentKeyUnwrapPath path) =>
      Uint8List.fromList('forge.sync.cek.wrap.v1|${path.name}'.codeUnits);

  Uint8List _deriveKek(List<int> secret, ContentKeyKdfParameters kdf) {
    if (secret.isEmpty) {
      throw const ContentKeyWrapException('Secret must not be empty.');
    }
    final pc.Argon2Parameters parameters = pc.Argon2Parameters(
      pc.Argon2Parameters.ARGON2_id,
      Uint8List.fromList(kdf.salt),
      version: pc.Argon2Parameters.ARGON2_VERSION_13,
      iterations: kdf.iterations,
      memory: kdf.memoryKiB,
      lanes: kdf.parallelism,
      desiredKeyLength: kekLength,
    );
    final pc.Argon2BytesGenerator generator = pc.Argon2BytesGenerator()
      ..init(parameters);
    final Uint8List out = Uint8List(kekLength);
    generator.deriveKey(Uint8List.fromList(secret), 0, out, 0);
    return out;
  }

  static pc.GCMBlockCipher _gcm(
    Uint8List key,
    Uint8List nonce,
    Uint8List associatedData, {
    required bool forEncryption,
  }) {
    final pc.GCMBlockCipher cipher = pc.GCMBlockCipher(pc.AESEngine());
    cipher.init(
      forEncryption,
      pc.AEADParameters(pc.KeyParameter(key), tagBits, nonce, associatedData),
    );
    return cipher;
  }

  static void _wipe(Uint8List bytes) {
    for (int i = 0; i < bytes.length; i += 1) {
      bytes[i] = 0;
    }
  }
}
