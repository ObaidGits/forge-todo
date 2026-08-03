/// Lightweight, presentation-safe performance instrumentation for the Tranche A
/// surfaces — Today, Tasks, Search, and Notes (`UXR-PRF-001`, `UXR-PRF-002`;
/// design.md "Frame and latency budgets" / "No input delay").
///
/// This is the presentation-layer measurement seam that complements the
/// in-process query tripwires (`today_actionability_perf_test`,
/// `task_list_pagination_perf_test`, `search_latency_test`) and the external
/// reference-profile campaign. It records three families of samples and checks
/// each against the baseline budgets the redesign must *preserve*:
///
///  * **Frame work** — build + raster duration per frame (excluding OS/vsync
///    stalls), checked at p99 against [kFrameBudgetP99] (`UXR-PRF-001`).
///  * **Surface actionability** — the time from a surface starting to load to
///    it becoming actionable, tagged cold/warm, checked against the Today
///    cold/warm budgets (`UXR-PRF-001`).
///  * **Input feedback latency** — the time from an input to first visual
///    feedback, checked against the `immediate` motion-token budget so a
///    migrated control never introduces perceptible input delay
///    (`UXR-PRF-002`).
///
/// Like `CaptureTiming`, it is deliberately plugin-free and side-effect-free: it
/// holds an injected clock (defaulting to a process [Stopwatch]) and bounded
/// rolling sample lists. It never touches database tables, network adapters,
/// secure storage, or platform plugins, so it is safe to construct in the
/// presentation layer and share app-wide behind a provider (`UXR-CMP-001`).
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart' show FrameTiming, TimingsCallback;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/features/redesign/domain/presentation_performance_budgets.dart';

/// The Tranche A surfaces whose presentation performance this recorder tracks
/// (task 7.3: Today, Tasks, Search, Notes).
enum PerformanceSurface { today, tasks, search, notes }

/// Whether a surface-load measurement was taken from a cold start (fresh
/// process / first paint) or a warm start (already-resident process). Only
/// Today has distinct published cold/warm budgets; other surfaces reuse the
/// warm budget as their actionability tripwire.
enum SurfaceStartKind { cold, warm }

/// Computes the value at [percentile] (0..1) of [samples] using the nearest-rank
/// method shared with the in-process perf tripwires
/// (`sorted[(n * p).floor()]`), so presentation and query evidence agree on how
/// a percentile is read. Returns null for an empty input.
Duration? percentileOf(List<Duration> samples, double percentile) {
  if (samples.isEmpty) {
    return null;
  }
  final List<Duration> sorted = List<Duration>.of(samples)
    ..sort((Duration a, Duration b) => a.compareTo(b));
  final int index = (sorted.length * percentile).floor().clamp(
    0,
    sorted.length - 1,
  );
  return sorted[index];
}

/// One recorded frame's work: build + raster duration excluding vsync/OS stalls.
@immutable
final class FrameWorkSample {
  const FrameWorkSample({required this.work});

  /// Build + raster duration for the frame (the work the frame did), which
  /// excludes the OS/vsync wait the frame budget explicitly ignores.
  final Duration work;

  @override
  String toString() => 'FrameWorkSample(${work.inMicroseconds}µs)';
}

/// One recorded surface-load measurement.
@immutable
final class SurfaceLoadSample {
  const SurfaceLoadSample({
    required this.surface,
    required this.kind,
    required this.duration,
  });

  final PerformanceSurface surface;
  final SurfaceStartKind kind;

  /// Elapsed time from load-start to the surface becoming actionable.
  final Duration duration;

  @override
  String toString() =>
      'SurfaceLoadSample(${surface.name}/${kind.name}: '
      '${duration.inMilliseconds}ms)';
}

/// One recorded input-to-first-feedback measurement.
@immutable
final class InputLatencySample {
  const InputLatencySample({required this.surface, required this.latency});

  final PerformanceSurface surface;

  /// Elapsed time from the input to the first visual feedback.
  final Duration latency;

  @override
  String toString() =>
      'InputLatencySample(${surface.name}: ${latency.inMicroseconds}µs)';
}

/// A monotonic clock seam so tests can drive deterministic durations. Defaults
/// to a process [Stopwatch] reading (monotonic, immune to wall-clock changes).
typedef MonotonicReading = Duration Function();

/// Records presentation performance samples for Today/Tasks/Search/Notes and
/// checks them against the preserved baseline budgets (`UXR-PRF-001`,
/// `UXR-PRF-002`).
///
/// The recorder keeps at most [maxSamples] of each family so long sessions do
/// not grow unbounded; the performance evidence matrix reads the p99 frame
/// value and the per-surface budget-holding predicates.
final class PresentationPerformanceRecorder {
  PresentationPerformanceRecorder({
    MonotonicReading? clock,
    this.maxSamples = 1000,
    this.inputFeedbackBudget = ForgeDurations.immediate,
  }) : _clock = clock ?? _stopwatchReading();

  final MonotonicReading _clock;

  /// The default monotonic reading: a process [Stopwatch] started at
  /// construction. Never moves backward and is immune to wall-clock changes.
  static MonotonicReading _stopwatchReading() {
    final Stopwatch stopwatch = Stopwatch()..start();
    return () => stopwatch.elapsed;
  }

  /// The most recent samples retained per family (bounded).
  final int maxSamples;

  /// The input-to-first-feedback budget (`UXR-PRF-002`). Defaults to the
  /// `immediate` motion token (press/color feedback), the budget the design
  /// names for the first visual response to an interaction.
  final Duration inputFeedbackBudget;

  final List<FrameWorkSample> _frames = <FrameWorkSample>[];
  final List<SurfaceLoadSample> _loads = <SurfaceLoadSample>[];
  final List<InputLatencySample> _inputs = <InputLatencySample>[];

  final Map<PerformanceSurface, Duration> _loadStartedAt =
      <PerformanceSurface, Duration>{};
  final Map<PerformanceSurface, Duration> _inputStartedAt =
      <PerformanceSurface, Duration>{};

  // --- Frame work --------------------------------------------------------

  /// Records a single frame's build+raster work. Intended to be fed from
  /// Flutter's frame-timing callback via [addFrameTimings]; exposed directly so
  /// tests can supply deterministic samples.
  void recordFrameWork(Duration work) {
    _push<FrameWorkSample>(_frames, FrameWorkSample(work: work));
  }

  /// Records the build+raster work of each [FrameTiming] reported by the
  /// engine. `buildDuration + rasterDuration` is the frame's own work and
  /// excludes the vsync/OS wait the p99 budget ignores.
  void addFrameTimings(List<FrameTiming> timings) {
    for (final FrameTiming timing in timings) {
      recordFrameWork(timing.buildDuration + timing.rasterDuration);
    }
  }

  /// Subscribes this recorder to engine frame timings and returns a disposer
  /// that unsubscribes it. The add/remove functions are injected (rather than
  /// reaching for `SchedulerBinding.instance` directly) so the recorder stays
  /// plugin/binding-free and unit-testable; production wiring passes
  /// `SchedulerBinding.instance.addTimingsCallback` /
  /// `removeTimingsCallback`.
  VoidCallback attachFrameTimings(
    void Function(TimingsCallback) addTimingsCallback,
    void Function(TimingsCallback) removeTimingsCallback,
  ) {
    void callback(List<FrameTiming> timings) => addFrameTimings(timings);
    addTimingsCallback(callback);
    return () => removeTimingsCallback(callback);
  }

  /// The p99 of retained frame work, or null when no frames were recorded.
  Duration? get frameWorkP99 => percentileOf(<Duration>[
    for (final FrameWorkSample s in _frames) s.work,
  ], kFramePercentile);

  /// Whether measured frame work meets the preserved p99 budget
  /// (`UXR-PRF-001`). Vacuously true when no frames have been recorded.
  bool get frameBudgetHolds {
    final Duration? p99 = frameWorkP99;
    return p99 == null || p99 <= kFrameBudgetP99;
  }

  // --- Surface actionability ---------------------------------------------

  /// Marks the moment a [surface] begins loading (cold or warm). Idempotent per
  /// surface until [markSurfaceActionable] or [resetSurface] is called.
  void markSurfaceLoadStart(PerformanceSurface surface) {
    _loadStartedAt[surface] ??= _clock();
  }

  /// Records the elapsed load time when [surface] becomes actionable, tagging
  /// it [kind]. Returns the measured duration, or null when no load-start was
  /// observed for the surface.
  Duration? markSurfaceActionable(
    PerformanceSurface surface, {
    required SurfaceStartKind kind,
  }) {
    final Duration? startedAt = _loadStartedAt.remove(surface);
    if (startedAt == null) {
      return null;
    }
    final Duration duration = _clock() - startedAt;
    _push<SurfaceLoadSample>(
      _loads,
      SurfaceLoadSample(surface: surface, kind: kind, duration: duration),
    );
    return duration;
  }

  /// Clears an armed load measurement for [surface] without recording it (e.g.
  /// the surface was dismissed before becoming actionable).
  void resetSurface(PerformanceSurface surface) {
    _loadStartedAt.remove(surface);
  }

  /// The budget a [surface]/[kind] pair is measured against: Today has distinct
  /// cold/warm budgets; every other surface uses the warm actionability budget.
  Duration budgetFor(PerformanceSurface surface, SurfaceStartKind kind) {
    if (surface == PerformanceSurface.today && kind == SurfaceStartKind.cold) {
      return kTodayColdActionableBudget;
    }
    return kTodayWarmActionableBudget;
  }

  /// Whether every retained load sample is within its [budgetFor] budget
  /// (`UXR-PRF-001`). Vacuously true when nothing has been recorded.
  bool get surfaceBudgetsHold => _loads.every(
    (SurfaceLoadSample s) => s.duration <= budgetFor(s.surface, s.kind),
  );

  // --- Input feedback latency --------------------------------------------

  /// Marks the instant an input arrives on [surface]. Idempotent per surface
  /// until [markInputFeedback] or [resetInput] is called.
  void markInputStart(PerformanceSurface surface) {
    _inputStartedAt[surface] ??= _clock();
  }

  /// Records the input-to-first-feedback latency for [surface]. Returns the
  /// measured latency, or null when no input-start was observed.
  Duration? markInputFeedback(PerformanceSurface surface) {
    final Duration? startedAt = _inputStartedAt.remove(surface);
    if (startedAt == null) {
      return null;
    }
    final Duration latency = _clock() - startedAt;
    _push<InputLatencySample>(
      _inputs,
      InputLatencySample(surface: surface, latency: latency),
    );
    return latency;
  }

  /// Clears an armed input measurement for [surface] without recording it.
  void resetInput(PerformanceSurface surface) {
    _inputStartedAt.remove(surface);
  }

  /// Whether every retained input sample began visual feedback within the
  /// [inputFeedbackBudget] (`UXR-PRF-002`). Vacuously true when nothing has
  /// been recorded.
  bool get inputBudgetHolds =>
      _inputs.every((InputLatencySample s) => s.latency <= inputFeedbackBudget);

  // --- Views -------------------------------------------------------------

  List<FrameWorkSample> get frameSamples =>
      List<FrameWorkSample>.unmodifiable(_frames);

  List<SurfaceLoadSample> get surfaceSamples =>
      List<SurfaceLoadSample>.unmodifiable(_loads);

  List<InputLatencySample> get inputSamples =>
      List<InputLatencySample>.unmodifiable(_inputs);

  /// Whether every measured budget currently holds (`UXR-PRF-001`,
  /// `UXR-PRF-002`).
  bool get allBudgetsHold =>
      frameBudgetHolds && surfaceBudgetsHold && inputBudgetHolds;

  void _push<T>(List<T> into, T sample) {
    into.add(sample);
    if (into.length > maxSamples) {
      into.removeAt(0);
    }
  }
}

/// App-wide presentation performance recorder shared by the Tranche A surfaces
/// so the performance evidence matrix (task 7.3) can read accumulated frame,
/// actionability, and input-latency measurements (`UXR-PRF-001`,
/// `UXR-PRF-002`).
final Provider<PresentationPerformanceRecorder>
presentationPerformanceRecorderProvider =
    Provider<PresentationPerformanceRecorder>(
      (Ref ref) => PresentationPerformanceRecorder(),
    );
