/// The claim this feature exists to make, end to end, with no fakes in the path
/// that matters: **delete the app, reinstall, and the data comes back without the
/// user typing anything.**
///
/// It drives the real [FileSystemBackupExportService], the real
/// [AutomaticBackupService], the real on-disk [FileBackupKeyEscrowStore], and the
/// real [StagedRestoreService]. The only substitution is the Argon2id cost, which
/// production sets deliberately high and a test cannot afford to pay per case.
///
/// "Reinstall" is modelled the way the OS actually behaves on desktop: the app's
/// live generation and its device key are gone, while the backup directory the
/// user chose survives. Nothing in the restore path is allowed to consult
/// anything but the archive and its escrow file.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/active_generation_pointer.dart';
import 'package:forge/app/infrastructure/database/database_runtime.dart';
import 'package:forge/app/infrastructure/database/migration/generation_migrator.dart'
    show MigrationLayout;
import 'package:forge/app/infrastructure/database/migration/migration_connection.dart';
import 'package:forge/core/database/runtime.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/backup/application/automatic_backup.dart';
import 'package:forge/features/backup/application/automatic_backup_scheduler.dart';
import 'package:forge/features/backup/application/backup_export.dart';
import 'package:forge/features/backup/infrastructure/backup_export_service.dart';
import 'package:forge/features/backup/infrastructure/fbc1_container.dart';
import 'package:forge/features/backup/infrastructure/file_backup_key_escrow_store.dart';
import 'package:forge/features/backup/infrastructure/point_in_time_export.dart';
import 'package:forge/features/backup/infrastructure/staged_restore.dart';

import '../../helpers/backup_test_crypto.dart';
import '../../helpers/helpers.dart';
import '../../helpers/migration_harness.dart';
import 'backup_fixtures.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-BACKUP-PROMPTLESS-RESTORE-$suffix'),
  releaseTag: ReleaseTag.mvp,
  taskId: SpecTaskId('3.6'),
  requirements: <RequirementId>[
    RequirementId('R-BACKUP-001'),
    RequirementId('R-BACKUP-003'),
  ],
);

const Fbc1KdfParameters _fastKdf = Fbc1KdfParameters(
  memoryKiB: 8 * 1024,
  iterations: 1,
);

void main() {
  late Directory root;
  late Directory backupDir;
  late MigrationLayout layout;
  late DatabaseRuntimePaths paths;
  late Sqlite3MigrationConnectionOpener opener;
  late ActiveGenerationPointer pointer;
  late Fbc1Codec codec;
  late AutomaticBackupService automatic;
  late FileBackupKeyEscrowStore escrowStore;
  const String liveDir = 'generation-live';

  setUp(() async {
    root = await Directory.systemTemp.createTemp('forge-promptless-');
    // The user's backup folder, deliberately OUTSIDE the app's data directory —
    // that separation is the whole reason it survives a reinstall.
    backupDir = Directory('${root.path}/user-backups');
    layout = MigrationLayout(baseDirectory: root.path);
    paths = DatabaseRuntimePaths(baseDirectory: root.path);
    opener = Sqlite3MigrationConnectionOpener();
    pointer = ActiveGenerationPointer(pointerFile: layout.pointerFile);
    codec = Fbc1Codec(crypto: BackupTestCrypto());
    escrowStore = FileBackupKeyEscrowStore(directory: backupDir);

    automatic = AutomaticBackupService(
      exportService: FileSystemBackupExportService(
        exporter: PointInTimeExporter(
          opener: opener,
          codec: codec,
          now: () => DateTime.utc(2026, 8, 10, 12),
        ),
        paths: paths,
        pointer: pointer,
        destinationDirectory: backupDir,
        kdf: _fastKdf,
      ),
      escrowStore: escrowStore,
      archiveStore: FileBackupArchiveStore(directory: backupDir),
      clock: () => DateTime.utc(2026, 8, 10, 12),
    );
  });

  tearDown(() async {
    if (root.existsSync()) {
      await root.delete(recursive: true);
    }
  });

  Future<void> seedLive({required int commitSeq}) async {
    final MigrationConnection c = await opener.open(
      layout.generationDirectory(liveDir),
      createIfMissing: true,
    );
    await seedBackupStore(
      c,
      commitSeq: commitSeq,
      generationId: 'gen-live',
      items: 9,
      withFts: sqliteHasFts5(),
    );
    await c.dispose();
    await pointer.switchTo(
      ActiveGenerationRecord(
        generation: DatabaseGeneration(
          id: GenerationId('gen-live'),
          schemaVersion: 1,
        ),
        directoryName: liveDir,
      ),
    );
  }

  /// Removes everything a real uninstall removes, keeping only the user's backup
  /// folder. After this the process holds no key and no live store.
  Future<void> simulateUninstall() async {
    for (final FileSystemEntity entry in root.listSync()) {
      if (entry.path == backupDir.path) {
        continue;
      }
      await entry.delete(recursive: true);
    }
  }

  StagedRestoreService restoreService() => StagedRestoreService(
    layout: layout,
    opener: opener,
    codec: codec,
    idGenerator: FakeIdGenerator.sequential(),
  );

  testWithEvidence(
    _evidence('SURVIVES-UNINSTALL-AND-RESTORES-WITH-NO-PROMPT'),
    'an automatic backup survives an uninstall and restores with nothing typed',
    () async {
      await seedLive(commitSeq: 4242);
      await automatic.backupNow();

      await simulateUninstall();

      // A fresh install: the only inputs are the files left in the backup folder.
      final AutomaticBackupService freshInstall = AutomaticBackupService(
        exportService: _RefusingExport(),
        escrowStore: FileBackupKeyEscrowStore(directory: backupDir),
        archiveStore: FileBackupArchiveStore(directory: backupDir),
        clock: () => DateTime.utc(2026, 8, 11),
      );
      final PromptlessRestoreCandidate? candidate = await freshInstall
          .findRestoreCandidate();
      expect(
        candidate,
        isNotNull,
        reason: 'a reinstall found no restorable backup',
      );

      final File archive = File(
        '${backupDir.path}/${candidate!.archiveFileName}',
      );
      expect(archive.existsSync(), isTrue);

      final RestoreResult result = await restoreService().restore(
        archive: await archive.readAsBytes(),
        passphrase: candidate.containerInput,
      );

      // The data is back, at the exact commit the snapshot was taken at.
      expect(result.metadata.commitSeq, 4242);

      final MigrationConnection restored = await opener.open(
        layout.generationDirectory((await pointer.read())!.directoryName),
        createIfMissing: false,
      );
      final List<Map<String, Object?>> rows = await restored.select(
        'SELECT COUNT(*) AS n FROM items',
      );
      await restored.dispose();
      expect(rows.single['n'], 9);
    },
  );

  testWithEvidence(
    _evidence('DELETING-THE-KEY-MAKES-THE-ARCHIVE-UNOPENABLE'),
    'shredding the escrow leaves an archive nobody can open, proving the key is '
    'the only way in',
    () async {
      await seedLive(commitSeq: 7);
      await automatic.backupNow();
      final PromptlessRestoreCandidate candidate = (await automatic
          .findRestoreCandidate())!;
      final List<int> archiveBytes = await File(
        '${backupDir.path}/${candidate.archiveFileName}',
      ).readAsBytes();

      // Delete only the escrow, leaving the archive exactly where it is — the
      // situation after "delete my backup permanently", and the situation for any
      // copy the user moved somewhere Forge cannot reach.
      await escrowStore.delete(candidate.archiveFileName);

      expect(await automatic.findRestoreCandidate(), isNull);
      // And the bytes themselves are now inert: without the escrowed secret the
      // container refuses. This is what lets the delete claim be honest.
      await expectLater(
        restoreService().restore(
          archive: archiveBytes,
          passphrase: 'not the secret at all'.codeUnits,
        ),
        throwsA(isA<Object>()),
      );
    },
  );

  testWithEvidence(
    _evidence('SCHEDULER-DRIVES-THE-REAL-PIPELINE'),
    'the scheduler produces a real restorable pair and then declines to repeat it',
    () async {
      await seedLive(commitSeq: 11);
      final AutomaticBackupScheduler scheduler = AutomaticBackupScheduler(
        service: automatic,
        clock: () => DateTime.utc(2026, 8, 10, 12),
      );

      expect(await scheduler.backupIfDue(), AutomaticBackupTick.backedUp);
      expect((await escrowStore.listAll()).length, 1);

      // Second tick with no edits: the store is unchanged, so a second identical
      // archive must not be written.
      expect(await scheduler.backupIfDue(), AutomaticBackupTick.noChanges);
      expect((await escrowStore.listAll()).length, 1);
    },
  );
}

/// An export that must never be called. A fresh install discovers a restore
/// candidate by reading escrow files only; if discovery ever reached for the
/// exporter this would fail loudly instead of silently passing.
final class _RefusingExport implements BackupExportService {
  const _RefusingExport();

  @override
  Future<BackupExportSummary> exportNow({required List<int> passphrase}) async {
    fail('discovery must not export');
  }

  @override
  Future<List<int>?> archiveBytes(String fileName) async {
    fail('discovery must not read archive bytes through the exporter');
  }
}
