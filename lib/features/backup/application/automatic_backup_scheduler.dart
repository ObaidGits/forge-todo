/// Decides *when* an automatic backup runs (R-BACKUP-001, R-BACKUP-003).
///
/// The policy is deliberately small, because the failure modes of a backup
/// scheduler are asymmetric. Backing up too often costs disk and battery and
/// churns identical archives; backing up too rarely loses work. But the worst
/// outcome is neither: it is a scheduler that *appears* to run and does not, so
/// the user learns their backup is stale at the moment they need it.
///
/// Three rules, and each exists because of a specific way this goes wrong:
///
///  * **Not more often than [minimumInterval].** Without it, every foreground
///    event would export the entire store.
///  * **Not when nothing has changed.** An unchanged store produces an archive
///    identical in content to the last one, which spends the rotation budget and
///    pushes a genuinely useful older backup out of retention.
///  * **Never two at once.** Two concurrent exports would snapshot the same
///    generation twice and race on the escrow directory. A tick that arrives mid
///    run is dropped, not queued: the run already in flight captures the same
///    state the queued one would have.
///
/// Every outcome is reported as an [AutomaticBackupTick] rather than a bool, so a
/// surface can distinguish "not due yet" from "failed" — the two states a user
/// most needs told apart, and the two a boolean conflates.
///
/// The scheduler holds no timer of its own by default. Ticking is the caller's
/// job ([backupIfDue] on foreground, on a periodic wake, or after a large edit),
/// which keeps this class free of platform lifecycle and trivially testable.
library;

import 'dart:async';

import 'package:forge/features/backup/application/automatic_backup.dart';
import 'package:forge/features/backup/application/backup_export.dart';

/// What one scheduling tick did.
enum AutomaticBackupTick {
  /// A backup ran and a restorable pair now exists.
  backedUp,

  /// [AutomaticBackupScheduler.minimumInterval] has not elapsed since the newest
  /// surviving backup.
  notDue,

  /// Nothing has changed in the store since the last backup.
  noChanges,

  /// A backup was already running; this tick was dropped.
  alreadyRunning,

  /// The attempt failed. The previous backups are untouched.
  failed,
}

/// Applies the automatic-backup policy.
final class AutomaticBackupScheduler {
  AutomaticBackupScheduler({
    required this.service,
    required this.clock,
    this.minimumInterval = const Duration(hours: 6),
  });

  final AutomaticBackupService service;
  final DateTime Function() clock;

  /// Shortest gap between two automatic backups.
  ///
  /// Six hours: a user who loses their phone loses at most part of a day, while a
  /// heavy day of edits still produces several distinct restore points rather
  /// than one.
  final Duration minimumInterval;

  bool _running = false;

  /// Whether the store has changed since the last successful backup.
  ///
  /// Starts **true** so a fresh launch is always eligible. The alternative —
  /// starting false and waiting for a change — would mean a user who installs,
  /// restores, and then only *reads* their data for a week has no backup of it.
  bool _dirty = true;

  /// The reason the last tick declined, for a surface that wants to explain
  /// itself without re-running the policy.
  AutomaticBackupTick? _lastOutcome;

  AutomaticBackupTick? get lastOutcome => _lastOutcome;

  /// True when a backup is in flight.
  bool get isRunning => _running;

  /// Records that user data changed, making the next due tick eligible.
  ///
  /// Cheap and idempotent by design: it is called from the after-commit path, so
  /// it must cost nothing to call on every single write.
  void noteStoreChanged() {
    _dirty = true;
  }

  /// Runs a backup if the policy allows, and reports what happened.
  ///
  /// [force] bypasses the interval and change checks — the "Back up now" button —
  /// but never the concurrency guard, because two exports at once is a defect
  /// regardless of who asked.
  Future<AutomaticBackupTick> backupIfDue({bool force = false}) async {
    if (_running) {
      return _record(AutomaticBackupTick.alreadyRunning);
    }
    if (!force) {
      if (!_dirty) {
        return _record(AutomaticBackupTick.noChanges);
      }
      final DateTime? last = await service.lastSuccessfulBackupAt();
      if (last != null && clock().toUtc().difference(last) < minimumInterval) {
        return _record(AutomaticBackupTick.notDue);
      }
    }

    _running = true;
    try {
      final BackupExportSummary summary = await service.backupNow();
      // Cleared only on success. A failed attempt leaves the store dirty so the
      // next tick retries rather than concluding there is nothing to do.
      _dirty = false;
      assert(summary.fileName.isNotEmpty, 'a backup must name its archive');
      return _record(AutomaticBackupTick.backedUp);
    } on AutomaticBackupFailure {
      return _record(AutomaticBackupTick.failed);
    } finally {
      // In a `finally` because an exception escaping any other way would leave
      // the scheduler permanently convinced a backup is in flight, and it would
      // then never back up again for the life of the process.
      _running = false;
    }
  }

  AutomaticBackupTick _record(AutomaticBackupTick outcome) {
    _lastOutcome = outcome;
    return outcome;
  }
}

/// Drives [AutomaticBackupScheduler.backupIfDue] on a timer.
///
/// Split from the policy so the policy has no timer to fake: tests drive
/// [AutomaticBackupScheduler] directly, and only this thin wrapper is untested by
/// construction.
final class TimerAutomaticBackupDriver {
  TimerAutomaticBackupDriver({
    required this.scheduler,
    this.tickInterval = const Duration(minutes: 30),
  });

  final AutomaticBackupScheduler scheduler;

  /// How often the policy is *asked*, which is not how often it acts — the
  /// interval and change rules do that. Asking often is cheap and means a store
  /// that becomes eligible does not wait for a long timer to come round.
  final Duration tickInterval;

  Timer? _timer;

  void start() {
    _timer?.cancel();
    _timer = Timer.periodic(tickInterval, (Timer _) {
      // Fire-and-forget on purpose: a tick that overlaps the previous one is
      // dropped by the scheduler's own guard, so there is nothing to await here.
      unawaited(scheduler.backupIfDue());
    });
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// Releases the timer. Named for the disposal contract the fitness gate checks.
  void dispose() => stop();
}
