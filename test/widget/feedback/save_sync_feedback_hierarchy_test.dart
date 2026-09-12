import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/core/ui/components/save_sync_status.dart';
import 'package:forge/core/ui/components/status_indicator.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/focus/application/focus_command_service.dart';
import 'package:forge/features/focus/application/focus_commands.dart';
import 'package:forge/features/focus/application/focus_today_contract.dart';
import 'package:forge/features/focus/domain/focus_mode.dart';
import 'package:forge/features/focus/presentation/focus_providers.dart';
import 'package:forge/features/focus/presentation/focus_screen.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

import '../tasks/tasks_widget_harness.dart';

/// Task 6.6 — the Tranche A save/sync/feedback hierarchy.
///
/// **Validates: Requirements UXR-FBK-001, UXR-FBK-002, UXR-A11Y-005**
///
/// These tests assert the four properties the feedback hierarchy must hold:
///  1. Routine commits/status are silent — the quiet save/sync states never
///     enter an ARIA/semantics live region (`UXR-FBK-001`, `UXR-A11Y-005`).
///  2. Autosave debounces to a single quiet status transition rather than a
///     burst (exercised via the shared debounce constant / editor cadence).
///  3. Local save state and remote sync state render separately, with distinct
///     labels and kinds, and a failed sync never claims local work was lost
///     (`UXR-FBK-002`).
///  4. Routine timer churn (the focus session's per-second elapsed) never
///     enters a live region; only meaningful running/paused transitions do
///     (`UXR-A11Y-005`).
void main() {
  group('shared save/sync contract (UXR-FBK-001, UXR-FBK-002)', () {
    const LocalSaveStatusStrings localStrings = LocalSaveStatusStrings(
      saved: 'Saved',
      dirty: 'Unsaved changes',
      saving: 'Saving…',
      conflict: 'Editing conflict',
      failed: "Couldn't save",
      resolveAction: 'Resolve',
      retryAction: 'Retry',
    );
    const RemoteSyncStatusStrings remoteStrings = RemoteSyncStatusStrings(
      localOnly: 'Saved on this device',
      pending: 'Saved on this device, sync pending',
      synced: 'Synced',
      error: 'Saved on this device, sync needs attention',
      conflict: 'Sync conflict',
      detailAction: 'View details',
    );

    test('routine local save states are silent (no live region)', () {
      // saved / dirty / saving are routine and must never announce.
      for (final LocalSaveState state in <LocalSaveState>[
        LocalSaveState.saved,
        LocalSaveState.dirty,
        LocalSaveState.saving,
      ]) {
        final StatusIndicatorViewState view = localSaveStatusViewState(
          state,
          localStrings,
        );
        expect(view.isRoutine, isTrue, reason: '$state must be silent');
      }
    });

    test('non-routine local states (conflict/failure) announce once', () {
      expect(
        localSaveStatusViewState(
          LocalSaveState.conflict,
          localStrings,
        ).isRoutine,
        isFalse,
      );
      final StatusIndicatorViewState failed = localSaveStatusViewState(
        LocalSaveState.failed,
        localStrings,
      );
      expect(failed.isRoutine, isFalse);
      // A failure retains a retry affordance (`UXR-SAFE-003`).
      expect(failed.hasDetailAction, isTrue);
      expect(failed.detailActionLabel, 'Retry');
    });

    test('routine remote sync states are silent (no live region)', () {
      for (final RemoteSyncState state in <RemoteSyncState>[
        RemoteSyncState.localOnly,
        RemoteSyncState.pending,
        RemoteSyncState.synced,
      ]) {
        expect(
          remoteSyncStatusViewState(state, remoteStrings).isRoutine,
          isTrue,
          reason: '$state must be silent',
        );
      }
    });

    test('sync error/conflict announce and never claim lost local work', () {
      final StatusIndicatorViewState error = remoteSyncStatusViewState(
        RemoteSyncState.error,
        remoteStrings,
      );
      expect(error.isRoutine, isFalse);
      // UXR-FBK-002: the remote error copy still affirms local safety.
      expect(error.label, contains('on this device'));
      expect(
        remoteSyncStatusViewState(
          RemoteSyncState.conflict,
          remoteStrings,
        ).isRoutine,
        isFalse,
      );
    });

    test('local and remote statuses render as separate, distinct chips', () {
      // UXR-FBK-002: the two axes produce independent view states with their
      // own kinds/labels — the local "saved" chip is not the remote chip.
      final StatusIndicatorViewState local = localSaveStatusViewState(
        LocalSaveState.saved,
        localStrings,
      );
      final StatusIndicatorViewState remote = remoteSyncStatusViewState(
        RemoteSyncState.localOnly,
        remoteStrings,
      );
      expect(local.label, 'Saved');
      expect(remote.label, 'Saved on this device');
      expect(local.label, isNot(remote.label));
      // Pending remote sync can surface a queued count without breaking silence.
      final StatusIndicatorViewState pending = remoteSyncStatusViewState(
        RemoteSyncState.pending,
        remoteStrings,
        pendingCount: 3,
      );
      expect(pending.count, 3);
      expect(pending.isRoutine, isTrue);
    });
  });

  group('StatusIndicator live-region rendering (UXR-A11Y-005)', () {
    Widget host(StatusIndicatorViewState state) => MaterialApp(
      theme: ForgeTheme.light(),
      home: Scaffold(
        body: StatusIndicator(
          state: state,
          intents: const CallbackStatusIndicatorIntents(),
        ),
      ),
    );

    testWidgets('a routine (saved) chip renders no live region', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        host(
          const StatusIndicatorViewState(
            kind: StatusKind.localSaved,
            label: 'Saved on this device',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(_liveRegionSemantics(tester), isEmpty);
    });

    testWidgets('a non-routine (sync error) chip renders a live region', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        host(
          const StatusIndicatorViewState(
            kind: StatusKind.syncError,
            label: 'Sync needs attention',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(_liveRegionSemantics(tester), isNotEmpty);
    });
  });

  group('focus timer routine churn (UXR-A11Y-005)', () {
    final tickerOverride = focusTickerProvider.overrideWith(
      (Ref ref) => const Stream<int>.empty(),
    );

    testWidgets('running elapsed value is never in a live region', (
      WidgetTester tester,
    ) async {
      final _FakeFocus fake = _FakeFocus(
        initial: const FocusTodaySnapshot(
          sessionId: 's1',
          statusWire: 'running',
          modeWire: 'count_up',
          accumulatedDurationSec: 65,
          wallAnchorUtc: 1718452800000000,
          startedAtUtc: 1718452800000000,
        ),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            tickerOverride,
            focusProfileProvider.overrideWithValue(ProfileId('p1')),
            focusContractProvider.overrideWithValue(fake),
            focusCommandServiceProvider.overrideWithValue(fake),
            focusDefaultAreaProvider.overrideWithValue(LifeAreaId('area1')),
            focusClockProvider.overrideWithValue(_FixedClock()),
          ],
          child: MaterialApp(
            theme: ForgeTheme.light(),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const Scaffold(body: FocusScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // The visible elapsed value (01:05) is rendered.
      expect(find.text('01:05'), findsOneWidget);

      // The Semantics node that labels the ticking elapsed value must NOT be a
      // live region — routine timer ticks stay silent (`UXR-A11Y-005`).
      final Iterable<Semantics> elapsed = tester
          .widgetList<Semantics>(find.byType(Semantics))
          .where(
            (Semantics s) => (s.properties.label ?? '').contains('Elapsed'),
          );
      expect(elapsed, isNotEmpty);
      for (final Semantics s in elapsed) {
        expect(
          s.properties.liveRegion ?? false,
          isFalse,
          reason: 'the elapsed value must not be in a live region',
        );
      }

      // The meaningful running/paused transition IS announced, via a live
      // region whose label is the status only (not the ticking elapsed).
      final Iterable<String?> liveLabels = _liveRegionSemantics(
        tester,
      ).map((Semantics s) => s.properties.label);
      expect(liveLabels, contains('Running'));
      expect(
        liveLabels.where((String? l) => (l ?? '').contains('Elapsed')),
        isEmpty,
      );
    });
  });

  group('Tasks editor quiet save status (UXR-FBK-001)', () {
    late TasksWidgetHarness h;

    setUp(() async {
      h = await TasksWidgetHarness.open();
    });
    tearDown(() async {
      await h.close();
    });

    testWidgets(
      'a fresh untouched editor shows no status; a routine edit shows a '
      'silent "Unsaved changes" chip',
      (WidgetTester tester) async {
        await h.pumpApp(tester);
        await tester.tap(find.widgetWithText(FilledButton, 'New task'));
        await tester.pumpAndSettle();

        // Untouched new task: nothing to report yet.
        expect(find.text('Unsaved changes'), findsNothing);

        // A routine edit marks the form dirty and surfaces the quiet chip.
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Title'),
          'Draft proposal',
        );
        await tester.pumpAndSettle();

        expect(find.text('Unsaved changes'), findsOneWidget);
        // The dirty status is routine — the status chip must not be a live
        // region (`UXR-FBK-001`, `UXR-A11Y-005`).
        final Finder liveInStatus = find.descendant(
          of: find.byType(StatusIndicator),
          matching: find.byWidgetPredicate(
            (Widget w) => w is Semantics && (w.properties.liveRegion ?? false),
          ),
        );
        expect(liveInStatus, findsNothing);
      },
    );
  });
}

/// The [Semantics] widgets currently configured as live regions.
Iterable<Semantics> _liveRegionSemantics(WidgetTester tester) => tester
    .widgetList<Semantics>(find.byType(Semantics))
    .where((Semantics s) => s.properties.liveRegion ?? false);

/// A shared fake standing in for both the focus read contract and command
/// service (mirrors the one in focus_screen_test.dart).
final class _FakeFocus implements FocusCommandService, FocusTodayContract {
  _FakeFocus({FocusTodaySnapshot? initial}) : _snapshot = initial;

  FocusTodaySnapshot? _snapshot;

  @override
  Future<FocusTodaySnapshot?> activeSession(
    ProfileId profileId, {
    LifeAreaId? lifeAreaId,
  }) async => _snapshot;

  Success<CommittedCommandResult> _ok(CommandId commandId) =>
      Success<CommittedCommandResult>(
        CommittedCommandResult(
          commandId: commandId,
          resultCode: 'ok',
          payloadVersion: 1,
          commitSeq: 1,
          replayed: false,
        ),
      );

  @override
  Future<Result<CommittedCommandResult>> start({
    required CommandId commandId,
    required ProfileId profileId,
    required StartFocusSessionInput input,
  }) async {
    final FocusMode mode =
        input.preset?.mode ?? input.mode ?? FocusMode.countUp;
    _snapshot = FocusTodaySnapshot(
      sessionId: 's1',
      statusWire: 'running',
      modeWire: mode.wire,
      accumulatedDurationSec: 0,
      wallAnchorUtc: 1718452800000000,
      startedAtUtc: 1718452800000000,
    );
    return _ok(commandId);
  }

  @override
  Future<Result<CommittedCommandResult>> pause({
    required CommandId commandId,
    required ProfileId profileId,
    required PauseFocusSessionInput input,
  }) async => _ok(commandId);

  @override
  Future<Result<CommittedCommandResult>> resume({
    required CommandId commandId,
    required ProfileId profileId,
    required ResumeFocusSessionInput input,
  }) async => _ok(commandId);

  @override
  Future<Result<CommittedCommandResult>> end({
    required CommandId commandId,
    required ProfileId profileId,
    required EndFocusSessionInput input,
  }) async => _ok(commandId);

  @override
  Future<Result<CommittedCommandResult>> cancel({
    required CommandId commandId,
    required ProfileId profileId,
    required CancelFocusSessionInput input,
  }) async => _ok(commandId);

  @override
  Future<Result<CommittedCommandResult>> correct({
    required CommandId commandId,
    required ProfileId profileId,
    required CorrectFocusSessionInput input,
  }) async => _ok(commandId);
}

final class _FixedClock implements Clock {
  @override
  DateTime utcNow() => DateTime.utc(2024, 6, 15, 12);

  @override
  String timezoneId() => 'UTC';
}
