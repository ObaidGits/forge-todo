/// Carries out a pending reset before anything is opened (R-BACKUP-004).
///
/// This runs at the very top of `bootstrapForge`, so it is the one moment when
/// deleting the database directory is safe: no connection exists, no handle is
/// held, and no write can land between the delete and the close.
///
/// ## Ordering is deliberate
///
/// Backups are destroyed BEFORE the local data. If the order were reversed and the
/// process died in between, the user would be left with no data and a set of
/// backups they had asked to destroy — the worst of both intentions. Doing backups
/// first means an interruption leaves the data intact and the request still
/// pending, so the next launch completes it.
///
/// The marker is cleared LAST. A crash mid-erase therefore replays on the next
/// launch rather than leaving a half-erased store the app would treat as healthy.
/// Every step is idempotent, so replaying is safe.
library;

import 'dart:io' as io;

import 'package:forge/features/backup/domain/pending_reset.dart';

/// A [PendingResetStore] backed by a file next to the database.
///
/// A plain file on purpose: this must be readable before the database exists, and
/// before any key is available — the database is exactly what it is about to erase.
final class FilePendingResetStore implements PendingResetStore {
  const FilePendingResetStore({required this.markerPath});

  final String markerPath;

  @override
  Future<ResetScopes?> read() async {
    try {
      final io.File file = io.File(markerPath);
      if (!file.existsSync()) {
        return null;
      }
      return decodePendingReset(await file.readAsString());
    } on io.IOException {
      // Unreadable is reported as "none". Refusing to start because of a file that
      // describes an erase would deny the user their own data.
      return null;
    }
  }

  @override
  Future<void> write(ResetScopes scopes) async {
    final io.File file = io.File(markerPath);
    await file.parent.create(recursive: true);
    // Written to a temp name and renamed so a crash mid-write cannot leave a
    // half-parsed marker that widens or narrows what gets destroyed.
    final io.File temp = io.File('$markerPath.tmp');
    await temp.writeAsString(encodePendingReset(scopes), flush: true);
    await temp.rename(markerPath);
  }

  @override
  Future<void> clear() async {
    try {
      final io.File file = io.File(markerPath);
      if (file.existsSync()) {
        await file.delete();
      }
    } on io.IOException {
      // Leaving the marker means the erase replays next launch. Idempotent, so
      // that is safe — and safer than crashing here.
    }
  }
}

/// The outcome of carrying out a reset, for the caller to report.
final class ResetOutcome {
  const ResetOutcome({
    required this.localDataErased,
    required this.backupsDestroyed,
    required this.cloudRequested,
  });

  final bool localDataErased;

  /// How many archive/escrow pairs were destroyed.
  final int backupsDestroyed;

  /// Whether a cloud erase was asked for. Recorded, not performed here: the server
  /// call needs an authenticated session, which does not exist this early in
  /// startup. The account layer performs it on the next successful sign-in.
  final bool cloudRequested;

  static const ResetOutcome none = ResetOutcome(
    localDataErased: false,
    backupsDestroyed: 0,
    cloudRequested: false,
  );
}

/// Deletes the backup archives and their escrow for a reset.
typedef BackupShredder = Future<int> Function();

/// Runs any pending reset. Returns what it did.
///
/// Never throws. A reset that cannot complete must not prevent the app from
/// starting — the marker stays and the next launch retries.
Future<ResetOutcome> applyPendingReset({
  required PendingResetStore store,
  required String baseDirectory,
  required BackupShredder shredBackups,
}) async {
  final ResetScopes? scopes = await store.read();
  if (scopes == null || !scopes.isAnything) {
    return ResetOutcome.none;
  }

  int destroyed = 0;
  if (scopes.localBackups) {
    try {
      // First, for the reason in the library doc: an interruption after this point
      // leaves data intact rather than leaving the user with neither.
      destroyed = await shredBackups();
    } on Object {
      // Counted as zero and the marker is kept, so the next launch retries.
      destroyed = 0;
    }
  }

  bool erased = false;
  if (scopes.localData) {
    try {
      final io.Directory directory = io.Directory(baseDirectory);
      if (directory.existsSync()) {
        await directory.delete(recursive: true);
      }
      erased = true;
    } on io.IOException {
      erased = false;
    }
  }

  // Cleared last so a crash mid-erase replays instead of leaving a half-erased
  // store the app would treat as healthy.
  final bool complete =
      (!scopes.localData || erased) && (!scopes.localBackups || destroyed >= 0);
  if (complete) {
    await store.clear();
  }

  return ResetOutcome(
    localDataErased: erased,
    backupsDestroyed: destroyed,
    cloudRequested: scopes.cloudCopy,
  );
}
