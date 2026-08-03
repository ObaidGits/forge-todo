import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/focus/domain/focus_interval.dart';
import 'package:forge/features/focus/domain/focus_interval_kind.dart';
import 'package:forge/features/focus/domain/focus_policies.dart';

/// A [FocusInterval] is an immutable projection (R-FOCUS-003): it is open while
/// unbounded and only a closed interval exposes a bounded [FocusTimeSpan].
void main() {
  FocusInterval interval({int? endedAtUtc}) => FocusInterval(
    id: 'i-1',
    profileId: 'p-1',
    sessionId: 's-1',
    kind: FocusIntervalKind.work,
    startedAtUtc: 1000,
    bootSessionId: 'boot-1',
    createdAtUtc: 1000,
    endedAtUtc: endedAtUtc,
  );

  test('an unbounded interval is open', () {
    expect(interval().isOpen, isTrue);
  });

  test('a bounded interval is closed and exposes its span', () {
    final FocusInterval closed = interval(endedAtUtc: 5000);
    expect(closed.isOpen, isFalse);
    final FocusTimeSpan span = closed.span;
    expect(span.startUtc, 1000);
    expect(span.endUtc, 5000);
    expect(span.lengthMicros, 4000);
  });

  test('an open interval has no bounded span', () {
    expect(() => interval().span, throwsStateError);
  });
}
