import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/time_span.dart';

/// Additional coverage for [TimeSpan] value semantics (inequality against a
/// non-span, hashCode, and the string form) not exercised by the union suite.
void main() {
  test('a span is never equal to a non-span', () {
    expect(TimeSpan(startUtc: 1, endUtc: 2) == Object(), isFalse);
  });

  test('equal spans share a hashCode', () {
    expect(
      TimeSpan(startUtc: 1, endUtc: 2).hashCode,
      TimeSpan(startUtc: 1, endUtc: 2).hashCode,
    );
  });

  test('toString renders the half-open interval', () {
    expect(TimeSpan(startUtc: 5, endUtc: 9).toString(), '[5, 9)');
  });
}
