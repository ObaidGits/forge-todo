/// Lifecycle-owned production host for the pure [SyncScheduler].
///
/// The scheduler owns policy only. This host owns the impure runtime resources
/// needed to apply that policy: one wake timer, lifecycle/connectivity/commit/
/// realtime subscriptions, and one bounded engine call in flight. Generation
/// switches, sign-out, unlink, lock, and process teardown suspend this host and
/// await the current call before generation-scoped resources may close.
///
/// Task trace: sync-live-convergence-hardening 3.4, 3.5, and 3.6; canonical
/// tasks 3.3, 8.4, 9.2, 9.4, 9.6, 9.9, 12.2, and 12.3. Requirements:
/// R-GEN-001, R-SYNC-001, R-SYNC-003, R-SYNC-005, NFR-PERF-001,
/// NFR-PERF-004, NFR-PERF-005, NFR-REL-004, and NFR-UX-001.
library;

// Public named constructor parameters intentionally stay non-private. Signal
// subscriptions are generation fields and are all awaited before rebind or
// disposal.
// ignore_for_file: cancel_subscriptions, prefer_initializing_formals

import 'dart:async';
import 'dart:math';

import 'package:forge/core/domain/clock.dart';
import 'package:forge/features/sync/application/sync_scheduler.dart';
import 'package:forge/features/sync/domain/sync_backoff.dart';
import 'package:forge/features/sync/domain/sync_connectivity.dart';
import 'package:forge/features/sync/domain/sync_trigger.dart';

/// One engine entry point. Each callback must already enforce its own page,
/// group, and byte ceilings; the host invokes at most one callback per wake.
typedef SyncRuntimeEngineCall = Future<void> Function();

/// One adapter-side read of current connectivity constraints.
///
/// The host invokes this only from its single one-shot wake. The reader owns no
/// cadence and may therefore use platform APIs without becoming a second timer
/// or subscription owner.
typedef SyncRuntimeEnvironmentReader = Future<SyncEnvironment> Function();

/// Redaction-safe observer for a failed runtime call or signal stream.
typedef SyncRuntimeFailureSink =
    void Function(Object error, StackTrace stackTrace);

/// Engine calls available to one generation binding.
///
/// Callbacks keep Supabase and concrete transport types in infrastructure while
/// this application owner deals only in [SyncWorkKind].
final class SyncRuntimeEngineCalls {
  const SyncRuntimeEngineCalls({
    required this.push,
    required this.pull,
    required this.pushAndPull,
  });

  final SyncRuntimeEngineCall push;
  final SyncRuntimeEngineCall pull;
  final SyncRuntimeEngineCall pushAndPull;
}

/// Optional app-owned signal streams for one generation.
///
/// Concrete lifecycle, connectivity, after-commit, and realtime adapters map
/// onto these framework-free values outside this file. Realtime payloads never
/// cross this boundary: only an IDs-free hint and availability state do.
final class SyncRuntimeSignalSources {
  const SyncRuntimeSignalSources({
    this.lifecycleTriggers,
    this.connectivityChanges,
    this.batteryConstraintChanges,
    this.committedSyncWork,
    this.realtimeHints,
    this.realtimeAvailability,
  });

  final Stream<SyncTriggerSource>? lifecycleTriggers;
  final Stream<SyncEnvironment>? connectivityChanges;

  /// Optional low-power signal. `true` defers only work the scheduler has
  /// classified as background/opportunistic; it never drops queued demand.
  final Stream<bool>? batteryConstraintChanges;

  final Stream<void>? committedSyncWork;
  final Stream<void>? realtimeHints;
  final Stream<bool>? realtimeAvailability;
}

/// Scheduler, bounded engine calls, and signal sources for one DB generation.
final class SyncRuntimeBinding {
  const SyncRuntimeBinding({
    required this.scheduler,
    required this.engine,
    this.signals = const SyncRuntimeSignalSources(),
    this.environmentReader,
  });

  final SyncScheduler scheduler;
  final SyncRuntimeEngineCalls engine;
  final SyncRuntimeSignalSources signals;
  final SyncRuntimeEnvironmentReader? environmentReader;
}

/// Cancel handle for the host's single external wake.
///
/// Abstracted only so disposal and stale-callback behavior are deterministic in
/// synthetic host tests. Production uses a single [Timer].
abstract interface class SyncRuntimeWakeHandle {
  void cancel();
}

typedef SyncRuntimeWakeFactory =
    SyncRuntimeWakeHandle Function(Duration delay, void Function() callback);

/// Hard limits for one externally initiated wake cycle.
///
/// One cycle may run an initial exchange plus one retained in-flight follow-up.
/// Immediate self-wakes are separately capped so zero-delay full jitter or a
/// stream of faults cannot form an endless retry loop. Positive-delay wakes and
/// later external triggers start a fresh bounded cycle.
final class SyncRuntimeLimits {
  factory SyncRuntimeLimits({
    int maxAttemptsPerWakeCycle = 2,
    int maxImmediateWakeupsPerCycle = 1,
  }) {
    if (maxAttemptsPerWakeCycle < 2) {
      throw ArgumentError.value(
        maxAttemptsPerWakeCycle,
        'maxAttemptsPerWakeCycle',
        'Must allow the initial attempt and one retained follow-up.',
      );
    }
    if (maxImmediateWakeupsPerCycle < 1) {
      throw ArgumentError.value(
        maxImmediateWakeupsPerCycle,
        'maxImmediateWakeupsPerCycle',
        'Must allow one retained follow-up wake.',
      );
    }
    return SyncRuntimeLimits._(
      maxAttemptsPerWakeCycle: maxAttemptsPerWakeCycle,
      maxImmediateWakeupsPerCycle: maxImmediateWakeupsPerCycle,
    );
  }

  const SyncRuntimeLimits._({
    required this.maxAttemptsPerWakeCycle,
    required this.maxImmediateWakeupsPerCycle,
  });

  static const SyncRuntimeLimits standard = SyncRuntimeLimits._(
    maxAttemptsPerWakeCycle: 2,
    maxImmediateWakeupsPerCycle: 1,
  );

  final int maxAttemptsPerWakeCycle;
  final int maxImmediateWakeupsPerCycle;
}

/// Production entropy adapter for full-jitter retry policy.
///
/// Randomness stays outside [SyncScheduler], which remains deterministic under
/// an injected [JitterEntropy].
final class RandomJitterEntropy implements JitterEntropy {
  RandomJitterEntropy() : _random = Random.secure();

  final Random _random;

  @override
  int nextBelow(int boundExclusive) {
    if (boundExclusive <= 0) {
      return 0;
    }
    if (boundExclusive <= 0xFFFFFFFF) {
      return _random.nextInt(boundExclusive);
    }
    return (_random.nextDouble() * boundExclusive).floor();
  }
}

/// Exactly one lifecycle-owned runtime coordinator around [SyncScheduler].
///
/// A trigger is one wake. A timer callback is one wake. Either may start at most
/// one engine call; follow-up work retained by the scheduler is armed onto a new
/// wake instead of being drained in an unbounded loop. Foreground fallback and
/// connectivity observation share that same one-shot wake and re-arm from the
/// injected monotonic clock.
final class SyncRuntimeHost {
  SyncRuntimeHost({
    required MonotonicClock clock,
    required SyncRuntimeBinding binding,
    SyncRuntimeWakeFactory? wakeFactory,
    SyncRuntimeFailureSink? onFailure,
    SyncRuntimeLimits limits = SyncRuntimeLimits.standard,
    Duration foregroundFallbackInterval = const Duration(seconds: 30),
    Duration connectivityProbeInterval = const Duration(seconds: 30),
    bool initiallyPaused = false,
    bool initiallyForegroundActive = true,
    bool initiallyUnlocked = true,
    bool initiallyRealtimeAvailable = false,
  }) : _clock = clock,
       _binding = binding,
       _wakeFactory = wakeFactory ?? _createTimerWake,
       _onFailure = onFailure,
       _limits = limits,
       _attemptsRemaining = limits.maxAttemptsPerWakeCycle,
       _immediateWakeupsRemaining = limits.maxImmediateWakeupsPerCycle,
       _fallbackInterval = _requirePositive(
         foregroundFallbackInterval,
         'foregroundFallbackInterval',
       ),
       _connectivityProbeInterval = _requirePositive(
         connectivityProbeInterval,
         'connectivityProbeInterval',
       ),
       _paused = initiallyPaused,
       _foregroundActive = initiallyForegroundActive,
       _locked = !initiallyUnlocked,
       _realtimeAvailable = initiallyRealtimeAvailable {
    if (!initiallyPaused && initiallyUnlocked) {
      _subscribeToSignals(binding, _generation);
      _resetWakeCycleBudgets();
      _resetCadence(binding, probeImmediately: true);
      _armNextWake(_generation, allowImmediate: true);
    }
  }

  static Duration _requirePositive(Duration value, String name) {
    if (value <= Duration.zero) {
      throw ArgumentError.value(value, name, 'Must be positive.');
    }
    return value;
  }

  final MonotonicClock _clock;
  final SyncRuntimeWakeFactory _wakeFactory;
  final SyncRuntimeFailureSink? _onFailure;
  final SyncRuntimeLimits _limits;
  final Duration _fallbackInterval;
  final Duration _connectivityProbeInterval;

  SyncRuntimeBinding? _binding;
  SyncRuntimeWakeHandle? _wake;
  StreamSubscription<SyncTriggerSource>? _lifecycleSubscription;
  StreamSubscription<SyncEnvironment>? _connectivitySubscription;
  StreamSubscription<bool>? _batteryConstraintSubscription;
  StreamSubscription<void>? _commitSubscription;
  StreamSubscription<void>? _realtimeHintSubscription;
  StreamSubscription<bool>? _realtimeAvailabilitySubscription;
  Future<void>? _inFlight;

  Future<void> _transitionTail = Future<void>.value();
  Future<void>? _disposeFuture;
  int _generation = 1;
  int? _fallbackDueMicros;
  int? _connectivityProbeDueMicros;
  int _attemptsRemaining;
  int _immediateWakeupsRemaining;
  bool _paused;
  bool _foregroundActive;
  bool _locked;
  bool _realtimeAvailable;
  bool _closing = false;
  bool _closed = false;

  bool get isPaused => _paused;
  bool get isInFlight => _inFlight != null;
  bool get isClosed => _closed;
  bool get isForegroundActive => _foregroundActive;
  bool get isUnlocked => !_locked;
  bool get isRealtimeAvailable => _realtimeAvailable;

  int get _nowMicros => _clock.now().elapsedSinceBoot.inMicroseconds;

  /// Records one framework-free trigger and drains at most one due call.
  ///
  /// A linked but locked runtime retains direct launch/resume demand. Unlock
  /// then observes the queued work; no exchange touches locked generation
  /// resources.
  void trigger(SyncTriggerSource source) {
    final SyncRuntimeBinding? binding = _triggerBinding;
    if (binding == null) {
      return;
    }
    binding.scheduler.trigger(source);
    if (_canObserve(binding)) {
      _beginExternalWakeCycleIfIdle();
      _drainDue(_generation);
    }
  }

  /// Routes a manual retry through the same scheduler/host flight as automatic
  /// work, clears obsolete backoff through scheduler policy, and waits for at
  /// most the current flight plus one retained follow-up.
  ///
  /// Returns false when linked runtime capability cannot start a call now (for
  /// example, it is signed out, locked, or still offline after an environment
  /// read). It never spins through scheduled retries.
  Future<bool> triggerAndSettle(SyncTriggerSource source) async {
    final SyncRuntimeBinding? binding = _triggerBinding;
    if (binding == null || _locked) {
      return false;
    }
    final int generation = _generation;
    final Future<void>? preexistingFlight = _inFlight;
    bool requestedFlightStarted = false;
    binding.scheduler.trigger(source);
    _beginExternalWakeCycleIfIdle();
    await _readEnvironmentIfDue(binding, generation, force: true);
    if (!_isCurrent(binding, generation)) {
      return false;
    }

    for (int attempt = 0; attempt < 2; attempt += 1) {
      _drainDue(generation);
      final Future<void>? flight = _inFlight;
      if (flight == null) {
        break;
      }
      if (!identical(flight, preexistingFlight)) {
        requestedFlightStarted = true;
      }
      await flight;
      await Future<void>.microtask(() {});
      if (!_isCurrent(binding, generation) ||
          !binding.scheduler.hasScheduledWork) {
        break;
      }
      if (source.clearsBackoff) {
        // A pre-existing call may fail after this request first cleared stale
        // outage backoff. Re-assert the secondary trigger before its retained
        // follow-up so that new failure delay cannot swallow a manual retry.
        binding.scheduler.trigger(source);
      }
    }
    return requestedFlightStarted;
  }

  /// Convenience for the secondary manual retry control.
  Future<bool> requestManualSync() =>
      triggerAndSettle(SyncTriggerSource.manual);

  /// Applies the latest adapter-provided environment snapshot.
  ///
  /// [SyncScheduler.updateEnvironment] owns offline-to-online detection, so a
  /// reconnect clears obsolete outage backoff and requests push-and-pull.
  void updateEnvironment(SyncEnvironment environment) {
    final SyncRuntimeBinding? binding = _triggerBinding;
    if (binding == null) {
      return;
    }
    binding.scheduler.updateEnvironment(environment);
    _refreshFallbackDeadline(binding, preserveExisting: true);
    if (_canObserve(binding)) {
      _beginExternalWakeCycleIfIdle();
      _drainDue(_generation);
    }
  }

  /// Applies low-power capability without delaying required foreground work.
  ///
  /// Platforms with no battery signal leave this false; that absence remains an
  /// honest capability limit rather than an invented background guarantee.
  void setBatteryConstrained(bool constrained) {
    final SyncRuntimeBinding? binding = _triggerBinding;
    if (binding == null) {
      return;
    }
    binding.scheduler.updateBatteryConstraint(constrained);
    if (_canObserve(binding)) {
      _beginExternalWakeCycleIfIdle();
      _drainDue(_generation);
    }
  }

  /// Marks whether Forge is foreground-active.
  ///
  /// Inactive/background state disables fixed fallback and connectivity cadence.
  /// Existing scheduler work remains queued and may run only through an explicit
  /// best-effort background trigger or the next supported foreground event.
  void setForegroundActive(bool active) {
    if (_closing || _closed || _foregroundActive == active) {
      return;
    }
    _foregroundActive = active;
    final SyncRuntimeBinding? binding = _triggerBinding;
    if (binding == null) {
      _clearCadence();
      return;
    }
    if (active) {
      _resetWakeCycleBudgets();
      _resetCadence(binding, probeImmediately: true);
    } else {
      _clearCadence();
    }
    if (_canObserve(binding)) {
      _armNextWake(_generation, allowImmediate: true);
    }
  }

  /// Marks realtime account-hint availability.
  ///
  /// A live channel suppresses fallback. Absence or loss re-arms one ordered
  /// pull deadline no later than [_fallbackInterval] from current fake-clock
  /// state.
  void setRealtimeAvailable(bool available) {
    if (_closing || _closed || _realtimeAvailable == available) {
      return;
    }
    _realtimeAvailable = available;
    final SyncRuntimeBinding? binding = _triggerBinding;
    if (binding == null) {
      _fallbackDueMicros = null;
      return;
    }
    _refreshFallbackDeadline(binding, preserveExisting: false);
    if (_canObserve(binding)) {
      _armNextWake(_generation, allowImmediate: true);
    }
  }

  /// Records a payload-free realtime account hint as ordered pull demand only.
  void noteRealtimeHint() => trigger(SyncTriggerSource.realtimeHint);

  /// Settles current work while the session is locked, without forgetting that
  /// the account remains linked. Unlock resubscribes only when sign-out has not
  /// separately paused the host.
  Future<void> setUnlocked(bool unlocked) {
    if (_closing || _closed) {
      return Future<void>.value();
    }
    if (!unlocked) {
      if (_locked) {
        return Future<void>.value();
      }
      _locked = true;
      _generation += 1;
      _cancelWake();
      _clearCadence();
      return _enqueueTransition(() async {
        await _cancelSignalSubscriptions();
        await _settleInFlight();
      });
    }
    if (!_locked) {
      return Future<void>.value();
    }
    return _enqueueTransition(() async {
      if (_closing || _closed || !_locked) {
        return;
      }
      _locked = false;
      _generation += 1;
      final SyncRuntimeBinding? binding = _binding;
      if (binding == null || _paused) {
        return;
      }
      _subscribeToSignals(binding, _generation);
      _resetWakeCycleBudgets();
      _resetCadence(binding, probeImmediately: true);
      _armNextWake(_generation, allowImmediate: true);
    });
  }

  /// Stops accepting work, cancels owned resources, and awaits the current call.
  ///
  /// Used before sign-out, unlink, maintenance, or generation teardown.
  Future<void> suspendAndSettle() {
    if (_paused) {
      return _transitionTail;
    }
    _paused = true;
    _generation += 1;
    _cancelWake();
    _clearCadence();
    return _enqueueTransition(_settleObservationResources);
  }

  /// Resumes the current linked generation after identity capability exists.
  Future<void> resume() {
    if (_closing || _closed) {
      return Future<void>.value();
    }
    return _enqueueTransition(() async {
      if (_closing || _closed || !_paused) {
        return;
      }
      final SyncRuntimeBinding? binding = _binding;
      if (binding == null) {
        return;
      }
      _generation += 1;
      _paused = false;
      if (_locked) {
        return;
      }
      _subscribeToSignals(binding, _generation);
      _resetWakeCycleBudgets();
      _resetCadence(binding, probeImmediately: true);
      _armNextWake(_generation, allowImmediate: true);
    });
  }

  /// Settles the old generation before installing and observing [binding].
  Future<void> rebindGeneration(SyncRuntimeBinding binding) {
    if (_closing || _closed) {
      return Future<void>.error(
        StateError('Cannot rebind a closed SyncRuntimeHost.'),
      );
    }
    _paused = true;
    _generation += 1;
    _cancelWake();
    _clearCadence();
    return _enqueueTransition(() async {
      if (_closing || _closed) {
        throw StateError('Cannot rebind a closed SyncRuntimeHost.');
      }
      await _settleObservationResources();
      if (_closing || _closed) {
        return;
      }
      _binding = binding;
      _generation += 1;
      _paused = false;
      if (_locked) {
        return;
      }
      _subscribeToSignals(binding, _generation);
      _resetWakeCycleBudgets();
      _resetCadence(binding, probeImmediately: true);
      _armNextWake(_generation, allowImmediate: true);
    });
  }

  /// Permanently closes the host after all generation-owned work settles.
  Future<void> dispose() {
    final Future<void>? existing = _disposeFuture;
    if (existing != null) {
      return existing;
    }
    _closing = true;
    _paused = true;
    _generation += 1;
    _cancelWake();
    _clearCadence();
    final Future<void> disposing = _enqueueTransition(() async {
      await _settleObservationResources();
      _binding = null;
      _closed = true;
    });
    _disposeFuture = disposing;
    return disposing;
  }

  SyncRuntimeBinding? get _triggerBinding {
    if (_paused || _closing || _closed) {
      return null;
    }
    return _binding;
  }

  SyncRuntimeBinding? get _runnableBinding {
    if (_locked) {
      return null;
    }
    return _triggerBinding;
  }

  bool _canObserve(SyncRuntimeBinding binding) =>
      identical(_runnableBinding, binding);

  Future<void> _enqueueTransition(Future<void> Function() action) {
    final Completer<void> result = Completer<void>();
    _transitionTail = _transitionTail.then<void>((_) async {
      try {
        await action();
        result.complete();
      } on Object catch (error, stackTrace) {
        result.completeError(error, stackTrace);
      }
    });
    return result.future;
  }

  Future<void> _settleObservationResources() async {
    await _cancelSignalSubscriptions();
    await _settleInFlight();
  }

  Future<void> _settleInFlight() async {
    final Future<void>? flight = _inFlight;
    if (flight != null) {
      await flight;
      if (identical(_inFlight, flight)) {
        _inFlight = null;
      }
    }
  }

  void _subscribeToSignals(SyncRuntimeBinding binding, int generation) {
    final SyncRuntimeSignalSources signals = binding.signals;
    final Stream<SyncTriggerSource>? lifecycle = signals.lifecycleTriggers;
    if (lifecycle != null) {
      _lifecycleSubscription = lifecycle.listen(
        (SyncTriggerSource source) {
          if (_isCurrent(binding, generation)) {
            trigger(source);
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          _notifyFailure(error, stackTrace);
        },
      );
    }

    final Stream<SyncEnvironment>? connectivity = signals.connectivityChanges;
    if (connectivity != null) {
      _connectivitySubscription = connectivity.listen(
        (SyncEnvironment environment) {
          if (_isCurrent(binding, generation)) {
            updateEnvironment(environment);
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          _notifyFailure(error, stackTrace);
        },
      );
    }

    final Stream<bool>? batteryConstraints = signals.batteryConstraintChanges;
    if (batteryConstraints != null) {
      _batteryConstraintSubscription = batteryConstraints.listen(
        (bool constrained) {
          if (_isCurrent(binding, generation)) {
            setBatteryConstrained(constrained);
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          _notifyFailure(error, stackTrace);
        },
      );
    }

    final Stream<void>? commits = signals.committedSyncWork;
    if (commits != null) {
      _commitSubscription = commits.listen(
        (_) {
          if (_isCurrent(binding, generation)) {
            binding.scheduler.noteLocalEdit();
            _beginExternalWakeCycleIfIdle();
            _drainDue(generation);
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          _notifyFailure(error, stackTrace);
        },
      );
    }

    final Stream<void>? realtimeHints = signals.realtimeHints;
    if (realtimeHints != null) {
      _realtimeHintSubscription = realtimeHints.listen(
        (_) {
          if (_isCurrent(binding, generation)) {
            noteRealtimeHint();
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          if (_isCurrent(binding, generation)) {
            setRealtimeAvailable(false);
          }
          _notifyFailure(error, stackTrace);
        },
        onDone: () {
          if (_isCurrent(binding, generation)) {
            setRealtimeAvailable(false);
          }
        },
      );
    }

    final Stream<bool>? realtimeAvailability = signals.realtimeAvailability;
    if (realtimeAvailability != null) {
      _realtimeAvailabilitySubscription = realtimeAvailability.listen(
        (bool available) {
          if (_isCurrent(binding, generation)) {
            setRealtimeAvailable(available);
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          if (_isCurrent(binding, generation)) {
            setRealtimeAvailable(false);
          }
          _notifyFailure(error, stackTrace);
        },
        onDone: () {
          if (_isCurrent(binding, generation)) {
            setRealtimeAvailable(false);
          }
        },
      );
    }
  }

  Future<void> _cancelSignalSubscriptions() async {
    final StreamSubscription<SyncTriggerSource>? lifecycle =
        _lifecycleSubscription;
    final StreamSubscription<SyncEnvironment>? connectivity =
        _connectivitySubscription;
    final StreamSubscription<bool>? batteryConstraints =
        _batteryConstraintSubscription;
    final StreamSubscription<void>? commits = _commitSubscription;
    final StreamSubscription<void>? realtimeHints = _realtimeHintSubscription;
    final StreamSubscription<bool>? realtimeAvailability =
        _realtimeAvailabilitySubscription;
    _lifecycleSubscription = null;
    _connectivitySubscription = null;
    _batteryConstraintSubscription = null;
    _commitSubscription = null;
    _realtimeHintSubscription = null;
    _realtimeAvailabilitySubscription = null;

    if (lifecycle != null) {
      await lifecycle.cancel();
    }
    if (connectivity != null) {
      await connectivity.cancel();
    }
    if (batteryConstraints != null) {
      await batteryConstraints.cancel();
    }
    if (commits != null) {
      await commits.cancel();
    }
    if (realtimeHints != null) {
      await realtimeHints.cancel();
    }
    if (realtimeAvailability != null) {
      await realtimeAvailability.cancel();
    }
  }

  void _beginExternalWakeCycleIfIdle() {
    if (_inFlight == null) {
      _resetWakeCycleBudgets();
    }
  }

  void _resetWakeCycleBudgets() {
    _attemptsRemaining = _limits.maxAttemptsPerWakeCycle;
    _immediateWakeupsRemaining = _limits.maxImmediateWakeupsPerCycle;
  }

  void _drainDue(int generation) {
    final SyncRuntimeBinding? binding = _runnableBinding;
    if (binding == null || !_isCurrent(binding, generation)) {
      return;
    }
    if (_inFlight != null) {
      return;
    }
    if (_attemptsRemaining <= 0) {
      // Retain scheduler demand, but never create another immediate self-wake
      // after this cycle's work budget is exhausted. A positive-delay cadence
      // wake or later external trigger starts a fresh bounded cycle.
      _armNextWake(generation, allowImmediate: false);
      return;
    }

    _cancelWake();
    final SyncWorkKind work = binding.scheduler.pollDueWork();
    if (work == SyncWorkKind.none) {
      // A due item can be held by offline/data-saver/battery capability. Ignore
      // that stale scheduler instant while preserving a later one-shot
      // environment or foreground fallback wake.
      _armNextWake(generation, allowImmediate: false);
      return;
    }

    _attemptsRemaining -= 1;
    final Future<void> flight = _execute(binding, work);
    _inFlight = flight;
    unawaited(_afterFlight(binding, generation, flight));
  }

  Future<void> _execute(SyncRuntimeBinding binding, SyncWorkKind work) async {
    try {
      switch (work) {
        case SyncWorkKind.none:
          return;
        case SyncWorkKind.push:
          await binding.engine.push();
        case SyncWorkKind.pull:
          await binding.engine.pull();
        case SyncWorkKind.pushAndPull:
          await binding.engine.pushAndPull();
      }
      binding.scheduler.onSyncSucceeded();
    } on Object catch (error, stackTrace) {
      binding.scheduler.onSyncFailed();
      _notifyFailure(error, stackTrace);
    }
  }

  Future<void> _afterFlight(
    SyncRuntimeBinding binding,
    int generation,
    Future<void> flight,
  ) async {
    await flight;
    if (identical(_inFlight, flight)) {
      _inFlight = null;
    }
    if (_isCurrent(binding, generation)) {
      // Work that arrived during the call remains in the scheduler. Give it one
      // new external wake rather than recursively draining in this wake.
      _armNextWake(generation, allowImmediate: true);
    }
  }

  Future<void> _handleWake(SyncRuntimeBinding binding, int generation) async {
    if (!_isCurrent(binding, generation)) {
      return;
    }
    await _readEnvironmentIfDue(binding, generation);
    if (!_isCurrent(binding, generation)) {
      return;
    }

    final int now = _nowMicros;
    final int? fallbackDue = _fallbackDueMicros;
    if (_fallbackEligible(binding) &&
        fallbackDue != null &&
        fallbackDue <= now) {
      // Fallback is the same payload-free ordered-pull request as a realtime
      // hint. Advancing from `now` makes fake-clock jumps deterministic and
      // avoids a catch-up loop after suspension.
      binding.scheduler.noteRealtimeHint();
      _fallbackDueMicros = now + _fallbackInterval.inMicroseconds;
    }
    _drainDue(generation);
  }

  Future<void> _readEnvironmentIfDue(
    SyncRuntimeBinding binding,
    int generation, {
    bool force = false,
  }) async {
    final SyncRuntimeEnvironmentReader? reader = binding.environmentReader;
    if (reader == null || !_foregroundActive) {
      return;
    }
    final int now = _nowMicros;
    final int? due = _connectivityProbeDueMicros;
    if (!force && (due == null || due > now)) {
      return;
    }
    _connectivityProbeDueMicros = null;
    try {
      final SyncEnvironment environment = await reader();
      if (!_isCurrent(binding, generation)) {
        return;
      }
      binding.scheduler.updateEnvironment(environment);
    } on Object catch (error, stackTrace) {
      _notifyFailure(error, stackTrace);
    }
    if (!_isCurrent(binding, generation) || !_foregroundActive) {
      return;
    }
    _connectivityProbeDueMicros =
        _nowMicros + _connectivityProbeInterval.inMicroseconds;
    _refreshFallbackDeadline(binding, preserveExisting: true);
  }

  void _resetCadence(
    SyncRuntimeBinding binding, {
    required bool probeImmediately,
  }) {
    if (!_foregroundActive) {
      _clearCadence();
      return;
    }
    _connectivityProbeDueMicros = binding.environmentReader == null
        ? null
        : _nowMicros +
              (probeImmediately
                  ? 0
                  : _connectivityProbeInterval.inMicroseconds);
    _refreshFallbackDeadline(binding, preserveExisting: false);
  }

  void _clearCadence() {
    _fallbackDueMicros = null;
    _connectivityProbeDueMicros = null;
  }

  bool _fallbackEligible(SyncRuntimeBinding binding) =>
      _foregroundActive &&
      !_locked &&
      !_realtimeAvailable &&
      binding.scheduler.environment.isOnline;

  void _refreshFallbackDeadline(
    SyncRuntimeBinding binding, {
    required bool preserveExisting,
  }) {
    if (!_fallbackEligible(binding)) {
      _fallbackDueMicros = null;
      return;
    }
    if (preserveExisting && _fallbackDueMicros != null) {
      return;
    }
    _fallbackDueMicros = _nowMicros + _fallbackInterval.inMicroseconds;
  }

  void _armNextWake(int generation, {required bool allowImmediate}) {
    final SyncRuntimeBinding? binding = _runnableBinding;
    if (binding == null ||
        !_foregroundActive ||
        !_isCurrent(binding, generation) ||
        _inFlight != null) {
      _cancelWake();
      return;
    }
    final int now = _nowMicros;
    int? wakeAt;

    void consider(int candidate, {required bool requiresAttempt}) {
      final bool immediate = candidate <= now;
      if (immediate &&
          (!allowImmediate ||
              _immediateWakeupsRemaining <= 0 ||
              (requiresAttempt && _attemptsRemaining <= 0))) {
        return;
      }
      wakeAt = _earliest(wakeAt, candidate);
    }

    final int? schedulerWake = binding.scheduler.nextWakeMicros();
    if (schedulerWake != null) {
      consider(schedulerWake, requiresAttempt: true);
    }
    final int? probeDue = _connectivityProbeDueMicros;
    if (probeDue != null) {
      consider(probeDue, requiresAttempt: false);
    }
    if (_fallbackEligible(binding)) {
      final int? fallbackDue = _fallbackDueMicros;
      if (fallbackDue != null) {
        consider(fallbackDue, requiresAttempt: false);
      }
    }
    final int? selectedWake = wakeAt;
    if (selectedWake == null) {
      _cancelWake();
      return;
    }

    final bool immediate = selectedWake <= now;
    if (immediate) {
      _immediateWakeupsRemaining -= 1;
    }
    final Duration delay = Duration(
      microseconds: selectedWake > now ? selectedWake - now : 0,
    );
    _cancelWake();
    late final SyncRuntimeWakeHandle wake;
    wake = _wakeFactory(delay, () {
      if (!identical(_wake, wake)) {
        return;
      }
      _wake = null;
      if (_isCurrent(binding, generation)) {
        if (!immediate) {
          _resetWakeCycleBudgets();
        }
        unawaited(_handleWake(binding, generation));
      }
    });
    _wake = wake;
  }

  void _cancelWake() {
    final SyncRuntimeWakeHandle? wake = _wake;
    _wake = null;
    wake?.cancel();
  }

  bool _isCurrent(SyncRuntimeBinding binding, int generation) =>
      !_paused &&
      !_locked &&
      !_closing &&
      !_closed &&
      identical(_binding, binding) &&
      _generation == generation;

  void _notifyFailure(Object error, StackTrace stackTrace) {
    try {
      _onFailure?.call(error, stackTrace);
    } on Object {
      // Observability must never break scheduling or disposal.
    }
  }

  static int _earliest(int? existing, int candidate) {
    if (existing == null || candidate < existing) {
      return candidate;
    }
    return existing;
  }

  static SyncRuntimeWakeHandle _createTimerWake(
    Duration delay,
    void Function() callback,
  ) => _TimerSyncRuntimeWake(delay, callback);
}

final class _TimerSyncRuntimeWake implements SyncRuntimeWakeHandle {
  _TimerSyncRuntimeWake(Duration delay, void Function() callback)
    : _timer = Timer(delay, callback);

  final Timer _timer;

  @override
  void cancel() => _timer.cancel();
}
