/// Tests for [QuickNoteWidgetCommandHandler] (R-WIDGET-003, R-WIDGET-004).
///
/// The behaviour worth pinning is the indirection itself: captured text is
/// exchanged for an opaque one-shot key, so
///
///   * the words never appear in the intent (nothing to leak through a
///     PendingIntent or the OS work queue);
///   * a replayed delivery finds the key consumed and commits nothing, so a
///     retried broadcast cannot append the same line twice.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/notes/application/note_quick_capture_contract.dart';
import 'package:forge/features/widgets/domain/widget_intent.dart';
import 'package:forge/features/widgets/infrastructure/in_memory_widget_host_channel.dart';
import 'package:forge/features/widgets/infrastructure/quick_note_widget_command_handler.dart';

final class _FakeCapture implements NoteQuickCaptureContract {
  final List<String> appended = <String>[];
  CommandId? lastCommandId;

  @override
  Future<Result<CommittedCommandResult>> appendToQuickNote({
    required CommandId commandId,
    required ProfileId profileId,
    required String text,
  }) async {
    appended.add(text);
    lastCommandId = commandId;
    return Success<CommittedCommandResult>(
      CommittedCommandResult(
        commandId: commandId,
        resultCode: 'appended',
        payloadVersion: 1,
        commitSeq: 1,
        replayed: false,
      ),
    );
  }
}

VerifiedWidgetCommand _command({
  String intentId = 'i-1',
  String stagingKey = 'stage-1',
}) => VerifiedWidgetCommand(
  intentId: intentId,
  profileId: 'p-1',
  action: WidgetIntentAction.appendQuickNote,
  surfaceWire: 'quick_note',
  targetEntityId: stagingKey,
  canonicalPayload: '{}',
);

void main() {
  test('supports only the append action', () {
    final QuickNoteWidgetCommandHandler handler = QuickNoteWidgetCommandHandler(
      capture: _FakeCapture(),
      channel: InMemoryWidgetHostChannel(),
    );

    expect(handler.supports(WidgetIntentAction.appendQuickNote), isTrue);
    expect(handler.supports(WidgetIntentAction.completeTask), isFalse);
    expect(handler.supports(WidgetIntentAction.startFocus), isFalse);
  });

  test('exchanges the staging key for the text and appends it', () async {
    final _FakeCapture capture = _FakeCapture();
    final InMemoryWidgetHostChannel channel = InMemoryWidgetHostChannel();
    channel.stagedCaptures['stage-7'] = 'ring the dentist';

    final Result<CommittedCommandResult> result =
        await QuickNoteWidgetCommandHandler(
          capture: capture,
          channel: channel,
        ).handle(_command(intentId: 'abc', stagingKey: 'stage-7'));

    expect(result, isA<Success<CommittedCommandResult>>());
    expect(capture.appended, <String>['ring the dentist']);
    expect(capture.lastCommandId!.value, 'widget-abc');
  });

  test('a replayed delivery appends nothing (the key is one-shot)', () async {
    final _FakeCapture capture = _FakeCapture();
    final InMemoryWidgetHostChannel channel = InMemoryWidgetHostChannel();
    channel.stagedCaptures['stage-7'] = 'once only';
    final QuickNoteWidgetCommandHandler handler = QuickNoteWidgetCommandHandler(
      capture: capture,
      channel: channel,
    );

    await handler.handle(_command(stagingKey: 'stage-7'));
    final Result<CommittedCommandResult> replay = await handler.handle(
      _command(stagingKey: 'stage-7'),
    );

    expect(capture.appended, <String>['once only']);
    expect(replay, isA<Failed<CommittedCommandResult>>());
    expect(replay.failureOrNull!.code, 'widget_capture_not_staged');
  });

  test('a blank staged capture is not committed as an empty note', () async {
    final _FakeCapture capture = _FakeCapture();
    final InMemoryWidgetHostChannel channel = InMemoryWidgetHostChannel();
    channel.stagedCaptures['stage-7'] = '   \n  ';

    final Result<CommittedCommandResult> result =
        await QuickNoteWidgetCommandHandler(
          capture: capture,
          channel: channel,
        ).handle(_command(stagingKey: 'stage-7'));

    expect(result, isA<Failed<CommittedCommandResult>>());
    expect(capture.appended, isEmpty);
  });
}
