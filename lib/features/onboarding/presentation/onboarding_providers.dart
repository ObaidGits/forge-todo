import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/composition/first_run_provisioning.dart';
import 'package:forge/app/composition/life_area_seams.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/areas/application/life_area_command_service.dart';
import 'package:forge/features/areas/application/life_area_commands.dart';
import 'package:forge/features/areas/application/life_area_query_service.dart';
import 'package:forge/features/onboarding/domain/onboarding_view_state.dart';

// ---------------------------------------------------------------------------
// Composition seams. Defaults keep the flow safe and honest before the
// encrypted runtime is wired; the composition root and tests override them.
// The onboarding feature owns its own seams so it never imports another
// feature's presentation or infrastructure (design.md §4).
// ---------------------------------------------------------------------------

/// Whether the device currently appears to be online. Onboarding never blocks
/// on the network — this only selects the honest offline welcome variant.
/// Defaults to `true`; the composition root/tests override it.
final Provider<bool> onboardingOnlineProvider = Provider<bool>(
  (Ref ref) => true,
);

/// The durable finalize step run when the user continues out of onboarding: it
/// confirms the default Life Areas exist (behavior-preserving with the bootstrap
/// first-run provisioning, `R-GEN-002`) so Today is usable with zero
/// configuration (`UXR-FND-003`). If the areas stack is not wired it is a safe
/// no-op success (the local-first app is never blocked).
typedef OnboardingFinalize =
    Future<OnboardingFinalizeResult> Function(OnboardingChoices choices);

/// Requests the optional reminders platform capability. The default reports
/// `unsupported` so onboarding never implies a capability the build cannot
/// provide (`UXR-STA-004`); the composition root/tests override it with the
/// real permission port.
typedef OnboardingReminderPermission =
    Future<OnboardingPermissionOutcome> Function();

final Provider<OnboardingReminderPermission>
onboardingReminderPermissionProvider = Provider<OnboardingReminderPermission>(
  (Ref ref) =>
      () async => OnboardingPermissionOutcome.unsupported,
);

final Provider<OnboardingFinalize>
onboardingFinalizerProvider = Provider<OnboardingFinalize>((Ref ref) {
  return (OnboardingChoices choices) async {
    final ProfileId? profile = ref.read(areasProfileProvider);
    final LifeAreaQueryService? query = ref.read(lifeAreaQueryServiceProvider);
    // Nothing wired yet: continue offline safely — the app stays usable.
    if (profile == null || query == null) {
      return const OnboardingFinalizeResult.success();
    }
    try {
      final List<LifeAreaSummary> areas = await query.list(profile);
      final bool hasLiveArea = areas.any((LifeAreaSummary a) => !a.isArchived);
      if (hasLiveArea) {
        return const OnboardingFinalizeResult.success();
      }
      // Defensive: the bootstrap seed always creates the canonical defaults, so
      // this path only runs if a prior run left none. Recreate them through the
      // durable command service so each is a receipted command (`R-GEN-005`).
      final LifeAreaCommandService? commands = ref.read(
        lifeAreaCommandServiceProvider,
      );
      if (commands == null) {
        return const OnboardingFinalizeResult.success();
      }
      final CommandId Function() nextId = ref.read(
        areasCommandIdFactoryProvider,
      );
      for (
        int i = 0;
        i < FirstRunProvisioning.defaultLifeAreaNames.length;
        i++
      ) {
        final result = await commands.create(
          commandId: nextId(),
          profileId: profile,
          input: CreateLifeAreaInput(
            name: FirstRunProvisioning.defaultLifeAreaNames[i],
            makeDefault: i == 0,
          ),
        );
        if (result is! Success) {
          return const OnboardingFinalizeResult.failure(
            'onboarding.finalize_failed',
          );
        }
      }
      return const OnboardingFinalizeResult.success();
    } on Object {
      return const OnboardingFinalizeResult.failure(
        'onboarding.finalize_failed',
      );
    }
  };
});

// ---------------------------------------------------------------------------
// Onboarding controller (route/controller layer). It orchestrates the flow and
// holds only transient state; the durable seeding lives in the finalize seam.
// ---------------------------------------------------------------------------

/// Drives the retained first-run/onboarding flow (`UXR-SCR-010`). It implements
/// the typed [OnboardingIntents]; the screen renders the immutable
/// [OnboardingViewState] and performs navigation on completion.
final class OnboardingController extends Notifier<OnboardingViewState>
    implements OnboardingIntents {
  @override
  OnboardingViewState build() {
    final bool online = ref.watch(onboardingOnlineProvider);
    return OnboardingViewState(
      phase: online ? OnboardingPhase.populated : OnboardingPhase.offline,
      choices: const OnboardingChoices(),
      online: online,
    );
  }

  @override
  void remindersChoiceChanged(bool enabled) {
    state = state.copyWith(
      choices: state.choices.copyWith(remindersEnabled: enabled),
    );
  }

  @override
  void reviewReminders() {
    state = state.copyWith(
      phase: OnboardingPhase.permission,
      clearPermissionOutcome: true,
    );
  }

  @override
  Future<void> enableReminders() async {
    final OnboardingReminderPermission request = ref.read(
      onboardingReminderPermissionProvider,
    );
    final OnboardingPermissionOutcome outcome = await request();
    final bool granted = outcome == OnboardingPermissionOutcome.granted;
    state = state.copyWith(
      permissionOutcome: outcome,
      choices: state.choices.copyWith(remindersEnabled: granted),
      // On a grant, return to the welcome step; otherwise stay so the honest
      // alternative is shown and the user can skip.
      phase: granted ? state.basePhase : OnboardingPhase.permission,
    );
  }

  @override
  void skipReminders() {
    state = state.copyWith(
      phase: state.basePhase,
      choices: state.choices.copyWith(remindersEnabled: false),
      clearPermissionOutcome: true,
    );
  }

  @override
  Future<void> continueOffline() {
    state = state.copyWith(
      choices: state.choices.copyWith(path: OnboardingPath.continueOffline),
    );
    return _finalize();
  }

  @override
  Future<void> signIn() {
    state = state.copyWith(
      choices: state.choices.copyWith(path: OnboardingPath.signIn),
    );
    return _finalize();
  }

  @override
  Future<void> restoreFromBackup() {
    state = state.copyWith(
      choices: state.choices.copyWith(path: OnboardingPath.restore),
    );
    // Provisioning still runs before the handoff: if the user backs out of the
    // recovery center, they land on a usable Today rather than an empty,
    // half-provisioned profile.
    return _finalize();
  }

  @override
  Future<void> retry() => _finalize();

  /// Confirms/creates the default Life Areas, then resolves the handoff
  /// destination. Transient choices are retained across loading and failure so
  /// a retry never loses the user's selections (`UXR-SCR-010`).
  Future<void> _finalize() async {
    final OnboardingChoices choices = state.choices;
    state = state.copyWith(
      phase: OnboardingPhase.loading,
      clearFailureCode: true,
    );
    final OnboardingFinalize finalize = ref.read(onboardingFinalizerProvider);
    final OnboardingFinalizeResult result = await finalize(choices);
    if (!result.ok) {
      state = state.copyWith(
        phase: OnboardingPhase.failure,
        failureCode: result.failureCode,
      );
      return;
    }
    state = state.copyWith(
      phase: OnboardingPhase.completed,
      destination: switch (choices.path) {
        OnboardingPath.signIn => OnboardingDestination.accountSync,
        OnboardingPath.restore => OnboardingDestination.recovery,
        OnboardingPath.continueOffline => OnboardingDestination.today,
      },
    );
  }
}

final NotifierProvider<OnboardingController, OnboardingViewState>
onboardingControllerProvider =
    NotifierProvider<OnboardingController, OnboardingViewState>(
      OnboardingController.new,
    );
