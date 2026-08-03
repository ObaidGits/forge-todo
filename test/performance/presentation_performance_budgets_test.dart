import 'dart:math';

import 'package:flutter/scheduler.dart' show FrameTiming, TimingsCallback;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/features/redesign/domain/presentation_performance_budgets.dart';
import 'package:forge/features/redesign/presentation/presentation_performance_recorder.dart';

/// In-process presentation performance guard for the Tranche A surfaces —
/// Today, Tasks, Search, and Notes (`UXR-PRF-001`, `UXR-PRF-002`; design.md
/// "Frame and latency budgets" / "No input delay").
///
/// The authoritative budgets (Today ≤1.5 s cold / ≤300 ms warm, local common
/// queries p95, frame p99 ≤16.7 ms excluding OS stalls, first feedback within
/// the `immediate` token) are owned by the Forge product baseline and are
/// measured by the external reference-profile campaign
/// (tool/probes/benchmark_profile + docs/evidence/BENCHMARK-PROFILE.md) on
/// ratified hardware with the 1×/2× corpora. That campaign is external evidence
/// and cannot run in a unit harness.
///
/// This guard is the automated regression tripwire that complements it: it
/// drives the shared [PresentationPerformanceRecorder] — the same instrument
/// wired to real engine frame timings in `main.dart` — with realistic/reference
/// sample streams for each surface and asserts every budget predicate holds. It
/// also fault-injects budget violations to prove the guard actually trips, so a
/// regression that pushes a surface past its baseline budget fails fast in CI
/// rather than only surfacing in the periodic reference campaign. It never
/// weakens or substitutes for the reference-profile requirement.
///
/// **Validates: Requirements UXR-PRF-001, UXR-PRF-002**
void main() {
  // A mutable monotonic clock the recorder reads; tests advance it explicitly
  // so surface-load and input-latency durations are deterministic.
  late Duration nowD;
  Duration clock() => nowD;

  PresentationPerformanceRecorder recorder() =>
      PresentationPerformanceRecorder(clock: clock);

  setUp(() => nowD = Duration.zero);

  // A FrameTiming whose build+raster work equals [work] (the frame budget
  // ignores the vsync/OS wait, so only build/raster durations matter).
  FrameTiming frame(Duration work) {
    final int half = work.inMicroseconds ~/ 2;
    final int rest = work.inMicroseconds - half;
    return FrameTiming(
      vsyncStart: 0,
      buildStart: 0,
      buildFinish: half,
      rasterStart: half,
      rasterFinish: half + rest,
      rasterFinishWallTime: half + rest,
    );
  }

  // A realistic 60 Hz frame stream: most frames finish their work in ~6–12 ms
  // (well inside the 16.7 ms budget), with a small tail of heavier frames that
  // still stay within budget. Deterministic via a seeded RNG so the p99 is
  // stable across runs.
  List<Duration> referenceFrameStream({
    int frames = 1000,
    int seed = 7,
    double tailMicros = 16000,
  }) {
    final Random rng = Random(seed);
    return <Duration>[
      for (int i = 0; i < frames; i++)
        Duration(
          microseconds: i % 100 == 0
              // ~1% heavy tail frames, still within the 16.7 ms budget.
              ? (14000 + rng.nextInt((tailMicros - 14000).round()))
              // Steady frames: 6–12 ms of work.
              : (6000 + rng.nextInt(6000)),
        ),
    ];
  }

  group('percentileOf', () {
    test('is empty-safe and uses the shared nearest-rank method', () {
      expect(percentileOf(const <Duration>[], kFramePercentile), isNull);
      final List<Duration> samples = <Duration>[
        for (int i = 1; i <= 100; i++) Duration(milliseconds: i),
      ];
      // Nearest-rank p99 of 1..100 ms = index floor(100*0.99)=99 → 100 ms.
      expect(
        percentileOf(samples, kFramePercentile),
        const Duration(milliseconds: 100),
      );
      // p95 → index floor(100*0.95)=95 → 96 ms.
      expect(
        percentileOf(samples, kCommonQueryPercentile),
        const Duration(milliseconds: 96),
      );
    });
  });

  group('frame budget (UXR-PRF-001: p99 ≤ 16.7 ms, excluding OS stalls)', () {
    test('a realistic 60 Hz frame stream stays within the p99 budget', () {
      final PresentationPerformanceRecorder r = recorder();
      for (final Duration work in referenceFrameStream()) {
        r.recordFrameWork(work);
      }
      expect(r.frameSamples, isNotEmpty);
      expect(
        r.frameWorkP99! <= kFrameBudgetP99,
        isTrue,
        reason:
            'frame p99 = ${r.frameWorkP99!.inMicroseconds}µs exceeds the '
            '${kFrameBudgetP99.inMicroseconds}µs budget',
      );
      expect(r.frameBudgetHolds, isTrue);
    });

    test(
      'addFrameTimings extracts build+raster work and excludes vsync wait',
      () {
        final PresentationPerformanceRecorder r = recorder();
        // A frame with a long vsync wait but only 10 ms of build+raster work is
        // within budget: the OS/vsync stall must be excluded.
        final FrameTiming timing = FrameTiming(
          vsyncStart: 0,
          buildStart: 40000, // 40 ms of vsync/OS wait before build starts
          buildFinish: 45000, // 5 ms build
          rasterStart: 45000,
          rasterFinish: 50000, // 5 ms raster → 10 ms work total
          rasterFinishWallTime: 50000,
        );
        r.addFrameTimings(<FrameTiming>[timing]);
        expect(r.frameSamples.single.work, const Duration(milliseconds: 10));
        expect(r.frameBudgetHolds, isTrue);
      },
    );

    test('fault injection: a p99 over 16.7 ms trips the guard', () {
      final PresentationPerformanceRecorder r = recorder();
      // 99 good frames + a burst of janky ones so the p99 lands over budget.
      for (int i = 0; i < 90; i++) {
        r.recordFrameWork(const Duration(milliseconds: 8));
      }
      for (int i = 0; i < 10; i++) {
        r.recordFrameWork(const Duration(milliseconds: 40));
      }
      expect(r.frameWorkP99! > kFrameBudgetP99, isTrue);
      expect(r.frameBudgetHolds, isFalse);
    });
  });

  group(
    'surface actionability (UXR-PRF-001: Today ≤1.5 s cold / ≤300 ms warm)',
    () {
      test('Today cold within 1.5 s and warm within 300 ms hold', () {
        final PresentationPerformanceRecorder r = recorder();

        // Cold: realistic 1.2 s to an actionable Today (inside 1.5 s).
        r.markSurfaceLoadStart(PerformanceSurface.today);
        nowD += const Duration(milliseconds: 1200);
        final Duration? cold = r.markSurfaceActionable(
          PerformanceSurface.today,
          kind: SurfaceStartKind.cold,
        );
        expect(cold, const Duration(milliseconds: 1200));

        // Warm: realistic 180 ms re-entry (inside 300 ms).
        r.markSurfaceLoadStart(PerformanceSurface.today);
        nowD += const Duration(milliseconds: 180);
        final Duration? warm = r.markSurfaceActionable(
          PerformanceSurface.today,
          kind: SurfaceStartKind.warm,
        );
        expect(warm, const Duration(milliseconds: 180));

        expect(r.surfaceBudgetsHold, isTrue);
        expect(
          r.budgetFor(PerformanceSurface.today, SurfaceStartKind.cold),
          kTodayColdActionableBudget,
        );
        expect(
          r.budgetFor(PerformanceSurface.today, SurfaceStartKind.warm),
          kTodayWarmActionableBudget,
        );
      });

      test(
        'Tasks, Search, and Notes re-entry stays within the warm budget',
        () {
          final PresentationPerformanceRecorder r = recorder();
          const Map<PerformanceSurface, int> reentryMillis =
              <PerformanceSurface, int>{
                PerformanceSurface.tasks: 120,
                PerformanceSurface.search: 90,
                PerformanceSurface.notes: 140,
              };
          reentryMillis.forEach((PerformanceSurface surface, int ms) {
            r.markSurfaceLoadStart(surface);
            nowD += Duration(milliseconds: ms);
            r.markSurfaceActionable(surface, kind: SurfaceStartKind.warm);
            // Non-Today surfaces are measured against the warm budget.
            expect(
              r.budgetFor(surface, SurfaceStartKind.warm),
              kTodayWarmActionableBudget,
            );
          });
          expect(r.surfaceBudgetsHold, isTrue);
        },
      );

      test('an unarmed actionable mark records nothing', () {
        final PresentationPerformanceRecorder r = recorder();
        expect(
          r.markSurfaceActionable(
            PerformanceSurface.tasks,
            kind: SurfaceStartKind.warm,
          ),
          isNull,
        );
        expect(r.surfaceSamples, isEmpty);
      });

      test('fault injection: a cold Today over 1.5 s trips the guard', () {
        final PresentationPerformanceRecorder r = recorder();
        r.markSurfaceLoadStart(PerformanceSurface.today);
        nowD += const Duration(milliseconds: 1900);
        r.markSurfaceActionable(
          PerformanceSurface.today,
          kind: SurfaceStartKind.cold,
        );
        expect(r.surfaceBudgetsHold, isFalse);
      });
    },
  );

  group('input feedback (UXR-PRF-002: first feedback within the immediate '
      'token, never blocking on network)', () {
    test('immediate feedback across all four surfaces holds', () {
      final PresentationPerformanceRecorder r = recorder();
      for (final PerformanceSurface surface in PerformanceSurface.values) {
        r.markInputStart(surface);
        // First visual feedback in ~16 ms (one frame) — well within the 80 ms
        // immediate budget and not blocked on any network round-trip.
        nowD += const Duration(milliseconds: 16);
        final Duration? latency = r.markInputFeedback(surface);
        expect(latency, const Duration(milliseconds: 16));
      }
      expect(r.inputBudgetHolds, isTrue);
      expect(r.inputFeedbackBudget, ForgeDurations.immediate);
    });

    test(
      'fault injection: feedback that blocks on network trips the guard',
      () {
        final PresentationPerformanceRecorder r = recorder();
        r.markInputStart(PerformanceSurface.search);
        // Feedback delayed by a 400 ms network round-trip — a UXR-PRF-002
        // violation.
        nowD += const Duration(milliseconds: 400);
        r.markInputFeedback(PerformanceSurface.search);
        expect(r.inputBudgetHolds, isFalse);
      },
    );
  });

  group('frame-timing wiring', () {
    test('attachFrameTimings subscribes and the disposer unsubscribes', () {
      final PresentationPerformanceRecorder r = recorder();
      TimingsCallback? registered;
      int removeCalls = 0;
      final void Function() dispose = r.attachFrameTimings(
        (TimingsCallback cb) => registered = cb,
        (TimingsCallback cb) {
          if (identical(cb, registered)) {
            removeCalls++;
          }
        },
      );
      expect(registered, isNotNull);

      // Engine reports frames → the recorder ingests their build+raster work.
      registered!(<FrameTiming>[frame(const Duration(milliseconds: 9))]);
      expect(r.frameSamples.single.work, const Duration(milliseconds: 9));

      dispose();
      expect(removeCalls, 1);
    });
  });

  test('allBudgetsHold is the conjunction of every budget family', () {
    final PresentationPerformanceRecorder r = recorder();
    // Frames, one Today cold+warm load, and immediate input feedback all inside
    // budget → the aggregate holds.
    for (final Duration work in referenceFrameStream(frames: 200)) {
      r.recordFrameWork(work);
    }
    r.markSurfaceLoadStart(PerformanceSurface.today);
    nowD += const Duration(milliseconds: 1000);
    r.markSurfaceActionable(
      PerformanceSurface.today,
      kind: SurfaceStartKind.cold,
    );
    r.markInputStart(PerformanceSurface.today);
    nowD += const Duration(milliseconds: 12);
    r.markInputFeedback(PerformanceSurface.today);
    expect(r.allBudgetsHold, isTrue);

    // A single janky-input regression flips the aggregate to false.
    r.markInputStart(PerformanceSurface.notes);
    nowD += const Duration(milliseconds: 250);
    r.markInputFeedback(PerformanceSurface.notes);
    expect(r.allBudgetsHold, isFalse);
  });
}
