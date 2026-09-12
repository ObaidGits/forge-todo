import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/focus/application/focus_command_service.dart';
import 'package:forge/features/focus/application/focus_commands.dart';
import 'package:forge/features/focus/application/focus_resume_reconciler.dart';
import 'package:forge/features/focus/application/focus_session_read_contract.dart';
import 'package:forge/features/focus/application/focus_today_contract.dart';
import 'package:forge/features/focus/domain/focus_preset.dart';
import 'package:forge/features/focus/domain/focus_time_policy.dart';

// ---------------------------------------------------------------------------
// Composition seams. Defaults keep the running app safe and honest before the
// encrypted runtime is wired; the composition root and tests override them. The
// focus feature owns its own seams so its presentation never imports another
// feature's presentation nor its own infrastructure (design.md §4/§16).
// ---------------------------------------------------------------------------

/// The active local profile, or null when no generation is open yet.
final Provider<ProfileId?> focusProfileProvider = Provider<ProfileId?>(
  (Ref ref) => null,
);

/// The focus feature's exported read contract used to surface the single open
/// session (R-FOCUS-001..003). Null until wired.
final Provider<FocusTodayContract?> focusContractProvider =
    Provider<FocusTodayContract?>((Ref ref) => null);

/// The focus feature's durable command contract (R-FOCUS-001..005). Null until
/// wired.
final Provider<FocusCommandService?> focusCommandServiceProvider =
    Provider<FocusCommandService?>((Ref ref) => null);

/// The focus feature's exported per-session read contract used to render a
/// read-only session detail (R-FOCUS-003). Null until wired.
final Provider<FocusSessionReadContract?> focusSessionReadProvider =
    Provider<FocusSessionReadContract?>((Ref ref) => null);

/// Loads the read-only detail projection for a focus session id. Auto-disposes
/// when the detail route is popped. Returns null when the stack is not wired or
/// the session does not exist.
final focusSessionDetailProvider = FutureProvider.autoDispose
    .family<FocusSessionDetail?, String>((Ref ref, String sessionId) async {
      final ProfileId? profile = ref.watch(focusProfileProvider);
      final FocusSessionReadContract? read = ref.watch(
        focusSessionReadProvider,
      );
      if (profile == null || read == null) {
        return null;
      }
      return read.sessionDetail(profile, FocusSessionId(sessionId));
    });

/// Trusted clock used only to derive the cosmetic running-segment tick from the
/// durable accumulated seconds; persistence stays anchor based (R-FOCUS-002).
final Provider<Clock> focusClockProvider = Provider<Clock>(
  (Ref ref) => const _SystemUtcClock(),
);

/// The Life Area a newly started focus session inherits (R-FOCUS-001). Null when
/// unavailable, in which case starting a session is unavailable.
final Provider<LifeAreaId?> focusDefaultAreaProvider = Provider<LifeAreaId?>(
  (Ref ref) => null,
);

/// Produces a fresh unique [CommandId] per durable command (R-GEN-005).
final Provider<CommandId Function()> focusCommandIdFactoryProvider =
    Provider<CommandId Function()>((Ref ref) => _defaultCommandId);

/// Whether the focus stack is wired at all: a profile plus a command service.
/// Drives the calm empty/unavailable distinction in the UI.
final Provider<bool> focusConfiguredProvider = Provider<bool>((Ref ref) {
  return ref.watch(focusProfileProvider) != null &&
      ref.watch(focusCommandServiceProvider) != null;
});

// ---------------------------------------------------------------------------
// Post-reboot / discontinuity time-correction explanation (R-FOCUS-002,
// UXR-SCR-007).
// ---------------------------------------------------------------------------

/// A presentation-safe description of an *ambiguous* focus elapsed time that
/// the app could not measure after a device reboot or clock discontinuity
/// (R-FOCUS-002).
///
/// The domain [FocusResumeReconciler]/[FocusTimePolicy] resolve the current
/// running segment on launch/resume; when the resolution is [ElapsedAmbiguous]
/// the timer cannot be trusted and the presentation layer must *explain* the
/// ambiguity rather than record a fabricated duration. This immutable view
/// carries only the opaque [sessionId], the [reason] the resolution was
/// ambiguous, and the safe [floorSeconds] lower bound (the accumulated work
/// plus the segment lower bound, never an invented value) so the Focus screen
/// can render a calm, honest correction notice (`UXR-SCR-007`).
@immutable
final class FocusTimeCorrection {
  const FocusTimeCorrection({
    required this.sessionId,
    required this.reason,
    required this.floorSeconds,
  });

  /// The opaque session id the ambiguity applies to.
  final String sessionId;

  /// Why the elapsed time could not be resolved without user input.
  final AmbiguityReason reason;

  /// The safe lower-bound elapsed seconds to state in the explanation. Never a
  /// fabricated value: it is the accumulated work plus the resolved segment
  /// floor (R-FOCUS-002).
  final int floorSeconds;
}

/// The resume reconciler seam (R-FOCUS-002). Null until wired.
final Provider<FocusResumeReconciler?> focusResumeReconcilerProvider =
    Provider<FocusResumeReconciler?>((Ref ref) => null);

/// Holds the time-correction explanation for the single open focus session, or
/// null when the resolved elapsed time is unambiguous.
///
/// [reconcile] runs the domain [FocusResumeReconciler] against a fresh clock
/// reading and keeps only the *ambiguous* outcome — an unambiguous resolution
/// clears the state, because there is nothing to explain. It records no duration
/// and writes nothing: correction is the user's decision (R-FOCUS-002).
///
/// This used to be an inert `Provider` returning null that the composition root
/// never overrode, so the notice was unreachable in the shipped app no matter
/// what the device clock did.
// Deliberately not `final`: tests seed the ambiguous state directly so the
// correction notice can be asserted without a real clock discontinuity.
class FocusTimeCorrectionController extends Notifier<FocusTimeCorrection?> {
  @override
  FocusTimeCorrection? build() => null;

  /// Re-resolves the open session's current segment. Safe to call repeatedly and
  /// on any platform; a missing reconciler or profile is a no-op.
  Future<void> reconcile() async {
    final FocusResumeReconciler? reconciler = ref.read(
      focusResumeReconcilerProvider,
    );
    final ProfileId? profile = ref.read(focusProfileProvider);
    if (reconciler == null || profile == null) {
      return;
    }
    final FocusResumeReport report = await reconciler.reconcileOnResume(
      profile,
      maxPlausibleSegment: kMaxPlausibleFocusSegment,
    );
    final String? sessionId = report.sessionId;
    if (!report.needsUserCorrection || sessionId == null) {
      // Resolved cleanly: drop any stale notice rather than leaving a warning on
      // screen for a session whose time is now known.
      state = null;
      return;
    }
    final ElapsedResolution? resolution = report.resolution;
    state = FocusTimeCorrection(
      sessionId: sessionId,
      reason: resolution is ElapsedAmbiguous
          ? resolution.reason
          : AmbiguityReason.wallDeltaExceedsBound,
      // The floor, never an invented value: accumulated work plus the segment
      // lower bound the policy could actually establish.
      floorSeconds: report.liveElapsed?.inSeconds ?? 0,
    );
  }
}

final NotifierProvider<FocusTimeCorrectionController, FocusTimeCorrection?>
focusTimeCorrectionProvider =
    NotifierProvider<FocusTimeCorrectionController, FocusTimeCorrection?>(
      FocusTimeCorrectionController.new,
    );

// ---------------------------------------------------------------------------
// Presentation-safe view of the active session.
// ---------------------------------------------------------------------------

/// A presentation view of the single open focus session, derived entirely from
/// the durable [FocusTodaySnapshot].
///
/// The displayed elapsed time is a derived projection (R-FOCUS-002): the durable
/// [accumulatedDurationSec] holds whole seconds already completed by closed
/// segments, and while [isRunning] the UI adds the wall time elapsed since the
/// segment's own [wallAnchorUtc]. UI ticks are never persisted — pause/resume/end
/// recompute the real accumulated seconds from the timer anchors.
///
/// Deriving from the durable anchor rather than from when the snapshot happened
/// to be read is what makes the value stable: reloading the provider, or
/// relaunching the app onto an already-running session, recomputes the same
/// elapsed time instead of restarting from zero.
final class FocusSessionView {
  const FocusSessionView({
    required this.sessionId,
    required this.isRunning,
    required this.isPaused,
    required this.modeWire,
    required this.accumulatedDurationSec,
    required this.wallAnchorUtc,
    required this.startedAtUtc,
    this.plannedDurationSec,
    this.linkLabel,
  });

  factory FocusSessionView.fromSnapshot(FocusTodaySnapshot snapshot) =>
      FocusSessionView(
        sessionId: snapshot.sessionId,
        isRunning: snapshot.isRunning,
        isPaused: snapshot.isPaused,
        modeWire: snapshot.modeWire,
        accumulatedDurationSec: snapshot.accumulatedDurationSec,
        wallAnchorUtc: snapshot.wallAnchorUtc,
        startedAtUtc: snapshot.startedAtUtc,
        plannedDurationSec: snapshot.plannedDurationSec,
        linkLabel: snapshot.linkLabel,
      );

  final String sessionId;
  final bool isRunning;
  final bool isPaused;
  final String modeWire;
  final int accumulatedDurationSec;

  /// The wall anchor (UTC micros) of the current running segment (R-FOCUS-002).
  final int wallAnchorUtc;

  /// The instant the session first started (UTC micros).
  final int startedAtUtc;
  final int? plannedDurationSec;
  final String? linkLabel;

  bool get isInterval => modeWire == 'interval';

  /// The remaining whole seconds of an interval session at [nowUtc], or null for
  /// a count-up session. Clamped at zero once the planned length is reached.
  int? remainingSec(DateTime nowUtc) {
    final int? planned = plannedDurationSec;
    if (planned == null) {
      return null;
    }
    final int remaining = planned - displayedElapsedSec(nowUtc);
    return remaining < 0 ? 0 : remaining;
  }

  /// The elapsed seconds to display at wall instant [nowUtc] (R-FOCUS-002).
  /// Never negative; a running session adds the time since its durable wall
  /// anchor, a paused session shows only the accumulated anchor.
  int displayedElapsedSec(DateTime nowUtc) {
    if (!isRunning) {
      return accumulatedDurationSec;
    }
    final int deltaSec =
        (nowUtc.microsecondsSinceEpoch - wallAnchorUtc) ~/ 1000000;
    return accumulatedDurationSec + (deltaSec < 0 ? 0 : deltaSec);
  }
}

// ---------------------------------------------------------------------------
// Active session loader + intent controller.
// ---------------------------------------------------------------------------

const Failure _unavailableFailure = Failure(
  kind: FailureKind.unavailableCapability,
  code: 'focus.unavailable',
  safeMessageKey: 'error.capability',
  retryable: false,
);

/// Loads the single open focus session and orchestrates the start/pause/resume/
/// end intents over the durable command contract (R-FOCUS-001..003).
///
/// It holds no business rules: it maps a UI intent to a command, awaits the
/// committed result, and reloads the active-session read so the screen reflects
/// the new local canonical state (R-HOME-005). Reads run against the active
/// local generation, so the view is always available offline (R-GEN-001).
final class FocusController extends AsyncNotifier<FocusSessionView?> {
  @override
  Future<FocusSessionView?> build() async {
    final ProfileId? profile = ref.watch(focusProfileProvider);
    final FocusTodayContract? contract = ref.watch(focusContractProvider);
    if (profile == null || contract == null) {
      return null;
    }
    final FocusTodaySnapshot? snapshot = await contract.activeSession(profile);
    if (snapshot == null) {
      return null;
    }
    return FocusSessionView.fromSnapshot(snapshot);
  }

  void reload() => ref.invalidateSelf();

  ProfileId? get _profile => ref.read(focusProfileProvider);
  FocusCommandService? get _commands => ref.read(focusCommandServiceProvider);
  CommandId _id() => ref.read(focusCommandIdFactoryProvider)();

  /// Starts an open-ended count-up session in the default Life Area
  /// (R-FOCUS-001).
  Future<Result<CommittedCommandResult>> startCountUp() {
    final LifeAreaId? area = ref.read(focusDefaultAreaProvider);
    if (area == null) {
      return _fail();
    }
    return _start(StartFocusSessionInput.countUp(lifeAreaId: area.value));
  }

  /// Starts a timed interval session from a named [preset] (R-FOCUS-004).
  Future<Result<CommittedCommandResult>> startPreset(FocusPreset preset) {
    final LifeAreaId? area = ref.read(focusDefaultAreaProvider);
    if (area == null) {
      return _fail();
    }
    return _start(
      StartFocusSessionInput(lifeAreaId: area.value, preset: preset),
    );
  }

  Future<Result<CommittedCommandResult>> _start(
    StartFocusSessionInput input,
  ) async {
    final FocusCommandService? commands = _commands;
    final ProfileId? profile = _profile;
    if (commands == null || profile == null) {
      return _fail();
    }
    final Result<CommittedCommandResult> result = await commands.start(
      commandId: _id(),
      profileId: profile,
      input: input,
    );
    if (result is Success<CommittedCommandResult>) {
      reload();
    } else if (result is Failed<CommittedCommandResult> &&
        result.failure.code == focusSessionAlreadyOpenCode) {
      // Self-correcting: the one-open constraint rejected the start because a
      // session is already running (R-FOCUS-003). This view was showing a stale
      // "no session" state, which is exactly why the start was offered. Re-read
      // so the surface immediately shows the running session instead of leaving
      // the user on a dead end.
      reload();
    }
    return result;
  }

  /// Pauses the running session (R-FOCUS-003).
  Future<Result<CommittedCommandResult>> pause() => _transition(
    (FocusCommandService c, ProfileId p, String id) => c.pause(
      commandId: _id(),
      profileId: p,
      input: PauseFocusSessionInput(sessionId: id),
    ),
  );

  /// Resumes the paused session (R-FOCUS-003).
  Future<Result<CommittedCommandResult>> resume() => _transition(
    (FocusCommandService c, ProfileId p, String id) => c.resume(
      commandId: _id(),
      profileId: p,
      input: ResumeFocusSessionInput(sessionId: id),
    ),
  );

  /// Ends the open session, keeping the work it recorded (R-FOCUS-003). This is
  /// the ordinary "stop" a user wants: the elapsed time is accumulated and the
  /// session closes as completed.
  Future<Result<CommittedCommandResult>> end() => _transition(
    (FocusCommandService c, ProfileId p, String id) => c.end(
      commandId: _id(),
      profileId: p,
      input: EndFocusSessionInput(sessionId: id),
    ),
  );

  /// Discards the open session (R-FOCUS-003), closing it as `cancelled` rather
  /// than `completed`. Distinct from [end]: this is the "that was not real work"
  /// escape hatch, so the session is not counted as a completed block.
  Future<Result<CommittedCommandResult>> cancel() => _transition(
    (FocusCommandService c, ProfileId p, String id) => c.cancel(
      commandId: _id(),
      profileId: p,
      input: CancelFocusSessionInput(sessionId: id),
    ),
  );

  Future<Result<CommittedCommandResult>> _transition(
    Future<Result<CommittedCommandResult>> Function(
      FocusCommandService commands,
      ProfileId profile,
      String sessionId,
    )
    run,
  ) async {
    final FocusCommandService? commands = _commands;
    final ProfileId? profile = _profile;
    final String? sessionId = state.value?.sessionId;
    if (commands == null || profile == null || sessionId == null) {
      return _fail();
    }
    final Result<CommittedCommandResult> result = await run(
      commands,
      profile,
      sessionId,
    );
    if (result is Success<CommittedCommandResult>) {
      reload();
    }
    return result;
  }

  Future<Result<CommittedCommandResult>> _fail() async =>
      const Failed<CommittedCommandResult>(_unavailableFailure);
}

final AsyncNotifierProvider<FocusController, FocusSessionView?>
focusControllerProvider =
    AsyncNotifierProvider<FocusController, FocusSessionView?>(
      FocusController.new,
    );

/// A lightweight one-second ticker used ONLY to recompute the displayed elapsed
/// time from the durable accumulated seconds plus the running segment
/// (R-FOCUS-002). It is cosmetic: nothing here is persisted. Auto-disposes so
/// the periodic timer stops when the Focus screen is not mounted.
final focusTickerProvider = StreamProvider.autoDispose<int>((Ref ref) {
  return Stream<int>.periodic(const Duration(seconds: 1), (int tick) => tick);
});

// ---------------------------------------------------------------------------
// Helpers.
// ---------------------------------------------------------------------------

final Random _random = Random();

CommandId _defaultCommandId() {
  final int micros = DateTime.now().toUtc().microsecondsSinceEpoch;
  final String salt = _random.nextInt(1 << 32).toRadixString(16);
  return CommandId('cmd-$micros-$salt');
}

final class _SystemUtcClock implements Clock {
  const _SystemUtcClock();

  @override
  DateTime utcNow() => DateTime.now().toUtc();

  @override
  String timezoneId() => 'UTC';
}
