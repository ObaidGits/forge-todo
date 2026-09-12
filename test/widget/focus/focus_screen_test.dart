import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/core/ui/components/forge_milestone.dart';
import 'package:forge/core/ui/components/state_view.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/core/ui/motifs/forge_ember.dart';
import 'package:forge/features/focus/application/focus_command_service.dart';
import 'package:forge/features/focus/application/focus_commands.dart';
import 'package:forge/features/focus/application/focus_today_contract.dart';
import 'package:forge/features/focus/domain/focus_mode.dart';
import 'package:forge/features/focus/domain/focus_time_policy.dart';
import 'package:forge/features/focus/presentation/focus_providers.dart';
import 'package:forge/features/focus/presentation/focus_screen.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Widget, semantics and interaction tests for the Foundry-migrated Focus
/// screen (`UXR-SCR-007`, `UXR-MTF-003`, `UXR-SCR-009`).
///
/// **Validates: Requirements R-FOCUS-001, R-FOCUS-002, R-FOCUS-003,
/// R-FOCUS-004, R-FOCUS-006, NFR-A11Y-001, NFR-A11Y-002, NFR-A11Y-003**
void main() {
  // A controllable, non-ticking cosmetic ticker so pumpAndSettle settles.
  final tickerOverride = focusTickerProvider.overrideWith(
    (Ref ref) => const Stream<int>.empty(),
  );

  MaterialApp app() => MaterialApp(
    theme: ForgeTheme.light(),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    // The shell owns the Ember viewport scope in production; the test provides
    // one so the active-focus accent registers against the budget.
    home: const ForgeEmberScope(child: Scaffold(body: FocusScreen())),
  );

  // Not wired: no profile / command service, so the screen is unavailable.
  Widget unwired() => ProviderScope(overrides: [tickerOverride], child: app());

  Widget wiredHost(_FakeFocus fake, {FocusTimeCorrection? correction}) =>
      ProviderScope(
        overrides: [
          tickerOverride,
          focusProfileProvider.overrideWithValue(ProfileId('p1')),
          focusContractProvider.overrideWithValue(fake),
          focusCommandServiceProvider.overrideWithValue(fake),
          focusDefaultAreaProvider.overrideWithValue(LifeAreaId('area1')),
          focusClockProvider.overrideWithValue(_FixedClock()),
          // The correction is produced by a controller now (it runs the resume
          // reconciler on launch/resume), so the test supplies a controller
          // seeded with the ambiguous outcome rather than a bare value.
          if (correction != null)
            focusTimeCorrectionProvider.overrideWith(
              () => _SeededTimeCorrection(correction),
            ),
        ],
        child: app(),
      );

  testWidgets('shows a calm unavailable state via the shared StateView', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(unwired());
    await tester.pumpAndSettle();

    expect(find.byType(StateView), findsOneWidget);
    expect(find.text("Focus isn't available yet"), findsOneWidget);
    // No dominant action in the unavailable state.
    expect(find.byType(FilledButton), findsNothing);
  });

  testWidgets('no active session shows the start presets (R-FOCUS-004)', (
    WidgetTester tester,
  ) async {
    final _FakeFocus fake = _FakeFocus();
    await tester.pumpWidget(wiredHost(fake));
    await tester.pumpAndSettle();

    expect(find.text('Start a focus session'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('focus-start-count-up')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('focus-start-pomodoro')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('focus-start-deep-work')),
      findsOneWidget,
    );
  });

  testWidgets('starting count up opens a running session (R-FOCUS-001)', (
    WidgetTester tester,
  ) async {
    final _FakeFocus fake = _FakeFocus();
    await tester.pumpWidget(wiredHost(fake));
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey<String>('focus-start-count-up')),
    );
    await tester.pumpAndSettle();

    expect(fake.calls, contains('start'));
    expect(find.text('Running'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('focus-pause')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('focus-end')), findsOneWidget);
  });

  testWidgets('running session can be paused and resumed (R-FOCUS-003)', (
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
    await tester.pumpWidget(wiredHost(fake));
    await tester.pumpAndSettle();

    // Elapsed derives from the durable accumulated seconds (01:05).
    expect(find.text('01:05'), findsOneWidget);
    expect(find.text('Running'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('focus-pause')));
    await tester.pumpAndSettle();
    expect(fake.calls, contains('pause'));
    expect(find.text('Paused'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('focus-resume')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('focus-resume')));
    await tester.pumpAndSettle();
    expect(fake.calls, contains('resume'));
    expect(find.text('Running'), findsOneWidget);
  });

  testWidgets('ending the session returns to the start area (R-FOCUS-003)', (
    WidgetTester tester,
  ) async {
    final _FakeFocus fake = _FakeFocus(
      initial: const FocusTodaySnapshot(
        sessionId: 's1',
        statusWire: 'running',
        modeWire: 'count_up',
        accumulatedDurationSec: 0,
        wallAnchorUtc: 1718452800000000,
        startedAtUtc: 1718452800000000,
      ),
    );
    await tester.pumpWidget(wiredHost(fake));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey<String>('focus-end')));
    await tester.pumpAndSettle();

    expect(fake.calls, contains('end'));
    expect(find.text('Start a focus session'), findsOneWidget);
  });

  testWidgets('timer position and dominant control size are stable across '
      'pause/resume (UXR-SCR-007)', (WidgetTester tester) async {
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
    await tester.pumpWidget(wiredHost(fake));
    await tester.pumpAndSettle();

    final Finder timer = find.byKey(const ValueKey<String>('focus-elapsed'));
    final Offset timerRunning = tester.getTopLeft(timer);
    final Size controlRunning = tester.getSize(
      find.byKey(const ValueKey<String>('focus-pause')),
    );

    await tester.tap(find.byKey(const ValueKey<String>('focus-pause')));
    await tester.pumpAndSettle();

    // The timer has not moved and the dominant control keeps its dimensions
    // even though its label switched from Pause to Resume (UXR-SCR-007).
    expect(tester.getTopLeft(timer), timerRunning);
    final Size controlPaused = tester.getSize(
      find.byKey(const ValueKey<String>('focus-resume')),
    );
    expect(controlPaused, controlRunning);
  });

  testWidgets(
    'active session is the reserved Ember active-focus accent (UXR-MTF-003)',
    (WidgetTester tester) async {
      final _FakeFocus fake = _FakeFocus(
        initial: const FocusTodaySnapshot(
          sessionId: 's1',
          statusWire: 'running',
          modeWire: 'count_up',
          accumulatedDurationSec: 0,
          wallAnchorUtc: 1718452800000000,
          startedAtUtc: 1718452800000000,
        ),
      );
      await tester.pumpWidget(wiredHost(fake));
      await tester.pumpAndSettle();

      final ForgeEmberAccent accent = tester.widget<ForgeEmberAccent>(
        find.byType(ForgeEmberAccent),
      );
      expect(accent.purpose, ForgeEmberPurpose.activeFocus);
      // No assertion should have tripped for the one-dominant-per-viewport
      // budget.
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'reboot/discontinuity time-correction is explained, not fabricated '
    '(UXR-SCR-007, R-FOCUS-002)',
    (WidgetTester tester) async {
      final _FakeFocus fake = _FakeFocus(
        initial: const FocusTodaySnapshot(
          sessionId: 's1',
          statusWire: 'running',
          modeWire: 'count_up',
          accumulatedDurationSec: 0,
          wallAnchorUtc: 1718452800000000,
          startedAtUtc: 1718452800000000,
        ),
      );
      await tester.pumpWidget(
        wiredHost(
          fake,
          correction: const FocusTimeCorrection(
            sessionId: 's1',
            reason: AmbiguityReason.wallDeltaExceedsBound,
            floorSeconds: 1500,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text("Check this session's time"), findsOneWidget);
      // The explanation states the safe lower bound (25:00), never a
      // fabricated duration.
      expect(find.textContaining('25:00'), findsOneWidget);

      // It can be acknowledged and dismissed.
      await tester.tap(
        find.byKey(const ValueKey<String>('focus-time-correction-dismiss')),
      );
      await tester.pumpAndSettle();
      expect(find.text("Check this session's time"), findsNothing);
    },
  );

  testWidgets('a time correction for a different session is not shown', (
    WidgetTester tester,
  ) async {
    final _FakeFocus fake = _FakeFocus(
      initial: const FocusTodaySnapshot(
        sessionId: 's1',
        statusWire: 'running',
        modeWire: 'count_up',
        accumulatedDurationSec: 0,
        wallAnchorUtc: 1718452800000000,
        startedAtUtc: 1718452800000000,
      ),
    );
    await tester.pumpWidget(
      wiredHost(
        fake,
        correction: const FocusTimeCorrection(
          sessionId: 'other-session',
          reason: AmbiguityReason.wallClockWentBackwards,
          floorSeconds: 60,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text("Check this session's time"), findsNothing);
  });

  testWidgets('the running accent breathes and a paused one holds still '
      '(UXR-MTF-003, UXR-SCR-007)', (WidgetTester tester) async {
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
    await tester.pumpWidget(wiredHost(fake));
    await tester.pumpAndSettle();

    final Finder breath = find.byType(ForgeEmberBreath);
    expect(tester.widget<ForgeEmberBreath>(breath).breathing, isTrue);
    // The breath rides the same cosmetic heartbeat as the timer.
    expect(tester.widget<ForgeEmberBreath>(breath).phaseSeconds, 65);

    final Offset timer = tester.getTopLeft(
      find.byKey(const ValueKey<String>('focus-elapsed')),
    );
    await tester.tap(find.byKey(const ValueKey<String>('focus-pause')));
    await tester.pumpAndSettle();

    // Paused: static glow, and the glow never moved the timer.
    expect(tester.widget<ForgeEmberBreath>(breath).breathing, isFalse);
    expect(
      tester.getTopLeft(find.byKey(const ValueKey<String>('focus-elapsed'))),
      timer,
    );
  });

  testWidgets('a completed timed block earns one milestone moment on end '
      '(UXR-MTF-003)', (WidgetTester tester) async {
    final _FakeFocus fake = _FakeFocus(
      initial: const FocusTodaySnapshot(
        sessionId: 's1',
        statusWire: 'running',
        modeWire: 'interval',
        accumulatedDurationSec: 1500,
        wallAnchorUtc: 1718452800000000,
        startedAtUtc: 1718452800000000,
        plannedDurationSec: 1500,
      ),
    );
    await tester.pumpWidget(wiredHost(fake));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey<String>('focus-end')));
    await tester.pump();
    await tester.pump();

    expect(find.byType(ForgeMilestone), findsOneWidget);
    expect(find.text('Deep focus block complete'), findsOneWidget);
    expect(find.text('25:00'), findsWidgets);

    // One shot: the moment leaves on its own.
    await tester.pumpAndSettle();
    expect(find.byType(ForgeMilestone), findsNothing);
    expect(find.text('Start a focus session'), findsOneWidget);
  });

  testWidgets('an unfinished session ends quietly, with no celebration', (
    WidgetTester tester,
  ) async {
    final _FakeFocus fake = _FakeFocus(
      initial: const FocusTodaySnapshot(
        sessionId: 's1',
        statusWire: 'running',
        modeWire: 'interval',
        accumulatedDurationSec: 120,
        wallAnchorUtc: 1718452800000000,
        startedAtUtc: 1718452800000000,
        plannedDurationSec: 1500,
      ),
    );
    await tester.pumpWidget(wiredHost(fake));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey<String>('focus-end')));
    await tester.pumpAndSettle();

    expect(find.byType(ForgeMilestone), findsNothing);
    expect(find.text('Start a focus session'), findsOneWidget);
  });

  testWidgets('active session meets tap-target and labeling guidelines', (
    WidgetTester tester,
  ) async {
    final _FakeFocus fake = _FakeFocus(
      initial: const FocusTodaySnapshot(
        sessionId: 's1',
        statusWire: 'running',
        modeWire: 'interval',
        accumulatedDurationSec: 0,
        wallAnchorUtc: 1718452800000000,
        startedAtUtc: 1718452800000000,
        plannedDurationSec: 1500,
      ),
    );
    await tester.pumpWidget(wiredHost(fake));
    await tester.pumpAndSettle();

    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    expect(tester.takeException(), isNull);
  });
}

/// A shared fake standing in for both the read contract and command service so
/// intents mutate the observed active session in place.
final class _FakeFocus implements FocusCommandService, FocusTodayContract {
  _FakeFocus({FocusTodaySnapshot? initial}) : _snapshot = initial;

  FocusTodaySnapshot? _snapshot;
  final List<String> calls = <String>[];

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

  FocusTodaySnapshot _withStatus(String statusWire) => FocusTodaySnapshot(
    sessionId: _snapshot!.sessionId,
    statusWire: statusWire,
    modeWire: _snapshot!.modeWire,
    accumulatedDurationSec: _snapshot!.accumulatedDurationSec,
    wallAnchorUtc: _snapshot!.wallAnchorUtc,
    startedAtUtc: _snapshot!.startedAtUtc,
    plannedDurationSec: _snapshot!.plannedDurationSec,
    linkLabel: _snapshot!.linkLabel,
  );

  @override
  Future<Result<CommittedCommandResult>> start({
    required CommandId commandId,
    required ProfileId profileId,
    required StartFocusSessionInput input,
  }) async {
    calls.add('start');
    final FocusMode mode =
        input.preset?.mode ?? input.mode ?? FocusMode.countUp;
    _snapshot = FocusTodaySnapshot(
      sessionId: 's1',
      statusWire: 'running',
      modeWire: mode.wire,
      accumulatedDurationSec: 0,
      wallAnchorUtc: 1718452800000000,
      startedAtUtc: 1718452800000000,
      plannedDurationSec: mode == FocusMode.interval
          ? (input.preset?.plannedDurationSec ?? input.plannedDurationSec)
          : null,
    );
    return _ok(commandId);
  }

  @override
  Future<Result<CommittedCommandResult>> pause({
    required CommandId commandId,
    required ProfileId profileId,
    required PauseFocusSessionInput input,
  }) async {
    calls.add('pause');
    _snapshot = _withStatus('paused');
    return _ok(commandId);
  }

  @override
  Future<Result<CommittedCommandResult>> resume({
    required CommandId commandId,
    required ProfileId profileId,
    required ResumeFocusSessionInput input,
  }) async {
    calls.add('resume');
    _snapshot = _withStatus('running');
    return _ok(commandId);
  }

  @override
  Future<Result<CommittedCommandResult>> end({
    required CommandId commandId,
    required ProfileId profileId,
    required EndFocusSessionInput input,
  }) async {
    calls.add('end');
    _snapshot = null;
    return _ok(commandId);
  }

  @override
  Future<Result<CommittedCommandResult>> cancel({
    required CommandId commandId,
    required ProfileId profileId,
    required CancelFocusSessionInput input,
  }) async {
    calls.add('cancel');
    _snapshot = null;
    return _ok(commandId);
  }

  @override
  Future<Result<CommittedCommandResult>> correct({
    required CommandId commandId,
    required ProfileId profileId,
    required CorrectFocusSessionInput input,
  }) async {
    calls.add('correct');
    return _ok(commandId);
  }
}

final class _FixedClock implements Clock {
  @override
  DateTime utcNow() => DateTime.utc(2024, 6, 15, 12);

  @override
  String timezoneId() => 'UTC';
}

/// A [FocusTimeCorrectionController] pre-seeded with an ambiguous outcome, so the
/// notice can be asserted without running the real resume reconciler.
final class _SeededTimeCorrection extends FocusTimeCorrectionController {
  _SeededTimeCorrection(this._seed);

  final FocusTimeCorrection _seed;

  @override
  FocusTimeCorrection? build() => _seed;

  @override
  Future<void> reconcile() async {
    // The seeded state is the subject under test; re-resolving would clear it.
  }
}
