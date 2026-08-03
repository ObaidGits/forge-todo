import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/learning/domain/study_session.dart';
import 'package:forge/features/learning/domain/study_session_event_kind.dart';

/// A [StudySession] is an immutable version row (R-LEARN-002): it validates its
/// interval, duration, and version, and preserves its facts verbatim.
void main() {
  StudySession session({
    int startedAtUtc = 1000,
    int endedAtUtc = 5000,
    int durationSec = 4,
    int version = 1,
  }) => StudySession(
    id: 'v-1',
    profileId: 'p-1',
    courseId: 'c-1',
    logicalId: 'log-1',
    startedAtUtc: startedAtUtc,
    endedAtUtc: endedAtUtc,
    durationSec: durationSec,
    version: version,
    isCurrent: true,
    createdAtUtc: 1000,
  );

  test('constructs a valid current version row', () {
    final StudySession s = session();
    expect(s.logicalId, 'log-1');
    expect(s.durationSec, 4);
    expect(s.isCurrent, isTrue);
    expect(StudySession.microsPerSecond, 1000000);
  });

  test('rejects an end that precedes the start', () {
    expect(
      () => session(startedAtUtc: 5000, endedAtUtc: 1000),
      throwsFormatException,
    );
  });

  test('rejects a negative duration', () {
    expect(() => session(durationSec: -1), throwsFormatException);
  });

  test('rejects a version below 1', () {
    expect(() => session(version: 0), throwsFormatException);
  });

  test('StudySessionEvent stores its append-only lifecycle facts', () {
    const StudySessionEvent event = StudySessionEvent(
      id: 'e-1',
      profileId: 'p-1',
      sessionId: 'v-1',
      logicalId: 'log-1',
      kind: StudySessionEventKind.logged,
      payloadVersion: 1,
      occurredAtUtc: 2000,
    );
    expect(event.kind, StudySessionEventKind.logged);
    expect(event.payloadVersion, 1);
    expect(event.supersedesId, isNull);
  });
}
