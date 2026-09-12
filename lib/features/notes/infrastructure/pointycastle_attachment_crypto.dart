/// The production [AttachmentCrypto] adapter (R-SEC-002, R-NOTE-006).
///
/// AES-256-GCM via `pointycastle`, the same library and the same construction the
/// backup container already uses (`PointyCastleBackupCrypto`). Reusing it rather
/// than adding a cipher dependency matters for a reason beyond tidiness: a second
/// crypto library is a second thing to audit, a second thing to keep current, and
/// a second way for the two encrypted surfaces in this app to disagree.
///
/// ## Envelope layout
///
/// Both the key-wrap and the content seal produce `nonce || ciphertext || tag`,
/// with the 12-byte nonce first and GCM's 16-byte tag appended by the cipher. The
/// nonce is random per operation and stored with the output, because a reused
/// nonce under the same key is the one mistake that breaks GCM outright.
///
/// ## Domain separation
///
/// A wrap and a content seal use **different associated data**
/// (`kAttachmentWrapAad` vs `kAttachmentContentAad`). Without it, a wrapped key
/// envelope and a content envelope are interchangeable ciphertexts under the same
/// construction, and an attacker who could swap one for the other would get a
/// decryption the app never intended to perform. The AAD is authenticated but not
/// secret, so this costs nothing and closes that swap.
///
/// ## Fail-closed
///
/// Authentication failure throws [AttachmentCryptoAuthError] and never returns
/// partial plaintext. That is the whole point of an AEAD: a wrong key, a truncated
/// file, or a flipped byte are indistinguishable, and all three must refuse.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:forge/features/notes/application/attachments/attachment_crypto.dart';
import 'package:pointycastle/export.dart' as pc;

/// Associated data binding an envelope to the key-wrap role.
const String kAttachmentWrapAad = 'forge.attachment.dek.v1';

/// Associated data binding an envelope to the content role.
const String kAttachmentContentAad = 'forge.attachment.content.v1';

/// AES-256-GCM attachment cipher.
final class PointyCastleAttachmentCrypto implements AttachmentCrypto {
  PointyCastleAttachmentCrypto({Random? random})
    : _random = random ?? Random.secure();

  final Random _random;

  /// GCM's standard nonce width. 96 bits is the size the construction is defined
  /// for; anything else forces an internal derivation with weaker guarantees.
  static const int _nonceLength = 12;

  /// GCM tag length in bits.
  static const int _macBits = 128;

  @override
  String get cipherVersion => 'forge-attach-aes256gcm-v1';

  @override
  int get dekLength => 32;

  @override
  Uint8List newDek() => _randomBytes(dekLength);

  @override
  String wrapDek({required List<int> dek, required List<int> kek}) {
    if (dek.length != dekLength) {
      throw const AttachmentCryptoAuthError('dek_length');
    }
    return base64Encode(
      _seal(
        plaintext: Uint8List.fromList(dek),
        key: kek,
        aad: kAttachmentWrapAad,
      ),
    );
  }

  @override
  Uint8List unwrapDek({required String wrappedDek, required List<int> kek}) {
    final Uint8List envelope;
    try {
      envelope = base64Decode(wrappedDek);
    } on FormatException {
      // A malformed envelope is not distinguishable from a tampered one, and both
      // must refuse rather than surface a decoding error to the caller.
      throw const AttachmentCryptoAuthError('envelope_encoding');
    }
    final Uint8List dek = _open(
      envelope: envelope,
      key: kek,
      aad: kAttachmentWrapAad,
    );
    if (dek.length != dekLength) {
      wipe(dek);
      throw const AttachmentCryptoAuthError('dek_length');
    }
    return dek;
  }

  @override
  Uint8List sealContent({
    required List<int> plaintext,
    required List<int> dek,
  }) => _seal(
    plaintext: Uint8List.fromList(plaintext),
    key: dek,
    aad: kAttachmentContentAad,
  );

  @override
  Uint8List openContent({
    required List<int> ciphertext,
    required List<int> dek,
  }) => _open(
    envelope: Uint8List.fromList(ciphertext),
    key: dek,
    aad: kAttachmentContentAad,
  );

  @override
  String contentHashHex(List<int> plaintext) {
    // pointycastle's SHA-256, not `package:crypto`: the latter is a dev dependency
    // here, so importing it in `lib/` would ship a package the app does not
    // declare. The backup container hashes the same way.
    final Uint8List digest = pc.SHA256Digest().process(
      Uint8List.fromList(plaintext),
    );
    final StringBuffer hex = StringBuffer();
    for (final int byte in digest) {
      hex.write(byte.toRadixString(16).padLeft(2, '0'));
    }
    return hex.toString();
  }

  @override
  void wipe(Uint8List bytes) => bytes.fillRange(0, bytes.length, 0);

  Uint8List _seal({
    required Uint8List plaintext,
    required List<int> key,
    required String aad,
  }) {
    _requireKey(key);
    final Uint8List nonce = _randomBytes(_nonceLength);
    final Uint8List sealed = _cipher(
      key: key,
      nonce: nonce,
      aad: aad,
      forEncryption: true,
    ).process(plaintext);
    // Nonce first so the reader can slice it off without extra metadata.
    return Uint8List(nonce.length + sealed.length)
      ..setRange(0, nonce.length, nonce)
      ..setRange(nonce.length, nonce.length + sealed.length, sealed);
  }

  Uint8List _open({
    required Uint8List envelope,
    required List<int> key,
    required String aad,
  }) {
    _requireKey(key);
    // A GCM output is at least a nonce plus a tag; anything shorter cannot be one.
    if (envelope.length <= _nonceLength + _macBits ~/ 8) {
      throw const AttachmentCryptoAuthError('envelope_too_short');
    }
    final Uint8List nonce = Uint8List.sublistView(envelope, 0, _nonceLength);
    final Uint8List body = Uint8List.sublistView(envelope, _nonceLength);
    try {
      return _cipher(
        key: key,
        nonce: nonce,
        aad: aad,
        forEncryption: false,
      ).process(body);
    } on pc.InvalidCipherTextException {
      // The authentication tag did not verify. Wrong key, wrong AAD, truncated, or
      // tampered — deliberately not distinguished, because telling them apart is
      // an oracle.
      throw const AttachmentCryptoAuthError('authentication');
    }
  }

  pc.GCMBlockCipher _cipher({
    required List<int> key,
    required Uint8List nonce,
    required String aad,
    required bool forEncryption,
  }) {
    final pc.GCMBlockCipher cipher = pc.GCMBlockCipher(pc.AESEngine());
    cipher.init(
      forEncryption,
      pc.AEADParameters(
        pc.KeyParameter(Uint8List.fromList(key)),
        _macBits,
        nonce,
        Uint8List.fromList(ascii.encode(aad)),
      ),
    );
    return cipher;
  }

  void _requireKey(List<int> key) {
    if (key.length != dekLength) {
      // A short key would still "work" in AES with padding surprises; refusing is
      // the only safe reading of a caller that supplied the wrong material.
      throw const AttachmentCryptoAuthError('key_length');
    }
  }

  Uint8List _randomBytes(int length) {
    final Uint8List bytes = Uint8List(length);
    for (int i = 0; i < length; i += 1) {
      bytes[i] = _random.nextInt(256);
    }
    return bytes;
  }
}
