/// The concrete [BackupExportService] over the existing [PointInTimeExporter]
/// (`R-BACKUP-001`, `R-BACKUP-003`).
///
/// This is orchestration, not a second backup engine. It resolves the live
/// generation, hands it to the exporter that already produces authenticated FBC1
/// archives, and writes the result where the Recovery Center already scans — so
/// an exported backup is restorable through machinery that is already tested,
/// rather than through a parallel path.
library;

import 'dart:io';

import 'package:forge/app/infrastructure/database/active_generation_pointer.dart';
import 'package:forge/app/infrastructure/database/database_runtime.dart';
import 'package:forge/core/security/redacting_log.dart';
import 'package:forge/features/backup/application/backup_export.dart';
import 'package:forge/features/backup/infrastructure/fbc1_container.dart';
import 'package:forge/features/backup/infrastructure/point_in_time_export.dart';

/// Writes user-initiated FBC1 backups into the Recovery Center's user-backup
/// directory.
final class FileSystemBackupExportService implements BackupExportService {
  FileSystemBackupExportService({
    required this.exporter,
    required this.paths,
    required this.pointer,
    required this.destinationDirectory,
    this.kdf = const Fbc1KdfParameters(),
    this.logger,
  });

  final PointInTimeExporter exporter;

  /// Runtime layout, used to turn the active generation's directory *name* into
  /// an absolute path.
  final DatabaseRuntimePaths paths;

  /// The active-generation pointer. Read at export time rather than captured at
  /// construction, so an export after a restore or migration snapshots the
  /// generation that is live *now*.
  final ActiveGenerationPointer pointer;

  /// Where archives are written. Must be the directory the Recovery Center scans
  /// for [RecoverySource.userBackup], or exports would be invisible to restore.
  final Directory destinationDirectory;

  /// Argon2id cost sealed into the archive header.
  ///
  /// Defaults to the production parameters. Injectable because the production
  /// cost is deliberately expensive — that cost is the archive's whole defence
  /// once it leaves the device — and a test suite that paid it on every case
  /// would be unusable. Only tests lower it.
  final Fbc1KdfParameters kdf;

  final StructuredLogger? logger;

  static const String _component = 'backup.export_service';

  /// The extension the Recovery Center recognises. An archive written with any
  /// other suffix is silently unlistable, so this is not a cosmetic choice.
  static const String archiveExtension = '.fbc1';

  @override
  Future<BackupExportSummary> exportNow({required List<int> passphrase}) async {
    final BackupPassphraseIssue? issue = _validate(passphrase);
    if (issue != null) {
      // Rejected before any work: no snapshot is taken and no file is created.
      throw BackupExportFailure(
        BackupExportFailureReason.weakPassphrase,
        issue: issue,
      );
    }

    final String generationDirectory = await _resolveGenerationDirectory();

    final BackupExportResult result;
    try {
      result = await exporter.export(
        generationDirectory: generationDirectory,
        passphrase: passphrase,
        kdf: kdf,
      );
    } on BackupExportException {
      _log(LogLevel.warning, 'snapshot_failed');
      throw const BackupExportFailure(BackupExportFailureReason.snapshotFailed);
    } on Object {
      // Includes a missing/unopenable generation store. Reported as a snapshot
      // failure rather than propagating a raw error that could carry a path.
      _log(LogLevel.warning, 'snapshot_failed');
      throw const BackupExportFailure(BackupExportFailureReason.snapshotFailed);
    }

    final String fileName = _fileNameFor(result.metadata.createdAtUtcMicros);
    final File target = File('${destinationDirectory.path}/$fileName');
    try {
      await destinationDirectory.create(recursive: true);
      // Flushed: an archive that is only in the page cache is not a backup. A
      // crash right after "Backup saved" must leave a readable file.
      await target.writeAsBytes(result.archive, flush: true);
    } on Object {
      // A partial archive that looks like a recovery point is worse than none,
      // so the incomplete file is removed before the failure surfaces.
      try {
        if (target.existsSync()) {
          await target.delete();
        }
      } on FileSystemException {
        // Best effort: if the partial file cannot be removed there is nothing
        // more this layer can safely do, and the failure is still reported.
      }
      _log(LogLevel.warning, 'write_failed');
      throw const BackupExportFailure(BackupExportFailureReason.writeFailed);
    }

    final int sizeBytes = await target.length();
    _log(LogLevel.info, 'exported');
    return BackupExportSummary(
      fileName: fileName,
      sizeBytes: sizeBytes,
      commitSeq: result.metadata.commitSeq,
      createdAtUtcMicros: result.metadata.createdAtUtcMicros,
    );
  }

  /// Applies the passphrase policy to raw bytes.
  ///
  /// The port takes bytes, but the policy is expressed in characters, so the
  /// length is measured here without reconstructing a String — that would put a
  /// second copy of the passphrase on the heap for no benefit. UTF-8
  /// continuation bytes (`10xxxxxx`) are skipped so a multi-byte passphrase is
  /// not credited more characters than it has.
  BackupPassphraseIssue? _validate(List<int> passphrase) {
    if (passphrase.isEmpty) {
      return BackupPassphraseIssue.empty;
    }
    int characters = 0;
    for (final int byte in passphrase) {
      if ((byte & 0xC0) != 0x80) {
        characters++;
      }
    }
    if (characters < BackupPassphrasePolicy.minimumLength) {
      return BackupPassphraseIssue.tooShort;
    }
    return null;
  }

  Future<String> _resolveGenerationDirectory() async {
    final ActiveGenerationRecord? record;
    try {
      record = await pointer.read();
    } on ActiveGenerationPointerCorrupt {
      // A corrupt pointer is a Recovery-Mode signal, never a reason to guess at
      // a generation and snapshot the wrong store.
      throw const BackupExportFailure(
        BackupExportFailureReason.noActiveGeneration,
      );
    }
    final String directoryName =
        record?.directoryName ?? paths.initialGenerationDirectoryName;
    final String directory = paths.generationDirectory(directoryName);
    if (!Directory(directory).existsSync()) {
      throw const BackupExportFailure(
        BackupExportFailureReason.noActiveGeneration,
      );
    }
    return directory;
  }

  /// A sortable, collision-resistant, content-free file name.
  ///
  /// The timestamp is the archive's own `created_at`, so the name matches the
  /// metadata sealed inside it. Colons are omitted because they are illegal in
  /// filenames on Windows, which is a supported target.
  /// The bytes of the archive named [fileName] in the export directory, or null
  /// when it is absent.
  ///
  /// [fileName] is treated as a bare name: any path separator is rejected rather
  /// than resolved, so a crafted value cannot read outside the export directory.
  @override
  Future<List<int>?> archiveBytes(String fileName) async {
    if (fileName.isEmpty ||
        fileName.contains('/') ||
        fileName.contains(r'\') ||
        fileName.contains('..')) {
      return null;
    }
    final File file = File('${destinationDirectory.path}/$fileName');
    if (!file.existsSync()) {
      return null;
    }
    return file.readAsBytes();
  }

  String _fileNameFor(int createdAtUtcMicros) {
    final DateTime stamp = DateTime.fromMicrosecondsSinceEpoch(
      createdAtUtcMicros,
      isUtc: true,
    );
    final String date =
        '${stamp.year.toString().padLeft(4, '0')}'
        '${stamp.month.toString().padLeft(2, '0')}'
        '${stamp.day.toString().padLeft(2, '0')}';
    final String time =
        '${stamp.hour.toString().padLeft(2, '0')}'
        '${stamp.minute.toString().padLeft(2, '0')}'
        '${stamp.second.toString().padLeft(2, '0')}';
    return 'forge-backup-$date-$time$archiveExtension';
  }

  void _log(LogLevel level, String eventCode) {
    logger?.log(level: level, component: _component, eventCode: eventCode);
  }
}
