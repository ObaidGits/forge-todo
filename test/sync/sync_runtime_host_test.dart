/// Lifecycle ownership and trigger wiring tests for the SyncScheduler host.
///
/// Local tasks: sync-live-convergence-hardening 3.4, 3.5, and 3.6.
/// Canonical tasks: 3.3, 8.4, 9.2, 9.4, 9.6, 9.9, 12.2, and 12.3.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/application/sync_runtime_host.dart';
import 'package:forge/features/sync/application/sync_scheduler.dart';
import 'package:forge/features/sync/domain/sync_backoff.dart';
import 'package:forge/features/sync/domain/sync_connectivity.dart';
import 'package:forge/features/sync/domain/sync_trigger.dart';

import '../helpers/evidence.dart';
import '../helpers/fake_clock.dart';
import '../helpers/fake_jitter_entropy.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-RUNTIME-HOST-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.6'),
  requirements: <RequirementId>[
    RequirementId('R-GEN-001'),
    RequirementId('R-SYNC-001'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-SYNC-005'),
    RequirementId('NFR-PERF-005'),
    RequirementId('NFR-REL-004'),
    RequirementId('NFR-UX-001'),
  ],
);

const SyncEnvironment _online = SyncEnvironment(
  connectivity: Connectivity.unmetered,
);
const SyncEnvironment _offline = SyncEnvironment(
  connectivity: Connectivity.offline,
);
const SyncEnvironment _restricted = SyncEnvironment(
  connectivity: Connectivity.metered,
  dataSaverEnabled: true,
);

SyncScheduler _scheduler(
  FakeMonotonicClock clock, {
  SyncEnvironment environment = _online,
}) => SyncScheduler(
  clock: clock,
  backoff: FullJitterBackoff(
    base: const Duration(seconds: 1),
    cap: const Duration(seconds: 30),
  ),
  entropy: SeededJitterEntropy(37),
  environment: environment,
);

final class _RecordingEngine {
  int pushes = 0;
  int pulls = 0;
  int pushAndPulls = 0;
  int failingPushAndPulls = 0;
  Completer<void>? pushGate;
  Completer<void>? pushAndPullGate;

  SyncRuntimeEngineCalls get calls => SyncRuntimeEngineCalls(
    push: () async {
      pushes += 1;
      final Completer<void>? gate = pushGate;
      if (gate != null) {
        await gate.future;
      }
    },
    pull: () async {
      pulls += 1;
    },
    pushAndPull: () async {
      pushAndPulls += 1;
      final Completer<void>? gate = pushAndPullGate;
      if (gate != null) {
        await gate.future;
      }
      if (failingPushAndPulls > 0) {
        failingPushAndPulls -= 1;
        throw StateError('synthetic exchange failure');
      }
    },
  );

  int get totalCalls => pushes + pulls + pushAndPulls;
}

final class _FakeWake implements SyncRuntimeWakeHandle {
  _FakeWake(this.delay, this._callback);

  final Duration delay;
  final void Function() _callback;
  bool canceled = false;
  bool fired = false;

  @override
  void cancel() {
    canceled = true;
  }

  void fire() {
    if (canceled || fired) {
      return;
    }
    fired = true;
    _callback();
  }

  void fireEvenIfCanceled() {
    fired = true;
    _callback();
  }
}

final class _FakeWakeFactory {
  final List<_FakeWake> wakes = <_FakeWake>[];

  SyncRuntimeWakeHandle create(Duration delay, void Function() callback) {
    final _FakeWake wake = _FakeWake(delay, callback);
    wakes.add(wake);
    return wake;
  }

  List<_FakeWake> get active => wakes
      .where((_FakeWake wake) => !wake.canceled && !wake.fired)
      .toList(growable: false);
}

Future<void> _flushAsync() => Future<void>.delayed(Duration.zero);

void main() {
  group('SyncRuntimeHost independent triggers', () {
    testWithEvidence(
      _evidence('LAUNCH-RESUME'),
      'launch and foreground resume each request push-and-pull',
      () async {
        final FakeMonotonicClock clock = FakeMonotonicClock();
        final _RecordingEngine engine = _RecordingEngine();
        final SyncRuntimeHost host = SyncRuntimeHost(
          clock: clock,
          binding: SyncRuntimeBinding(
            scheduler: _scheduler(clock),
            engine: engine.calls,
          ),
        );

        host.trigger(SyncTriggerSource.appLaunch);
        await _flushAsync();
        host.trigger(SyncTriggerSource.appResume);
        await _flushAsync();

        expect(engine.pushAndPulls, 2);
        expect(engine.pushes, 0);
        expect(engine.pulls, 0);
        await host.dispose();
      },
    );

    testWithEvidence(
      _evidence('LOCAL-COMMIT-DEBOUNCE'),
      'committed local work bursts become one push at two seconds',
      () async {
        final FakeMonotonicClock clock = FakeMonotonicClock();
        final _RecordingEngine engine = _RecordingEngine();
        final _FakeWakeFactory wakes = _FakeWakeFactory();
        final StreamController<void> commits =
            StreamController<void>.broadcast();
        final SyncRuntimeHost host = SyncRuntimeHost(
          clock: clock,
          wakeFactory: wakes.create,
          binding: SyncRuntimeBinding(
            scheduler: _scheduler(clock),
            engine: engine.calls,
            signals: SyncRuntimeSignalSources(
              committedSyncWork: commits.stream,
            ),
          ),
        );

        commits
          ..add(null)
          ..add(null)
          ..add(null);
        await _flushAsync();

        expect(engine.totalCalls, 0);
        expect(wakes.active, hasLength(1));
        expect(wakes.active.single.delay, const Duration(seconds: 2));

        clock.advance(const Duration(seconds: 2));
        wakes.active.single.fire();
        await _flushAsync();
        expect(engine.pushes, 1);
        expect(engine.totalCalls, 1);

        await host.dispose();
        await commits.close();
      },
    );

    testWithEvidence(
      _evidence('REALTIME-PULL-ONLY'),
      'realtime account hint requests ordered pull only',
      () async {
        final FakeMonotonicClock clock = FakeMonotonicClock();
        final _RecordingEngine engine = _RecordingEngine();
        final SyncRuntimeHost host = SyncRuntimeHost(
          clock: clock,
          binding: SyncRuntimeBinding(
            scheduler: _scheduler(clock),
            engine: engine.calls,
          ),
        );

        host.noteRealtimeHint();
        await _flushAsync();

        expect(engine.pulls, 1);
        expect(engine.pushes, 0);
        expect(engine.pushAndPulls, 0);
        await host.dispose();
      },
    );

    testWithEvidence(
      _evidence('RECONNECT-RESET'),
      'offline to online clears outage backoff and reconciles immediately',
      () async {
        final FakeMonotonicClock clock = FakeMonotonicClock();
        final _RecordingEngine engine = _RecordingEngine()
          ..failingPushAndPulls = 1;
        final SyncScheduler scheduler = _scheduler(clock);
        final _FakeWakeFactory wakes = _FakeWakeFactory();
        final SyncRuntimeHost host = SyncRuntimeHost(
          clock: clock,
          wakeFactory: wakes.create,
          binding: SyncRuntimeBinding(
            scheduler: scheduler,
            engine: engine.calls,
          ),
        );

        host.trigger(SyncTriggerSource.appLaunch);
        await _flushAsync();
        expect(engine.pushAndPulls, 1);
        expect(scheduler.consecutiveFailures, 1);

        host.updateEnvironment(_offline);
        host.updateEnvironment(_online);
        await _flushAsync();

        expect(engine.pushAndPulls, 2);
        expect(scheduler.consecutiveFailures, 0);
        expect(scheduler.isBackingOff(), isFalse);
        await host.dispose();
      },
    );

    testWithEvidence(
      _evidence('MANUAL-SECONDARY'),
      'manual retry survives a failing pre-existing flight and clears backoff',
      () async {
        final FakeMonotonicClock clock = FakeMonotonicClock();
        final Completer<void> firstFlight = Completer<void>();
        final _RecordingEngine engine = _RecordingEngine()
          ..pushAndPullGate = firstFlight
          ..failingPushAndPulls = 1;
        final SyncRuntimeHost host = SyncRuntimeHost(
          clock: clock,
          binding: SyncRuntimeBinding(
            scheduler: _scheduler(clock),
            engine: engine.calls,
          ),
        );

        host.trigger(SyncTriggerSource.appLaunch);
        expect(engine.pushAndPulls, 1);
        final Future<bool> manual = host.requestManualSync();
        await _flushAsync();
        expect(engine.pushAndPulls, 1);

        firstFlight.complete();
        expect(await manual, isTrue);
        expect(engine.pushAndPulls, 2);
        await host.dispose();
      },
    );
  });

  group('SyncRuntimeHost fallback and foreground state', () {
    testWithEvidence(
      _evidence('FALLBACK-FAKE-CLOCK'),
      'fallback pulls once then re-arms from current fake-clock state',
      () async {
        final FakeMonotonicClock clock = FakeMonotonicClock();
        final _RecordingEngine engine = _RecordingEngine();
        final _FakeWakeFactory wakes = _FakeWakeFactory();
        final SyncRuntimeHost host = SyncRuntimeHost(
          clock: clock,
          wakeFactory: wakes.create,
          binding: SyncRuntimeBinding(
            scheduler: _scheduler(clock),
            engine: engine.calls,
          ),
        );

        expect(wakes.active, hasLength(1));
        expect(wakes.active.single.delay, const Duration(seconds: 30));
        clock.advance(const Duration(seconds: 95));
        wakes.active.single.fire();
        await _flushAsync();

        expect(engine.pulls, 1);
        expect(engine.totalCalls, 1);
        expect(wakes.active, hasLength(1));
        expect(wakes.active.single.delay, const Duration(seconds: 30));
        await host.dispose();
      },
    );

    testWithEvidence(
      _evidence('REALTIME-LOSS'),
      'losing realtime availability re-arms fallback within 30 seconds',
      () async {
        final FakeMonotonicClock clock = FakeMonotonicClock();
        final _RecordingEngine engine = _RecordingEngine();
        final _FakeWakeFactory wakes = _FakeWakeFactory();
        final StreamController<bool> availability = StreamController<bool>();
        final SyncRuntimeHost host = SyncRuntimeHost(
          clock: clock,
          wakeFactory: wakes.create,
          initiallyRealtimeAvailable: true,
          binding: SyncRuntimeBinding(
            scheduler: _scheduler(clock),
            engine: engine.calls,
            signals: SyncRuntimeSignalSources(
              realtimeAvailability: availability.stream,
            ),
          ),
        );

        expect(wakes.active, isEmpty);
        await availability.close();
        await _flushAsync();
        expect(wakes.active.single.delay, const Duration(seconds: 30));
        clock.advance(const Duration(seconds: 30));
        wakes.active.single.fire();
        await _flushAsync();
        expect(engine.pulls, 1);
        await host.dispose();
      },
    );

    testWithEvidence(
      _evidence('BACKGROUND-DEGRADATION'),
      'background cancels fixed cadence and keeps restricted flush best effort',
      () async {
        final FakeMonotonicClock clock = FakeMonotonicClock();
        final _RecordingEngine engine = _RecordingEngine();
        final _FakeWakeFactory wakes = _FakeWakeFactory();
        final SyncRuntimeHost host = SyncRuntimeHost(
          clock: clock,
          wakeFactory: wakes.create,
          binding: SyncRuntimeBinding(
            scheduler: _scheduler(clock, environment: _restricted),
            engine: engine.calls,
          ),
        );

        expect(wakes.active, hasLength(1));
        host.setForegroundActive(false);
        expect(wakes.active, isEmpty);

        host.trigger(SyncTriggerSource.appBackground);
        await _flushAsync();
        expect(engine.totalCalls, 0);
        expect(wakes.active, isEmpty);

        host.setForegroundActive(true);
        host.trigger(SyncTriggerSource.appResume);
        await _flushAsync();
        expect(engine.pushAndPulls, 1);
        await host.dispose();
      },
    );

    testWithEvidence(
      _evidence('BATTERY-DEFERS-BACKGROUND-ONLY'),
      'battery signal defers background work but not foreground reconcile',
      () async {
        final FakeMonotonicClock clock = FakeMonotonicClock();
        final _RecordingEngine engine = _RecordingEngine();
        final StreamController<bool> battery = StreamController<bool>();
        final SyncRuntimeHost host = SyncRuntimeHost(
          clock: clock,
          binding: SyncRuntimeBinding(
            scheduler: _scheduler(clock),
            engine: engine.calls,
            signals: SyncRuntimeSignalSources(
              batteryConstraintChanges: battery.stream,
            ),
          ),
        );

        battery.add(true);
        await _flushAsync();
        host.trigger(SyncTriggerSource.appBackground);
        await _flushAsync();
        expect(engine.totalCalls, 0);

        host.trigger(SyncTriggerSource.appResume);
        await _flushAsync();
        expect(engine.pushAndPulls, 1);

        await host.dispose();
        await battery.close();
      },
    );
  });

  group('SyncRuntimeHost bounded execution', () {
    testWithEvidence(
      _evidence('MAPS-DUE-WORK'),
      'maps each due work kind to one matching bounded engine call',
      () async {
        final FakeMonotonicClock clock = FakeMonotonicClock();
        final _RecordingEngine engine = _RecordingEngine();
        final SyncRuntimeHost host = SyncRuntimeHost(
          clock: clock,
          binding: SyncRuntimeBinding(
            scheduler: _scheduler(clock),
            engine: engine.calls,
          ),
        );

        host.trigger(SyncTriggerSource.appBackground);
        await _flushAsync();
        expect(engine.pushes, 1);

        host.trigger(SyncTriggerSource.realtimeHint);
        await _flushAsync();
        expect(engine.pulls, 1);

        host.trigger(SyncTriggerSource.appLaunch);
        await _flushAsync();
        expect(engine.pushAndPulls, 1);
        expect(engine.totalCalls, 3);

        await host.dispose();
      },
    );

    testWithEvidence(
      _evidence('RETAINS-BURST-FOLLOW-UP'),
      'coalesces a mixed in-flight burst into one retained follow-up',
      () async {
        final FakeMonotonicClock clock = FakeMonotonicClock();
        final _RecordingEngine engine = _RecordingEngine();
        final Completer<void> gate = Completer<void>();
        engine.pushAndPullGate = gate;
        final _FakeWakeFactory wakes = _FakeWakeFactory();
        final SyncRuntimeHost host = SyncRuntimeHost(
          clock: clock,
          wakeFactory: wakes.create,
          binding: SyncRuntimeBinding(
            scheduler: _scheduler(clock),
            engine: engine.calls,
          ),
        );

        host.trigger(SyncTriggerSource.appLaunch);
        expect(engine.pushAndPulls, 1);
        host
          ..trigger(SyncTriggerSource.appResume)
          ..trigger(SyncTriggerSource.realtimeHint)
          ..trigger(SyncTriggerSource.localEdit);
        expect(engine.totalCalls, 1);

        gate.complete();
        await _flushAsync();
        expect(wakes.active, hasLength(1));
        expect(wakes.active.single.delay, Duration.zero);

        wakes.active.single.fire();
        await _flushAsync();
        expect(engine.pushAndPulls, 2);
        expect(engine.totalCalls, 2);
        await host.dispose();
      },
    );
  });

  group('SyncRuntimeHost lifecycle ownership', () {
    testWithEvidence(
      _evidence('DISPOSAL-SETTLES'),
      'disposal cancels timer and subscriptions and awaits in-flight work',
      () async {
        final FakeMonotonicClock clock = FakeMonotonicClock();
        final _RecordingEngine engine = _RecordingEngine();
        final Completer<void> pushGate = Completer<void>();
        engine.pushGate = pushGate;
        final _FakeWakeFactory wakes = _FakeWakeFactory();
        final StreamController<SyncTriggerSource> lifecycle =
            StreamController<SyncTriggerSource>.broadcast();
        final StreamController<SyncEnvironment> connectivity =
            StreamController<SyncEnvironment>.broadcast();
        final StreamController<void> commits =
            StreamController<void>.broadcast();
        final SyncRuntimeHost host = SyncRuntimeHost(
          clock: clock,
          wakeFactory: wakes.create,
          binding: SyncRuntimeBinding(
            scheduler: _scheduler(clock),
            engine: engine.calls,
            signals: SyncRuntimeSignalSources(
              lifecycleTriggers: lifecycle.stream,
              connectivityChanges: connectivity.stream,
              committedSyncWork: commits.stream,
            ),
          ),
        );

        commits.add(null);
        await _flushAsync();
        expect(wakes.active, hasLength(1));

        lifecycle.add(SyncTriggerSource.appBackground);
        await _flushAsync();
        expect(engine.pushes, 1);
        expect(host.isInFlight, isTrue);

        bool disposalCompleted = false;
        final Future<void> disposal = host.dispose().then((_) {
          disposalCompleted = true;
        });
        await _flushAsync();
        expect(disposalCompleted, isFalse);
        expect(wakes.active, isEmpty);

        lifecycle.add(SyncTriggerSource.appLaunch);
        connectivity.add(_online);
        commits.add(null);
        pushGate.complete();
        await disposal;
        expect(disposalCompleted, isTrue);
        expect(host.isClosed, isTrue);
        expect(engine.totalCalls, 1);

        await lifecycle.close();
        await connectivity.close();
        await commits.close();
      },
    );

    testWithEvidence(
      _evidence('LOCK-UNLOCK'),
      'lock holds queued foreground work until unlock re-arms it',
      () async {
        final FakeMonotonicClock clock = FakeMonotonicClock();
        final _RecordingEngine engine = _RecordingEngine();
        final _FakeWakeFactory wakes = _FakeWakeFactory();
        final SyncRuntimeHost host = SyncRuntimeHost(
          clock: clock,
          wakeFactory: wakes.create,
          binding: SyncRuntimeBinding(
            scheduler: _scheduler(clock),
            engine: engine.calls,
          ),
        );

        await host.setUnlocked(false);
        host.trigger(SyncTriggerSource.appResume);
        await _flushAsync();
        expect(engine.totalCalls, 0);
        expect(wakes.active, isEmpty);

        await host.setUnlocked(true);
        expect(wakes.active, hasLength(1));
        expect(wakes.active.single.delay, Duration.zero);
        wakes.active.single.fire();
        await _flushAsync();
        expect(engine.pushAndPulls, 1);
        await host.dispose();
      },
    );

    testWithEvidence(
      _evidence('SIGN-OUT-SUSPENDS'),
      'sign-out suspension rejects later automatic and manual triggers',
      () async {
        final FakeMonotonicClock clock = FakeMonotonicClock();
        final _RecordingEngine engine = _RecordingEngine();
        final SyncRuntimeHost host = SyncRuntimeHost(
          clock: clock,
          binding: SyncRuntimeBinding(
            scheduler: _scheduler(clock),
            engine: engine.calls,
          ),
        );

        await host.suspendAndSettle();
        host
          ..trigger(SyncTriggerSource.appLaunch)
          ..noteRealtimeHint();
        expect(await host.requestManualSync(), isFalse);
        await _flushAsync();
        expect(engine.totalCalls, 0);
        await host.dispose();
      },
    );

    testWithEvidence(
      _evidence('RESTART'),
      'restart ignores old wakes and launch drives only the new host',
      () async {
        final FakeMonotonicClock clock = FakeMonotonicClock();
        final _RecordingEngine oldEngine = _RecordingEngine();
        final _FakeWakeFactory oldWakes = _FakeWakeFactory();
        final SyncRuntimeHost oldHost = SyncRuntimeHost(
          clock: clock,
          wakeFactory: oldWakes.create,
          binding: SyncRuntimeBinding(
            scheduler: _scheduler(clock),
            engine: oldEngine.calls,
          ),
        );
        final _FakeWake staleWake = oldWakes.active.single;
        await oldHost.dispose();

        final _RecordingEngine newEngine = _RecordingEngine();
        final SyncRuntimeHost newHost = SyncRuntimeHost(
          clock: clock,
          binding: SyncRuntimeBinding(
            scheduler: _scheduler(clock),
            engine: newEngine.calls,
          ),
        );
        staleWake.fireEvenIfCanceled();
        newHost.trigger(SyncTriggerSource.appLaunch);
        await _flushAsync();

        expect(oldEngine.totalCalls, 0);
        expect(newEngine.pushAndPulls, 1);
        await newHost.dispose();
      },
    );

    testWithEvidence(
      _evidence('GENERATION-REBIND'),
      'generation rebind settles old work before new resources become active',
      () async {
        final FakeMonotonicClock clock = FakeMonotonicClock();
        final _RecordingEngine oldEngine = _RecordingEngine();
        final Completer<void> oldGate = Completer<void>();
        oldEngine.pushGate = oldGate;
        final _RecordingEngine newEngine = _RecordingEngine();
        final SyncRuntimeHost host = SyncRuntimeHost(
          clock: clock,
          binding: SyncRuntimeBinding(
            scheduler: _scheduler(clock),
            engine: oldEngine.calls,
          ),
        );

        host.trigger(SyncTriggerSource.appBackground);
        expect(oldEngine.pushes, 1);

        bool rebound = false;
        final Future<void> rebind = host
            .rebindGeneration(
              SyncRuntimeBinding(
                scheduler: _scheduler(clock),
                engine: newEngine.calls,
              ),
            )
            .then((_) {
              rebound = true;
            });
        await _flushAsync();
        expect(rebound, isFalse);
        host.trigger(SyncTriggerSource.appLaunch);
        expect(newEngine.totalCalls, 0);

        oldGate.complete();
        await rebind;
        expect(rebound, isTrue);
        expect(oldEngine.totalCalls, 1);

        host.trigger(SyncTriggerSource.appLaunch);
        await _flushAsync();
        expect(newEngine.pushAndPulls, 1);
        expect(oldEngine.totalCalls, 1);
        await host.dispose();
      },
    );

    testWithEvidence(
      _evidence('NO-USE-AFTER-CLOSE'),
      'stale timers, signals, and direct triggers cannot use a closed binding',
      () async {
        final FakeMonotonicClock clock = FakeMonotonicClock();
        final _RecordingEngine engine = _RecordingEngine();
        final _FakeWakeFactory wakes = _FakeWakeFactory();
        final StreamController<SyncTriggerSource> lifecycle =
            StreamController<SyncTriggerSource>.broadcast();
        final SyncRuntimeBinding binding = SyncRuntimeBinding(
          scheduler: _scheduler(clock),
          engine: engine.calls,
          signals: SyncRuntimeSignalSources(
            lifecycleTriggers: lifecycle.stream,
          ),
        );
        final SyncRuntimeHost host = SyncRuntimeHost(
          clock: clock,
          wakeFactory: wakes.create,
          binding: binding,
        );

        host.trigger(SyncTriggerSource.localEdit);
        expect(wakes.active, hasLength(1));
        final _FakeWake staleWake = wakes.active.single;

        await host.dispose();
        expect(staleWake.canceled, isTrue);

        staleWake.fireEvenIfCanceled();
        lifecycle.add(SyncTriggerSource.appLaunch);
        host.trigger(SyncTriggerSource.appLaunch);
        host.updateEnvironment(_online);
        await _flushAsync();
        expect(engine.totalCalls, 0);

        await expectLater(
          host.rebindGeneration(binding),
          throwsA(isA<StateError>()),
        );
        await lifecycle.close();
      },
    );
  });

  testWithEvidence(
    _evidence('LIMITS-REQUIRE-FOLLOW-UP-BUDGET'),
    'runtime limits preserve one bounded in-flight follow-up',
    () {
      expect(
        () => SyncRuntimeLimits(maxAttemptsPerWakeCycle: 1),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => SyncRuntimeLimits(maxImmediateWakeupsPerCycle: 0),
        throwsA(isA<ArgumentError>()),
      );
    },
  );

  testWithEvidence(
    _evidence('RANDOM-JITTER-BOUNDS'),
    'production jitter entropy stays inside every requested bound',
    () {
      final RandomJitterEntropy entropy = RandomJitterEntropy();
      expect(entropy.nextBelow(0), 0);
      expect(entropy.nextBelow(-1), 0);
      for (int i = 0; i < 200; i += 1) {
        expect(entropy.nextBelow(17), inInclusiveRange(0, 16));
      }
    },
  );
}
