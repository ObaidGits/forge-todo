/// The "Account & Sync" surface migrated to the Forge Foundry composed anatomy
/// (`UXR-SCR-008`, `UXR-FBK-002`, `UXR-SCR-009`; R-SYNC-001, R-SYNC-005,
/// R-SYNC-007).
///
/// A single **Continue with Google** provider action links a device; the panel
/// renders every canonical auth/link/sync state. Same-account setup and staged
/// adoption are automatic and appear only as plain-language progress. User
/// decisions remain limited to specific account recovery or semantic conflicts.
/// Opening the route — and returning from the single-instance OAuth callback —
/// moves focus to the heading so assistive technology announces the destination
/// and callback result ([ForgeHeadingFocus]).
///
/// Setup never exposes remote-profile creation or generic merge choices. Sign
/// out remains the non-destructive escape, and manual sync remains a secondary
/// diagnostic retry. Every surface is honest about the trust model: the device
/// is the source of truth and sync is NOT end-to-end encrypted
/// (`UXR-FBK-002`). When sync is not configured in this build the route says so
/// through the shared [StateView] and offers nothing else — the local-first app
/// is unaffected (`UXR-SCR-009`).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/developer/developer_options_providers.dart';
import 'package:forge/app/navigation/forge_navigation_safety.dart';
import 'package:forge/core/ui/components/section.dart';
import 'package:forge/core/ui/components/state_view.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/sync/application/account_sync_facade.dart';
import 'package:forge/features/sync/application/sync_inventory.dart';
import 'package:forge/features/sync/domain/local_store_error_code.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_state.dart';
import 'package:forge/features/sync/domain/sync_trust_disclosure.dart';
import 'package:forge/features/sync/presentation/content_sealing_controller.dart';
import 'package:forge/features/sync/presentation/content_sealing_providers.dart';
import 'package:forge/features/sync/presentation/content_sealing_section.dart';
import 'package:forge/features/sync/presentation/sync_convergence_labels.dart';
import 'package:forge/features/sync/presentation/sync_inventory_section.dart';
import 'package:forge/features/sync/presentation/sync_providers.dart';
import 'package:forge/features/sync/presentation/sync_status_panel.dart';

/// The route title and the honest trust line, kept as presentation constants
/// (the mandated non-E2EE disclosure sentence is verbatim per `UXR-SCR-008`).
const String _kRouteTitle = 'Account & Sync';

/// The only convergence blocker the user is asked to resolve (clause 2.7).
/// Proposed l10n key `accountSyncConflictNeedsDecision`.
const String _kConflictNeedsDecision =
    'Some changes were edited in two places and need your decision before '
    'they can finish syncing. Your local data is safe.';

/// Proposed l10n key `accountSyncResetInProgress`.
const String _kResetInProgress =
    'Forge is fetching a fresh copy of your account data before syncing '
    'again. Your local data is safe.';

/// The last-resort sentence for a failure with no recognised code.
///
/// It deliberately does NOT promise self-repair. Every genuinely retryable cause
/// now carries its own code and its own sentence, so anything reaching this line
/// is by definition unidentified — and claiming an unidentified fault will fix
/// itself is what made a permanent failure look like a transient one, run after
/// run, with nothing for the user to act on. Naming the diagnostics code as the
/// next step is the only honest move here. Proposed l10n key
/// `accountSyncUnidentifiedFault`.
const String _kAutomaticRepair =
    'Sync stopped on a problem Forge does not recognise, so it did not retry '
    'blindly. Your local data is safe and untouched. Try again — if it keeps '
    'stopping, the diagnostics code below identifies it.';

/// Proposed l10n key `accountSyncDiagnosticsTitle`.
const String _kDiagnosticsTitle = 'Diagnostics';

/// Proposed l10n key `accountSyncDiagnosticsHint`.
const String _kDiagnosticsHint =
    'A stable code for a bug report. It contains no personal content, and your '
    'local data is safe.';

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
  SyncInventoryViewState _inventory = const SyncInventoryViewState.loading();

  @override
  void initState() {
    super.initState();
    unawaited(_refreshInventory());
  }

  /// Re-reads the per-category counts.
  ///
  /// Read on demand rather than on every status tick: it is roughly 40 aggregate
  /// queries, and the status listenable fires for link-state changes that cannot
  /// alter a count.
  Future<void> _refreshInventory() async {
    final SyncInventory inventory = await widget.service.readInventory();
    if (!mounted) {
      return;
    }
    setState(() => _inventory = _inventoryViewStateFor(inventory));
  }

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
    // The counts are stale the moment an action completes — a push empties the
    // queue — so the breakdown is re-read rather than left showing the pre-sync
    // numbers.
    await _refreshInventory();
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
                  state: _panelStateFor(context, status),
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
                // The stable redacted code the plain-language messages no
                // longer carry, one tap away (clause 2.7).
                if (status.currentErrorCode != null) ...<Widget>[
                  const SizedBox(height: ForgeSpacing.md),
                  _DiagnosticsSection(code: status.currentErrorCode!),
                ],
                // Whether live updates are actually running. Developer-gated on
                // purpose: an unavailable channel is NOT a fault — sync still
                // converges on the periodic exchange — so telling a layman about
                // it would report a non-problem. A developer, meanwhile, has no
                // other way to tell a working channel from one that silently
                // never connected.
                if (status.linkState.canExchange) ...<Widget>[
                  const SizedBox(height: ForgeSpacing.md),
                  _LiveChannelSection(channel: status.liveChannel),
                ],
                // The breakdown only means anything once an account can
                // exchange data; before that every row would read "0 synced" and
                // imply something is wrong when nothing is.
                if (status.linkState.canExchange) ...<Widget>[
                  const SizedBox(height: ForgeSpacing.lg),
                  SyncInventorySection(state: _inventory),
                ],
                const SizedBox(height: ForgeSpacing.lg),
                const ContentSealingSection(),
                const _TrustDisclosureSection(),
                if (_message != null) ...<Widget>[
                  const SizedBox(height: ForgeSpacing.md),
                  // Announced, because it is the outcome of something the user
                  // explicitly asked for (`UXR-FBK-001`).
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      _message!,
                      key: const Key('account-sync-message'),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  SyncStatusPanelViewState _panelStateFor(
    BuildContext context,
    SyncStatus status,
  ) {
    final bool hasError = status.error != SyncErrorKind.none;
    return SyncStatusPanelViewState(
      phase: _phaseFor(status.linkState),
      statusLabel: _statusLabelFor(context, status),
      trustSummary: _kTrustSummary,
      hasError: hasError,
      errorLabel: _errorLabelFor(status),
      pendingCount: status.pendingOperationCount,
      conflictCount: status.openConflictCount,
      canRetry: status.canRetry,
      isSyncing: status.isSyncing,
      progressLabel: _progressLabelFor(status.activity),
      progressFraction: status.activity.isDeterminate
          ? status.activity.pushFraction
          : null,
    );
  }

  /// Builds inventory rows while withholding every synced ratio until the
  /// latest exchange has proved inbound completeness.
  SyncInventoryViewState _inventoryViewStateFor(SyncInventory inventory) {
    final bool complete = inventory.hasCompleteRatio;
    return SyncInventoryViewState(
      rows: <SyncInventoryRowViewState>[
        for (final SyncInventoryEntry entry in inventory.populated)
          SyncInventoryRowViewState(
            id: entry.categoryId,
            label: entry.label,
            syncedCount: complete ? entry.acknowledgedLocalCount : null,
            totalCount: entry.totalCount,
            pendingCount: entry.pendingCount,
          ),
      ],
      syncedCount: inventory.syncedCount,
      totalCount: inventory.totalCount,
    );
  }
}

/// What the progress row says while a sync runs.
///
/// Each stage names the direction and, where the total is known, the position in
/// it. "Syncing…" alone cannot distinguish a slow upload from a stalled one, which
/// is the difference a user needs in order to decide whether to wait.
String? _progressLabelFor(SyncActivity activity) => switch (activity.phase) {
  SyncPhase.idle => null,
  SyncPhase.preparing => 'Checking what needs to sync…',
  SyncPhase.pushing =>
    activity.totalGroups == 0
        ? 'Nothing to upload.'
        : 'Uploading ${activity.pushedGroups} of ${activity.totalGroups} '
              'changes…',
  SyncPhase.pulling =>
    activity.appliedChanges == 0
        ? 'Checking for changes from your other devices…'
        : 'Downloaded ${activity.appliedChanges} changes…',
  SyncPhase.finishing => 'Finishing up…',
};

/// Maps the domain link state onto the presentation phase the panel renders.
SyncPanelPhase _phaseFor(SyncLinkState linkState) => switch (linkState) {
  SyncLinkState.signedOut => SyncPanelPhase.signedOut,
  SyncLinkState.authenticating => SyncPanelPhase.authenticating,
  SyncLinkState.linkPreview => SyncPanelPhase.settingUp,
  SyncLinkState.linked => SyncPanelPhase.linked,
  SyncLinkState.expired => SyncPanelPhase.expired,
  SyncLinkState.revoked => SyncPanelPhase.revoked,
  SyncLinkState.accountChanged => SyncPanelPhase.accountChanged,
  SyncLinkState.remoteDeleteReauth => SyncPanelPhase.remoteDeleteReauth,
};

/// What the error banner says, in plain language and with no diagnostic code.
///
/// A code alone is not a message: a fresh server reported
/// `sync.transport.protocol`, which told the user nothing about the fact that
/// sign-in had actually succeeded and only the server setup was missing. Each
/// known cause therefore gets a sentence naming the cause and the next step.
///
/// The stable redacted code no longer rides along in this sentence. It lives in
/// the expandable diagnostics region instead ([_DiagnosticsSection], clause
/// 2.7): still one screenshot away for a bug report, out of the normal surface.
String? _errorLabelFor(SyncStatus status) {
  final String? code = status.currentErrorCode;
  return switch (status.error) {
    SyncErrorKind.none => null,
    SyncErrorKind.configuration =>
      'Signed in, but this sync server has no Forge schema yet. Apply the '
          'migrations in supabase/migrations/ to your project and add "forge" '
          "to the project's exposed schemas, then retry.",
    SyncErrorKind.network =>
      'Could not reach the sync service. Local work is unaffected.',
    SyncErrorKind.authentication
        when (code?.startsWith('sync.auth.gateway_network') ?? false) =>
      'Forge could not reach the sign-in server. Check your connection and try '
          "again. If this keeps happening, this build's sync server may be "
          'unavailable. Local work is unaffected.',
    // A timed-out redirect is not the same as a rejected one, and telling the
    // user to "try again" without saying what went wrong is what left this screen
    // spinning with no explanation. Name the cause and the next step.
    SyncErrorKind.authentication when code == 'sync.auth.callback_timed_out' =>
      "Sign-in didn't finish. Forge stopped waiting for the browser to come "
          'back. This usually means the browser was closed, or the system paused '
          'Forge in the background. Try signing in again.',
    SyncErrorKind.authentication
        when code == 'sync.auth.account_guard_unreadable' =>
      'Forge could not check which account this device is linked to, so it '
          'stopped rather than risk mixing two accounts. Restart Forge and sign '
          'in again. Your local content is unchanged.',
    // The redirect receiver, not the provider. Naming it separately is what keeps
    // "this device cannot receive the callback at all" from reading as the
    // generic self-repairing fault, which offers no next step.
    SyncErrorKind.authentication
        when code == 'sync.auth.callback_unavailable' =>
      'Forge cannot receive the sign-in redirect on this device, so Google '
          'sign-in cannot finish. Reinstalling Forge usually restores it. Your '
          'local content is unchanged and everything else keeps working.',
    SyncErrorKind.authentication when code == 'sync.auth.callback_stream' =>
      'Forge stopped listening for the sign-in redirect. Restart Forge, then '
          'sign in again. Your local content is unchanged.',
    SyncErrorKind.authentication =>
      'Sign-in could not be completed. Try signing in again.',
    SyncErrorKind.server =>
      'The sync service reported an error. This is usually temporary.',
    // Each local-store cause gets its own next step. They used to share one
    // message, which is how a missing index spent a release looking like an
    // unreadable database (ADR-0006).
    SyncErrorKind.unexpected when code == LocalStoreErrorCode.schemaDrift =>
      'Forge repaired local sync storage. Restart Forge once, then try again. '
          'Your local content is unchanged.',
    SyncErrorKind.unexpected when code == LocalStoreErrorCode.constraintShape =>
      'Local sync storage was missing part of its structure. Restart Forge to '
          'finish repairing it, then try again. Your local content is '
          'unchanged.',
    SyncErrorKind.unexpected
        when code == LocalStoreErrorCode.constraintViolation =>
      'A queued change could not be stored. Sync is paused; your local content '
          'is unchanged. Restart Forge and try again — if it persists, export a '
          'backup from Settings before continuing.',
    SyncErrorKind.unexpected when code == LocalStoreErrorCode.busy =>
      'Local storage was busy. Nothing was lost — Forge will try again.',
    SyncErrorKind.unexpected when code == LocalStoreErrorCode.readOnly =>
      'Forge could not write to local storage. Check that the device has free '
          'space and that Forge still has access to its files, then try again.',
    SyncErrorKind.unexpected when code == LocalStoreErrorCode.io =>
      'The device reported a storage error. Free up space, then try again. '
          'Your local content is unchanged.',
    // Deliberately different in tone from the rest: these two are the only
    // local-store codes a restart cannot fix, and telling the user to retry
    // would waste the window in which a backup is still possible.
    SyncErrorKind.unexpected when code == LocalStoreErrorCode.unreadable =>
      'Forge could not open local sync storage with this device\'s key. Sync '
          'is unavailable. Export a backup from Settings before reinstalling.',
    SyncErrorKind.unexpected when code == LocalStoreErrorCode.corrupt =>
      'Local storage reported damage. Export a backup from Settings now, then '
          'restore it into a fresh install.',
    SyncErrorKind.unexpected when code == LocalStoreErrorCode.unavailable =>
      'Forge could not read local sync storage. Restart Forge, then try again. '
          'Your local content is unchanged.',
    // A semantic conflict is the one case the user must decide, so it names the
    // decision rather than the failure.
    SyncErrorKind.conflict => _kConflictNeedsDecision,
    SyncErrorKind.retentionOrEpochReset => _kResetInProgress,
    // These two are NOT self-repairing, so they must not borrow the sentence that
    // says they are. Both come from first-device adoption and both recur on every
    // attempt until something changes, so each names its own next step.
    SyncErrorKind.unexpected when code == 'sync.adoption.remote_changed' =>
      'Your account data changed while Forge was setting this device up, so it '
          'stopped instead of linking against a stale copy. Tap Continue with '
          'Google again — it should complete on the second attempt. Your local '
          'content is unchanged.',
    SyncErrorKind.unexpected
        when code == 'sync.adoption.initial_pull_incomplete' =>
      'Forge linked your account but could not finish downloading its first '
          'full copy of your data, so it stopped rather than sync from an '
          'incomplete picture. Check your connection and sign in again. Nothing '
          'on this device was changed or lost.',
    // The whole `sync.bootstrap.*` family. Building this device's first synced
    // copy runs under a maintenance gate and either completes or is discarded
    // whole, so an aborted bootstrap genuinely cannot have damaged local data —
    // and saying so is the reassurance that matters. It is not self-repairing:
    // the same phase fails again until its cause changes.
    SyncErrorKind.unexpected
        when code?.startsWith('sync.bootstrap.') ?? false =>
      "Forge could not finish building this device's first synced copy of your "
          'account, so it stopped and discarded the attempt. Everything on this '
          'device is untouched — nothing was changed or lost. Try signing in '
          'again; if it stops at the same point, the diagnostics code below '
          'names the stage that failed.',
    SyncErrorKind.unexpected => _kAutomaticRepair,
  };
}

/// The headline.
///
/// A linked account says only one of the five plain-language convergence states
/// the domain projection decides ([SyncStatus.convergenceState], clause 2.7).
/// The old headline was derived from the link state and said "Linked" or
/// "Linked · needs attention", which told the user neither what sync was doing
/// nor whether they had to do anything: a repairable internal failure and a
/// genuine semantic conflict produced the same sentence (clause 1.14).
///
/// The authentication states keep their own vocabulary — they are not
/// convergence claims, and the design keeps the two separate.
String _statusLabelFor(BuildContext context, SyncStatus status) {
  final SyncConvergenceState? convergence = status.convergenceState;
  if (convergence != null) {
    return SyncConvergenceLabels.of(convergence);
  }
  return switch (status.linkState) {
    SyncLinkState.signedOut => 'Signed out',
    SyncLinkState.authenticating => 'Signing in…',
    SyncLinkState.linkPreview => context.l10n.accountSyncSettingUpTitle,
    // Unreachable while `canExchange` is true only for `linked`, but a link
    // state that cannot exchange has no convergence claim to make.
    SyncLinkState.linked => SyncConvergenceLabels.savingLocally,
    SyncLinkState.expired => 'Session expired',
    SyncLinkState.revoked => 'Device revoked',
    SyncLinkState.accountChanged => 'Account changed',
    SyncLinkState.remoteDeleteReauth => 'Reauthentication required',
  };
}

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
      SyncLinkState.linkPreview => _SettingUpSyncArea(
        busy: busy,
        onSignOut: () => run(() async {
          await service.signOut();
          return const Success<void>(null);
        }, successMessage: 'Signed out. Local data is safe.'),
      ),
      SyncLinkState.linked => _LinkedArea(
        busy: busy,
        showDiagnosticRetry: !status.canRetry,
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
        // Only `account_changed` is a "wrong account" problem; the other reauth
        // states are resolved by reconnecting as the same account, and offering an
        // unlink there would invite an unnecessary destructive step.
        onUnlink: status.linkState == SyncLinkState.accountChanged
            ? () => run(
                service.unlinkAccount,
                successMessage:
                    'Unlinked. Local data is safe. You can now sign in with a '
                    'different account.',
              )
            : null,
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
    required this.showDiagnosticRetry,
    required this.onSyncNow,
    required this.onSignOut,
  });

  final bool busy;
  final bool showDiagnosticRetry;
  final VoidCallback onSyncNow;
  final VoidCallback onSignOut;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (showDiagnosticRetry) ...<Widget>[
          Text(
            l10n.accountSyncManualRetryHint,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              key: const Key('account-sync-now'),
              onPressed: busy ? null : onSyncNow,
              icon: const Icon(Icons.refresh_outlined),
              label: Text(l10n.accountSyncManualRetry),
            ),
          ),
          const SizedBox(height: ForgeSpacing.sm),
        ],
        ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: ForgeSizes.minimumInteractiveDimension,
          ),
          child: OutlinedButton.icon(
            key: const Key('account-sync-signout'),
            onPressed: busy ? null : onSignOut,
            icon: const Icon(Icons.logout),
            label: Text(l10n.accountSyncSignOut),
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
    this.onUnlink,
  });

  final bool busy;
  final VoidCallback onReauth;
  final VoidCallback onSignOut;

  /// Offered only for `account_changed`: the escape hatch that lets a *different*
  /// account take over this installation. Null in every other reauth state, where
  /// reconnecting with the same account is the answer and unlinking would be a
  /// destructive detour.
  final VoidCallback? onUnlink;

  @override
  Widget build(BuildContext context) {
    final VoidCallback? unlink = onUnlink;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (unlink != null)
          Padding(
            padding: const EdgeInsets.only(bottom: ForgeSpacing.sm),
            child: Text(
              'This device is linked to a different account. Sign in with that '
              'account to continue syncing, or unlink this device first.\n\n'
              'Unlinking keeps everything on this device. It does not copy this '
              "device's existing data into the other account.",
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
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
        if (unlink != null) ...<Widget>[
          const SizedBox(height: ForgeSpacing.sm),
          ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: ForgeSizes.minimumInteractiveDimension,
            ),
            child: OutlinedButton.icon(
              key: const Key('account-sync-unlink'),
              onPressed: busy ? null : unlink,
              icon: const Icon(Icons.link_off),
              label: const Text('Unlink this device'),
            ),
          ),
        ],
      ],
    );
  }
}

/// Automatic same-account setup progress. No routine profile or merge decision
/// is exposed; sign-out remains the non-destructive escape (`UXR-SCR-008`).
final class _SettingUpSyncArea extends StatelessWidget {
  const _SettingUpSyncArea({required this.busy, required this.onSignOut});

  final bool busy;
  final VoidCallback onSignOut;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final String semanticProgress =
        '${l10n.accountSyncSettingUpTitle}. '
        '${l10n.accountSyncBringingUpToDate}. '
        '${l10n.accountSyncSetupBody}';
    return Section(
      state: SectionViewState(title: l10n.accountSyncBringingUpToDate),
      intents: const _NoopSectionIntents(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Semantics(
            key: const Key('account-sync-setting-up-progress'),
            container: true,
            label: semanticProgress,
            child: ExcludeSemantics(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Icon(
                    Icons.sync_outlined,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(width: ForgeSpacing.sm),
                  Expanded(
                    child: Text(
                      l10n.accountSyncSetupBody,
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: ForgeSpacing.md),
          ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: ForgeSizes.minimumInteractiveDimension,
            ),
            child: OutlinedButton.icon(
              key: const Key('account-sync-signout'),
              onPressed: busy ? null : onSignOut,
              icon: const Icon(Icons.logout),
              label: Text(l10n.accountSyncSignOut),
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

/// The collapsed diagnostics region (clause 2.7, R-SEC-004, NFR-SEC-003).
///
/// The codes are already redaction-safe by construction — a stable
/// `sync.<area>.<cause>` token with no table, column, value, or identifier — so
/// what this region protects is not secrecy but attention: a code in the normal
/// status line reads as a crash and pushes the plain-language state aside. It
/// stays collapsed by default and is still one tap from a screenshot, which is
/// what makes a fault identifiable on a device nobody can attach.
///
/// It is shown **only when developer options are on**. A stable code is the most
/// useful line in a bug report and the least useful line on screen for someone
/// who has never read the code: `sync.conflict.open` tells a developer exactly
/// where to look and tells everybody else that something is broken. With the
/// switch off the plain-language state stands alone; with it on, this region is
/// back, unchanged.
final class _DiagnosticsSection extends ConsumerWidget {
  const _DiagnosticsSection({required this.code});

  final String code;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(developerOptionsEnabledProvider)) {
      return const SizedBox.shrink();
    }
    final ThemeData theme = Theme.of(context);
    return ExpansionTile(
      key: const Key('account-sync-diagnostics'),
      title: Text(_kDiagnosticsTitle, style: theme.textTheme.titleSmall),
      childrenPadding: const EdgeInsets.only(
        left: ForgeSpacing.md,
        right: ForgeSpacing.md,
        bottom: ForgeSpacing.md,
      ),
      children: <Widget>[
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: Text(
            _kDiagnosticsHint,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        const SizedBox(height: ForgeSpacing.xs),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: Text(
            code,
            key: const Key('account-sync-diagnostic-code'),
            style: theme.textTheme.bodySmall,
          ),
        ),
      ],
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

/// The developer-gated live-updates readout.
///
/// Exists because the live channel fails silently by design: it is pure
/// acceleration, so a channel that never connects leaves sync correct and leaves
/// nobody informed. Both causes are server-side and invisible from the client —
/// Realtime switched off at the project level, or row-level security refusing the
/// subscribing role — so without this line the only available diagnosis was
/// "changes seem slow sometimes".
///
/// Hidden unless developer options are on, because degraded-to-periodic is not a
/// fault and a layman shown a warning about it would reasonably conclude their
/// data is at risk.
final class _LiveChannelSection extends ConsumerWidget {
  const _LiveChannelSection({required this.channel});

  final SyncLiveChannel channel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(developerOptionsEnabledProvider)) {
      return const SizedBox.shrink();
    }
    final ThemeData theme = Theme.of(context);
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Text(
        key: const Key('account-sync-live-channel'),
        switch (channel) {
          SyncLiveChannel.connected => kLiveChannelConnected,
          SyncLiveChannel.unavailable => kLiveChannelUnavailable,
          SyncLiveChannel.unknown => kLiveChannelUnknown,
        },
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// Live-channel copy. Public so a test asserts the exact strings rather than a
/// paraphrase that could drift from what ships.
const String kLiveChannelConnected =
    'Live updates: on. Changes from your other devices arrive within seconds.';
const String kLiveChannelUnavailable =
    'Live updates: off. Sync still works — changes arrive on the regular '
    'schedule instead of instantly. Check that Realtime is enabled for this '
    'project and that the change feed is readable.';
const String kLiveChannelUnknown = 'Live updates: not established yet.';
