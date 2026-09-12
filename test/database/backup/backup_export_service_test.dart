import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/active_generation_pointer.dart';
import 'package:forge/app/infrastructure/database/database_runtime.dart';
import 'package:forge/app/infrastructure/database/migration/generation_migrator.dart'
    show MigrationLayout;
import 'package:forge/app/infrastructure/database/migration/migration_connection.dart';
import 'package:forge/core/database/runtime.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/backup/application/backup_export.dart';
import 'package:forge/features/backup/application/recovery_center.dart';
import 'package:forge/features/backup/infrastructure/backup_export_service.dart';
import 'package:forge/features/backup/infrastructure/fbc1_container.dart';
import 'package:forge/features/backup/infrastructure/point_in_time_export.dart';
import 'package:forge/features/backup/infrastructure/recovery_center.dart';
import 'package:forge/features/backup/infrastructure/staged_restore.dart';

import '../../helpers/backup_test_crypto.dart';
import '../../helpers/helpers.dart';
import '../../helpers/migration_harness.dart';
import 'backup_fixtures.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-BACKUP-EXPORT-SERVICE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('10.6'),
  requirements: <RequirementId>[
    RequirementId('R-BACKUP-001'),
    RequirementId('R-BACKUP-003'),
  ],
);

const Fbc1KdfParameters _fastKdf = Fbc1KdfParameters(
  memoryKiB: 8 * 1024,
  iterations: 1,
);

/// Backend coverage for user-initiated backup export (`R-BACKUP-001`).
///
/// The load-bearing test here is the **round trip**: an archive this service
/// produces is handed to the real [RecoveryCenterService] and the real staged
/// restore. Before this feature existed the app could restore FBC1 archives but
/// had no way to create one, so "export writes a file" would be a worthless
/// assertion on its own — the file has to be one the existing restore path
/// actually discovers and accepts.
void main() {
  late Directory root;
  late Directory backupsDir;
  late MigrationLayout layout;
  late DatabaseRuntimePaths paths;
  late Sqlite3MigrationConnectionOpener opener;
  late ActiveGenerationPointer pointer;
  late Fbc1Codec codec;
  late FileSystemBackupExportService service;
  const String liveDir = 'generation-live';

  /// Long enough to satisfy the passphrase policy in the happy-path cases.
  final List<int> passphrase = 'correct horse battery staple'.codeUnits;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('forge-export-service-');
    backupsDir = Directory('${root.path}/backups');
    layout = MigrationLayout(baseDirectory: root.path);
    paths = DatabaseRuntimePaths(baseDirectory: root.path);
    opener = Sqlite3MigrationConnectionOpener();
    pointer = ActiveGenerationPointer(pointerFile: layout.pointerFile);
    codec = Fbc1Codec(crypto: BackupTestCrypto());
    service = FileSystemBackupExportService(
      exporter: PointInTimeExporter(
        opener: opener,
        codec: codec,
        now: () => DateTime.utc(2026, 8, 3, 19, 30, 45),
      ),
      paths: paths,
      pointer: pointer,
      destinationDirectory: backupsDir,
      kdf: _fastKdf,
    );
  });

  tearDown(() async {
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  Future<void> seedLive({required int commitSeq, int items = 4}) async {
    final MigrationConnection c = await opener.open(
      layout.generationDirectory(liveDir),
      createIfMissing: true,
    );
    await seedBackupStore(
      c,
      commitSeq: commitSeq,
      generationId: 'gen-source',
      items: items,
      withFts: sqliteHasFts5(),
    );
    await c.dispose();
    await pointer.switchTo(
      ActiveGenerationRecord(
        generation: DatabaseGeneration(
          id: GenerationId('gen-source'),
          schemaVersion: 1,
        ),
        directoryName: liveDir,
      ),
    );
  }

  RecoveryCenterService buildRecoveryCenter() => RecoveryCenterService(
    stagedRestore: StagedRestoreService(
      layout: layout,
      opener: opener,
      codec: codec,
      idGenerator: FakeIdGenerator.sequential(),
    ),
    recoveryDirectories: <RecoveryDirectory>[
      RecoveryDirectory(
        path: backupsDir.path,
        source: RecoverySource.userBackup,
      ),
    ],
  );

  group('export produces a restorable archive', () {
    testWithEvidence(
      _evidence('001'),
      'the exported archive is discovered by the recovery center',
      () async {
        await seedLive(commitSeq: 42);
        final BackupExportSummary summary = await service.exportNow(
          passphrase: passphrase,
        );

        // This is the assertion the whole feature exists for: what export
        // writes, restore can see. It fails if the extension, the destination
        // directory, or the container format ever drift apart.
        final List<RecoveryPoint> points = await buildRecoveryCenter()
            .listRecoveryPoints();
        expect(points, hasLength(1));
        expect(points.single.id, summary.fileName);
        expect(points.single.source, RecoverySource.userBackup);
        expect(points.single.sizeBytes, summary.sizeBytes);
      },
    );

    testWithEvidence(
      _evidence('002'),
      'the exported archive restores through the real staged restore',
      () async {
        await seedLive(commitSeq: 42);
        final BackupExportSummary summary = await service.exportNow(
          passphrase: passphrase,
        );
        final RecoveryCenterService center = buildRecoveryCenter();
        final List<RecoveryPoint> points = await center.listRecoveryPoints();

        final RecoveryRestoreOutcome outcome = await center.restore(
          point: points.single,
          passphrase: passphrase,
        );

        expect(outcome.recoveredCommitSeq, 42);
        expect(outcome.schemaVersion, 1);
        expect(outcome.rolledBack, isFalse);
        expect(summary.commitSeq, 42);
      },
    );

    testWithEvidence(
      _evidence('003'),
      'the summary reports the archive that is actually on disk',
      () async {
        await seedLive(commitSeq: 7);
        final BackupExportSummary summary = await service.exportNow(
          passphrase: passphrase,
        );
        final File written = File('${backupsDir.path}/${summary.fileName}');
        expect(written.existsSync(), isTrue);
        expect(await written.length(), summary.sizeBytes);
        expect(summary.sizeBytes, greaterThan(0));
        expect(
          summary.fileName,
          endsWith(FileSystemBackupExportService.archiveExtension),
        );
      },
    );

    testWithEvidence(
      _evidence('004'),
      'the file name is sortable, content-free, and filesystem-safe',
      () async {
        await seedLive(commitSeq: 1);
        final BackupExportSummary summary = await service.exportNow(
          passphrase: passphrase,
        );
        // Derived from the archive's own created_at, which the fixture clock
        // pins, so the name matches the metadata sealed inside it.
        expect(summary.fileName, 'forge-backup-20260803-193045.fbc1');
        // Colons and path separators are illegal or ambiguous on supported
        // desktop targets; a name carrying them would be unwritable on Windows.
        expect(summary.fileName, isNot(contains(':')));
        expect(summary.fileName, isNot(contains('/')));
        expect(summary.fileName, isNot(contains(r'\')));
      },
    );
  });

  group('export never mutates the live store', () {
    testWithEvidence(
      _evidence('005'),
      'the live generation is byte-for-byte unchanged after an export',
      () async {
        await seedLive(commitSeq: 12);
        final Directory live = Directory(layout.generationDirectory(liveDir));
        Map<String, int> fingerprint() => <String, int>{
          for (final FileSystemEntity e in live.listSync())
            if (e is File) e.path.split('/').last: e.lengthSync(),
        };
        final Map<String, int> before = fingerprint();

        await service.exportNow(passphrase: passphrase);

        expect(fingerprint(), before);
      },
    );
  });

  group('passphrase policy is enforced before any work', () {
    testWithEvidence(
      _evidence('006'),
      'a short passphrase is rejected and no file is created',
      () async {
        await seedLive(commitSeq: 3);
        await expectLater(
          service.exportNow(passphrase: 'short'.codeUnits),
          throwsA(
            isA<BackupExportFailure>()
                .having(
                  (BackupExportFailure f) => f.reason,
                  'reason',
                  BackupExportFailureReason.weakPassphrase,
                )
                .having(
                  (BackupExportFailure f) => f.issue,
                  'issue',
                  BackupPassphraseIssue.tooShort,
                ),
          ),
        );
        // The directory is not even created: rejection happens before the
        // snapshot, so a refused export leaves no trace.
        expect(
          backupsDir.existsSync()
              ? backupsDir.listSync()
              : const <FileSystemEntity>[],
          isEmpty,
        );
      },
    );

    testWithEvidence(
      _evidence('007'),
      'an empty passphrase is rejected',
      () async {
        await seedLive(commitSeq: 3);
        await expectLater(
          service.exportNow(passphrase: const <int>[]),
          throwsA(
            isA<BackupExportFailure>().having(
              (BackupExportFailure f) => f.issue,
              'issue',
              BackupPassphraseIssue.empty,
            ),
          ),
        );
      },
    );

    testWithEvidence(
      _evidence('008'),
      'a multi-byte passphrase is measured in characters, not bytes',
      () async {
        await seedLive(commitSeq: 3);
        // Twelve Devanagari characters are well over twelve UTF-8 bytes. A
        // byte-length check would accept four such characters as twelve, which
        // is far weaker than the policy intends.
        final List<int> fourCharacters = 'मेरा'.codeUnits;
        expect(fourCharacters.length, lessThan(12));
        await expectLater(
          service.exportNow(passphrase: fourCharacters),
          throwsA(isA<BackupExportFailure>()),
        );
      },
    );
  });

  group('missing store', () {
    testWithEvidence(
      _evidence('009'),
      'reports no active generation rather than writing an empty archive',
      () async {
        // No seedLive: the pointer is absent and the default generation
        // directory does not exist.
        await expectLater(
          service.exportNow(passphrase: passphrase),
          throwsA(
            isA<BackupExportFailure>().having(
              (BackupExportFailure f) => f.reason,
              'reason',
              BackupExportFailureReason.noActiveGeneration,
            ),
          ),
        );
      },
    );

    testWithEvidence(
      _evidence('010'),
      'a corrupt pointer fails closed instead of snapshotting a guess',
      () async {
        await seedLive(commitSeq: 5);
        // A corrupt pointer is a Recovery-Mode signal. Falling back to the
        // default generation name here could snapshot a stale store and present
        // it as a current backup.
        await layout.pointerFile.writeAsString('{not json');
        await expectLater(
          service.exportNow(passphrase: passphrase),
          throwsA(
            isA<BackupExportFailure>().having(
              (BackupExportFailure f) => f.reason,
              'reason',
              BackupExportFailureReason.noActiveGeneration,
            ),
          ),
        );
      },
    );
  });

  group('the active generation is resolved at export time', () {
    testWithEvidence(
      _evidence('011'),
      'an export after a generation switch snapshots the new generation',
      () async {
        await seedLive(commitSeq: 10);

        // A second generation with a distinguishable commit_seq, as a restore
        // or migration would leave behind.
        const String switched = 'generation-switched';
        final MigrationConnection c = await opener.open(
          layout.generationDirectory(switched),
          createIfMissing: true,
        );
        await seedBackupStore(
          c,
          commitSeq: 99,
          generationId: 'gen-switched',
          items: 2,
          withFts: sqliteHasFts5(),
        );
        await c.dispose();
        await pointer.switchTo(
          ActiveGenerationRecord(
            generation: DatabaseGeneration(
              id: GenerationId('gen-switched'),
              schemaVersion: 1,
            ),
            directoryName: switched,
          ),
        );

        final BackupExportSummary summary = await service.exportNow(
          passphrase: passphrase,
        );
        // 99, not 10: the pointer is read per export, so the backup follows the
        // live generation instead of the one that was live at construction.
        expect(summary.commitSeq, 99);
      },
    );
  });
}
