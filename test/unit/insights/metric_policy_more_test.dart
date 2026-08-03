import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/insights/domain/metric_policy.dart';

/// Additional coverage for the [MetricRatio] value semantics (equality,
/// hashCode, toString) that the ratio/label suite does not already exercise.
void main() {
  test('equality is by numerator and denominator', () {
    final MetricRatio a = MetricRatio(numerator: 3, denominator: 4);
    final MetricRatio b = MetricRatio(numerator: 3, denominator: 4);
    final MetricRatio other = MetricRatio(numerator: 2, denominator: 4);
    expect(a, equals(b));
    expect(a, isNot(equals(other)));
    expect(a == Object(), isFalse);
  });

  test('equal ratios share a hashCode', () {
    expect(
      MetricRatio(numerator: 3, denominator: 4).hashCode,
      MetricRatio(numerator: 3, denominator: 4).hashCode,
    );
  });

  test('toString renders the transparent fraction', () {
    expect(
      MetricRatio(numerator: 3, denominator: 4).toString(),
      'MetricRatio(3/4)',
    );
  });
}
