/// A promptless restore depends on one small file being read correctly, and on
/// every malformed version of it degrading to "ask the user" rather than to a
/// crash on the first frame after a reinstall.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/backup/domain/backup_key_escrow.dart';

import '../../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-BACKUP-KEYESCROW-$suffix'),
  releaseTag: ReleaseTag.mvp,
  taskId: SpecTaskId('3.6'),
  requirements: <RequirementId>[
    RequirementId('R-BACKUP-001'),
    RequirementId('R-BACKUP-003'),
  ],
);

BackupKeyEscrow _escrow({String archive = 'forge-20260810.fbc1'}) =>
    BackupKeyEscrow(
      archiveFileName: archive,
      secret: Uint8List.fromList(
        List<int>.generate(kBackupKeySecretLength, (int i) => i),
      ),
      createdAtUtc: DateTime.utc(2026, 8, 10, 17, 5),
    );

void main() {
  testWithEvidence(
    _evidence('ROUND-TRIP'),
    'an escrow survives encode and decode intact',
    () {
      final BackupKeyEscrow original = _escrow();

      final BackupKeyEscrow? decoded = BackupKeyEscrowCodec.decode(
        BackupKeyEscrowCodec.encode(original),
      );

      expect(decoded, isNotNull);
      expect(decoded!.archiveFileName, original.archiveFileName);
      expect(decoded.secret, original.secret);
      expect(decoded.createdAtUtc, original.createdAtUtc);
      expect(decoded.isUsable, isTrue);
    },
  );

  testWithEvidence(
    _evidence('WARNING-FIRST-LINE'),
    'the file opens with the plain-language warning, not a field',
    () {
      final String text = BackupKeyEscrowCodec.encode(_escrow());

      // The warning is the contract with whoever opens this file in an editor.
      // If it ever stops being the first line, the file becomes an anonymous
      // blob that looks safe to copy or safe to delete, and it is neither.
      expect(const LineSplitter().convert(text).first, kBackupKeyEscrowWarning);
      expect(text, contains('opens the Forge backup next to it'));
      expect(text, contains('can never be opened again'));
    },
  );

  testWithEvidence(
    _evidence('SECRET-SURVIVES-BASE64-PADDING'),
    'a secret whose base64 contains padding is not truncated',
    () {
      // 32 bytes encode to 44 base64 characters ending in '='. Splitting the
      // line on every '=' rather than the first would silently cut the secret
      // short, and the archive would then fail to open with no clue why.
      final BackupKeyEscrow original = _escrow();
      final String text = BackupKeyEscrowCodec.encode(original);
      expect(text, contains('='));

      final BackupKeyEscrow? decoded = BackupKeyEscrowCodec.decode(text);

      expect(decoded, isNotNull);
      expect(decoded!.secret.length, kBackupKeySecretLength);
      expect(decoded.secret, original.secret);
    },
  );

  testWithEvidence(
    _evidence('MALFORMED-YIELDS-NULL'),
    'every malformed escrow decodes to null instead of throwing',
    () {
      final String valid = BackupKeyEscrowCodec.encode(_escrow());

      final Map<String, String> corrupt = <String, String>{
        'empty': '',
        'only the warning': kBackupKeyEscrowWarning,
        'unknown format': valid.replaceAll(
          kBackupKeyEscrowFormat,
          'FORGE-BACKUP-KEY-99',
        ),
        'missing format line': valid
            .split('\n')
            .where((String l) => !l.startsWith('format='))
            .join('\n'),
        'missing archive': valid
            .split('\n')
            .where((String l) => !l.startsWith('archive='))
            .join('\n'),
        'empty archive': valid.replaceAll(
          'archive=forge-20260810.fbc1',
          'archive=',
        ),
        'missing secret': valid
            .split('\n')
            .where((String l) => !l.startsWith('secret='))
            .join('\n'),
        'secret is not base64': valid.replaceAll(
          RegExp(r'secret=.*'),
          'secret=!!!not base64!!!',
        ),
        'secret too short': valid.replaceAll(
          RegExp(r'secret=.*'),
          'secret=${base64Encode(Uint8List(16))}',
        ),
        'secret too long': valid.replaceAll(
          RegExp(r'secret=.*'),
          'secret=${base64Encode(Uint8List(64))}',
        ),
        'unparseable timestamp': valid.replaceAll(
          RegExp(r'created=.*'),
          'created=not-a-date',
        ),
        'binary noise': String.fromCharCodes(<int>[0, 1, 2, 255, 254]),
      };

      for (final MapEntry<String, String> entry in corrupt.entries) {
        expect(
          BackupKeyEscrowCodec.decode(entry.value),
          isNull,
          reason: '${entry.key} must decode to null, never throw or half-parse',
        );
      }
    },
  );

  testWithEvidence(
    _evidence('DISCRIMINATOR-VALID-STILL-DECODES'),
    'the valid escrow still decodes, so the rejection tests prove something',
    () {
      // Without this, a decode() that returned null unconditionally would pass
      // every assertion above.
      expect(
        BackupKeyEscrowCodec.decode(BackupKeyEscrowCodec.encode(_escrow())),
        isNotNull,
      );
    },
  );

  testWithEvidence(
    _evidence('FILE-NAME-PAIRING'),
    'the escrow file name is derived from the archive it opens',
    () {
      expect(
        BackupKeyEscrowCodec.escrowFileNameFor('forge-20260810.fbc1'),
        'forge-20260810.fbc1$kBackupKeyEscrowExtension',
      );
    },
  );

  testWithEvidence(
    _evidence('UNUSABLE-WHEN-WRONG-WIDTH'),
    'an escrow carrying a wrong-width secret reports itself unusable',
    () {
      final BackupKeyEscrow short = BackupKeyEscrow(
        archiveFileName: 'a.fbc1',
        secret: Uint8List(8),
        createdAtUtc: DateTime.utc(2026),
      );

      expect(short.isUsable, isFalse);
      expect(_escrow().isUsable, isTrue);
    },
  );

  testWithEvidence(
    _evidence('CONTAINER-INPUT-ALWAYS-CLEARS-POLICY'),
    'the container input is pure ASCII and always clears the length floor',
    () {
      // The export service counts passphrase "characters" over raw bytes by
      // skipping UTF-8 continuation bytes (0b10xxxxxx). A quarter of random bytes
      // land there, so a raw random secret could — rarely, unreproducibly — count
      // under the 12-character floor and be rejected as weak. This asserts the
      // derived form removes the possibility rather than making it unlikely.
      final Random random = Random(20260810);

      for (int trial = 0; trial < 500; trial++) {
        final Uint8List secret = Uint8List.fromList(
          List<int>.generate(
            kBackupKeySecretLength,
            (_) => random.nextInt(256),
          ),
        );

        final Uint8List input = BackupKeyEscrowCodec.passphraseBytesFor(secret);

        expect(
          input.every((int b) => b > 0 && b < 128),
          isTrue,
          reason: 'trial $trial produced a non-ASCII byte',
        );
        final int counted = input.where((int b) => (b & 0xC0) != 0x80).length;
        expect(
          counted,
          greaterThanOrEqualTo(12),
          reason: 'trial $trial counted $counted characters, under the floor',
        );
      }
    },
  );

  testWithEvidence(
    _evidence('CONTAINER-INPUT-DETERMINISTIC'),
    'the same secret always derives the same container input',
    () {
      // Sealing and opening derive this independently; if it were not stable the
      // archive would seal fine and never open again.
      final Uint8List secret = _escrow().secret;

      expect(
        BackupKeyEscrowCodec.passphraseBytesFor(secret),
        BackupKeyEscrowCodec.passphraseBytesFor(secret),
      );
      expect(
        BackupKeyEscrowCodec.passphraseBytesFor(secret),
        isNot(BackupKeyEscrowCodec.passphraseBytesFor(Uint8List(32))),
      );
    },
  );
}
