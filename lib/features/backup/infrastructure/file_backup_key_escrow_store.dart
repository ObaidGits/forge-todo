/// File-backed [BackupKeyEscrowStore] for platforms where the backup directory is
/// a real, user-reachable folder — Linux, Windows, macOS (R-BACKUP-001,
/// R-BACKUP-003).
///
/// The escrow sits in the same directory as the archive it opens, so the pair
/// moves together when a user copies the folder, and so a person browsing the
/// folder can see that the two belong together.
///
/// Writes go through a temp file and a rename. That is not defensive habit: a
/// half-written escrow is indistinguishable from a corrupt one, and the archive it
/// belongs to is unopenable without it. Interrupting an atomic write leaves either
/// the previous escrow or none — never a truncated secret that turns a good backup
/// into a lost one.
///
/// Reads are total. A directory full of unrelated files, a `.forgekey` that is
/// actually a JPEG, a file the process cannot read — each is skipped rather than
/// raised, because this store is consulted on the first frame after a reinstall
/// and an exception there would mean the app cannot start.
library;

import 'dart:io';

import 'package:forge/core/security/redacting_log.dart';
import 'package:forge/features/backup/application/automatic_backup.dart';
import 'package:forge/features/backup/domain/backup_key_escrow.dart';

/// Persists escrow records as text files beside their archives.
final class FileBackupKeyEscrowStore implements BackupKeyEscrowStore {
  FileBackupKeyEscrowStore({required this.directory, this.logger});

  /// The directory holding both archives and their escrow files.
  final Directory directory;

  final StructuredLogger? logger;

  static const String _component = 'backup.escrow_store';

  /// Suffix of the temp file used for the atomic write.
  ///
  /// Deliberately *not* [kBackupKeyEscrowExtension] plus something — a leftover
  /// temp must never match the scan pattern, or a crashed write would be listed
  /// as a real escrow.
  static const String _tempSuffix = '.writing';

  @override
  Future<void> write(BackupKeyEscrow escrow) async {
    await directory.create(recursive: true);
    final String fileName = BackupKeyEscrowCodec.escrowFileNameFor(
      escrow.archiveFileName,
    );
    final File target = File(
      '${directory.path}${Platform.pathSeparator}$fileName',
    );
    final File temp = File('${target.path}$_tempSuffix');

    // Flush before rename: a rename is atomic with respect to the directory
    // entry, not with respect to the file's contents reaching disk.
    final RandomAccessFile handle = await temp.open(mode: FileMode.writeOnly);
    try {
      await handle.writeString(BackupKeyEscrowCodec.encode(escrow));
      await handle.flush();
    } finally {
      await handle.close();
    }
    await temp.rename(target.path);

    // No path, no secret, no archive name in the record: the archive name is
    // user-chosen text and therefore content.
    _log(LogLevel.info, 'escrow_written');
  }

  @override
  Future<BackupKeyEscrow?> read(String archiveFileName) async {
    final File file = File(
      '${directory.path}${Platform.pathSeparator}'
      '${BackupKeyEscrowCodec.escrowFileNameFor(archiveFileName)}',
    );
    return _decodeQuietly(file);
  }

  @override
  Future<void> delete(String archiveFileName) async {
    final File file = File(
      '${directory.path}${Platform.pathSeparator}'
      '${BackupKeyEscrowCodec.escrowFileNameFor(archiveFileName)}',
    );
    try {
      if (file.existsSync()) {
        await file.delete();
      }
    } on FileSystemException {
      // Absent is success; a real permission failure is reported by the caller's
      // subsequent archive delete, which is the operation the user asked for.
      _log(LogLevel.warning, 'escrow_delete_failed');
    }
  }

  @override
  Future<List<BackupKeyEscrow>> listAll() async {
    if (!directory.existsSync()) {
      return const <BackupKeyEscrow>[];
    }

    final List<BackupKeyEscrow> found = <BackupKeyEscrow>[];
    final List<FileSystemEntity> entries;
    try {
      entries = directory.listSync(followLinks: false);
    } on FileSystemException {
      _log(LogLevel.warning, 'escrow_scan_failed');
      return const <BackupKeyEscrow>[];
    }

    for (final FileSystemEntity entry in entries) {
      if (entry is! File || !entry.path.endsWith(kBackupKeyEscrowExtension)) {
        continue;
      }
      final BackupKeyEscrow? escrow = await _decodeQuietly(entry);
      if (escrow != null && escrow.isUsable) {
        found.add(escrow);
      }
    }
    return found;
  }

  void _log(LogLevel level, String eventCode) {
    logger?.log(level: level, component: _component, eventCode: eventCode);
  }

  /// Reads and decodes [file], or null for anything that is not a usable escrow.
  Future<BackupKeyEscrow?> _decodeQuietly(File file) async {
    try {
      if (!file.existsSync()) {
        return null;
      }
      // An escrow is a handful of lines. A cap keeps a mis-named multi-gigabyte
      // file from being pulled into memory during first-run discovery.
      if (await file.length() > 8192) {
        return null;
      }
      return BackupKeyEscrowCodec.decode(await file.readAsString());
    } on FileSystemException {
      return null;
    } on FormatException {
      // Not UTF-8 — something else wearing the extension.
      return null;
    }
  }
}

/// File-backed [BackupArchiveStore] over the same directory.
final class FileBackupArchiveStore implements BackupArchiveStore {
  const FileBackupArchiveStore({required this.directory});

  final Directory directory;

  @override
  Future<void> delete(String fileName) async {
    final File file = File(
      '${directory.path}${Platform.pathSeparator}$fileName',
    );
    if (!file.existsSync()) {
      return;
    }
    // Deliberately NOT swallowed. The caller has already shredded the key, so a
    // surface that reported success here would be claiming the file is gone when
    // it is not — the key being destroyed is what makes that survivable, not
    // something to hide.
    await file.delete();
  }
}
