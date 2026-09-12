/// Tests for [FocusWidgetCommandHandler] (R-WIDGET-003, R-FOCUS-001..003).
///
/// These three actions are what make the Focus widget a control rather than a
/// shortcut, so the behaviour worth pinning is:
///
///   * start opens a COUNT-UP session — a home-screen button cannot ask which
///     preset the user meant, so it must not silently pick a 25-minute timer;
///   * pause/resume/stop act on the session that is actually open, read at
///     execution time, NOT on the id the (possibly stale) widget sent;
///   * a tap that arrives after the session ended fails honestly instead of
///     inventing a target.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/focus/application/focus_command_service.dart';
import 'package:forge/features/focus/application/focus_commands.dart';
import 'package:forge/features/focus/application/focus_today_contract.dart';
import 'package:forge/features/widgets/domain/widget_intent.dart';
import 'package:forge/features/widgets/infrastructure/focus_widget_command_handler.dart';

final class _FakeFocusCommands implements FocusCommandService {
  final List<String> calls = <String>[];
  CommandId? lastCommandId;
  String? lastSessionId;
  String? lastLifeAreaId;

  Result<CommittedCommandResult> _ok(CommandId commandId, String code) {
    lastCommandId = commandId;
    return Success<CommittedCommandResult>(
      CommittedCommandResult(
        commandId: commandId,
        resultCode: code,
        payloadVersion: 1,
        commitSeq: 1,
        replayed: false,
      ),
    );
  }

  @override
  Future<Result<CommittedCommandResult>> start({
    required CommandId commandId,
    required ProfileId profileId,
    required StartFocusSessionInput input,
  }) async {
    calls.add('start');
    lastLifeAreaId = input.lifeAreaId;
    return _ok(commandId, 'started');
  }

  @override
  Future<Result<CommittedCommandResult>> pause({
    required CommandId commandId,
    required ProfileId profileId,
    required PauseFocusSessionInput input,
  }) async {
    calls.add('pause');
    lastSessionId = input.sessionId;
    return _ok(commandId, 'paused');
  }

  @override
  Future<Result<CommittedCommandResult>> resume({
    required CommandId commandId,
    required ProfileId profileId,
    required ResumeFocusSessionInput input,
  }) async {
    calls.add('resume');
    lastSessionId = input.sessionId;
    return _ok(commandId, 'resumed');
  }

  @override
  Future<Result<CommittedCommandResult>> end({
    required CommandId commandId,
    required ProfileId profileId,
    required EndFocusSessionInput input,
  }) async {
    calls.add('end');
    lastSessionId = input.sessionId;
    return _ok(commandId, 'ended');
  }

  @override
  Future<Result<CommittedCommandResult>> cancel({
    required CommandId commandId,
    required ProfileId profileId,
    required CancelFocusSessionInput input,
  }) => throw UnimplementedError();

  @override
  Future<Result<CommittedCommandResult>> correct({
    required CommandId commandId,
    required ProfileId profileId,
    required CorrectFocusSessionInput input,
  }) => throw UnimplementedError();
}

final class _FakeToday implements FocusTodayContract {
  _FakeToday(this._session);

  final FocusSnapshotStub? _session;

  @override
  Future<FocusTodaySnapshot?> activeSession(
    ProfileId profileId, {
    LifeAreaId? lifeAreaId,
  }) async => _session?.build();
}

/// Minimal builder for the fields this handler reads.
final class FocusSnapshotStub {
  const FocusSnapshotStub({required this.sessionId, required this.statusWire});

  final String sessionId;
  final String statusWire;

  FocusTodaySnapshot build() => FocusTodaySnapshot(
    sessionId: sessionId,
    statusWire: statusWire,
    modeWire: 'count_up',
    accumulatedDurationSec: 60,
    wallAnchorUtc: 0,
    startedAtUtc: 0,
  );
}

FocusWidgetCommandHandler _handler(
  _FakeFocusCommands commands, {
  FocusSnapshotStub? session,
}) => FocusWidgetCommandHandler(
  commands: commands,
  today: _FakeToday(session),
  defaultLifeAreaId: LifeAreaId('area-1'),
);

VerifiedWidgetCommand _command(
  WidgetIntentAction action, {
  String intentId = 'i-1',
  String target = 'focus-session',
}) => VerifiedWidgetCommand(
  intentId: intentId,
  profileId: 'p-1',
  action: action,
  surfaceWire: 'study_focus_countdown',
  targetEntityId: target,
  canonicalPayload: '{}',
);

void main() {
  test('supports exactly the three focus actions', () {
    final FocusWidgetCommandHandler handler = _handler(_FakeFocusCommands());

    expect(handler.supports(WidgetIntentAction.startFocus), isTrue);
    expect(handler.supports(WidgetIntentAction.toggleFocus), isTrue);
    expect(handler.supports(WidgetIntentAction.stopFocus), isTrue);
    expect(handler.supports(WidgetIntentAction.completeTask), isFalse);
    expect(handler.supports(WidgetIntentAction.appendQuickNote), isFalse);
  });

  test('start opens a count-up session in the default life area', () async {
    final _FakeFocusCommands commands = _FakeFocusCommands();

    final Result<CommittedCommandResult> result = await _handler(
      commands,
    ).handle(_command(WidgetIntentAction.startFocus, intentId: 'abc'));

    expect(result, isA<Success<CommittedCommandResult>>());
    expect(commands.calls, <String>['start']);
    expect(commands.lastLifeAreaId, 'area-1');
    // Idempotency: the same tap re-delivered derives the same command id.
    expect(commands.lastCommandId!.value, 'widget-abc');
  });

  test('toggle pauses a running session', () async {
    final _FakeFocusCommands commands = _FakeFocusCommands();

    await _handler(
      commands,
      session: const FocusSnapshotStub(sessionId: 's-9', statusWire: 'running'),
    ).handle(_command(WidgetIntentAction.toggleFocus));

    expect(commands.calls, <String>['pause']);
    expect(commands.lastSessionId, 's-9');
  });

  test('toggle resumes a paused session', () async {
    final _FakeFocusCommands commands = _FakeFocusCommands();

    await _handler(
      commands,
      session: const FocusSnapshotStub(sessionId: 's-9', statusWire: 'paused'),
    ).handle(_command(WidgetIntentAction.toggleFocus));

    expect(commands.calls, <String>['resume']);
  });

  test('stop ends the session that is open, not the id sent', () async {
    final _FakeFocusCommands commands = _FakeFocusCommands();

    // The widget's snapshot is seconds old and names a session the user already
    // ended and replaced. Acting on the sent id would stop the WRONG session.
    await _handler(
      commands,
      session: const FocusSnapshotStub(
        sessionId: 'live-session',
        statusWire: 'running',
      ),
    ).handle(_command(WidgetIntentAction.stopFocus, target: 'stale-session'));

    expect(commands.calls, <String>['end']);
    expect(commands.lastSessionId, 'live-session');
  });

  test('a tap with no open session fails instead of guessing', () async {
    final _FakeFocusCommands commands = _FakeFocusCommands();

    final Result<CommittedCommandResult> result = await _handler(
      commands,
    ).handle(_command(WidgetIntentAction.stopFocus));

    expect(result, isA<Failed<CommittedCommandResult>>());
    expect(result.failureOrNull!.kind, FailureKind.conflict);
    expect(commands.calls, isEmpty);
  });

  test('an unknown session status commits nothing', () async {
    final _FakeFocusCommands commands = _FakeFocusCommands();

    final Result<CommittedCommandResult> result = await _handler(
      commands,
      session: const FocusSnapshotStub(
        sessionId: 's-1',
        statusWire: 'completed',
      ),
    ).handle(_command(WidgetIntentAction.toggleFocus));

    expect(result, isA<Failed<CommittedCommandResult>>());
    expect(commands.calls, isEmpty);
  });
}
