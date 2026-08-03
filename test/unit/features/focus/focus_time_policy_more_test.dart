import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/focus/domain/focus_time_policy.dart';

/// Additional coverage for the value semantics of the [ElapsedResolution]
/// results and the ambiguous-branch of [FocusTimePolicy.liveElapsed] that the
/// reconciliation suite does not already exercise.
void main() {
  group('ElapsedKnown', () {
    test('equality is by segment and source', () {
      const ElapsedKnown a = ElapsedKnown(
        segment: Duration(minutes: 5),
        source: ElapsedSource.monotonic,
      );
      const ElapsedKnown b = ElapsedKnown(
        segment: Duration(minutes: 5),
        source: ElapsedSource.monotonic,
      );
      const ElapsedKnown other = ElapsedKnown(
        segment: Duration(minutes: 6),
        source: ElapsedSource.monotonic,
      );
      const ElapsedKnown otherSource = ElapsedKnown(
        segment: Duration(minutes: 5),
        source: ElapsedSource.wallClock,
      );
      expect(a, equals(b));
      expect(a, isNot(equals(other)));
      expect(a, isNot(equals(otherSource)));
      expect(a == Object(), isFalse);
      expect(a.hashCode, b.hashCode);
    });
  });

  group('ElapsedAmbiguous', () {
    test('equality is by reason, lower bound, and wall estimate', () {
      const ElapsedAmbiguous a = ElapsedAmbiguous(
        reason: AmbiguityReason.wallDeltaExceedsBound,
        lowerBound: Duration(hours: 2),
        wallEstimate: Duration(hours: 10),
      );
      const ElapsedAmbiguous b = ElapsedAmbiguous(
        reason: AmbiguityReason.wallDeltaExceedsBound,
        lowerBound: Duration(hours: 2),
        wallEstimate: Duration(hours: 10),
      );
      const ElapsedAmbiguous other = ElapsedAmbiguous(
        reason: AmbiguityReason.wallClockWentBackwards,
        lowerBound: Duration.zero,
        wallEstimate: Duration.zero,
      );
      expect(a, equals(b));
      expect(a, isNot(equals(other)));
      expect(a == Object(), isFalse);
      expect(a.hashCode, b.hashCode);
    });
  });

  test('liveElapsed adds the ambiguous lower bound as a floor', () {
    const ElapsedAmbiguous ambiguous = ElapsedAmbiguous(
      reason: AmbiguityReason.wallDeltaExceedsBound,
      lowerBound: Duration(hours: 2),
      wallEstimate: Duration(hours: 10),
    );
    expect(
      FocusTimePolicy.liveElapsed(const Duration(minutes: 30), ambiguous),
      const Duration(hours: 2, minutes: 30),
    );
  });
}
