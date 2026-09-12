/// The scheduler's job is to decline correctly. Each case is a specific way a
/// backup schedule goes wrong: churning identical archives, declining forever
/// after one failure, or wedging itself so it never runs again.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/backup/application/automatic_backup.dart';
import 'package:forge/features/backup/application/automatic_backup_scheduler.dart';
import 'package:forge/features/backup/application/backup_export.dart';
import 'package:forge/features/backup/domain/backup_key_escrow.dart';

import '../../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-BACKUP-SCHEDULER-$suffix'),
  releaseTag: ReleaseTag.mvp,
  taskId: SpecTaskId('3.6'),
  requirements: <RequirementId>[
    RequirementId('R-BACKUP-001'),
    RequirementId('R-BACKUP-003'),
  ],
);

final class _FakeExport implements BackupExportService {
  _FakeExport();

  bool fail = false;

  /// Completed by the test to hold an export open, so concurrency is observable.
  Completer<void>? gate;

  int calls = 0;

  @override
  Future<BackupExportSummary> exportNow({required List<int> passphrase}) async {
    calls++;
    if (gate != null) {
      await gate!.future;
    }
    if (fail) {
      throw const BackupExportFailure(BackupExportFailureReason.snapshotFailed);
    }
    return BackupExportSummary(
      fileName: 'forge-$calls.fbc1',
      sizeBytes: 10,
      commitSeq: calls,
      createdAtUtcMicros: calls,
    );
  }

  @override
  Future<List<int>?> archiveBytes(String fileName) async => const <int>[1];
}

final class _MemEscrow implements BackupKeyEscrowStore {
  final Map<String, BackupKeyEscrow> records = <String, BackupKeyEscrow>{};

  @override
  Future<void> write(BackupKeyEscrow escrow) async =>
      records[escrow.archiveFileName] = escrow;

  @override
  Future<BackupKeyEscrow?> read(String n) async => records[n];

  @override
  Future<void> delete(String n) async => records.remove(n);

  @override
  Future<List<BackupKeyEscrow>> listAll() async =>
      records.values.toList(growable: false);
}

final class _MemArchives implements BackupArchiveStore {
  final List<String> deleted = <String>[];

  @override
  Future<void> delete(String fileName) async => deleted.add(fileName);
}

final class _Secrets implements BackupSecretSource {
  int _n = 1;

  @override
  Uint8List next() =>
      Uint8List.fromList(List<int>.filled(kBackupKeySecretLength, _n++ & 0xFF));
}

({
  AutomaticBackupScheduler scheduler,
  _FakeExport export,
  _MemEscrow escrow,
  void Function(Duration) advance,
})
_build({Duration minimum = const Duration(hours: 6)}) {
  final _FakeExport export = _FakeExport();
  final _MemEscrow escrow = _MemEscrow();
  DateTime now = DateTime.utc(2026, 8, 10, 12);
  final AutomaticBackupService service = AutomaticBackupService(
    exportService: export,
    escrowStore: escrow,
    archiveStore: _MemArchives(),
    secrets: _Secrets(),
    retainCount: 5,
    clock: () => now,
  );
  return (
    scheduler: AutomaticBackupScheduler(
      service: service,
      clock: () => now,
      minimumInterval: minimum,
    ),
    export: export,
    escrow: escrow,
    advance: (Duration d) => now = now.add(d),
  );
}

void main() {
  testWithEvidence(
    _evidence('FIRST-TICK-BACKS-UP'),
    'a fresh launch with no backup at all backs up immediately',
    () async {
      final harness = _build();

      // Starting "not dirty" would mean a user who installs and only reads their
      // data never gets a backup of it.
      expect(
        await harness.scheduler.backupIfDue(),
        AutomaticBackupTick.backedUp,
      );
      expect(harness.escrow.records.length, 1);
    },
  );

  testWithEvidence(
    _evidence('SECOND-TICK-DECLINES-AS-UNCHANGED'),
    'an unchanged store is not backed up again',
    () async {
      final harness = _build();
      await harness.scheduler.backupIfDue();

      // Identical content would spend a rotation slot and evict a genuinely
      // different older backup.
      expect(
        await harness.scheduler.backupIfDue(),
        AutomaticBackupTick.noChanges,
      );
      expect(harness.export.calls, 1);
    },
  );

  testWithEvidence(
    _evidence('CHANGED-BUT-TOO-SOON-DECLINES-AS-NOT-DUE'),
    'a changed store still waits out the minimum interval',
    () async {
      final harness = _build();
      await harness.scheduler.backupIfDue();
      harness.scheduler.noteStoreChanged();
      harness.advance(const Duration(hours: 1));

      expect(await harness.scheduler.backupIfDue(), AutomaticBackupTick.notDue);
      expect(harness.export.calls, 1);
    },
  );

  testWithEvidence(
    _evidence('CHANGED-AND-DUE-BACKS-UP'),
    'a changed store past the interval backs up',
    () async {
      final harness = _build();
      await harness.scheduler.backupIfDue();
      harness.scheduler.noteStoreChanged();
      harness.advance(const Duration(hours: 7));

      expect(
        await harness.scheduler.backupIfDue(),
        AutomaticBackupTick.backedUp,
      );
      expect(harness.export.calls, 2);
    },
  );

  testWithEvidence(
    _evidence('FORCE-BYPASSES-INTERVAL-AND-CHANGES'),
    'Back up now works immediately on an unchanged store',
    () async {
      final harness = _build();
      await harness.scheduler.backupIfDue();

      expect(
        await harness.scheduler.backupIfDue(force: true),
        AutomaticBackupTick.backedUp,
      );
      expect(harness.export.calls, 2);
    },
  );

  testWithEvidence(
    _evidence('FAILURE-KEEPS-RETRYING'),
    'a failed backup leaves the store dirty so the next tick retries',
    () async {
      final harness = _build(minimum: Duration.zero);
      harness.export.fail = true;

      expect(await harness.scheduler.backupIfDue(), AutomaticBackupTick.failed);

      // The dangerous bug is clearing the dirty flag on failure: the scheduler
      // would then report noChanges forever and never back up again.
      harness.export.fail = false;
      expect(
        await harness.scheduler.backupIfDue(),
        AutomaticBackupTick.backedUp,
      );
    },
  );

  testWithEvidence(
    _evidence('FAILURE-DOES-NOT-WEDGE-THE-RUNNING-FLAG'),
    'a failed backup does not leave the scheduler permanently busy',
    () async {
      final harness = _build(minimum: Duration.zero);
      harness.export.fail = true;

      await harness.scheduler.backupIfDue();

      expect(harness.scheduler.isRunning, isFalse);
    },
  );

  testWithEvidence(
    _evidence('CONCURRENT-TICK-IS-DROPPED'),
    'a tick arriving mid-run is dropped, not queued',
    () async {
      final harness = _build(minimum: Duration.zero);
      harness.export.gate = Completer<void>();

      final Future<AutomaticBackupTick> first = harness.scheduler.backupIfDue();
      // The first run is parked inside exportNow.
      await Future<void>.delayed(Duration.zero);
      expect(harness.scheduler.isRunning, isTrue);

      final AutomaticBackupTick second = await harness.scheduler.backupIfDue();
      expect(second, AutomaticBackupTick.alreadyRunning);

      harness.export.gate!.complete();
      expect(await first, AutomaticBackupTick.backedUp);
      // Two concurrent exports would snapshot the same generation twice.
      expect(harness.export.calls, 1);
    },
  );

  testWithEvidence(
    _evidence('OUTCOME-IS-REPORTED'),
    'the last outcome is retained so a surface can explain itself',
    () async {
      final harness = _build();

      expect(harness.scheduler.lastOutcome, isNull);
      await harness.scheduler.backupIfDue();
      expect(harness.scheduler.lastOutcome, AutomaticBackupTick.backedUp);
      await harness.scheduler.backupIfDue();
      expect(harness.scheduler.lastOutcome, AutomaticBackupTick.noChanges);
    },
  );

  testWithEvidence(
    _evidence('DRIVER-DISPOSES-ITS-TIMER'),
    'the timer driver can be started and stopped without leaking',
    () async {
      final harness = _build();
      final TimerAutomaticBackupDriver driver = TimerAutomaticBackupDriver(
        scheduler: harness.scheduler,
        tickInterval: const Duration(milliseconds: 10),
      );

      driver.start();
      // Restarting must replace rather than stack timers.
      driver.start();
      driver.dispose();
      driver.dispose();
    },
  );
}
