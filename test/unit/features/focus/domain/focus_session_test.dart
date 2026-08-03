import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/focus/domain/focus_mode.dart';
import 'package:forge/features/focus/domain/focus_session.dart';
import 'package:forge/features/focus/domain/focus_session_status.dart';
import 'package:forge/features/focus/domain/focus_time_policy.dart';

/// A [FocusSession] anchors timer truth rather than ticking it (R-FOCUS-002)
/// and exposes explicit-clear [FocusSession.copyWith] semantics (R-FOCUS-003).
void main() {
  FocusSession running() => FocusSession(
    id: FocusSessionId('fs-1'),
    profileId: ProfileId('p-1'),
    lifeAreaId: LifeAreaId('area-1'),
    mode: FocusMode.countUp,
    status: FocusSessionStatus.running,
    wallAnchorUtc: 1000,
    monotonicAnchorMicros: 5000,
    bootSessionId: 'boot-1',
    accumulatedDurationSec: 60,
    startedAtUtc: 1000,
    createdAtUtc: 1000,
    updatedAtUtc: 1000,
  );

  test('timerTruth reflects the anchored current segment', () {
    final TimerTruth truth = running().timerTruth;
    expect(truth.bootSessionId, 'boot-1');
    expect(truth.monotonicAnchor, const Duration(microseconds: 5000));
    expect(truth.wallAnchorUtcMicros, 1000);
  });

  test('isOpen is derived from the status', () {
    expect(running().isOpen, isTrue);
    expect(running().isDeleted, isFalse);
  });

  test('copyWith to a terminal status can set ended_at explicitly', () {
    final FocusSession ended = running().copyWith(
      status: FocusSessionStatus.completed,
      endedAtUtc: 9000,
      revision: 2,
      updatedAtUtc: 9000,
    );
    expect(ended.status, FocusSessionStatus.completed);
    expect(ended.isOpen, isFalse);
    expect(ended.endedAtUtc, 9000);
    expect(ended.revision, 2);
  });

  test('copyWith can set and clear the deleted tombstone', () {
    final FocusSession deleted = running().copyWith(deletedAtUtc: 7000);
    expect(deleted.deletedAtUtc, 7000);
    expect(deleted.isDeleted, isTrue);
    final FocusSession restored = deleted.copyWith(deletedAtUtc: null);
    expect(restored.deletedAtUtc, isNull);
    expect(restored.isDeleted, isFalse);
  });

  test('copyWith with no arguments preserves the open session', () {
    final FocusSession copy = running().copyWith();
    expect(copy.status, FocusSessionStatus.running);
    expect(copy.endedAtUtc, isNull);
    expect(copy.wallAnchorUtc, 1000);
    expect(copy.monotonicAnchorMicros, 5000);
    expect(copy.bootSessionId, 'boot-1');
    expect(copy.accumulatedDurationSec, 60);
  });
}
