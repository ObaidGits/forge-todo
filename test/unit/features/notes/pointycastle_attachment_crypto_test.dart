/// The production attachment cipher (R-SEC-002, R-NOTE-006).
///
/// The happy path is the least interesting part. What matters is that every way of
/// getting it wrong REFUSES rather than returning something: a wrong key, a
/// flipped byte, a truncated file, or an envelope used in the wrong role. An AEAD
/// that returns partial plaintext on any of those is not an AEAD.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/notes/application/attachments/attachment_crypto.dart';
import 'package:forge/features/notes/infrastructure/pointycastle_attachment_crypto.dart';

import '../../../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-NOTES-ATTACHCRYPTO-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.1'),
  requirements: <RequirementId>[
    RequirementId('R-SEC-002'),
    RequirementId('R-NOTE-006'),
  ],
);

void main() {
  late PointyCastleAttachmentCrypto crypto;

  setUp(() {
    crypto = PointyCastleAttachmentCrypto(random: Random(20260811));
  });

  Uint8List key([int fill = 7]) =>
      Uint8List.fromList(List<int>.filled(32, fill));

  testWithEvidence(
    _evidence('CONTENT-ROUND-TRIP'),
    'content seals and opens back to the same bytes',
    () {
      final Uint8List dek = crypto.newDek();
      final Uint8List plaintext = Uint8List.fromList(
        utf8.encode('the quick brown fox'),
      );

      final Uint8List sealed = crypto.sealContent(
        plaintext: plaintext,
        dek: dek,
      );

      expect(sealed, isNot(plaintext));
      expect(crypto.openContent(ciphertext: sealed, dek: dek), plaintext);
    },
  );

  testWithEvidence(
    _evidence('WRAP-ROUND-TRIP'),
    'a data key wraps and unwraps under the device key',
    () {
      final Uint8List dek = crypto.newDek();

      final String envelope = crypto.wrapDek(dek: dek, kek: key());

      expect(envelope, isNot(contains(base64Encode(dek))));
      expect(crypto.unwrapDek(wrappedDek: envelope, kek: key()), dek);
    },
  );

  testWithEvidence(
    _evidence('NONCE-IS-NEVER-REUSED'),
    'sealing the same plaintext twice produces different ciphertext',
    () {
      // A repeated nonce under one key breaks GCM outright, so identical output
      // for identical input is the visible symptom of the worst possible bug here.
      final Uint8List dek = crypto.newDek();
      final Uint8List plaintext = Uint8List.fromList(<int>[1, 2, 3, 4]);

      final Uint8List first = crypto.sealContent(
        plaintext: plaintext,
        dek: dek,
      );
      final Uint8List second = crypto.sealContent(
        plaintext: plaintext,
        dek: dek,
      );

      expect(first, isNot(second));
      // Both still open, so the difference is the nonce and not corruption.
      expect(crypto.openContent(ciphertext: first, dek: dek), plaintext);
      expect(crypto.openContent(ciphertext: second, dek: dek), plaintext);
    },
  );

  testWithEvidence(
    _evidence('WRONG-KEY-REFUSES'),
    'opening with a different key throws and returns nothing',
    () {
      final Uint8List dek = crypto.newDek();
      final Uint8List sealed = crypto.sealContent(
        plaintext: Uint8List.fromList(<int>[9, 9, 9]),
        dek: dek,
      );

      expect(
        () => crypto.openContent(ciphertext: sealed, dek: crypto.newDek()),
        throwsA(isA<AttachmentCryptoAuthError>()),
      );
      expect(
        () => crypto.unwrapDek(
          wrappedDek: crypto.wrapDek(dek: dek, kek: key(1)),
          kek: key(2),
        ),
        throwsA(isA<AttachmentCryptoAuthError>()),
      );
    },
  );

  testWithEvidence(
    _evidence('A-FLIPPED-BYTE-REFUSES'),
    'tampering with one byte of ciphertext throws',
    () {
      final Uint8List dek = crypto.newDek();
      final Uint8List sealed = crypto.sealContent(
        plaintext: Uint8List.fromList(<int>[5, 5, 5, 5, 5]),
        dek: dek,
      );

      // Flip a byte in the body, past the nonce.
      final Uint8List tampered = Uint8List.fromList(sealed);
      tampered[tampered.length - 3] ^= 0xFF;

      expect(
        () => crypto.openContent(ciphertext: tampered, dek: dek),
        throwsA(isA<AttachmentCryptoAuthError>()),
      );
    },
  );

  testWithEvidence(
    _evidence('TRUNCATION-REFUSES'),
    'a truncated envelope throws rather than returning partial plaintext',
    () {
      final Uint8List dek = crypto.newDek();
      final Uint8List sealed = crypto.sealContent(
        plaintext: Uint8List.fromList(List<int>.filled(64, 3)),
        dek: dek,
      );

      // A partial download is the realistic case, and returning what decrypted so
      // far would produce a file that silently opens to garbage.
      expect(
        () => crypto.openContent(
          ciphertext: Uint8List.sublistView(sealed, 0, sealed.length - 8),
          dek: dek,
        ),
        throwsA(isA<AttachmentCryptoAuthError>()),
      );
      expect(
        () => crypto.openContent(
          ciphertext: Uint8List.fromList(<int>[1, 2, 3]),
          dek: dek,
        ),
        throwsA(isA<AttachmentCryptoAuthError>()),
      );
    },
  );

  testWithEvidence(
    _evidence('ROLES-ARE-NOT-INTERCHANGEABLE'),
    'a wrapped-key envelope cannot be opened as content, or vice versa',
    () {
      // Domain separation via associated data. Without it these are the same
      // construction under the same key, and an attacker who swapped one for the
      // other would get a decryption the app never intended.
      final Uint8List k = key(4);
      final String wrapEnvelope = crypto.wrapDek(dek: crypto.newDek(), kek: k);

      expect(
        () =>
            crypto.openContent(ciphertext: base64Decode(wrapEnvelope), dek: k),
        throwsA(isA<AttachmentCryptoAuthError>()),
      );

      final Uint8List contentEnvelope = crypto.sealContent(
        plaintext: Uint8List.fromList(List<int>.filled(32, 8)),
        dek: k,
      );
      expect(
        () =>
            crypto.unwrapDek(wrappedDek: base64Encode(contentEnvelope), kek: k),
        throwsA(isA<AttachmentCryptoAuthError>()),
      );
    },
  );

  testWithEvidence(
    _evidence('WRONG-KEY-WIDTH-REFUSES'),
    'a key of the wrong length is refused rather than silently accepted',
    () {
      expect(
        () => crypto.sealContent(plaintext: Uint8List(4), dek: Uint8List(16)),
        throwsA(isA<AttachmentCryptoAuthError>()),
      );
    },
  );

  testWithEvidence(
    _evidence('MALFORMED-ENVELOPE-REFUSES'),
    'a non-base64 wrapped key throws the auth error, not a FormatException',
    () {
      // The caller has one failure mode to handle, and a decoding error leaking
      // out would be an unhandled exception on a restore path.
      expect(
        () => crypto.unwrapDek(wrappedDek: '!!!not base64!!!', kek: key()),
        throwsA(isA<AttachmentCryptoAuthError>()),
      );
    },
  );

  testWithEvidence(
    _evidence('HASH-IS-LOWERCASE-HEX-SHA256'),
    'the content hash is a 64-character lowercase hex SHA-256',
    () {
      // Pinned against a known vector: the row stores this and a download is
      // verified against it, so a wrong algorithm would fail every transfer.
      expect(
        crypto.contentHashHex(utf8.encode('abc')),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
      expect(crypto.contentHashHex(const <int>[]).length, 64);
    },
  );

  testWithEvidence(
    _evidence('WIPE-ZEROES-KEY-MATERIAL'),
    'wiping a key leaves no bytes behind',
    () {
      final Uint8List dek = crypto.newDek();
      expect(dek.any((int b) => b != 0), isTrue);

      crypto.wipe(dek);

      expect(dek.every((int b) => b == 0), isTrue);
    },
  );

  testWithEvidence(
    _evidence('DEK-IS-32-BYTES-AND-RANDOM'),
    'a fresh key is 256 bits and differs each time',
    () {
      final Uint8List a = crypto.newDek();
      final Uint8List b = crypto.newDek();

      expect(a.length, 32);
      expect(crypto.dekLength, 32);
      expect(a, isNot(b));
    },
  );
}
