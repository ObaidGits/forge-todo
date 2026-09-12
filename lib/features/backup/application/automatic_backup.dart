/// Automatic, promptless backup: takes an archive nobody had to ask for, and
/// leaves it openable by a fresh install (R-BACKUP-001, R-BACKUP-003).
///
/// A manual export is sealed under the user's passphrase and is the right shape
/// for an archive a person deliberately files away. An automatic backup cannot
/// use one: the person who needs it has just reinstalled, and never chose a
/// passphrase. So each automatic archive is sealed under a fresh random secret
/// which is escrowed beside it — see [BackupKeyEscrow] for the trade this makes
/// and why the secret lives in its own file.
///
/// Everything here is ordering. The pair (archive, escrow) is only useful whole,
/// so both the create path and the delete path are arranged so that an
/// interruption leaves the *safe* half-state rather than the dangerous one:
///
///  * **Creating** writes the archive first and the escrow last. An interruption
///    leaves an archive with no key — unopenable, so the create path deletes it
///    rather than leaving a backup that lies about being restorable.
///  * **Deleting** removes the escrow first and the archive second. An
///    interruption leaves an archive with no key, which is already unreadable by
///    anyone. The reverse order would, on failure, leave a readable archive the
///    user believes they deleted.
///
/// That asymmetry is the whole safety argument: every partial outcome is
/// "unopenable archive", and never "readable archive the user thinks is gone".
library;

import 'dart:math';
import 'dart:typed_data';

import 'package:forge/features/backup/application/backup_export.dart';
import 'package:forge/features/backup/domain/backup_key_escrow.dart';

/// Durable storage for escrow files, alongside the archives they open.
///
/// A port rather than direct file IO: the archive lives in a plain directory on
/// desktop and behind an opaque `content://` handle on Android, so the only thing
/// the application layer can portably assume is "store this record under this
/// archive's name".
abstract interface class BackupKeyEscrowStore {
  /// Persists [escrow], replacing any existing record for the same archive.
  ///
  /// Implementations must write **atomically** (temp file then rename): a
  /// half-written escrow is indistinguishable from a corrupt one, and would
  /// silently downgrade a promptless restore into an unrecoverable archive.
  Future<void> write(BackupKeyEscrow escrow);

  /// Reads the escrow for [archiveFileName], or null when absent or unusable.
  Future<BackupKeyEscrow?> read(String archiveFileName);

  /// Removes the escrow for [archiveFileName]. Absent is success, not an error.
  Future<void> delete(String archiveFileName);

  /// Every usable escrow this store holds, in unspecified order.
  Future<List<BackupKeyEscrow>> listAll();
}

/// Deletes an archive Forge itself wrote.
///
/// Separate from [BackupExportService] because export is deliberately read-only
/// with respect to user data, and because "delete a backup" must remain possible
/// on a platform where the archive is addressed by a handle rather than a path.
abstract interface class BackupArchiveStore {
  /// Removes the archive named [fileName]. Absent is success.
  ///
  /// May throw when the archive exists but cannot be removed; the caller has
  /// already shredded the key by then, so the leftover file is unreadable.
  Future<void> delete(String fileName);
}

/// Source of the per-archive secret. Injectable so a test can pin it.
abstract interface class BackupSecretSource {
  /// Returns [kBackupKeySecretLength] fresh, unpredictable bytes.
  Uint8List next();
}

/// The production secret source.
final class SecureRandomBackupSecretSource implements BackupSecretSource {
  SecureRandomBackupSecretSource({Random? random})
    : _random = random ?? Random.secure();

  final Random _random;

  @override
  Uint8List next() => Uint8List.fromList(
    List<int>.generate(kBackupKeySecretLength, (_) => _random.nextInt(256)),
  );
}

/// Why an automatic backup did not produce a restorable pair.
enum AutomaticBackupFailureReason {
  /// The export itself failed. Nothing was escrowed.
  exportFailed,

  /// The archive was written but its secret could not be escrowed, so the
  /// archive was unopenable and has been removed.
  escrowFailed,
}

/// An automatic backup that did not complete. Carries no path and no secret.
final class AutomaticBackupFailure implements Exception {
  const AutomaticBackupFailure(this.reason);

  final AutomaticBackupFailureReason reason;

  @override
  String toString() => 'AutomaticBackupFailure(${reason.name})';
}

/// A restorable archive plus the secret that opens it.
final class PromptlessRestoreCandidate {
  const PromptlessRestoreCandidate({
    required this.archiveFileName,
    required this.createdAtUtc,
    required this.containerInput,
  });

  final String archiveFileName;
  final DateTime createdAtUtc;

  /// The bytes to hand the container as its passphrase input.
  final Uint8List containerInput;
}

/// Produces and prunes promptless automatic backups.
final class AutomaticBackupService {
  AutomaticBackupService({
    required this.exportService,
    required this.escrowStore,
    required this.archiveStore,
    required this.clock,
    BackupSecretSource? secrets,
    this.retainCount = 3,
  }) : _secrets = secrets ?? SecureRandomBackupSecretSource(),
       assert(retainCount >= 1, 'retaining zero backups is not a backup');

  final BackupExportService exportService;
  final BackupKeyEscrowStore escrowStore;
  final BackupArchiveStore archiveStore;
  final DateTime Function() clock;
  final BackupSecretSource _secrets;

  /// How many automatic pairs to keep. Older ones are pruned after a success.
  ///
  /// More than one because the newest backup can be the one that captured a
  /// mistake — a bad import, an accidental bulk delete — and a single rolling
  /// slot would already have overwritten the good state by the time the user
  /// noticed.
  final int retainCount;

  /// Takes one automatic backup and escrows its secret.
  ///
  /// Throws [AutomaticBackupFailure] rather than returning a partial result: a
  /// caller that ignored a half-failure would go on to report a backup that
  /// cannot be restored.
  Future<BackupExportSummary> backupNow() async {
    final Uint8List secret = _secrets.next();
    final Uint8List containerInput = BackupKeyEscrowCodec.passphraseBytesFor(
      secret,
    );

    final BackupExportSummary summary;
    try {
      summary = await exportService.exportNow(passphrase: containerInput);
    } on BackupExportFailure {
      throw const AutomaticBackupFailure(
        AutomaticBackupFailureReason.exportFailed,
      );
    }

    try {
      await escrowStore.write(
        BackupKeyEscrow(
          archiveFileName: summary.fileName,
          secret: secret,
          createdAtUtc: clock().toUtc(),
        ),
      );
    } on Object {
      // The archive exists and nothing can open it. Leaving it would put an
      // entry in the Recovery Center that fails at restore time, which is worse
      // than having no backup: it is a backup the user believes in.
      await _deleteQuietly(summary.fileName);
      throw const AutomaticBackupFailure(
        AutomaticBackupFailureReason.escrowFailed,
      );
    }

    await _pruneOlderThanRetained();
    return summary;
  }

  /// The newest archive a fresh install can open without asking anything, or
  /// null when there is none.
  Future<PromptlessRestoreCandidate?> findRestoreCandidate() async {
    final List<BackupKeyEscrow> escrows = await escrowStore.listAll();
    final List<BackupKeyEscrow> usable = escrows
        .where((BackupKeyEscrow e) => e.isUsable)
        .toList(growable: false);
    if (usable.isEmpty) {
      return null;
    }

    BackupKeyEscrow newest = usable.first;
    for (final BackupKeyEscrow candidate in usable.skip(1)) {
      if (candidate.createdAtUtc.isAfter(newest.createdAtUtc)) {
        newest = candidate;
      }
    }

    return PromptlessRestoreCandidate(
      archiveFileName: newest.archiveFileName,
      createdAtUtc: newest.createdAtUtc,
      containerInput: BackupKeyEscrowCodec.passphraseBytesFor(newest.secret),
    );
  }

  /// When the newest surviving automatic backup was taken, or null when there is
  /// none.
  ///
  /// This is the durable "last successful backup" record, and it deliberately has
  /// no storage of its own. A separate timestamp — a settings row, a marker file —
  /// would be a second source of truth that can disagree with reality: it would
  /// survive a user deleting every archive, and the scheduler would then decline
  /// to back up because it believed it had recently succeeded. Reading the
  /// archives themselves cannot drift from them.
  Future<DateTime?> lastSuccessfulBackupAt() async {
    final PromptlessRestoreCandidate? newest = await findRestoreCandidate();
    return newest?.createdAtUtc;
  }

  /// Permanently destroys one backup: shreds the key, then removes the archive.
  ///
  /// Key-first is what makes this honest on a platform where the archive may have
  /// been copied somewhere Forge cannot reach — a cloud-synced folder, a memory
  /// card, a copy the user moved by hand. Those copies cannot be deleted, but
  /// without the 32-byte secret none of them can be opened either. A surface may
  /// therefore say the backup can no longer be opened; it must not claim every
  /// copy of the file is gone.
  Future<void> deleteBackup(String archiveFileName) async {
    await escrowStore.delete(archiveFileName);
    await archiveStore.delete(archiveFileName);
  }

  /// The backups currently held, newest first.
  ///
  /// Reads the escrow rather than the archive directory: an archive with no escrow
  /// cannot be opened, so listing it would offer the user a recovery that does not
  /// exist. The escrow is therefore the authoritative record of what is restorable.
  ///
  /// Returns an empty list rather than throwing when the store is unreadable. A
  /// surface that cannot count backups must present "none" — claiming an unknown
  /// number of backups exist would be worse than saying there are none.
  Future<List<BackupKeyEscrow>> listBackups() async {
    try {
      final List<BackupKeyEscrow> held = await escrowStore.listAll();
      return held.toList()..sort(
        (BackupKeyEscrow a, BackupKeyEscrow b) =>
            b.createdAtUtc.compareTo(a.createdAtUtc),
      );
    } on Object {
      return const <BackupKeyEscrow>[];
    }
  }

  /// Destroys every automatic backup. Returns how many pairs were removed.
  Future<int> deleteAllBackups() async {
    final List<BackupKeyEscrow> escrows = await escrowStore.listAll();
    for (final BackupKeyEscrow escrow in escrows) {
      await deleteBackup(escrow.archiveFileName);
    }
    return escrows.length;
  }

  /// Removes the oldest pairs beyond [retainCount].
  ///
  /// Pruning runs only after a successful backup, so a run of failures can never
  /// erode the archives already held.
  Future<void> _pruneOlderThanRetained() async {
    final List<BackupKeyEscrow> escrows = await escrowStore.listAll();
    if (escrows.length <= retainCount) {
      return;
    }
    final List<BackupKeyEscrow> byNewestFirst = escrows.toList()
      ..sort(
        (BackupKeyEscrow a, BackupKeyEscrow b) =>
            b.createdAtUtc.compareTo(a.createdAtUtc),
      );
    for (final BackupKeyEscrow stale in byNewestFirst.skip(retainCount)) {
      await deleteBackup(stale.archiveFileName);
    }
  }

  Future<void> _deleteQuietly(String fileName) async {
    try {
      await archiveStore.delete(fileName);
    } on Object {
      // Already reporting escrowFailed; a failed cleanup must not replace that
      // with a less specific error. The archive left behind has no key.
    }
  }
}
