/// The escrow store runs on the first frame after a reinstall, over a directory
/// the user owns and may have put anything into. Every case here is a way that
/// directory can be hostile, and the required outcome is always the same: skip it
/// and keep going, never throw.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/backup/domain/backup_key_escrow.dart';
import 'package:forge/features/backup/infrastructure/file_backup_key_escrow_store.dart';

import '../../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-BACKUP-ESCROWSTORE-$suffix'),
  releaseTag: ReleaseTag.mvp,
  taskId: SpecTaskId('3.6'),
  requirements: <RequirementId>[
    RequirementId('R-BACKUP-001'),
    RequirementId('R-BACKUP-003'),
  ],
);

BackupKeyEscrow _escrow(String archive, {int fill = 7, DateTime? at}) =>
    BackupKeyEscrow(
      archiveFileName: archive,
      secret: Uint8List.fromList(
        List<int>.filled(kBackupKeySecretLength, fill),
      ),
      createdAtUtc: at ?? DateTime.utc(2026, 8, 10, 12),
    );

void main() {
  late Directory dir;
  late FileBackupKeyEscrowStore store;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('forge-escrow-test-');
    store = FileBackupKeyEscrowStore(directory: dir);
  });

  tearDown(() async {
    if (dir.existsSync()) {
      await dir.delete(recursive: true);
    }
  });

  testWithEvidence(
    _evidence('ROUND-TRIP-ON-DISK'),
    'an escrow written to disk reads back identically',
    () async {
      final BackupKeyEscrow written = _escrow('forge-backup-1.fbc1');

      await store.write(written);
      final BackupKeyEscrow? read = await store.read('forge-backup-1.fbc1');

      expect(read, isNotNull);
      expect(read!.secret, written.secret);
      expect(read.archiveFileName, written.archiveFileName);
      expect(read.createdAtUtc, written.createdAtUtc);
    },
  );

  testWithEvidence(
    _evidence('WRITE-CREATES-DIRECTORY'),
    'the first backup on a fresh install creates its own directory',
    () async {
      final Directory nested = Directory(
        '${dir.path}${Platform.pathSeparator}deep'
        '${Platform.pathSeparator}backups',
      );
      final FileBackupKeyEscrowStore nestedStore = FileBackupKeyEscrowStore(
        directory: nested,
      );

      await nestedStore.write(_escrow('a.fbc1'));

      expect(nested.existsSync(), isTrue);
      expect(await nestedStore.read('a.fbc1'), isNotNull);
    },
  );

  testWithEvidence(
    _evidence('NO-TEMP-FILE-SURVIVES'),
    'the atomic write leaves no temp file behind and none is ever listed',
    () async {
      await store.write(_escrow('a.fbc1'));

      final List<String> names = dir
          .listSync()
          .map((FileSystemEntity e) => e.uri.pathSegments.last)
          .toList();

      // A leftover temp that matched the scan pattern would be listed as a real
      // escrow and offered as a restore, then fail to open the archive.
      expect(names.where((String n) => n.contains('.writing')), isEmpty);
      expect(names, contains('a.fbc1$kBackupKeyEscrowExtension'));
    },
  );

  testWithEvidence(
    _evidence('REWRITE-REPLACES'),
    'rewriting an escrow replaces it rather than appending',
    () async {
      await store.write(_escrow('a.fbc1', fill: 1));
      await store.write(_escrow('a.fbc1', fill: 2));

      final BackupKeyEscrow? read = await store.read('a.fbc1');

      expect(read, isNotNull);
      expect(read!.secret.first, 2);
      expect((await store.listAll()).length, 1);
    },
  );

  testWithEvidence(
    _evidence('LIST-IGNORES-EVERYTHING-ELSE'),
    'a directory full of unrelated files yields only the real escrows',
    () async {
      await store.write(_escrow('good.fbc1'));
      // The archives themselves, plus the debris a user directory accumulates.
      await File('${dir.path}/good.fbc1').writeAsBytes(<int>[1, 2, 3]);
      await File('${dir.path}/notes.txt').writeAsString('hello');
      await File('${dir.path}/photo.jpg').writeAsBytes(<int>[255, 216, 255]);
      // A file wearing the extension but holding something else entirely.
      await File(
        '${dir.path}/liar.fbc1$kBackupKeyEscrowExtension',
      ).writeAsBytes(<int>[0, 1, 2, 255, 254]);
      // A directory wearing the extension.
      await Directory(
        '${dir.path}/folder.fbc1$kBackupKeyEscrowExtension',
      ).create();

      final List<BackupKeyEscrow> found = await store.listAll();

      expect(found.length, 1);
      expect(found.single.archiveFileName, 'good.fbc1');
    },
  );

  testWithEvidence(
    _evidence('OVERSIZED-FILE-IS-SKIPPED'),
    'a huge file wearing the escrow extension is not read into memory',
    () async {
      // First-run discovery must not be a way to load an arbitrary file.
      await File(
        '${dir.path}/huge.fbc1$kBackupKeyEscrowExtension',
      ).writeAsBytes(Uint8List(64 * 1024));

      expect(await store.listAll(), isEmpty);
      expect(await store.read('huge.fbc1'), isNull);
    },
  );

  testWithEvidence(
    _evidence('MISSING-DIRECTORY-IS-EMPTY-NOT-AN-ERROR'),
    'a store over a directory that does not exist lists nothing',
    () async {
      final FileBackupKeyEscrowStore absent = FileBackupKeyEscrowStore(
        directory: Directory('${dir.path}/never-created'),
      );

      expect(await absent.listAll(), isEmpty);
      expect(await absent.read('a.fbc1'), isNull);
    },
  );

  testWithEvidence(
    _evidence('DELETE-IS-IDEMPOTENT'),
    'deleting an absent escrow succeeds quietly',
    () async {
      await store.delete('never-existed.fbc1');

      await store.write(_escrow('a.fbc1'));
      await store.delete('a.fbc1');
      await store.delete('a.fbc1');

      expect(await store.read('a.fbc1'), isNull);
      expect(await store.listAll(), isEmpty);
    },
  );

  testWithEvidence(
    _evidence('ARCHIVE-DELETE-REMOVES-THE-FILE'),
    'the archive store deletes the archive and tolerates an absent one',
    () async {
      final File archive = File('${dir.path}/a.fbc1');
      await archive.writeAsBytes(<int>[1, 2, 3]);
      final FileBackupArchiveStore real = FileBackupArchiveStore(
        directory: dir,
      );

      await real.delete('a.fbc1');
      await real.delete('a.fbc1');

      expect(archive.existsSync(), isFalse);
    },
  );

  testWithEvidence(
    _evidence('END-TO-END-PROMPTLESS-DISCOVERY'),
    'a real directory of pairs yields the newest as the restore candidate',
    () async {
      // The whole point, exercised over the real filesystem rather than a fake:
      // three backups on disk, and a fresh install picks the newest.
      await store.write(
        _escrow('old.fbc1', fill: 1, at: DateTime.utc(2026, 8, 1)),
      );
      await store.write(
        _escrow('newest.fbc1', fill: 2, at: DateTime.utc(2026, 8, 9)),
      );
      await store.write(
        _escrow('middle.fbc1', fill: 3, at: DateTime.utc(2026, 8, 5)),
      );

      final List<BackupKeyEscrow> all = await store.listAll();
      expect(all.length, 3);

      BackupKeyEscrow newest = all.first;
      for (final BackupKeyEscrow e in all.skip(1)) {
        if (e.createdAtUtc.isAfter(newest.createdAtUtc)) {
          newest = e;
        }
      }
      expect(newest.archiveFileName, 'newest.fbc1');
      expect(newest.secret.first, 2);
    },
  );
}
