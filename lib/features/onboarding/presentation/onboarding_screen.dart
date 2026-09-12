import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/ui/components/state_view.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/icons/forge_icon.dart';
import 'package:forge/core/ui/icons/forge_icon_token.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/onboarding/domain/onboarding_view_state.dart';
import 'package:forge/features/onboarding/presentation/onboarding_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// The retained first-run / onboarding surface (`UXR-SCR-010`), presented on the
/// redesigned Forge Foundry theme and tokens as a single focused step flow —
/// never multi-pane (design feature-composition matrix), so it lives outside the
/// navigation shell.
///
/// It is behavior-preserving: the default Life Areas are still seeded by the
/// bootstrap first-run provisioning (`R-GEN-002`). Here the first-time user can
/// **continue fully offline as the primary path** (no account/network required),
/// optionally enable reminders or sign in, and reach a usable, zero-configuration
/// Today (`UXR-FND-003`). Every non-populated state is rendered through the shared
/// [StateView] contract (populated/loading/offline/permission/failure) with
/// transient setup choices retained across loading/failure/retry. All copy is
/// localized (`UXR-LOC-002`) and focus moves to the heading on open
/// (`UXR-A11Y-001`, `UXR-A11Y-003`).
final class OnboardingScreen extends ConsumerWidget {
  const OnboardingScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final OnboardingViewState state = ref.watch(onboardingControllerProvider);
    final OnboardingController controller = ref.read(
      onboardingControllerProvider.notifier,
    );

    // Navigate exactly once when setup completes; the controller stays free of
    // routing (the route/controller layer owns the side effect here).
    ref.listen<OnboardingViewState>(onboardingControllerProvider, (
      OnboardingViewState? previous,
      OnboardingViewState next,
    ) {
      if (next.phase == OnboardingPhase.completed &&
          next.destination != null &&
          previous?.phase != OnboardingPhase.completed) {
        final String route = switch (next.destination!) {
          OnboardingDestination.today => '/today',
          OnboardingDestination.accountSync => '/account-sync',
          OnboardingDestination.recovery => '/recovery',
        };
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (context.mounted) {
            context.go(route);
          }
        });
      }
    });

    return Scaffold(
      body: SafeArea(
        child: switch (state.phase) {
          OnboardingPhase.populated || OnboardingPhase.offline => _Welcome(
            state: state,
            intents: controller,
          ),
          OnboardingPhase.loading => _loadingView(context),
          OnboardingPhase.permission => _permissionView(
            context,
            state,
            controller,
          ),
          OnboardingPhase.failure => _failureView(context, controller),
          OnboardingPhase.completed => _loadingView(context),
        },
      ),
    );
  }

  Widget _loadingView(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    return StateView(
      state: StateViewState(
        kind: StateViewKind.loading,
        title: l10n.onboardingLoadingTitle,
        explanation: l10n.onboardingLoadingBody,
      ),
      intents: const _StateViewIntentsAdapter(),
    );
  }

  Widget _permissionView(
    BuildContext context,
    OnboardingViewState state,
    OnboardingController controller,
  ) {
    final AppLocalizations l10n = context.l10n;
    final bool blocked =
        state.permissionOutcome == OnboardingPermissionOutcome.denied ||
        state.permissionOutcome == OnboardingPermissionOutcome.unsupported;
    return StateView(
      state: StateViewState(
        kind: StateViewKind.permission,
        title: l10n.onboardingPermissionTitle,
        explanation: blocked
            ? l10n.onboardingPermissionUnsupportedBody
            : l10n.onboardingPermissionBody,
        // When the capability is unavailable, only the skip path remains so we
        // never imply a guarantee the platform cannot provide (`UXR-STA-004`).
        primaryActionLabel: blocked ? null : l10n.onboardingPermissionEnable,
        secondaryActionLabel: l10n.onboardingPermissionSkip,
      ),
      intents: _StateViewIntentsAdapter(
        onPrimary: blocked ? null : controller.enableReminders,
        onSecondary: controller.skipReminders,
      ),
    );
  }

  Widget _failureView(BuildContext context, OnboardingController controller) {
    final AppLocalizations l10n = context.l10n;
    return StateView(
      state: StateViewState(
        kind: StateViewKind.error,
        title: l10n.onboardingFailureTitle,
        explanation: l10n.onboardingFailureBody,
        primaryActionLabel: l10n.onboardingRetry,
        // A failure never traps the user: continue-offline remains reachable.
        secondaryActionLabel: l10n.onboardingContinueOffline,
      ),
      intents: _StateViewIntentsAdapter(
        onPrimary: controller.retry,
        onSecondary: controller.continueOffline,
      ),
    );
  }
}

/// The populated welcome step (also used for the offline variant). Continue
/// offline is the single primary action; sign-in and reminders are secondary.
final class _Welcome extends StatelessWidget {
  const _Welcome({required this.state, required this.intents});

  final OnboardingViewState state;
  final OnboardingIntents intents;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AppLocalizations l10n = context.l10n;
    final bool offline = state.phase == OnboardingPhase.offline;

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(ForgeSpacing.lg),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: ForgeSizes.formMaxWidth),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              const ExcludeSemantics(
                child: ForgeIcon.decorative(
                  ForgeIconToken.today,
                  size: ForgeSizes.minimumInteractiveDimension,
                ),
              ),
              const SizedBox(height: ForgeSpacing.md),
              // Focus moves to the heading when the surface opens
              // (`UXR-A11Y-003`).
              Focus(
                autofocus: true,
                child: Semantics(
                  header: true,
                  child: Text(
                    l10n.onboardingTitle,
                    style: theme.textTheme.headlineMedium,
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
              const SizedBox(height: ForgeSpacing.sm),
              Text(
                l10n.onboardingBody,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: ForgeSpacing.xs),
              Text(
                l10n.onboardingDefaultAreasNote,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                textAlign: TextAlign.center,
              ),
              if (offline) ...<Widget>[
                const SizedBox(height: ForgeSpacing.md),
                Text(
                  l10n.onboardingOfflineBody,
                  key: const ValueKey<String>('onboarding-offline-note'),
                  style: theme.textTheme.bodyMedium,
                  textAlign: TextAlign.center,
                ),
              ],
              const SizedBox(height: ForgeSpacing.lg),
              FilledButton(
                key: const ValueKey<String>('onboarding-continue-offline'),
                onPressed: intents.continueOffline,
                child: Text(l10n.onboardingContinueOffline),
              ),
              const SizedBox(height: ForgeSpacing.sm),
              OutlinedButton(
                key: const ValueKey<String>('onboarding-reminders'),
                onPressed: intents.reviewReminders,
                child: Text(
                  state.choices.remindersEnabled
                      ? l10n.onboardingRemindersOn
                      : l10n.onboardingRemindersSetup,
                ),
              ),
              const SizedBox(height: ForgeSpacing.sm),
              TextButton(
                key: const ValueKey<String>('onboarding-sign-in'),
                onPressed: intents.signIn,
                child: Text(l10n.onboardingSignIn),
              ),
              // Restoring is offered at the only moment it is useful: before the
              // user starts filling a fresh profile. Someone reinstalling after a
              // device change had no way to discover this existed, and would
              // meet the recovery path only as an "erase all local data" prompt.
              const SizedBox(height: ForgeSpacing.sm),
              TextButton(
                key: const ValueKey<String>('onboarding-restore'),
                onPressed: intents.restoreFromBackup,
                child: Text(l10n.onboardingRestoreBackup),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Adapts the onboarding controller's callbacks to the shared [StateView]
/// intent contract.
final class _StateViewIntentsAdapter implements StateViewIntents {
  const _StateViewIntentsAdapter({this.onPrimary, this.onSecondary});

  final VoidCallback? onPrimary;
  final VoidCallback? onSecondary;

  @override
  void primaryActionInvoked() => onPrimary?.call();

  @override
  void secondaryActionInvoked() => onSecondary?.call();
}
