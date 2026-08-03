/// Lightweight, presentation-safe capture timing instrumentation
/// (`UXR-CAP-010`, `UXR-FND-004`; design.md "Usability timing starts when the
/// surface is visibly ready/focused and ends when committed success appears").
///
/// This is a Stopwatch-style measurement seam the Quick Capture controller uses
/// to record how long a title-only capture takes from the moment the surface is
/// visibly ready/focused ([markReady]) to the moment a committed success is
/// reported ([markCommitted]). It exists so the ≤5 s warm title-only budget
/// (`UXR-FND-004`) can be *measured* and exposed to the performance evidence
/// matrix (task 7.3).
///
/// It is deliberately plugin-free and side-effect-free: it holds an injected
/// monotonic-ish clock (defaulting to [DateTime.now]) and a bounded rolling
/// list of samples. It never touches database tables, network adapters, secure
/// storage, or platform plugins, so it is safe to construct in the presentation
/// layer and to share app-wide behind a provider (`UXR-CMP-001`).
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/features/redesign/domain/capture_timing_constants.dart';

/// A clock seam so tests can measure deterministic durations.
typedef CaptureClock = DateTime Function();

/// One recorded capture measurement: the wall-clock [duration] from
/// ready/focused to committed success, and when it was recorded.
@immutable
final class CaptureTimingSample {
  const CaptureTimingSample({
    required this.duration,
    required this.recordedAtUtc,
  });

  /// The elapsed time from surface-ready/focused to committed success.
  final Duration duration;

  /// When the sample was recorded (UTC).
  final DateTime recordedAtUtc;

  @override
  String toString() =>
      'CaptureTimingSample(${duration.inMilliseconds}ms @ $recordedAtUtc)';
}

/// Records capture timings from ready/focused → committed success
/// (`UXR-CAP-010`, `UXR-FND-004`).
///
/// The controller calls [markReady] when the surface becomes visibly
/// ready/focused (the first time the title gains focus for the current
/// capture), and [markCommitted] the instant a committed success is presented.
/// A capture that fails and is retried simply re-arms on the next
/// ready/focused edge; only committed successes produce a sample.
///
/// The recorder keeps at most [maxSamples] most-recent samples so long sessions
/// (e.g. rapid Today batch entry) do not grow unbounded; the performance
/// evidence matrix reads [samples] / [lastDuration] / [warmBudgetHoldsFor].
final class CaptureTiming {
  CaptureTiming({
    CaptureClock? clock,
    this.maxSamples = 100,
    this.warmBudget = kWarmCaptureBudget,
  }) : _clock = clock ?? DateTime.now;

  final CaptureClock _clock;

  /// The most recent samples retained for the evidence matrix (bounded).
  final int maxSamples;

  /// The warm title-only budget the samples are measured against
  /// (`UXR-FND-004`: under five seconds, warm reference profile).
  final Duration warmBudget;

  DateTime? _readyAt;
  final List<CaptureTimingSample> _samples = <CaptureTimingSample>[];

  /// Marks the surface as visibly ready/focused, starting the measurement. It
  /// is idempotent within a single capture: repeated ready edges (e.g. the
  /// field regaining focus) do not restart an already-armed measurement, so the
  /// timing reflects the earliest ready moment.
  void markReady() {
    _readyAt ??= _clock();
  }

  /// Clears any armed measurement without recording a sample (e.g. the surface
  /// closed or the draft was discarded before committing).
  void reset() {
    _readyAt = null;
  }

  /// Records a sample when committed success appears, returning the measured
  /// duration, or null when no ready edge was observed. After recording it
  /// re-arms for the next capture (batch entry).
  Duration? markCommitted() {
    final DateTime? readyAt = _readyAt;
    if (readyAt == null) {
      return null;
    }
    final DateTime now = _clock();
    final Duration duration = now.difference(readyAt);
    _samples.add(
      CaptureTimingSample(duration: duration, recordedAtUtc: now.toUtc()),
    );
    if (_samples.length > maxSamples) {
      _samples.removeAt(0);
    }
    _readyAt = null;
    return duration;
  }

  /// Whether a measurement is currently armed (ready observed, not yet
  /// committed).
  bool get isArmed => _readyAt != null;

  /// The most recent recorded duration, or null when none has been recorded.
  Duration? get lastDuration =>
      _samples.isEmpty ? null : _samples.last.duration;

  /// An immutable view of the retained samples, oldest first.
  List<CaptureTimingSample> get samples =>
      List<CaptureTimingSample>.unmodifiable(_samples);

  /// Whether every retained sample is within the warm title-only budget
  /// (`UXR-FND-004`). Vacuously true when no samples have been recorded.
  bool get warmBudgetHoldsForAll =>
      _samples.every((CaptureTimingSample s) => s.duration <= warmBudget);
}

/// App-wide capture-timing recorder shared by every capture surface so the
/// performance evidence matrix (task 7.3) can read accumulated measurements
/// (`UXR-CAP-010`, `UXR-FND-004`).
final Provider<CaptureTiming> captureTimingProvider = Provider<CaptureTiming>(
  (Ref ref) => CaptureTiming(),
);
