import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/backup/application/backup_export.dart';

/// Unit coverage for the passphrase rule applied before a backup is exported
/// (`R-BACKUP-001`).
///
/// This rule matters more than most validation: the exported archive is the one
/// copy of a user's data that leaves the encrypted store's protection, and the
/// passphrase is its only defence. It is also unrecoverable — nothing else can
/// open the archive — so the rule has to be enforced before the file exists, not
/// after.
void main() {
  group('acceptance', () {
    test('accepts a passphrase at exactly the minimum length', () {
      final String atFloor = 'a' * BackupPassphrasePolicy.minimumLength;
      expect(BackupPassphrasePolicy.validate(atFloor), isNull);
    });

    test('accepts a long passphrase', () {
      expect(
        BackupPassphrasePolicy.validate('correct horse battery staple'),
        isNull,
      );
    });

    test('accepts a matching confirmation', () {
      expect(
        BackupPassphrasePolicy.validate(
          'correct horse battery staple',
          confirmation: 'correct horse battery staple',
        ),
        isNull,
      );
    });

    test('does not require composition rules', () {
      // A long all-lowercase phrase is accepted on purpose. Requiring a digit
      // and a symbol pushes people toward short predictable strings, which is
      // the opposite of what protects an offline archive.
      expect(BackupPassphrasePolicy.validate('my quiet garden gate'), isNull);
    });

    test('does not trim, so surrounding spaces count and are preserved', () {
      // The bytes the user typed derive the key. Silently trimming would make
      // the archive openable by a passphrase the user never chose.
      final String padded = '  ${'a' * 10}  ';
      expect(padded.length, greaterThanOrEqualTo(14));
      expect(BackupPassphrasePolicy.validate(padded), isNull);
    });
  });

  group('rejection', () {
    test('rejects an empty passphrase', () {
      expect(BackupPassphrasePolicy.validate(''), BackupPassphraseIssue.empty);
    });

    test('rejects one character below the minimum', () {
      final String belowFloor =
          'a' * (BackupPassphrasePolicy.minimumLength - 1);
      expect(
        BackupPassphrasePolicy.validate(belowFloor),
        BackupPassphraseIssue.tooShort,
      );
    });

    test('rejects a mismatched confirmation', () {
      expect(
        BackupPassphrasePolicy.validate(
          'correct horse battery staple',
          confirmation: 'correct horse battery stapler',
        ),
        BackupPassphraseIssue.mismatch,
      );
    });

    test('reports the length problem before the mismatch', () {
      // A user who typed a short passphrase twice, with a typo, should be told
      // the real problem rather than being sent to fix a mismatch that would
      // still leave the passphrase too short.
      expect(
        BackupPassphrasePolicy.validate('short', confirmation: 'shorter'),
        BackupPassphraseIssue.tooShort,
      );
    });

    test(
      'treats a confirmation differing only by whitespace as a mismatch',
      () {
        final String base = 'a' * BackupPassphrasePolicy.minimumLength;
        expect(
          BackupPassphrasePolicy.validate(base, confirmation: '$base '),
          BackupPassphraseIssue.mismatch,
        );
      },
    );
  });

  group('length is counted in characters, not code units', () {
    test('a non-BMP passphrase is not credited double', () {
      // Each emoji is two UTF-16 code units. Counting code units would accept
      // six emoji as twelve characters, which is far weaker than the floor
      // intends.
      final String sixEmoji = '😀' * 6;
      expect(sixEmoji.length, 12, reason: 'code units, for contrast');
      expect(
        BackupPassphrasePolicy.validate(sixEmoji),
        BackupPassphraseIssue.tooShort,
      );
    });

    test('twelve non-BMP characters are accepted', () {
      expect(BackupPassphrasePolicy.validate('😀' * 12), isNull);
    });

    test('a twelve-character Devanagari passphrase is accepted', () {
      const String phrase = 'मेराबैकअपपासफ';
      expect(
        phrase.runes.length,
        greaterThanOrEqualTo(BackupPassphrasePolicy.minimumLength),
      );
      expect(BackupPassphrasePolicy.validate(phrase), isNull);
    });
  });

  group('the floor itself', () {
    test('is at least 12 characters', () {
      // Guards the constant against being lowered without a deliberate decision:
      // the archive is attackable offline at the attacker's own pace.
      expect(BackupPassphrasePolicy.minimumLength, greaterThanOrEqualTo(12));
    });
  });
}
