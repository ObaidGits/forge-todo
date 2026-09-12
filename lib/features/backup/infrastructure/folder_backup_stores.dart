/// Automatic-backup storage inside a user-granted folder (R-BACKUP-003).
///
/// The Linux/Windows stores write to a real path. Android cannot: everything under
/// the app's own directories is deleted on uninstall, which is exactly when a backup
/// matters. These stores put the same two files — the archive and its key escrow —
/// inside the folder the user granted once, so they outlive the app.
///
/// ## Same shape, different addressing
///
/// A granted folder is addressed by document NAME, not by path. There is no
/// `File`, no temp-file-then-rename, and no directory handle. So the atomicity the
/// escrow contract demands is provided differently: the platform side deletes any
/// existing document of that name and creates a fresh one, and a torn create leaves
/// no document rather than a half-written one. A reader therefore sees either the
/// previous escrow or the new one, never a mixture.
///
/// ## A lost grant is not a corrupt backup
///
/// Every read path treats "the folder is gone" as **absent**, not as failure. The
/// user revoking access must not make the app report its backups as damaged — they
/// are intact and unreadable only until the folder is granted again. Write paths
/// propagate the loss, because a caller that cannot write needs to know.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:forge/features/backup/application/automatic_backup.dart';
import 'package:forge/features/backup/domain/backup_folder_grant.dart';
import 'package:forge/features/backup/domain/backup_key_escrow.dart';

/// The suffix identifying an escrow document inside the granted folder.
const String kFolderEscrowSuffix = '.forgekey';

/// A [BackupKeyEscrowStore] holding its records in a granted folder.
final class FolderBackupKeyEscrowStore implements BackupKeyEscrowStore {
  const FolderBackupKeyEscrowStore({required this.folder});

  final BackupFolderGrant folder;

  String _escrowName(String archiveFileName) =>
      '$archiveFileName$kFolderEscrowSuffix';

  @override
  Future<void> write(BackupKeyEscrow escrow) async {
    // Replacing rather than appending: the platform side deletes the existing
    // document first, so a name never gains a "(1)" suffix that would orphan the
    // key from its archive.
    await folder.write(
      _escrowName(escrow.archiveFileName),
      Uint8List.fromList(utf8.encode(BackupKeyEscrowCodec.encode(escrow))),
    );
  }

  @override
  Future<BackupKeyEscrow?> read(String archiveFileName) async {
    try {
      final Uint8List? bytes = await folder.read(_escrowName(archiveFileName));
      if (bytes == null) {
        return null;
      }
      // Unusable decodes to null rather than throwing: a corrupt escrow means "no
      // promptless restore for this archive", which the caller already handles.
      return BackupKeyEscrowCodec.decode(
        utf8.decode(bytes, allowMalformed: true),
      );
    } on BackupFolderUnavailable {
      // The grant was withdrawn. Absent, not damaged.
      return null;
    } on FormatException {
      return null;
    }
  }

  @override
  Future<void> delete(String archiveFileName) async {
    try {
      await folder.delete(_escrowName(archiveFileName));
    } on BackupFolderUnavailable {
      // Nothing reachable to delete. The caller's intent — that this key stop
      // being usable — is satisfied for as long as the folder stays ungranted, and
      // a re-grant replays the delete.
    }
  }

  @override
  Future<List<BackupKeyEscrow>> listAll() async {
    final List<String> names;
    try {
      names = await folder.list();
    } on BackupFolderUnavailable {
      return const <BackupKeyEscrow>[];
    }
    final List<BackupKeyEscrow> found = <BackupKeyEscrow>[];
    for (final String name in names) {
      if (!name.endsWith(kFolderEscrowSuffix)) {
        continue;
      }
      final String archive = name.substring(
        0,
        name.length - kFolderEscrowSuffix.length,
      );
      final BackupKeyEscrow? escrow = await read(archive);
      if (escrow != null) {
        found.add(escrow);
      }
    }
    return found;
  }
}

/// A [BackupArchiveStore] deleting archives from a granted folder.
final class FolderBackupArchiveStore implements BackupArchiveStore {
  const FolderBackupArchiveStore({required this.folder});

  final BackupFolderGrant folder;

  @override
  Future<void> delete(String fileName) async {
    try {
      await folder.delete(fileName);
    } on BackupFolderUnavailable {
      // The archive is unreachable, and its key has already been shredded by the
      // caller, so the file left behind cannot be opened. Reporting a failure here
      // would only make the caller retry something that cannot succeed.
    }
  }
}
