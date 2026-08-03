/// Additional coverage for the sync scheduler: the debounce-window guard and
/// the observable state getters the host reads (R-SYNC-005, design.md §14).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/application/sync_scheduler.dart';
import 'package:forge/features/sync/domain/sync_backoff.dart';
import 'package:forge/features/sync/domain/sync_connectivity.dart';

import '../helpers/evidence.dart';
import '../helpers/fake_clock.dart';
import '../helpers/fake_jitter_entropy.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-SCHED-MORE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.6'),
  requirements: <RequirementId>[RequirementId('R-SYNC-005')],
);

const SyncEnvironment _online = SyncEnvironment(
  connectivity: Connectivity.unmetered,
);

FullJitterBackoff _backoff() => FullJitterBackoff(
  base: const Duration(seconds: 1),
  cap: const Duration(seconds: 30),
);

SyncScheduler _scheduler({
  FakeMonotonicClock? clock,
  Duration debounceWindow = const Duration(seconds: 2),
}) => SyncScheduler(
  clock: clock ?? FakeMonotonicClock(),
  backoff: _backoff(),
  entropy: SeededJitterEntropy(1),
  debounceWindow: debounceWindow,
  environment: _online,
);

void main() {
  group('SyncScheduler construction', () {
    testWithEvidence(
      _evidence('NON-POSITIVE-DEBOUNCE-REJECTED'),
      'a non-positive debounce window is rejected at construction',
      () {
        expect(
          () => _scheduler(debounceWindow: Duration.zero),
          throwsA(isA<ArgumentError>()),
        );
        expect(
          () => _scheduler(debounceWindow: const Duration(seconds: -1)),
          throwsA(isA<ArgumentError>()),
        );
      },
    );
  });

  group('SyncScheduler observable state', () {
    testWithEvidence(
      _evidence('EXPOSES-ENVIRONMENT-AND-FLAGS'),
      'the scheduler exposes its environment, in-flight, and scheduled-work '
      'state to the host',
      () {
        final SyncScheduler scheduler = _scheduler();
        // Environment snapshot is observable.
        expect(scheduler.environment, _online);
        // Nothing scheduled or in flight on a fresh scheduler.
        expect(scheduler.hasScheduledWork, isFalse);
        expect(scheduler.isInFlight, isFalse);

        // A manual trigger schedules work that is now observable.
        scheduler.requestManualSync();
        expect(scheduler.hasScheduledWork, isTrue);
        expect(scheduler.isInFlight, isFalse);

        // Polling runnable work marks an attempt in flight.
        scheduler.pollDueWork();
        expect(scheduler.isInFlight, isTrue);
        expect(scheduler.hasScheduledWork, isFalse);
      },
    );
  });
}
