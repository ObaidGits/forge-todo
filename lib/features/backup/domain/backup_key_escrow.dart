/// The escrowed archive secret that makes a restore promptless (R-BACKUP-001,
/// R-BACKUP-003).
///
/// ## What this is, and the trade it makes
///
/// An FBC1 archive is sealed under a key derived from a caller-supplied secret.
/// A *manual* export uses the passphrase the user typed, and nothing but that
/// passphrase can ever open it. That is the right shape for an archive a person
/// deliberately files away, and the wrong shape for an **automatic** backup whose
/// entire purpose is to be there after a reinstall — because the device key is
/// destroyed by uninstall, and a person who has just reinstalled is exactly the
/// person least likely to remember a passphrase they never chose.
///
/// So an automatic backup is sealed under a **random 32-byte secret**, and that
/// secret is written beside the archive in an escrow file. A fresh install reads
/// the escrow, opens the archive, and restores with no prompt at all.
///
/// **The archive is therefore only as private as the folder holding both files.**
/// Anyone who can read the pair can read the backup. This is a deliberate,
/// user-accepted trade in favour of a restore that always works, and it must be
/// stated on screen wherever a backup is configured — never implied.
///
/// Two things bound the damage, and both are why the secret lives in its own file
/// rather than inside the archive:
///
///  * **Deleting the escrow is a permanent delete.** 32 random bytes are not
///    guessable, so discarding them destroys the archive's contents without
///    having to overwrite it — the cheapest possible "delete my backup for good",
///    and it still works when the archive itself sits somewhere the app cannot
///    reach (a cloud-synced folder, a memory card, a copy the user moved).
///  * **Where the secret lives can change without changing the archive.** Moving
///    escrow into an OS store that outlives the app (Android Block Store, iOS
///    Keychain, libsecret/DPAPI) is a change of *storage*, not of format: the same
///    archives keep opening. Nothing here forecloses that upgrade.
///
/// ## Why the file is text, and starts with a warning
///
/// A binary blob beside a backup invites someone to assume it is unimportant and
/// delete it, or to assume it is harmless and copy it somewhere public. The
/// escrow is therefore human-readable and its first line says, in plain words,
/// that it opens the backup. A person who reads the file learns the truth about
/// it; a person who deletes it learns the consequence from the same line.
///
/// Decoding is **total** — it never throws, and any malformed input yields null.
/// A corrupt escrow means "ask the user instead", which is a recoverable state; a
/// thrown exception on the first-run path would mean the app cannot start.
library;

import 'dart:convert';
import 'dart:typed_data';

/// The escrow file's format tag. Bumped only for an incompatible change, so an
/// older build refuses a newer escrow instead of misreading it.
const String kBackupKeyEscrowFormat = 'FORGE-BACKUP-KEY-1';

/// Extension of the escrow file that sits beside `<name>.fbc1`.
///
/// A distinct extension rather than a dotfile: the pairing must be obvious in a
/// file manager, because the user is the one who chooses where these land and who
/// may move or delete them.
const String kBackupKeyEscrowExtension = '.forgekey';

/// The line the file opens with. Not a comment for programmers — the one chance
/// to tell whoever opens this file what it actually does.
const String kBackupKeyEscrowWarning =
    '# This file opens the Forge backup next to it. Anyone who has both can '
    'read your data. Delete this file and that backup can never be opened '
    'again.';

/// Secret length in bytes. 256 bits: far beyond guessing, and the exact width the
/// container already treats as a key-sized input.
const int kBackupKeySecretLength = 32;

/// The escrowed secret for one archive, plus the pairing metadata that lets a
/// restore refuse a mismatched file rather than fail deep inside decryption.
final class BackupKeyEscrow {
  const BackupKeyEscrow({
    required this.archiveFileName,
    required this.secret,
    required this.createdAtUtc,
  });

  /// The archive this secret opens, as a bare file name — never a path.
  ///
  /// A path would break the moment the user moved the pair, and on Android the
  /// archive is addressed by an opaque `content://` handle that is not a path at
  /// all. Recording only the name lets a restore confirm it is holding the right
  /// escrow wherever the two files ended up.
  final String archiveFileName;

  /// The random bytes the archive was sealed under.
  final Uint8List secret;

  /// When the pair was written, for choosing the newest of several backups.
  final DateTime createdAtUtc;

  /// True when this escrow is structurally usable.
  bool get isUsable =>
      archiveFileName.isNotEmpty && secret.length == kBackupKeySecretLength;
}

/// Encodes and decodes [BackupKeyEscrow]. Decoding is total.
abstract final class BackupKeyEscrowCodec {
  static const String _formatField = 'format';
  static const String _archiveField = 'archive';
  static const String _secretField = 'secret';
  static const String _createdField = 'created';

  /// Renders [escrow] as the text written beside the archive.
  ///
  /// Field-per-line rather than JSON so the warning can be the literal first
  /// line, and so a human can see at a glance which archive it belongs to.
  static String encode(BackupKeyEscrow escrow) {
    final StringBuffer out = StringBuffer()
      ..writeln(kBackupKeyEscrowWarning)
      ..writeln('$_formatField=$kBackupKeyEscrowFormat')
      ..writeln('$_archiveField=${escrow.archiveFileName}')
      ..writeln('$_secretField=${base64Encode(escrow.secret)}')
      ..writeln(
        '$_createdField=${escrow.createdAtUtc.toUtc().toIso8601String()}',
      );
    return out.toString();
  }

  /// Parses [text], or returns null when it is not a usable escrow.
  ///
  /// Null covers every failure — wrong format tag, missing field, malformed
  /// base64, wrong secret length, unparseable timestamp — because the caller's
  /// response to all of them is identical: fall back to asking the user. There is
  /// nothing a caller could do differently if the reasons were distinguished, and
  /// reporting *which* field of a key file was malformed is a detail no surface
  /// should print.
  static BackupKeyEscrow? decode(String text) {
    final Map<String, String> fields = <String, String>{};
    for (final String rawLine in const LineSplitter().convert(text)) {
      final String line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) {
        continue;
      }
      final int split = line.indexOf('=');
      if (split <= 0) {
        continue;
      }
      final String key = line.substring(0, split).trim();
      // The value keeps its interior characters: base64 contains '=' padding, so
      // splitting on every '=' would truncate the secret.
      fields[key] = line.substring(split + 1).trim();
    }

    if (fields[_formatField] != kBackupKeyEscrowFormat) {
      return null;
    }
    final String? archive = fields[_archiveField];
    final String? encodedSecret = fields[_secretField];
    final String? created = fields[_createdField];
    if (archive == null || archive.isEmpty) {
      return null;
    }
    if (encodedSecret == null || created == null) {
      return null;
    }

    final Uint8List secret;
    try {
      secret = base64Decode(encodedSecret);
    } on FormatException {
      return null;
    }
    if (secret.length != kBackupKeySecretLength) {
      return null;
    }

    final DateTime? createdAt = DateTime.tryParse(created);
    if (createdAt == null) {
      return null;
    }

    return BackupKeyEscrow(
      archiveFileName: archive,
      secret: secret,
      createdAtUtc: createdAt.toUtc(),
    );
  }

  /// The escrow file name for [archiveFileName].
  static String escrowFileNameFor(String archiveFileName) =>
      '$archiveFileName$kBackupKeyEscrowExtension';

  /// The bytes handed to the container as its passphrase input for [secret].
  ///
  /// ASCII base64 rather than the raw 32 bytes, and not for tidiness: the export
  /// service applies the passphrase-length policy to raw bytes and counts
  /// "characters" by skipping UTF-8 continuation bytes (`10xxxxxx`). A quarter of
  /// uniformly random bytes fall in that range, so a random 32-byte secret counts
  /// about 24 characters *on average* — but it is a random variable, and a draw
  /// that happened to contain 21 or more continuation bytes would be rejected as
  /// a weak passphrase. That failure would be rare, non-reproducible, and
  /// impossible for a user to act on, which is the worst combination a bug can
  /// have.
  ///
  /// Base64 is pure ASCII, so 32 bytes always present as exactly 44 counted
  /// characters. The derivation is deterministic, so sealing and opening always
  /// agree.
  static Uint8List passphraseBytesFor(Uint8List secret) =>
      Uint8List.fromList(ascii.encode(base64Encode(secret)));
}
