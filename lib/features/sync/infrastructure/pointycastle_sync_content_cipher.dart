/// Production [SyncContentCipher]: AES-256-GCM over pointycastle (R-SYNC-007).
///
/// Pure Dart and synchronous, matching the choice already made for the backup
/// container (`PointyCastleBackupCrypto`) — no isolates, no plugins, no native
/// libsodium (design.md §5). Reusing the same primitive and the same library
/// means the sync sealer inherits an implementation already exercised by the
/// backup conformance suite rather than introducing a second crypto stack.
///
/// ## Nonce policy
///
/// Every seal draws a **fresh random 96-bit nonce** from [Random.secure]. Nonce
/// reuse under one key is the failure mode GCM does not survive — it leaks the
/// XOR of two plaintexts and forfeits authentication — so a counter is
/// deliberately not used here. A counter would have to be durable, monotonic, and
/// coordinated across every device sharing the content key, and a single restored
/// backup or cloned install would silently repeat it. Random nonces need no
/// coordination, which is the property that matters when N devices seal
/// concurrently under one key.
///
/// At 96 bits the collision risk stays negligible far beyond any realistic field
/// count for one key: even 2^32 sealed values give roughly a 2^-33 chance of any
/// repeat.
library;

import 'dart:math';
import 'dart:typed_data';

import 'package:forge/features/sync/domain/crypto/sync_content_cipher.dart';
import 'package:pointycastle/export.dart' as pc;

final class PointyCastleSyncContentCipher implements SyncContentCipher {
  PointyCastleSyncContentCipher({Random? random})
    : _random = random ?? Random.secure();

  final Random _random;

  /// AES-GCM standard nonce length (96 bits), the size GCM is specified for.
  static const int nonceLength = 12;

  /// GCM authentication tag length in bits.
  static const int tagBits = 128;

  /// Tag length in bytes, appended to the ciphertext by pointycastle.
  static const int tagLength = tagBits ~/ 8;

  @override
  ({Uint8List nonce, Uint8List ciphertext}) seal({
    required SyncContentKey key,
    required List<int> plaintext,
    required List<int> associatedData,
  }) {
    final Uint8List nonce = _randomBytes(nonceLength);
    final Uint8List keyBytes = key.copyBytes();
    try {
      final pc.GCMBlockCipher cipher = _gcm(
        keyBytes,
        nonce,
        Uint8List.fromList(associatedData),
        forEncryption: true,
      );
      return (
        nonce: nonce,
        ciphertext: cipher.process(Uint8List.fromList(plaintext)),
      );
    } finally {
      // The lease copy exists only for the duration of the cipher setup.
      _wipe(keyBytes);
    }
  }

  @override
  Uint8List open({
    required SyncContentKey key,
    required List<int> nonce,
    required List<int> ciphertext,
    required List<int> associatedData,
  }) {
    if (nonce.length != nonceLength) {
      throw const SyncContentCipherException(
        'Sealed value has a malformed nonce.',
      );
    }
    if (ciphertext.length < tagLength) {
      throw const SyncContentCipherException(
        'Sealed value is shorter than its authentication tag.',
      );
    }
    final Uint8List keyBytes = key.copyBytes();
    try {
      final pc.GCMBlockCipher cipher = _gcm(
        keyBytes,
        Uint8List.fromList(nonce),
        Uint8List.fromList(associatedData),
        forEncryption: false,
      );
      return cipher.process(Uint8List.fromList(ciphertext));
    } on pc.InvalidCipherTextException {
      // Tamper, a wrong key, or a value moved to another field/entity (the
      // associated data no longer matches). The reason stays coarse on purpose:
      // distinguishing these would hand an attacker an oracle.
      throw const SyncContentCipherException(
        'Sealed value failed authentication.',
      );
    } on ArgumentError {
      throw const SyncContentCipherException('Sealed value is malformed.');
    } finally {
      _wipe(keyBytes);
    }
  }

  Uint8List _randomBytes(int length) {
    final Uint8List out = Uint8List(length);
    for (int i = 0; i < length; i += 1) {
      out[i] = _random.nextInt(256);
    }
    return out;
  }

  static void _wipe(Uint8List bytes) {
    for (int i = 0; i < bytes.length; i += 1) {
      bytes[i] = 0;
    }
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
}
