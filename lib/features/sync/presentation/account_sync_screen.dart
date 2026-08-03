/// The "Account & Sync" surface migrated to the Forge Foundry composed anatomy
/// (`UXR-SCR-008`, `UXR-FBK-002`, `UXR-SCR-009`; R-SYNC-001, R-SYNC-005,
/// R-SYNC-007).
///
/// A single **Continue with Google** provider action links a device; the panel
/// renders every canonical auth/link/sync state (signed out, authenticating,
/// link preview, linked, expired, revoked, account changed, remote-delete
/// reauthentication). Opening the route — and returning from the single-instance
/// OAuth callback — moves focus to the heading so assistive technology
/// announces the destination and the callback result ([ForgeHeadingFocus]).
///
/// The link-preview state shows the local/remote record counts and offers
/// Create remote / Merge / Cancel; resolving a preview never rekeys local
/// profile/entity IDs (`UXR-SCR-008`). Every surface is honest about the trust
/// model: the device is the source of truth and sync is NOT end-to-end
/// encrypted (`UXR-FBK-002`). When sync is not configured in this build the
/// route says so through the shared [StateView] and offers nothing else — the
/// local-first app is unaffected (`UXR-SCR-009`).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/navigation/forge_navigation_safety.dart';
import 'package:forge/core/ui/components/section.dart';
import 'package:forge/core/ui/components/state_view.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/features/sync/application/account_sync_facade.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_state.dart';
import 'package:forge/features/sync/domain/sync_trust_disclosure.dart';
import 'package:forge/features/sync/presentation/content_sealing_controller.dart';
import 'package:forge/features/sync/presentation/content_sealing_providers.dart';
import 'package:forge/features/sync/presentation/content_sealing_section.dart';
import 'package:forge/features/sync/presentation/sync_providers.dart';
import 'package:forge/features/sync/presentation/sync_status_panel.dart';

/// The route title and the honest trust line, kept as presentation constants
/// (the mandated non-E2EE disclosure sentence is verbatim per `UXR-SCR-008`).
const String _kRouteTitle = 'Account & Sync';
const String _kTrustSummary =
    'Your data is stored on this device first. Sync uses encrypted transport, '
    'but it is not end-to-end encrypted. The server operator can read synced '
    'content.';

final class AccountSyncScreen extends ConsumerWidget {
  const AccountSyncScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AccountSyncFacade? service = ref.watch(supabaseSyncServiceProvider);
    return Scaffold(
      appBar: AppBar(title: const Text(_kRouteTitle)),
      body: service == null
          ? StateView(
              state: const StateViewState(
                kind: StateViewKind.offline,
                title: _kRouteTitle,
                explanation:
                    'Sync is not configured in this build. Forge works fully '
                    'offline. To enable optional cloud sync, build with the '
                    'Supabase URL and anon-key dart-defines and sign in here.',
              ),
              intents: const _NoopStateIntents(),
            )
          : _AccountSyncView(service: service),
    );
  }
}

/// The stateful, status-driven body. It owns the busy/feedback state, subscribes
/// to the facade status, converts it into immutable view state, and wires the
/// typed intents to the facade — no reusable component touches the facade
/// directly (`UXR-CMP-001`).
final class _AccountSyncView extends StatefulWidget {
  const _AccountSyncView({required this.service});

  final AccountSyncFacade service;

  @override
  State<_AccountSyncView> createState() => _AccountSyncViewState();
}

class _AccountSyncViewState extends State<_AccountSyncView> {
  bool _busy = false;
  String? _message;

  Future<void> _run(
    Future<Result<void>> Function() action, {
    required String successMessage,
  }) async {
    setState(() {
      _busy = true;
      _message = null;
    });
    final Result<void> result = await action();
    if (!mounted) {
      return;
    }
    setState(() {
      _busy = false;
      _message = result.isSuccess
          ? successMessage
          : (result.errorCode ?? 'Something needs attention. Try again.');
    });
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<SyncStatus>(
      valueListenable: widget.service.status,
      builder: (BuildContext context, SyncStatus status, _) {
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: ForgeSizes.formMaxWidth,
            ),
            child: ListView(
              restorationId: 'content-account-sync',
              padding: const EdgeInsets.all(ForgeSpacing.lg),
              children: <Widget>[
                // Opening the route (and returning from the OAuth callback)
                // moves focus to the heading first (`UXR-A11Y-003`).
                ForgeHeadingFocus(
                  debugLabel: 'account-sync-heading',
                  child: Text(
                    _kRouteTitle,
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                ),
                const SizedBox(height: ForgeSpacing.lg),
                SyncStatusPanel(
                  state: _panelStateFor(status),
                  intents: _PanelIntents(
                    onRetry: () => _run(
                      widget.service.syncNow,
                      successMessage: 'Sync complete.',
                    ),
                  ),
                ),
                const SizedBox(height: ForgeSpacing.lg),
                _ActionArea(
                  status: status,
                  service: widget.service,
                  busy: _busy,
                  run: _run,
                ),
                const SizedBox(height: ForgeSpacing.lg),
                const ContentSealingSection(),
                const _TrustDisclosureSection(),
                if (_busy) ...<Widget>[
                  const SizedBox(height: ForgeSpacing.lg),
                  const Center(child: CircularProgressIndicator.adaptive()),
                ],
                if (_message != null) ...<Widget>[
                  const SizedBox(height: ForgeSpacing.md),
                  Text(_message!, key: const Key('account-sync-message')),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  SyncStatusPanelViewState _panelStateFor(SyncStatus status) {
    final bool hasError = status.error != SyncErrorKind.none;
    return SyncStatusPanelViewState(
      phase: _phaseFor(status.linkState),
      statusLabel: _statusLabelFor(status),
      trustSummary: _kTrustSummary,
      hasError: hasError,
      errorLabel: _errorLabelFor(status),
      pendingCount: status.pendingOperationCount,
      conflictCount: status.openConflictCount,
      backendLabel: 'Backend: ${widget.service.backendId}',
      canRetry: status.canRetry,
    );
  }
}

/// Maps the domain link state onto the presentation phase the panel renders.
SyncPanelPhase _phaseFor(SyncLinkState linkState) => switch (linkState) {
  SyncLinkState.signedOut => SyncPanelPhase.signedOut,
  SyncLinkState.authenticating => SyncPanelPhase.authenticating,
  SyncLinkState.linkPreview => SyncPanelPhase.linkPreview,
  SyncLinkState.linked => SyncPanelPhase.linked,
  SyncLinkState.expired => SyncPanelPhase.expired,
  SyncLinkState.revoked => SyncPanelPhase.revoked,
  SyncLinkState.accountChanged => SyncPanelPhase.accountChanged,
  SyncLinkState.remoteDeleteReauth => SyncPanelPhase.remoteDeleteReauth,
};

/// What the error banner says.
///
/// The raw `currentErrorCode` is kept as the fallback because it is precise and
/// greppable, but a code alone is not a message: a fresh backend reported
/// `sync.transport.protocol`, which told the user nothing about the fact that
/// sign-in had actually succeeded and only the server setup was missing. Known
/// kinds therefore get a sentence that names the cause and the next step, with
/// the code appended so a bug report still carries it.
String? _errorLabelFor(SyncStatus status) {
  final String? code = status.currentErrorCode;
  return switch (status.error) {
    SyncErrorKind.none => null,
    SyncErrorKind.configuration =>
      'Signed in, but this backend has no Forge schema yet. Apply the '
          'migrations in supabase/migrations/ to your project and add "forge" '
          "to the project's exposed schemas, then retry."
          '${code == null ? '' : ' ($code)'}',
    SyncErrorKind.network =>
      'Could not reach the backend. Local work is unaffected.'
          '${code == null ? '' : ' ($code)'}',
    SyncErrorKind.authentication =>
      'Sign-in could not be completed. Try signing in again.'
          '${code == null ? '' : ' ($code)'}',
    SyncErrorKind.server =>
      'The backend reported an error. This is usually temporary.'
          '${code == null ? '' : ' ($code)'}',
    SyncErrorKind.conflict ||
    SyncErrorKind.retentionOrEpochReset ||
    SyncErrorKind.unexpected => code,
  };
}

String _statusLabelFor(SyncStatus status) => switch (status.linkState) {
  SyncLinkState.signedOut => 'Signed out',
  SyncLinkState.authenticating => 'Signing in…',
  SyncLinkState.linkPreview => 'Reviewing link',
  SyncLinkState.linked =>
    status.error == SyncErrorKind.none ? 'Linked' : 'Linked · needs attention',
  SyncLinkState.expired => 'Session expired',
  SyncLinkState.revoked => 'Device revoked',
  SyncLinkState.accountChanged => 'Account changed',
  SyncLinkState.remoteDeleteReauth => 'Reauthentication required',
};

/// The phase-specific action area. It never gates local work on the network and
/// keeps a single primary action per phase (`UXR-SCR-008`).
final class _ActionArea extends StatelessWidget {
  const _ActionArea({
    required this.status,
    required this.service,
    required this.busy,
    required this.run,
  });

  final SyncStatus status;
  final AccountSyncFacade service;
  final bool busy;
  final Future<void> Function(
    Future<Result<void>> Function() action, {
    required String successMessage,
  })
  run;

  @override
  Widget build(BuildContext context) {
    return switch (status.linkState) {
      SyncLinkState.linkPreview => _LinkPreviewArea(
        preview: service.linkPreview,
        busy: busy,
        onResolve: (SyncLinkChoice choice) => run(
          () => service.resolveLinkPreview(choice),
          successMessage: switch (choice) {
            SyncLinkChoice.createRemote => 'Remote profile created and linked.',
            SyncLinkChoice.merge => 'Merged into your existing profile.',
            SyncLinkChoice.cancel => 'Linking cancelled. Local data is safe.',
          },
        ),
      ),
      SyncLinkState.linked => _LinkedArea(
        busy: busy,
        onSyncNow: () => run(service.syncNow, successMessage: 'Sync complete.'),
        onSignOut: () => run(() async {
          await service.signOut();
          return const Success<void>(null);
        }, successMessage: 'Signed out. Local data is safe.'),
      ),
      SyncLinkState.authenticating => const _AuthenticatingArea(),
      SyncLinkState.expired ||
      SyncLinkState.revoked ||
      SyncLinkState.accountChanged ||
      SyncLinkState.remoteDeleteReauth => _ReauthArea(
        busy: busy,
        onReauth: () => run(
          service.signInWithGoogle,
          successMessage: 'Browser opened. Complete Google sign-in there.',
        ),
        onSignOut: () => run(() async {
          await service.signOut();
          return const Success<void>(null);
        }, successMessage: 'Signed out. Local data is safe.'),
      ),
      SyncLinkState.signedOut => _SignedOutArea(
        busy: busy,
        onContinueWithGoogle: () => run(
          service.signInWithGoogle,
          successMessage: 'Browser opened. Complete Google sign-in there.',
        ),
      ),
    };
  }
}

/// A full-width, ≥48 dp primary button used across the action areas.
final class _PrimaryAction extends StatelessWidget {
  const _PrimaryAction({
    required this.buttonKey,
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final Key buttonKey;
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: ForgeSizes.minimumInteractiveDimension,
      ),
      child: FilledButton.icon(
        key: buttonKey,
        onPressed: onPressed,
        icon: Icon(icon),
        label: Text(label),
      ),
    );
  }
}

final class _SignedOutArea extends StatelessWidget {
  const _SignedOutArea({
    required this.busy,
    required this.onContinueWithGoogle,
  });

  final bool busy;
  final VoidCallback onContinueWithGoogle;

  @override
  Widget build(BuildContext context) {
    return _PrimaryAction(
      buttonKey: const Key('account-sync-google'),
      icon: Icons.account_circle_outlined,
      label: 'Continue with Google',
      onPressed: busy ? null : onContinueWithGoogle,
    );
  }
}

final class _AuthenticatingArea extends StatelessWidget {
  const _AuthenticatingArea();

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        const SizedBox(
          width: ForgeSpacing.lg,
          height: ForgeSpacing.lg,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
        const SizedBox(width: ForgeSpacing.sm),
        Expanded(
          child: Text(
            'Waiting for you to finish signing in with Google in your '
            'browser…',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ),
      ],
    );
  }
}

final class _LinkedArea extends StatelessWidget {
  const _LinkedArea({
    required this.busy,
    required this.onSyncNow,
    required this.onSignOut,
  });

  final bool busy;
  final VoidCallback onSyncNow;
  final VoidCallback onSignOut;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _PrimaryAction(
          buttonKey: const Key('account-sync-now'),
          icon: Icons.sync,
          label: 'Sync now',
          onPressed: busy ? null : onSyncNow,
        ),
        const SizedBox(height: ForgeSpacing.sm),
        ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: ForgeSizes.minimumInteractiveDimension,
          ),
          child: OutlinedButton.icon(
            key: const Key('account-sync-signout'),
            onPressed: busy ? null : onSignOut,
            icon: const Icon(Icons.logout),
            label: const Text('Sign out'),
          ),
        ),
      ],
    );
  }
}

final class _ReauthArea extends StatelessWidget {
  const _ReauthArea({
    required this.busy,
    required this.onReauth,
    required this.onSignOut,
  });

  final bool busy;
  final VoidCallback onReauth;
  final VoidCallback onSignOut;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _PrimaryAction(
          buttonKey: const Key('account-sync-reauth'),
          icon: Icons.account_circle_outlined,
          label: 'Reconnect with Google',
          onPressed: busy ? null : onReauth,
        ),
        const SizedBox(height: ForgeSpacing.sm),
        ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: ForgeSizes.minimumInteractiveDimension,
          ),
          child: OutlinedButton.icon(
            key: const Key('account-sync-signout'),
            onPressed: busy ? null : onSignOut,
            icon: const Icon(Icons.logout),
            label: const Text('Sign out'),
          ),
        ),
      ],
    );
  }
}

/// The link-preview area: it shows the local/remote record counts and offers
/// Create remote / Merge / Cancel. Resolving never rekeys local IDs
/// (`UXR-SCR-008`).
final class _LinkPreviewArea extends StatelessWidget {
  const _LinkPreviewArea({
    required this.preview,
    required this.busy,
    required this.onResolve,
  });

  final SyncLinkPreview? preview;
  final bool busy;
  final void Function(SyncLinkChoice choice) onResolve;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final SyncLinkPreview? p = preview;
    final bool canMerge = p?.remoteProfileExists ?? false;
    return Section(
      state: const SectionViewState(title: 'Review this link'),
      intents: const _NoopSectionIntents(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            p == null
                ? 'Comparing this device with your account before linking. '
                      'Your local IDs never change.'
                : 'This device has ${p.localRecordCount} records. Your account '
                      '${p.remoteProfileExists ? 'already has ${p.remoteRecordCount} records' : 'has no remote profile yet'}. '
                      'Your local IDs never change.',
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: ForgeSpacing.md),
          _PrimaryAction(
            buttonKey: const Key('account-sync-link-create'),
            icon: Icons.cloud_upload_outlined,
            label: 'Create remote profile',
            onPressed: busy
                ? null
                : () => onResolve(SyncLinkChoice.createRemote),
          ),
          const SizedBox(height: ForgeSpacing.sm),
          ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: ForgeSizes.minimumInteractiveDimension,
            ),
            child: OutlinedButton.icon(
              key: const Key('account-sync-link-merge'),
              onPressed: busy || !canMerge
                  ? null
                  : () => onResolve(SyncLinkChoice.merge),
              icon: const Icon(Icons.merge_outlined),
              label: const Text('Merge into existing profile'),
            ),
          ),
          const SizedBox(height: ForgeSpacing.sm),
          ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: ForgeSizes.minimumInteractiveDimension,
            ),
            child: TextButton(
              key: const Key('account-sync-link-cancel'),
              onPressed: busy ? null : () => onResolve(SyncLinkChoice.cancel),
              child: const Text('Cancel'),
            ),
          ),
        ],
      ),
    );
  }
}

/// The trust disclosure section: the versioned domain disclosure facts for the
/// trust model actually in force, rendered as a semantic region (`UXR-SCR-008`,
/// `UXR-FBK-002`, R-SYNC-007).
///
/// The disclosure is selected by the sealing surface's *effective* model, not by
/// whether sealing is switched on. An account with sealed new writes and cleartext
/// history still gets the transport-only disclosure, because the sealed one asserts
/// the operator cannot read the content — which remains false for everything
/// uploaded before the switch.
final class _TrustDisclosureSection extends ConsumerWidget {
  const _TrustDisclosureSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ContentSealingViewState? sealing = ref
        .watch(contentSealingControllerProvider)
        .value;
    final SyncTrustDisclosure disclosure =
        sealing?.disclosure ?? SyncTrustDisclosure.current;
    final ThemeData theme = Theme.of(context);
    return Section(
      state: SectionViewState(title: disclosure.title),
      intents: const _NoopSectionIntents(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(disclosure.summary, style: theme.textTheme.bodyMedium),
          const SizedBox(height: ForgeSpacing.xs),
          for (final SyncTrustFact fact in disclosure.facts)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: ForgeSpacing.xxs),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  ExcludeSemantics(
                    child: Icon(
                      Icons.shield_outlined,
                      size: 18,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: ForgeSpacing.xs),
                  Expanded(child: Text(disclosure.copyFor(fact))),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Routes the panel's retry intent to the account-sync controller.
final class _PanelIntents implements SyncStatusPanelIntents {
  const _PanelIntents({required this.onRetry});

  final VoidCallback onRetry;

  @override
  void retryRequested() => onRetry();
}

/// An inert [SectionIntents] for the non-collapsible, non-actionable sections.
final class _NoopSectionIntents implements SectionIntents {
  const _NoopSectionIntents();

  @override
  void actionInvoked() {}

  @override
  void collapseToggled() {}

  @override
  void retryRequested() {}
}

/// An inert [StateViewIntents] for the "sync not configured" state.
final class _NoopStateIntents implements StateViewIntents {
  const _NoopStateIntents();

  @override
  void primaryActionInvoked() {}

  @override
  void secondaryActionInvoked() {}
}
