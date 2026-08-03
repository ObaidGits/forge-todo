import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/time_span.dart';
import 'package:forge/features/focus/domain/focus_policies.dart';

/// Additional coverage for the [FocusTimeSpan] value type itself: its
/// validation, length, [TimeSpan] mapping, equality, hashCode, and string form
/// that the interval-union suite does not already exercise.
void main() {
  test('rejects an end that precedes its start', () {
    // In debug/test mode the constructor's `assert` fires before the parallel
    // FormatException guard, so an AssertionError surfaces first. (The
    // FormatException branch at focus_policies.dart:12-13 is only reachable in
    // an asserts-disabled release build and is therefore not unit-reachable.)
    expect(
      () => FocusTimeSpan(startUtc: 100, endUtc: 50),
      throwsA(isA<AssertionError>()),
    );
  });

  test('lengthMicros is the half-open span width', () {
    expect(FocusTimeSpan(startUtc: 100, endUtc: 400).lengthMicros, 300);
  });

  test('toTimeSpan maps onto the canonical shared span', () {
    final TimeSpan span = FocusTimeSpan(startUtc: 10, endUtc: 20).toTimeSpan();
    expect(span.startUtc, 10);
    expect(span.endUtc, 20);
  });

  test('equality is by bounds', () {
    final FocusTimeSpan a = FocusTimeSpan(startUtc: 1, endUtc: 2);
    final FocusTimeSpan b = FocusTimeSpan(startUtc: 1, endUtc: 2);
    final FocusTimeSpan other = FocusTimeSpan(startUtc: 1, endUtc: 3);
    expect(a, equals(b));
    expect(a, isNot(equals(other)));
    expect(a == Object(), isFalse);
    expect(a.hashCode, b.hashCode);
  });

  test('toString renders the half-open interval', () {
    expect(FocusTimeSpan(startUtc: 5, endUtc: 9).toString(), '[5, 9)');
  });
}
