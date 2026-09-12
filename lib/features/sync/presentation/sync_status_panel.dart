/// The shared `SyncStatusPanel` presentation component (`UXR-SCR-008`,
/// `UXR-FBK-002`, design "Shared component contracts").
///
/// `SyncStatusPanel` presents the canonical auth/sync state for the optional
/// Account & Sync surface: the current phase (signed out / authenticating /
/// automatic setup / linked / expired / revoked / account changed / remote-delete
/// reauthentication), last success, pending count, error, open conflicts, and a
/// manual retry. It is presentation-only: it receives an immutable
/// [SyncStatusPanelViewState] and emits typed [SyncStatusPanelIntents], and it
/// never touches database tables, network adapters, secure storage, or platform
/// plugins (`UXR-CMP-001`).
///
/// The panel is honest about the trust model (`UXR-FBK-002`): it clearly states
/// that the device is the source of truth and that sync is NOT end-to-end
/// encrypted, and it never implies a failed sync lost local work. Every state
/// pairs text with a semantic icon and a shape, so meaning is never carried by
/// color alone (`UXR-CMP-004`).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_tokens.dart';

/// The canonical auth/link/sync phases the panel renders. These are the
/// presentation projection of the domain `SyncLinkState`, kept local to the
/// presentation layer so the component consumes no domain type.
enum SyncPanelPhase {
  /// No account is linked; sync is inert and local-first behavior is unchanged.
  signedOut,

  /// A redirect auth flow is in progress.
  authenticating,

  /// Same-account setup or staged adoption is progressing automatically.
  settingUp,

  /// The account is linked and sync may push/pull.
  linked,

  /// The session expired; reauthentication is required.
  expired,

  /// The device was revoked server-side; it must reauthenticate.
  revoked,

  /// A different account signed in; unlink/preview is required before sync.
  accountChanged,

  /// Remote deletion was requested and requires recent reauthentication.
  remoteDeleteReauth,
}

/// Immutable view state for a [SyncStatusPanel] (`UXR-CMP-001`). All display
/// strings are already localized/humanized by the route layer.
@immutable
final class SyncStatusPanelViewState {
  const SyncStatusPanelViewState({
    required this.phase,
    required this.statusLabel,
    required this.trustSummary,
    this.hasError = false,
    this.errorLabel,
    this.pendingCount = 0,
    this.conflictCount = 0,
    this.lastSuccessLabel,
    this.backendLabel,
    this.canRetry = false,
    this.retryLabel = 'Retry sync',
    this.isSyncing = false,
    this.progressLabel,
    this.progressFraction,
  });

  /// The current auth/link/sync phase.
  final SyncPanelPhase phase;

  /// The concise, already-localized status label (e.g. "Linked", "Signed
  /// out").
  final String statusLabel;

  /// The already-localized trust line stating local source of truth and the
  /// non-end-to-end-encrypted disclosure (`UXR-FBK-002`, `UXR-SCR-008`).
  final String trustSummary;

  /// Whether the current sync state carries an error.
  final bool hasError;

  /// Optional already-localized error detail.
  final String? errorLabel;

  /// The number of local changes waiting to sync.
  final int pendingCount;

  /// The number of open sync conflicts.
  final int conflictCount;

  /// Optional already-humanized "last successful sync" label.
  final String? lastSuccessLabel;

  /// Optional already-localized backend descriptor for diagnostics.
  final String? backendLabel;

  /// Whether a manual retry is offered.
  final bool canRetry;

  /// Already-localized retry action label.
  final String retryLabel;

  /// Whether a sync is running right now, which is what turns the header icon
  /// into a live spinner and reveals the progress row.
  final bool isSyncing;

  /// Already-localized description of the running stage, e.g.
  /// "Uploading 3 of 7 changes…".
  final String? progressLabel;

  /// Upload progress in `0.0..1.0`, or null for an indeterminate stage.
  ///
  /// Null is deliberately distinct from `0.0`: a bar pinned at zero reads as
  /// stalled, whereas an indeterminate bar correctly says "working, length
  /// unknown" — which is the truth while pulling, because the server reveals
  /// `hasMore` only page by page.
  final double? progressFraction;

  /// Whether there is pending work to report.
  bool get hasPending => pendingCount > 0;

  /// Whether there are open conflicts to report.
  bool get hasConflicts => conflictCount > 0;
}

/// Typed intents a [SyncStatusPanel] emits (`UXR-CMP-001`). The route/controller
/// layer implements these and owns all side effects.
abstract interface class SyncStatusPanelIntents {
  /// The user asked to retry sync.
  void retryRequested();
}

/// The shared sync-status panel. See the library doc comment for the contract.
final class SyncStatusPanel extends StatelessWidget {
  const SyncStatusPanel({
    required this.state,
    required this.intents,
    super.key,
  });

  /// The immutable state to render.
  final SyncStatusPanelViewState state;

  /// Sink for typed intents.
  final SyncStatusPanelIntents intents;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final bool highContrast = MediaQuery.highContrastOf(context);
    final ForgeHighContrastOutline? outline = highContrast
        ? ForgeHighContrastOutline.of(colors)
        : null;

    final _PhaseVisual visual = _visualFor(
      context,
      state.phase,
      state.hasError,
    );

    final List<Widget> details = <Widget>[
      if (state.lastSuccessLabel != null)
        _DetailLine(
          icon: Icons.schedule_outlined,
          text: state.lastSuccessLabel!,
        ),
      if (state.hasPending)
        _DetailLine(
          icon: Icons.sync_outlined,
          text: '${state.pendingCount} changes waiting to sync',
        ),
      if (state.hasConflicts)
        _DetailLine(
          icon: Icons.merge_type_outlined,
          text: '${state.conflictCount} conflicts need attention',
        ),
      if (state.hasError && state.errorLabel != null)
        _DetailLine(
          icon: Icons.sync_problem_outlined,
          text: state.errorLabel!,
          foreground: colors.onErrorContainer,
        ),
      if (state.backendLabel != null)
        _DetailLine(
          icon: Icons.dns_outlined,
          text: state.backendLabel!,
          foreground: colors.onSurfaceVariant,
        ),
    ];

    return Semantics(
      container: true,
      // Only a non-routine error announces; routine status stays quiet
      // (`UXR-FBK-001`, `UXR-A11Y-005`).
      liveRegion: state.hasError,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(ForgeRadii.card),
          border: outline == null
              ? null
              : Border.all(color: outline.color, width: outline.width),
        ),
        child: Padding(
          padding: const EdgeInsets.all(ForgeSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  ExcludeSemantics(
                    child: state.isSyncing
                        ? _SpinningSyncIcon(color: colors.primary)
                        : Icon(visual.icon, color: visual.foreground),
                  ),
                  const SizedBox(width: ForgeSpacing.sm),
                  Expanded(
                    child: Text(
                      state.statusLabel,
                      key: const Key('account-sync-status'),
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                ],
              ),
              if (state.isSyncing) ...<Widget>[
                const SizedBox(height: ForgeSpacing.sm),
                _SyncProgressRow(
                  label: state.progressLabel,
                  fraction: state.progressFraction,
                ),
              ],
              if (details.isNotEmpty) ...<Widget>[
                const SizedBox(height: ForgeSpacing.sm),
                for (final Widget line in details)
                  Padding(
                    padding: const EdgeInsets.only(bottom: ForgeSpacing.xxs),
                    child: line,
                  ),
              ],
              const SizedBox(height: ForgeSpacing.sm),
              // The always-honest trust line: local source of truth + non-E2EE
              // (`UXR-FBK-002`, `UXR-SCR-008`).
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  ExcludeSemantics(
                    child: Icon(
                      Icons.info_outline,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: ForgeSpacing.sm),
                  Expanded(
                    child: Text(
                      state.trustSummary,
                      key: const Key('account-sync-trust'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
              if (state.canRetry) ...<Widget>[
                const SizedBox(height: ForgeSpacing.xs),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton.icon(
                    key: const Key('account-sync-retry'),
                    onPressed: intents.retryRequested,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(
                        ForgeSizes.minimumInteractiveDimension,
                        ForgeSizes.minimumInteractiveDimension,
                      ),
                    ),
                    icon: const Icon(Icons.refresh_outlined),
                    label: Text(state.retryLabel),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  _PhaseVisual _visualFor(
    BuildContext context,
    SyncPanelPhase phase,
    bool hasError,
  ) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    if (hasError) {
      return _PhaseVisual(
        icon: Icons.sync_problem_outlined,
        foreground: colors.onErrorContainer,
      );
    }
    return switch (phase) {
      SyncPanelPhase.signedOut => _PhaseVisual(
        icon: Icons.cloud_outlined,
        foreground: colors.onSurfaceVariant,
      ),
      SyncPanelPhase.authenticating => _PhaseVisual(
        icon: Icons.hourglass_top_outlined,
        foreground: colors.onSurfaceVariant,
      ),
      SyncPanelPhase.settingUp => _PhaseVisual(
        icon: Icons.sync_outlined,
        foreground: colors.onSurfaceVariant,
      ),
      SyncPanelPhase.linked => _PhaseVisual(
        icon: Icons.cloud_done_outlined,
        foreground: colors.primary,
      ),
      SyncPanelPhase.expired ||
      SyncPanelPhase.revoked ||
      SyncPanelPhase.accountChanged ||
      SyncPanelPhase.remoteDeleteReauth => _PhaseVisual(
        icon: Icons.lock_reset_outlined,
        foreground: colors.onSurfaceVariant,
      ),
    };
  }
}

@immutable
class _PhaseVisual {
  const _PhaseVisual({required this.icon, required this.foreground});
  final IconData icon;
  final Color foreground;
}

/// A continuously rotating sync glyph, shown only while a sync is running.
///
/// Honours `MediaQuery.disableAnimations` (`UXR-A11Y-*`): with reduced motion the
/// glyph is drawn static rather than spinning, because a persistent rotation is
/// exactly the kind of motion that triggers vestibular discomfort. The state is
/// still legible without it — the status label and progress row carry the meaning,
/// so motion is never the only channel.
class _SpinningSyncIcon extends StatefulWidget {
  const _SpinningSyncIcon({required this.color});

  final Color color;

  @override
  State<_SpinningSyncIcon> createState() => _SpinningSyncIconState();
}

class _SpinningSyncIconState extends State<_SpinningSyncIcon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: ForgeDurations.indeterminateCycle,
  );

  @override
  void initState() {
    super.initState();
    unawaited(_controller.repeat());
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Icon icon = Icon(Icons.sync, color: widget.color);
    if (MediaQuery.disableAnimationsOf(context)) {
      return icon;
    }
    // Keyed so a test can assert on THIS rotation. `find.byType` cannot:
    // Scaffold builds its own `RotationTransition` for the floating-action-button
    // transition, so a type-based finder matches framework internals and passes
    // whether or not this widget spins.
    return RotationTransition(
      key: const Key('account-sync-spinner'),
      turns: _controller,
      child: icon,
    );
  }
}

/// The progress row shown while a sync runs: a bar plus the stage description.
class _SyncProgressRow extends StatelessWidget {
  const _SyncProgressRow({required this.label, required this.fraction});

  final String? label;

  /// Determinate progress, or null for an indeterminate stage.
  final double? fraction;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        ClipRRect(
          borderRadius: BorderRadius.circular(ForgeRadii.control),
          child: LinearProgressIndicator(
            key: const Key('account-sync-progress'),
            // Null drives the indeterminate animation; a real value animates
            // toward the new fraction so the bar advances smoothly between the
            // discrete per-group reports instead of jumping.
            value: fraction,
            minHeight: 6,
            backgroundColor: colors.surfaceContainerHighest,
          ),
        ),
        if (label != null) ...<Widget>[
          const SizedBox(height: ForgeSpacing.xxs),
          Text(
            label!,
            key: const Key('account-sync-progress-label'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }
}

/// One detail line pairing a decorative icon with an already-localized string.
class _DetailLine extends StatelessWidget {
  const _DetailLine({required this.icon, required this.text, this.foreground});

  final IconData icon;
  final String text;
  final Color? foreground;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color color = foreground ?? theme.colorScheme.onSurfaceVariant;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        ExcludeSemantics(child: Icon(icon, size: 18, color: color)),
        const SizedBox(width: ForgeSpacing.xs),
        Expanded(
          child: Text(
            text,
            style: theme.textTheme.bodySmall?.copyWith(color: color),
          ),
        ),
      ],
    );
  }
}
