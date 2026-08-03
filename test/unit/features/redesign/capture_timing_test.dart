import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/redesign/presentation/capture_timing.dart';

/// Unit tests for the presentation-safe capture timing recorder: it measures
/// ready/focused → committed success, ignores unarmed commits, re-arms for
/// batch entry, and evaluates the warm title-only budget (`UXR-CAP-010`,
/// `UXR-FND-004`).
///
/// **Validates: Requirements UXR-CAP-010, UXR-FND-004**
void main() {
  /// Builds a clock that returns the given instants in order, holding the last.
  CaptureClock sequence(List<DateTime> instants) {
    int i = 0;
    return () {
      final DateTime value = instants[i];
      if (i < instants.length - 1) {
        i++;
      }
      return value;
    };
  }

  test('markReady then markCommitted records the elapsed duration', () {
    final CaptureTiming timing = CaptureTiming(
      clock: sequence(<DateTime>[
        DateTime.utc(2024, 1, 1, 9, 0, 0),
        DateTime.utc(2024, 1, 1, 9, 0, 2, 500),
      ]),
    );

    timing.markReady();
    final Duration? measured = timing.markCommitted();

    expect(measured, const Duration(milliseconds: 2500));
    expect(timing.lastDuration, const Duration(milliseconds: 2500));
    expect(timing.samples, hasLength(1));
  });

  test('markCommitted without markReady records nothing', () {
    final CaptureTiming timing = CaptureTiming();

    expect(timing.markCommitted(), isNull);
    expect(timing.lastDuration, isNull);
    expect(timing.samples, isEmpty);
  });

  test('markReady is idempotent within a single capture', () {
    // The clock only advances when actually read; a second markReady must not
    // read it (the earliest ready time is kept), so the committed read yields
    // the full elapsed time from the first ready.
    final CaptureTiming timing = CaptureTiming(
      clock: sequence(<DateTime>[
        DateTime.utc(2024, 1, 1, 9, 0, 0), // first ready
        DateTime.utc(2024, 1, 1, 9, 0, 3), // committed
      ]),
    );

    timing.markReady();
    timing.markReady(); // must not restart the measurement
    final Duration? measured = timing.markCommitted();

    expect(measured, const Duration(seconds: 3));
  });

  test('the recorder re-arms for the next capture after committing', () {
    final CaptureTiming timing = CaptureTiming(
      clock: sequence(<DateTime>[
        DateTime.utc(2024, 1, 1, 9, 0, 0),
        DateTime.utc(2024, 1, 1, 9, 0, 1),
        DateTime.utc(2024, 1, 1, 9, 0, 5),
        DateTime.utc(2024, 1, 1, 9, 0, 7),
      ]),
    );

    timing.markReady();
    timing.markCommitted();
    timing.markReady();
    timing.markCommitted();

    expect(timing.samples, hasLength(2));
    expect(timing.samples[0].duration, const Duration(seconds: 1));
    expect(timing.samples[1].duration, const Duration(seconds: 2));
  });

  test('reset disarms an in-flight measurement without recording', () {
    final CaptureTiming timing = CaptureTiming();

    timing.markReady();
    expect(timing.isArmed, isTrue);
    timing.reset();

    expect(timing.isArmed, isFalse);
    expect(timing.markCommitted(), isNull);
    expect(timing.samples, isEmpty);
  });

  test('warmBudgetHoldsForAll is false when a sample exceeds the budget', () {
    final CaptureTiming timing = CaptureTiming(
      warmBudget: const Duration(seconds: 5),
      clock: sequence(<DateTime>[
        DateTime.utc(2024, 1, 1, 9, 0, 0),
        DateTime.utc(2024, 1, 1, 9, 0, 6), // 6 s > 5 s budget
      ]),
    );

    timing.markReady();
    timing.markCommitted();

    expect(timing.warmBudgetHoldsForAll, isFalse);
  });

  test('warmBudgetHoldsForAll is vacuously true with no samples', () {
    expect(CaptureTiming().warmBudgetHoldsForAll, isTrue);
  });

  test('the retained sample list is bounded by maxSamples', () {
    int seconds = 0;
    final CaptureTiming timing = CaptureTiming(
      maxSamples: 3,
      clock: () => DateTime.utc(2024, 1, 1, 9, 0, seconds++),
    );

    for (int n = 0; n < 5; n++) {
      timing.markReady();
      timing.markCommitted();
    }

    expect(timing.samples, hasLength(3));
  });
}
