/// Generated runtime scheduling traces for Task 3.6 / Correctness Property 4.
///
/// **Validates: Requirements 2.3, 2.4, 2.5, 3.7, 3.9**
library;

import 'dart:async';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/application/sync_runtime_host.dart';
import 'package:forge/features/sync/application/sync_scheduler.dart';
import 'package:forge/features/sync/domain/sync_backoff.dart';
import 'package:forge/features/sync/domain/sync_connectivity.dart';
import 'package:forge/features/sync/domain/sync_trigger.dart';

import '../helpers/evidence.dart';
import '../helpers/fake_clock.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-RUNTIME-PROP-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.6'),
  requirements: <RequirementId>[
    RequirementId('R-GEN-001'),
    RequirementId('R-SYNC-005'),
    RequirementId('NFR-PERF-001'),
    RequirementId('NFR-PERF-004'),
    RequirementId('NFR-PERF-005'),
    RequirementId('NFR-REL-004'),
    RequirementId('NFR-UX-001'),
  ],
);

const SyncEnvironment _online = SyncEnvironment(
  connectivity: Connectivity.unmetered,
);

final class _ZeroEntropy implements JitterEntropy {
  const _ZeroEntropy();

  @override
  int nextBelow(int boundExclusive) => 0;
}

SyncScheduler _scheduler(FakeMonotonicClock clock) => SyncScheduler(
  clock: clock,
  backoff: FullJitterBackoff(
    base: const Duration(seconds: 1),
    cap: const Duration(seconds: 30),
  ),
  entropy: const _ZeroEntropy(),
  environment: _online,
);

final class _Wake implements SyncRuntimeWakeHandle {
  _Wake(this.delay, this._callback);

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
}

final class _WakeFactory {
  final List<_Wake> wakes = <_Wake>[];
  int maxActive = 0;

  SyncRuntimeWakeHandle create(Duration delay, void Function() callback) {
    final _Wake wake = _Wake(delay, callback);
    wakes.add(wake);
    final int activeCount = active.length;
    if (activeCount > maxActive) {
      maxActive = activeCount;
    }
    return wake;
  }

  List<_Wake> get active => wakes
      .where((_Wake wake) => !wake.canceled && !wake.fired)
      .toList(growable: false);
}

final class _GatedEngine {
  _GatedEngine(this._firstGate, {this.alwaysFail = false});

  final Completer<void>? _firstGate;
  final bool alwaysFail;
  final List<SyncWorkKind> calls = <SyncWorkKind>[];
  int concurrent = 0;
  int maxConcurrent = 0;

  SyncRuntimeEngineCalls get callbacks => SyncRuntimeEngineCalls(
    push: () => _run(SyncWorkKind.push),
    pull: () => _run(SyncWorkKind.pull),
    pushAndPull: () => _run(SyncWorkKind.pushAndPull),
  );

  Future<void> _run(SyncWorkKind kind) async {
    calls.add(kind);
    concurrent += 1;
    if (concurrent > maxConcurrent) {
      maxConcurrent = concurrent;
    }
    try {
      if (calls.length == 1) {
        final Completer<void>? gate = _firstGate;
        if (gate != null) {
          await gate.future;
        }
      }
      if (alwaysFail) {
        throw StateError('synthetic retryable failure');
      }
    } finally {
      concurrent -= 1;
    }
  }
}

Future<void> _flushAsync() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

void main() {
  testWithEvidence(
    _evidence('GENERATED-COALESCED-FOLLOW-UP'),
    'generated in-flight trigger bursts retain exactly one coalesced follow-up',
    () async {
      final List<SyncTriggerSource> generatedSources = <SyncTriggerSource>[
        SyncTriggerSource.appResume,
        SyncTriggerSource.appBackground,
        SyncTriggerSource.localEdit,
        SyncTriggerSource.realtimeHint,
        SyncTriggerSource.manual,
        SyncTriggerSource.idle,
      ];

      for (int seed = 0; seed < 150; seed += 1) {
        final Random random = Random(seed);
        final FakeMonotonicClock clock = FakeMonotonicClock();
        final Completer<void> firstGate = Completer<void>();
        final _GatedEngine engine = _GatedEngine(firstGate);
        final _WakeFactory wakes = _WakeFactory();
        final SyncRuntimeHost host = SyncRuntimeHost(
          clock: clock,
          wakeFactory: wakes.create,
          limits: SyncRuntimeLimits(
            maxAttemptsPerWakeCycle: 2,
            maxImmediateWakeupsPerCycle: 1,
          ),
          binding: SyncRuntimeBinding(
            scheduler: _scheduler(clock),
            engine: engine.callbacks,
          ),
        );

        host.trigger(SyncTriggerSource.appLaunch);
        expect(engine.calls, <SyncWorkKind>[SyncWorkKind.pushAndPull]);

        // Guarantee due follow-up demand, then add a generated compatible burst.
        host.trigger(SyncTriggerSource.appResume);
        final int eventCount = 1 + random.nextInt(30);
        for (int i = 0; i < eventCount; i += 1) {
          host.trigger(
            generatedSources[random.nextInt(generatedSources.length)],
          );
        }
        expect(engine.calls, hasLength(1), reason: 'second flight seed=$seed');
        expect(engine.maxConcurrent, 1, reason: 'overlap seed=$seed');

        firstGate.complete();
        await _flushAsync();
        expect(wakes.active, hasLength(1), reason: 'lost wake seed=$seed');
        expect(wakes.active.single.delay, Duration.zero);
        wakes.active.single.fire();
        await _flushAsync();

        expect(engine.calls, hasLength(2), reason: 'lost trigger seed=$seed');
        expect(engine.calls.last, SyncWorkKind.pushAndPull);
        expect(engine.maxConcurrent, 1, reason: 'overlap seed=$seed');
        expect(wakes.maxActive, 1, reason: 'multiple timers seed=$seed');

        // Further microtasks cannot invent a duplicate exchange.
        await _flushAsync();
        expect(engine.calls, hasLength(2), reason: 'duplicate seed=$seed');
        await host.dispose();
      }
    },
  );

  testWithEvidence(
    _evidence('ZERO-JITTER-FAULT-LOOP-BOUNDED'),
    'zero-jitter failures exhaust immediate work without an endless wake loop',
    () async {
      for (int seed = 0; seed < 100; seed += 1) {
        final FakeMonotonicClock clock = FakeMonotonicClock();
        final _GatedEngine engine = _GatedEngine(null, alwaysFail: true);
        final _WakeFactory wakes = _WakeFactory();
        final SyncRuntimeHost host = SyncRuntimeHost(
          clock: clock,
          wakeFactory: wakes.create,
          limits: SyncRuntimeLimits(
            maxAttemptsPerWakeCycle: 2,
            maxImmediateWakeupsPerCycle: 1,
          ),
          binding: SyncRuntimeBinding(
            scheduler: _scheduler(clock),
            engine: engine.callbacks,
          ),
        );

        host.trigger(SyncTriggerSource.appLaunch);
        await _flushAsync();
        expect(engine.calls, hasLength(1), reason: 'seed=$seed');
        final _Wake immediate = wakes.active.singleWhere(
          (_Wake wake) => wake.delay == Duration.zero,
        );
        immediate.fire();
        await _flushAsync();

        expect(engine.calls, hasLength(2), reason: 'seed=$seed');
        expect(engine.maxConcurrent, 1, reason: 'seed=$seed');
        expect(wakes.maxActive, 1, reason: 'seed=$seed');
        expect(
          wakes.active.where((_Wake wake) => wake.delay == Duration.zero),
          isEmpty,
          reason: 'immediate retry loop seed=$seed',
        );

        await _flushAsync();
        expect(engine.calls, hasLength(2), reason: 'fault loop seed=$seed');
        await host.dispose();
      }
    },
  );
}
