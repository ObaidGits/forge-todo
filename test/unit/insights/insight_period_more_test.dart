import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/insights/domain/insight_period.dart';

/// Additional coverage for [InsightPeriodKind.fromWire] decoding that the
/// window-construction suite does not already exercise.
void main() {
  test('fromWire maps every known kind', () {
    expect(InsightPeriodKind.fromWire('weekly'), InsightPeriodKind.weekly);
    expect(InsightPeriodKind.fromWire('monthly'), InsightPeriodKind.monthly);
  });

  test('fromWire rejects an unknown kind', () {
    expect(() => InsightPeriodKind.fromWire('daily'), throwsFormatException);
  });
}
