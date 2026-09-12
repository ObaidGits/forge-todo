/// The pair (archive, escrow) is only useful whole, so what matters is what each
/// partial failure leaves behind. Every assertion here is about ordering: no
/// interruption may leave a readable archive the user believes they deleted, and
/// none may leave an unopenable archive presented as a restore point.
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/backup/application/automatic_backup.dart';
import 'package:forge/features/backup/application/backup_export.dart';
import 'package:forge/features/backup/domain/backup_key_escrow.dart';

import '../../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-BACKUP-AUTOMATIC-$suffix'),
  releaseTag: ReleaseTag.mvp,
  taskId: SpecTaskId('3.6'),
  requirements: <RequirementId>[
    RequirementId('R-BACKUP-001'),
    RequirementId('R-BACKUP-003'),
  ],
);

/// Records the passphrase it was handed so a test can prove the archive was
/// sealed under the escrowed secret and not something else.
final class _FakeExport implements BackupExportService {
  _FakeExport({this.failWith});

  final BackupExportFailureReason? failWith;
  final List<Uint8List> received = <Uint8List>[];
  final List<String> written = <String>[];
  int _n = 0;

  @override
  Future<BackupExportSummary> exportNow({required List<int> passphrase}) async {
    if (failWith != null) {
      throw BackupExportFailure(failWith!);
    }
    received.add(Uint8List.fromList(passphrase));
    final String name = 'forge-${_n++}.fbc1';
    written.add(name);
    return BackupExportSummary(
      fileName: name,
      sizeBytes: 1024,
      commitSeq: _n,
      createdAtUtcMicros: _n,
    );
  }

  @override
  Future<List<int>?> archiveBytes(String fileName) async =>
      written.contains(fileName) ? const <int>[1, 2, 3] : null;
}

final class _FakeEscrowStore implements BackupKeyEscrowStore {
  _FakeEscrowStore({this.failWrites = false});

  bool failWrites;
  final Map<String, BackupKeyEscrow> records = <String, BackupKeyEscrow>{};

  @override
  Future<void> write(BackupKeyEscrow escrow) async {
    if (failWrites) {
      throw const _DiskFull();
    }
    records[escrow.archiveFileName] = escrow;
  }

  @override
  Future<BackupKeyEscrow?> read(String archiveFileName) async =>
      records[archiveFileName];

  @override
  Future<void> delete(String archiveFileName) async {
    records.remove(archiveFileName);
  }

  @override
  Future<List<BackupKeyEscrow>> listAll() async =>
      records.values.toList(growable: false);
}

final class _FakeArchiveStore implements BackupArchiveStore {
  _FakeArchiveStore({this.failDeletes = false});

  bool failDeletes;
  final List<String> deleted = <String>[];

  @override
  Future<void> delete(String fileName) async {
    if (failDeletes) {
      throw const _DiskFull();
    }
    deleted.add(fileName);
  }
}

final class _DiskFull implements Exception {
  const _DiskFull();
}

final class _FixedSecrets implements BackupSecretSource {
  _FixedSecrets();

  int _seed = 1;

  @override
  Uint8List next() => Uint8List.fromList(
    List<int>.filled(kBackupKeySecretLength, _seed++ & 0xFF),
  );
}

({
  AutomaticBackupService service,
  _FakeExport export,
  _FakeEscrowStore escrow,
  _FakeArchiveStore archive,
})
_build({
  BackupExportFailureReason? exportFails,
  bool escrowWriteFails = false,
  bool archiveDeleteFails = false,
  int retain = 3,
  DateTime? now,
}) {
  final _FakeExport export = _FakeExport(failWith: exportFails);
  final _FakeEscrowStore escrow = _FakeEscrowStore(
    failWrites: escrowWriteFails,
  );
  final _FakeArchiveStore archive = _FakeArchiveStore(
    failDeletes: archiveDeleteFails,
  );
  DateTime cursor = now ?? DateTime.utc(2026, 8, 10, 12);
  return (
    service: AutomaticBackupService(
      exportService: export,
      escrowStore: escrow,
      archiveStore: archive,
      secrets: _FixedSecrets(),
      retainCount: retain,
      clock: () {
        cursor = cursor.add(const Duration(minutes: 1));
        return cursor;
      },
    ),
    export: export,
    escrow: escrow,
    archive: archive,
  );
}

void main() {
  testWithEvidence(
    _evidence('SEALS-UNDER-THE-ESCROWED-SECRET'),
    'the archive is sealed under exactly the secret that gets escrowed',
    () async {
      final harness = _build();

      final BackupExportSummary summary = await harness.service.backupNow();

      final BackupKeyEscrow? escrow = await harness.escrow.read(
        summary.fileName,
      );
      expect(escrow, isNotNull);
      // If these ever diverged the backup would seal cleanly and never open,
      // which is the one failure a user cannot detect until they need it.
      expect(
        harness.export.received.single,
        BackupKeyEscrowCodec.passphraseBytesFor(escrow!.secret),
      );
    },
  );

  testWithEvidence(
    _evidence('RESTORE-CANDIDATE-IS-NEWEST'),
    'a fresh install is offered the newest openable archive',
    () async {
      final harness = _build();
      await harness.service.backupNow();
      await harness.service.backupNow();
      final BackupExportSummary third = await harness.service.backupNow();

      final PromptlessRestoreCandidate? candidate = await harness.service
          .findRestoreCandidate();

      expect(candidate, isNotNull);
      expect(candidate!.archiveFileName, third.fileName);
      final BackupKeyEscrow escrow = (await harness.escrow.read(
        third.fileName,
      ))!;
      expect(
        candidate.containerInput,
        BackupKeyEscrowCodec.passphraseBytesFor(escrow.secret),
      );
    },
  );

  testWithEvidence(
    _evidence('NO-CANDIDATE-WITHOUT-ESCROW'),
    'no restore is offered when nothing is escrowed',
    () async {
      final harness = _build();

      expect(await harness.service.findRestoreCandidate(), isNull);
    },
  );

  testWithEvidence(
    _evidence('UNUSABLE-ESCROW-IS-NOT-OFFERED'),
    'a corrupt escrow is skipped rather than offered and then failing',
    () async {
      final harness = _build();
      await harness.service.backupNow();
      // Simulate a truncated or tampered escrow surviving on disk.
      final String name = harness.export.written.single;
      harness.escrow.records[name] = BackupKeyEscrow(
        archiveFileName: name,
        secret: Uint8List(4),
        createdAtUtc: DateTime.utc(2026, 8, 10),
      );

      expect(await harness.service.findRestoreCandidate(), isNull);
    },
  );

  testWithEvidence(
    _evidence('ESCROW-FAILURE-REMOVES-THE-ARCHIVE'),
    'an archive whose secret could not be escrowed is deleted, not offered',
    () async {
      final harness = _build(escrowWriteFails: true);

      await expectLater(
        harness.service.backupNow(),
        throwsA(
          isA<AutomaticBackupFailure>().having(
            (AutomaticBackupFailure f) => f.reason,
            'reason',
            AutomaticBackupFailureReason.escrowFailed,
          ),
        ),
      );

      // Nothing openable was produced, so nothing may be left behind claiming to
      // be a restore point.
      expect(harness.archive.deleted, harness.export.written);
      expect(await harness.service.findRestoreCandidate(), isNull);
    },
  );

  testWithEvidence(
    _evidence('EXPORT-FAILURE-ESCROWS-NOTHING'),
    'a failed export leaves no escrow behind',
    () async {
      final harness = _build(
        exportFails: BackupExportFailureReason.snapshotFailed,
      );

      await expectLater(
        harness.service.backupNow(),
        throwsA(
          isA<AutomaticBackupFailure>().having(
            (AutomaticBackupFailure f) => f.reason,
            'reason',
            AutomaticBackupFailureReason.exportFailed,
          ),
        ),
      );
      expect(harness.escrow.records, isEmpty);
      expect(harness.archive.deleted, isEmpty);
    },
  );

  testWithEvidence(
    _evidence('DELETE-SHREDS-THE-KEY-FIRST'),
    'delete removes the key before the archive, so a failure leaves it unopenable',
    () async {
      // The dangerous ordering is archive-then-key: if the key delete failed the
      // user would be left with a readable backup they believe is gone. This
      // makes the archive delete fail and asserts the key is already gone.
      final harness = _build(archiveDeleteFails: true);
      harness.archive.failDeletes = false;
      final BackupExportSummary summary = await harness.service.backupNow();
      harness.archive.failDeletes = true;

      await expectLater(
        harness.service.deleteBackup(summary.fileName),
        throwsA(isA<Exception>()),
      );

      expect(await harness.escrow.read(summary.fileName), isNull);
      expect(await harness.service.findRestoreCandidate(), isNull);
    },
  );

  testWithEvidence(
    _evidence('DELETE-ALL-CLEARS-EVERY-PAIR'),
    'deleting all backups removes every pair and reports the count',
    () async {
      final harness = _build(retain: 5);
      await harness.service.backupNow();
      await harness.service.backupNow();

      expect(await harness.service.deleteAllBackups(), 2);
      expect(harness.escrow.records, isEmpty);
      expect(await harness.service.findRestoreCandidate(), isNull);
    },
  );

  testWithEvidence(
    _evidence('PRUNE-KEEPS-THE-NEWEST-N'),
    'rotation keeps the newest retainCount pairs and shreds the rest',
    () async {
      final harness = _build(retain: 2);

      await harness.service.backupNow();
      final BackupExportSummary second = await harness.service.backupNow();
      final BackupExportSummary third = await harness.service.backupNow();
      await harness.service.backupNow();

      final List<String> kept = harness.escrow.records.keys.toList(
        growable: false,
      )..sort();
      expect(kept.length, 2);
      // The two newest, and the pruned ones had their keys shredded too.
      expect(kept, contains('forge-3.fbc1'));
      expect(kept, contains(third.fileName));
      expect(harness.archive.deleted, contains(second.fileName));
    },
  );

  testWithEvidence(
    _evidence('PRUNE-DOES-NOT-RUN-ON-FAILURE'),
    'a failed backup never erodes the archives already held',
    () async {
      final harness = _build(retain: 1);
      final BackupExportSummary good = await harness.service.backupNow();

      harness.escrow.failWrites = true;
      await expectLater(
        harness.service.backupNow(),
        throwsA(isA<AutomaticBackupFailure>()),
      );

      // The good backup is still the restore candidate: a run of failures must
      // not leave the user with nothing.
      final PromptlessRestoreCandidate? candidate = await harness.service
          .findRestoreCandidate();
      expect(candidate, isNotNull);
      expect(candidate!.archiveFileName, good.fileName);
    },
  );
}
