import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/insights/domain/combined_time_metrics.dart';

/// [CombinedTimeMetrics] reports interval-unioned focus/study time with a
/// transparent range and validates its bounds (R-INSIGHT-001, R-FOCUS-005).
void main() {
  test('carries the range, component seconds, and overlap', () {
    final CombinedTimeMetrics metrics = CombinedTimeMetrics(
      rangeStartUtc: 0,
      rangeEndUtc: 1000,
      focusSeconds: 100,
      studySeconds: 80,
      combinedSeconds: 150,
      overlapSeconds: 30,
      lifeAreaId: 'area-1',
    );
    expect(metrics.focusSeconds, 100);
    expect(metrics.studySeconds, 80);
    expect(metrics.combinedSeconds, 150);
    expect(metrics.overlapSeconds, 30);
    expect(metrics.lifeAreaId, 'area-1');
  });

  test('rejects a range whose end precedes its start', () {
    expect(
      () => CombinedTimeMetrics(
        rangeStartUtc: 100,
        rangeEndUtc: 0,
        focusSeconds: 0,
        studySeconds: 0,
        combinedSeconds: 0,
        overlapSeconds: 0,
      ),
      throwsFormatException,
    );
  });

  test('rejects negative component seconds', () {
    expect(
      () => CombinedTimeMetrics(
        rangeStartUtc: 0,
        rangeEndUtc: 100,
        focusSeconds: -1,
        studySeconds: 0,
        combinedSeconds: 0,
        overlapSeconds: 0,
      ),
      throwsFormatException,
    );
  });
}
