/// Coverage for [ForgeWidgetBridge] routing and publish paths (R-WIDGET-002/003).
///
/// Complements the timeout suite by exercising the non-timeout branches: a
/// verification failure short-circuits to a failed result, a supported handler
/// is routed to and its receipt returned, an unsupported action yields a
/// non-retryable `unavailableCapability` failure, and a publish persists
/// locally then pushes to the native channel.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/widgets/application/forge_widget_bridge.dart';
import 'package:forge/features/widgets/application/widget_bridge.dart';
import 'package:forge/features/widgets/application/widget_intent_verifier.dart';
import 'package:forge/features/widgets/domain/widget_intent.dart';
import 'package:forge/features/widgets/domain/widget_snapshot.dart';
import 'package:forge/features/widgets/domain/widget_surface.dart';
import 'package:forge/features/widgets/infrastructure/in_memory_widget_host_channel.dart';
import 'package:forge/features/widgets/infrastructure/in_memory_widget_snapshot_store.dart';
import 'package:forge/features/widgets/infrastructure/keyed_hash_widget_intent_signer.dart';

import '../../../../helpers/fake_clock.dart';

const String _secret = 'shared-bridge-secret-value';

/// A handler that supports the completeTask action and returns a canned result.
final class _CompleteTaskHandler implements WidgetCommandHandler {
  int handleCalls = 0;
  VerifiedWidgetCommand? lastCommand;

  @override
  bool supports(WidgetIntentAction action) =>
      action == WidgetIntentAction.completeTask;

  @override
  Future<Result<CommittedCommandResult>> handle(
    VerifiedWidgetCommand command,
  ) async {
    handleCalls += 1;
    lastCommand = command;
    return Success<CommittedCommandResult>(
      CommittedCommandResult(
        commandId: CommandId(command.derivedCommandId),
        resultCode: 'ok',
        payloadVersion: 1,
        commitSeq: 11,
        replayed: false,
      ),
    );
  }
}

void main() {
  final ProfileId profile = ProfileId('profile-1');
  final FakeClock clock = FakeClock(initialUtc: DateTime.utc(2024, 6, 1, 12));
  final KeyedHashWidgetIntentSigner signer = KeyedHashWidgetIntentSigner(
    secret: _secret,
  );

  WidgetIntentVerifier verifier() => WidgetIntentVerifier(
    signer: signer,
    clock: clock,
    activeProfileId: profile,
  );

  WidgetIntent signedIntent({
    String intentId = 'tap-1',
    WidgetIntentAction action = WidgetIntentAction.completeTask,
    String target = 'task-1',
    String? token,
  }) {
    final int issued = clock.utcNow().microsecondsSinceEpoch;
    final WidgetIntent unsigned = WidgetIntent(
      intentId: intentId,
      profileId: profile.value,
      action: action,
      surfaceWire: WidgetSurface.todayTasks.wireName,
      targetEntityId: target,
      issuedAtUtcMicros: issued,
      token: '',
    );
    return WidgetIntent(
      intentId: intentId,
      profileId: profile.value,
      action: action,
      surfaceWire: WidgetSurface.todayTasks.wireName,
      targetEntityId: target,
      issuedAtUtcMicros: issued,
      token: token ?? signer.sign(unsigned.canonicalPayload()),
    );
  }

  ForgeWidgetBridge bridge({
    List<WidgetCommandHandler> handlers = const <WidgetCommandHandler>[],
  }) => ForgeWidgetBridge(
    verifier: verifier(),
    handlers: handlers,
    channel: InMemoryWidgetHostChannel(),
    snapshots: InMemoryWidgetSnapshotStore(),
  );

  group('execute', () {
    test('a verification failure short-circuits to a failed result', () async {
      final Result<CommittedCommandResult> result = await bridge(
        handlers: <WidgetCommandHandler>[_CompleteTaskHandler()],
      ).execute(signedIntent(token: 'forged-token'));

      expect(result, isA<Failed<CommittedCommandResult>>());
    });

    test('routes a verified command to the first supporting handler', () async {
      final _CompleteTaskHandler handler = _CompleteTaskHandler();
      final Result<CommittedCommandResult> result = await bridge(
        handlers: <WidgetCommandHandler>[handler],
      ).execute(signedIntent());

      expect(result, isA<Success<CommittedCommandResult>>());
      expect(handler.handleCalls, 1);
      expect(handler.lastCommand!.derivedCommandId, 'widget-tap-1');
      expect(
        (result as Success<CommittedCommandResult>).value.resultCode,
        'ok',
      );
    });

    test(
      'an unhandled action returns a non-retryable unavailable failure',
      () async {
        // No handler supports the (valid, signed) checkInHabit action.
        final Result<CommittedCommandResult> result =
            await bridge(
              handlers: <WidgetCommandHandler>[_CompleteTaskHandler()],
            ).execute(
              signedIntent(
                action: WidgetIntentAction.checkInHabit,
                target: 'habit-1',
              ),
            );

        final Failure failure =
            (result as Failed<CommittedCommandResult>).failure;
        expect(failure.kind, FailureKind.unavailableCapability);
        expect(failure.retryable, isFalse);
        expect(failure.code, startsWith('widget.action_unhandled'));
        expect(failure.redactedCause, WidgetIntentAction.checkInHabit.name);
      },
    );
  });

  group('publish', () {
    test(
      'persists to the local store and pushes to the native channel',
      () async {
        final InMemoryWidgetHostChannel channel = InMemoryWidgetHostChannel();
        final InMemoryWidgetSnapshotStore store = InMemoryWidgetSnapshotStore();
        final ForgeWidgetBridge widgetBridge = ForgeWidgetBridge(
          verifier: verifier(),
          handlers: const <WidgetCommandHandler>[],
          channel: channel,
          snapshots: store,
        );
        final WidgetSnapshot snapshot = WidgetSnapshot(
          version: WidgetSnapshot.currentVersion,
          surfaceWire: WidgetSurface.todayTasks.wireName,
          profileId: profile.value,
          generatedAtUtcMicros: clock.utcNow().microsecondsSinceEpoch,
          stalenessThresholdSeconds: 1800,
          redacted: false,
          items: <WidgetSnapshotItem>[
            WidgetSnapshotItem(id: 'task-1', title: 'Ship widgets'),
          ],
        );

        await widgetBridge.publish(snapshot);

        expect(await store.load(WidgetSurface.todayTasks), snapshot);
        expect(channel.read(WidgetSurface.todayTasks), snapshot);
      },
    );
  });
}
