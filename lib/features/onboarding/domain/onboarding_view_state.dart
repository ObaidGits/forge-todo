/// Immutable view state, typed intents, and result values for the retained
/// first-run / onboarding flow (`UXR-SCR-010`, `UXR-FND-003`).
///
/// Onboarding is a **global, retained** surface presented as a single focused
/// step flow (never multi-pane; see the design feature-composition matrix). It
/// is behavior-preserving: the default Life Areas are still seeded by the
/// bootstrap first-run provisioning (`R-GEN-002`); this presentation layer lets
/// a first-time user continue **fully offline as the primary path**, confirms
/// the default Life Areas are ready, and reaches a usable Today with zero
/// configuration.
///
/// This file is pure data: it holds no controllers, repositories, database
/// handles, or platform plugins, so it stays inside the presentation boundary
/// (Property 8 / `UXR-CMP-001`).
///
/// It carries **no** `@immutable` annotations, and deliberately so. That
/// annotation lives in `package:flutter/foundation.dart`, which a `domain/` file
/// may never import — domain is pure Dart. Every one of the other 147 domain files
/// in the codebase expresses the same guarantee structurally instead, with
/// `final class` and `final` fields, which the compiler enforces rather than
/// merely hinting at. This file was the single exception and is no longer one.
library;

/// The mutually-exclusive states the onboarding surface can present.
///
/// The set mirrors the design state-applicability row for
/// "First launch/onboarding (retained)": populated, loading, offline/continue,
/// permission/capability, and command failure — with transient setup choices
/// retained across every transition ([OnboardingViewState.choices]).
enum OnboardingPhase {
  /// The welcome step: continue-offline primary path plus the optional
  /// sign-in and reminders-capability affordances.
  populated,

  /// The welcome step shown when the device is offline. Continue-offline
  /// remains the primary path (the app is fully local-first).
  offline,

  /// The optional platform-capability step (turn reminders on or skip).
  permission,

  /// A durable setup step is in progress (confirming/creating default areas).
  loading,

  /// A setup step failed; the retained choices are preserved so a retry never
  /// loses the user's transient selections.
  failure,

  /// Setup finished; the route layer navigates to the resolved destination.
  completed,
}

/// Which path the user chose to leave onboarding by. Continue-offline is the
/// primary path; sign-in and restore are secondary/optional.
enum OnboardingPath { continueOffline, signIn, restore }

/// Where onboarding hands off once setup completes.
enum OnboardingDestination {
  /// The usable, zero-configuration Today (`UXR-FND-003`).
  today,

  /// The optional Account & Sync surface, reached only when the user chose the
  /// secondary sign-in path.
  accountSync,

  /// The recovery center, reached when the user chose to restore an existing
  /// backup instead of starting fresh (`R-BACKUP-003`).
  ///
  /// Setup still completes first, so backing out of the restore leaves a usable,
  /// zero-configuration Today rather than a half-provisioned profile.
  recovery,
}

/// The outcome of the optional reminders capability request.
enum OnboardingPermissionOutcome { granted, denied, unsupported }

/// The transient setup choices retained across loading/failure/retry
/// (`UXR-SCR-010` "transient setup choices retained").
final class OnboardingChoices {
  const OnboardingChoices({
    this.remindersEnabled = false,
    this.path = OnboardingPath.continueOffline,
  });

  /// Whether the user opted to enable reminders during onboarding.
  final bool remindersEnabled;

  /// The exit path the user last selected.
  final OnboardingPath path;

  OnboardingChoices copyWith({bool? remindersEnabled, OnboardingPath? path}) =>
      OnboardingChoices(
        remindersEnabled: remindersEnabled ?? this.remindersEnabled,
        path: path ?? this.path,
      );

  @override
  bool operator ==(Object other) =>
      other is OnboardingChoices &&
      other.remindersEnabled == remindersEnabled &&
      other.path == path;

  @override
  int get hashCode => Object.hash(remindersEnabled, path);
}

/// Everything the onboarding surface needs to render (`UXR-CMP-001`).
final class OnboardingViewState {
  const OnboardingViewState({
    required this.phase,
    required this.choices,
    required this.online,
    this.permissionOutcome,
    this.failureCode,
    this.destination,
  });

  /// The current onboarding phase.
  final OnboardingPhase phase;

  /// The retained transient choices.
  final OnboardingChoices choices;

  /// Whether the device currently appears to be online. Onboarding never
  /// requires the network, but it presents an honest offline variant.
  final bool online;

  /// The last reminders-capability outcome, when the permission step ran.
  final OnboardingPermissionOutcome? permissionOutcome;

  /// A stable code identifying a failure, localized by the view.
  final String? failureCode;

  /// The resolved handoff destination, set once [phase] is
  /// [OnboardingPhase.completed].
  final OnboardingDestination? destination;

  /// The base (non-transient) phase for the current connectivity: the welcome
  /// step, in its populated or offline variant.
  OnboardingPhase get basePhase =>
      online ? OnboardingPhase.populated : OnboardingPhase.offline;

  OnboardingViewState copyWith({
    OnboardingPhase? phase,
    OnboardingChoices? choices,
    bool? online,
    OnboardingPermissionOutcome? permissionOutcome,
    bool clearPermissionOutcome = false,
    String? failureCode,
    bool clearFailureCode = false,
    OnboardingDestination? destination,
  }) => OnboardingViewState(
    phase: phase ?? this.phase,
    choices: choices ?? this.choices,
    online: online ?? this.online,
    permissionOutcome: clearPermissionOutcome
        ? null
        : (permissionOutcome ?? this.permissionOutcome),
    failureCode: clearFailureCode ? null : (failureCode ?? this.failureCode),
    destination: destination ?? this.destination,
  );
}

/// The result of the durable onboarding finalize step (confirming/creating the
/// default Life Areas so Today is usable with zero configuration).
final class OnboardingFinalizeResult {
  const OnboardingFinalizeResult.success() : ok = true, failureCode = null;

  const OnboardingFinalizeResult.failure(this.failureCode) : ok = false;

  final bool ok;
  final String? failureCode;
}

/// Typed intents the onboarding surface emits (`UXR-CMP-001`). The
/// route/controller layer implements these and owns all side effects.
abstract interface class OnboardingIntents {
  /// The primary path: continue fully offline (no account/network required).
  void continueOffline();

  /// The secondary/optional path: proceed and sign in to sync afterwards.
  void signIn();

  /// Toggle the transient reminders choice on the welcome step.
  void remindersChoiceChanged(bool enabled);

  /// Open the optional reminders capability step.
  void reviewReminders();

  /// Request the reminders capability from the permission step.
  void enableReminders();

  /// Dismiss the permission step without enabling reminders.
  void skipReminders();

  /// Retry the durable setup step after a failure (retained choices reused).
  void retry();

  /// Open the recovery center to restore from an existing backup
  /// (`R-BACKUP-003`).
  ///
  /// Onboarding previously offered only continue-offline, reminders, and sign-in,
  /// so a returning user reinstalling the app had no way to discover that
  /// restoring was possible at the one moment it matters — before they start
  /// entering data into a fresh, empty profile.
  void restoreFromBackup();
}
