/// Application-layer contract for user-initiated backup export
/// (`R-BACKUP-001`).
///
/// Until now the app could *restore* an FBC1 archive but gave the user no way to
/// *create* one: `PointInTimeExporter` existed and was constructed at the
/// composition root, but nothing in presentation consumed it, so the Recovery
/// Center listed recovery points that could never come into existence. This port
/// closes that gap.
///
/// The exported archive is the one copy of a user's data that leaves the
/// encrypted store's protection. Its only defence is the passphrase the user
/// types, which is why [BackupPassphrasePolicy] lives here as a pure, testable
/// rule rather than as a validator buried in a text field.
///
/// These types are pure (no database, filesystem, or Flutter) so the surface can
/// be widget-tested with fakes.
library;

/// Why a passphrase was rejected before any export work began.
///
/// Rejection happens in the application layer, not in the crypto: producing an
/// archive and *then* discovering the passphrase was weak would have already
/// written the file.
enum BackupPassphraseIssue {
  /// Nothing was entered.
  empty,

  /// Shorter than [BackupPassphrasePolicy.minimumLength].
  tooShort,

  /// The confirmation field does not match.
  mismatch,
}

/// The passphrase rule applied before an export runs.
///
/// A single length floor, deliberately. Composition rules (a digit, a symbol,
/// mixed case) push people toward `Passw0rd!` — short, predictable, and worse
/// than a long passphrase — so length is the requirement that actually buys
/// resistance here. Nothing is silently normalised: the bytes the user typed are
/// the bytes that derive the key.
abstract final class BackupPassphrasePolicy {
  /// Minimum accepted passphrase length in characters.
  ///
  /// The archive is offline and attackable at the attacker's own pace, bounded
  /// only by the container's Argon2id cost. Twelve characters is the floor at
  /// which that cost is doing meaningful work.
  static const int minimumLength = 12;

  /// Validates [passphrase] against [confirmation], or null when acceptable.
  ///
  /// Order matters: emptiness and length are reported before a mismatch, so a
  /// user who typed a too-short passphrase twice is told the real problem rather
  /// than being sent to fix a mismatch that does not exist.
  static BackupPassphraseIssue? validate(
    String passphrase, {
    String? confirmation,
  }) {
    if (passphrase.isEmpty) {
      return BackupPassphraseIssue.empty;
    }
    if (passphrase.characters < minimumLength) {
      return BackupPassphraseIssue.tooShort;
    }
    if (confirmation != null && confirmation != passphrase) {
      return BackupPassphraseIssue.mismatch;
    }
    return null;
  }
}

extension on String {
  /// Length in user-perceived characters rather than UTF-16 code units, so a
  /// passphrase of emoji or non-BMP script is not credited double.
  int get characters => runes.length;
}

/// What an export produced. Carries only non-secret display metadata — never the
/// archive bytes and never the passphrase.
final class BackupExportSummary {
  const BackupExportSummary({
    required this.fileName,
    required this.sizeBytes,
    required this.commitSeq,
    required this.createdAtUtcMicros,
  });

  /// The archive's file name, which is also its Recovery Center id.
  final String fileName;

  final int sizeBytes;

  /// The single local commit sequence the snapshot was taken at.
  final int commitSeq;

  final int createdAtUtcMicros;

  @override
  bool operator ==(Object other) =>
      other is BackupExportSummary &&
      other.fileName == fileName &&
      other.sizeBytes == sizeBytes &&
      other.commitSeq == commitSeq &&
      other.createdAtUtcMicros == createdAtUtcMicros;

  @override
  int get hashCode =>
      Object.hash(fileName, sizeBytes, commitSeq, createdAtUtcMicros);
}

/// Why an export could not complete. Every reason is redaction-safe: none of
/// them carries a path, a passphrase, or any user content.
enum BackupExportFailureReason {
  /// The passphrase failed [BackupPassphrasePolicy]. Nothing was written.
  weakPassphrase,

  /// No provisioned store was found to snapshot.
  noActiveGeneration,

  /// The snapshot itself could not be produced or sealed.
  snapshotFailed,

  /// The archive was produced but could not be written durably. The partial file
  /// is removed so a truncated archive is never offered as a recovery point.
  writeFailed,
}

/// Raised when an export cannot produce a trustworthy archive.
final class BackupExportFailure implements Exception {
  const BackupExportFailure(this.reason, {this.issue});

  final BackupExportFailureReason reason;

  /// The specific passphrase problem when [reason] is
  /// [BackupExportFailureReason.weakPassphrase].
  final BackupPassphraseIssue? issue;

  @override
  String toString() =>
      'BackupExportFailure(${reason.name}${issue == null ? '' : ': ${issue!.name}'})';
}

/// Creates an encrypted, restorable point-in-time backup of the live store.
///
/// Implementations are **read-only with respect to user data**: they snapshot the
/// live generation and never modify it. The produced archive lands where the
/// Recovery Center already scans, so export and restore are two ends of one
/// mechanism rather than two features.
abstract interface class BackupExportService {
  /// Exports the live store, sealed with [passphrase].
  ///
  /// The caller owns [passphrase] and should zero it afterwards; implementations
  /// must not retain it beyond the call.
  ///
  /// Throws [BackupExportFailure]. A failure never leaves a partial archive
  /// behind, because a truncated file that looks like a recovery point is worse
  /// than no recovery point at all.
  Future<BackupExportSummary> exportNow({required List<int> passphrase});

  /// The bytes of a previously exported archive named [fileName], or null when it
  /// is no longer present.
  ///
  /// Exists so an archive can be copied into storage the user chooses. Everything
  /// the app writes under its own directories is deleted when the package is
  /// uninstalled, so a backup that never leaves app storage cannot survive the one
  /// event it exists for. The bytes are already sealed, so handing them out does
  /// not widen exposure.
  Future<List<int>?> archiveBytes(String fileName);
}
