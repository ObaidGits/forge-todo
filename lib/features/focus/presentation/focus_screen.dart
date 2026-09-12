import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/core/ui/components/forge_milestone.dart';
import 'package:forge/core/ui/components/state_view.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_messenger.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/core/ui/motifs/forge_ember.dart';
import 'package:forge/features/focus/domain/focus_preset.dart';
import 'package:forge/features/focus/presentation/focus_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// The Focus route: run and correct one reliable session (`UXR-SCR-007`,
/// `UXR-MTF-003`, `UXR-SCR-009`; R-FOCUS-001..006).
///
/// Migrated to the Forge Foundry composed anatomy (Tranche B): the calm
/// no-content states are the shared [StateView] (empty/loading/error), and the
/// active session presents **one dominant control** over a **stable,
/// non-moving timer** (`UXR-SCR-007`). The timer position and the primary
/// control's dimensions do not move as the running/paused state changes, and
/// the digits are tabular so they never reflow. The active session is the
/// reserved **Ember** accent of its viewport (`UXR-MTF-003`,
/// [ForgeEmberPurpose.activeFocus]). When a device reboot or clock
/// discontinuity leaves the elapsed time ambiguous, a calm explanation notice
/// is shown rather than a fabricated duration (R-FOCUS-002). It never claims to
/// block distractions (R-FOCUS-006).
final class FocusScreen extends ConsumerWidget {
  const FocusScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;

    if (!ref.watch(focusConfiguredProvider)) {
      // Focus stack not available in this build/configuration: a calm,
      // honest capability-style state via the shared component (`UXR-SCR-009`).
      return _FocusStateView(
        state: StateViewState(
          kind: StateViewKind.empty,
          title: l10n.focusUnavailableTitle,
          explanation: l10n.focusUnavailableBody,
        ),
      );
    }

    final AsyncValue<FocusSessionView?> session = ref.watch(
      focusControllerProvider,
    );
    return session.when(
      loading: () => _FocusStateView(
        state: StateViewState(
          kind: StateViewKind.loading,
          title: l10n.focusTitle,
          explanation: l10n.focusStartBody,
        ),
      ),
      error: (Object error, StackTrace _) => _FocusStateView(
        state: StateViewState(
          kind: StateViewKind.error,
          title: l10n.errorTitle,
          explanation: l10n.errorUnexpected,
        ),
      ),
      data: (FocusSessionView? view) => view == null
          ? const _FocusStartArea()
          : _FocusActiveSession(view: view),
    );
  }
}

/// Renders a shared [StateView] for the Focus route's no-content states. The
/// route has no actions to offer in these states, so the intents are inert.
final class _FocusStateView extends StatelessWidget {
  const _FocusStateView({required this.state});

  final StateViewState state;

  @override
  Widget build(BuildContext context) =>
      StateView(state: state, intents: const _InertStateIntents());
}

/// A no-op [StateViewIntents] used by states that expose no action.
final class _InertStateIntents implements StateViewIntents {
  const _InertStateIntents();

  @override
  void primaryActionInvoked() {}

  @override
  void secondaryActionInvoked() {}
}

/// The start area shown when no session is open: one dominant count-up start
/// plus timed presets (R-FOCUS-004). Buttons are disabled when no default Life
/// Area is available, in which case starting a session is honestly unavailable.
final class _FocusStartArea extends ConsumerWidget {
  const _FocusStartArea();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final bool canStart = ref.watch(focusDefaultAreaProvider) != null;
    final ButtonStyle fullWidth = FilledButton.styleFrom(
      minimumSize: const Size.fromHeight(
        ForgeSizes.minimumInteractiveDimension,
      ),
    );
    final ButtonStyle fullWidthOutlined = OutlinedButton.styleFrom(
      minimumSize: const Size.fromHeight(
        ForgeSizes.minimumInteractiveDimension,
      ),
    );

    return ListView(
      restorationId: 'content-focus-start',
      padding: const EdgeInsets.all(ForgeSpacing.lg),
      children: <Widget>[
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: ForgeSizes.readableContentMaxWidth,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Semantics(
                  header: true,
                  child: Text(
                    l10n.focusStartTitle,
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                ),
                const SizedBox(height: ForgeSpacing.xs),
                Text(
                  l10n.focusStartBody,
                  style: Theme.of(context).textTheme.bodyLarge,
                ),
                const SizedBox(height: ForgeSpacing.lg),
                // The single dominant control of the start area (R-FOCUS-004).
                FilledButton.icon(
                  key: const ValueKey<String>('focus-start-count-up'),
                  style: fullWidth,
                  onPressed: canStart
                      ? () => _run(
                          context,
                          () => ref
                              .read(focusControllerProvider.notifier)
                              .startCountUp(),
                        )
                      : null,
                  icon: const Icon(Icons.play_arrow),
                  label: Text(l10n.focusStartCountUp),
                ),
                const SizedBox(height: ForgeSpacing.sm),
                OutlinedButton.icon(
                  key: const ValueKey<String>('focus-start-pomodoro'),
                  style: fullWidthOutlined,
                  onPressed: canStart
                      ? () => _run(
                          context,
                          () => ref
                              .read(focusControllerProvider.notifier)
                              .startPreset(FocusPreset.pomodoro),
                        )
                      : null,
                  icon: const Icon(Icons.timelapse),
                  label: Text(l10n.focusStartPomodoro),
                ),
                const SizedBox(height: ForgeSpacing.sm),
                OutlinedButton.icon(
                  key: const ValueKey<String>('focus-start-deep-work'),
                  style: fullWidthOutlined,
                  onPressed: canStart
                      ? () => _run(
                          context,
                          () => ref
                              .read(focusControllerProvider.notifier)
                              .startPreset(FocusPreset.deepWork),
                        )
                      : null,
                  icon: const Icon(Icons.hourglass_bottom),
                  label: Text(l10n.focusStartDeepWork),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// The active-session view. It rebuilds every second via [focusTickerProvider]
/// to recompute the cosmetic displayed elapsed time (R-FOCUS-002) while keeping
/// the timer's position and the primary control's dimensions fixed
/// (`UXR-SCR-007`). The session is the reserved Ember accent of its viewport
/// (`UXR-MTF-003`).
final class _FocusActiveSession extends ConsumerWidget {
  const _FocusActiveSession({required this.view});

  final FocusSessionView view;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);

    // Subscribe to the cosmetic ticker so the elapsed time updates each second
    // while running; the durable state is untouched (R-FOCUS-002).
    ref.watch<AsyncValue<int>>(focusTickerProvider);
    final int elapsedSec = view.displayedElapsedSec(
      ref.read(focusClockProvider).utcNow(),
    );
    final String elapsed = _formatDuration(elapsedSec);
    final String statusLabel = view.isRunning
        ? l10n.focusStatusRunning
        : l10n.focusStatusPaused;

    final String? link = _linkLabel(l10n, view.linkLabel);

    // The post-reboot/discontinuity time-correction explanation, when the
    // resolved elapsed time is ambiguous for THIS session (R-FOCUS-002).
    final FocusTimeCorrection? correction = ref.watch(
      focusTimeCorrectionProvider,
    );
    final FocusTimeCorrection? activeCorrection =
        correction != null && correction.sessionId == view.sessionId
        ? correction
        : null;

    return ListView(
      restorationId: 'content-focus-active',
      padding: const EdgeInsets.all(ForgeSpacing.lg),
      children: <Widget>[
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: ForgeSizes.readableContentMaxWidth,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                // Status is conveyed by both an icon and a text label, never by
                // color alone (NFR-A11Y-003). It is a semantic header so the
                // route has a heading target on open (`UXR-A11Y-003`). Kept to
                // a single line so the timer below never shifts as the
                // running/paused status changes (`UXR-SCR-007`).
                Semantics(
                  header: true,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[
                      Icon(
                        view.isRunning
                            ? Icons.timelapse
                            : Icons.pause_circle_outline,
                      ),
                      const SizedBox(width: ForgeSpacing.xs),
                      Text(statusLabel, style: theme.textTheme.titleMedium),
                    ],
                  ),
                ),
                const SizedBox(height: ForgeSpacing.md),
                // The stable, non-moving timer (`UXR-SCR-007`). The value
                // updates every second via the cosmetic ticker but its layout
                // is fixed: tabular figures keep every digit the same width and
                // the centered row keeps its position independent of the
                // status/control state.
                //
                // It is NOT a live region: routine timer ticks must never enter
                // a live region or the screen reader would announce every
                // second (`UXR-A11Y-005`, `UXR-FBK-001`). The value stays
                // explorable on demand via its (excluded/relabelled) semantics;
                // meaningful running/paused transitions are announced by the
                // dedicated live region below.
                Semantics(
                  label: l10n.focusElapsedSemantics(elapsed, statusLabel),
                  child: ExcludeSemantics(
                    child: Text(
                      elapsed,
                      key: const ValueKey<String>('focus-elapsed'),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.displayMedium?.copyWith(
                        fontFeatures: const <FontFeature>[
                          FontFeature.tabularFigures(),
                        ],
                      ),
                    ),
                  ),
                ),
                // Meaningful-transition announcer: the label is the running/
                // paused status only (never the per-second elapsed), so the
                // live region re-announces solely when the timer starts,
                // pauses, or resumes — not on routine ticks (`UXR-A11Y-005`).
                Semantics(
                  liveRegion: true,
                  label: statusLabel,
                  child: const SizedBox.shrink(),
                ),
                const SizedBox(height: ForgeSpacing.xs),
                Text(
                  _modeLabel(l10n, view),
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                if (link != null) ...<Widget>[
                  const SizedBox(height: ForgeSpacing.xxs),
                  Text(
                    l10n.focusLinkedTo(link),
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
                const SizedBox(height: ForgeSpacing.xl),
                _FocusControls(view: view, elapsedSec: elapsedSec),
                // The time-correction explanation sits below the controls so it
                // never shifts the timer or the dominant control when it
                // appears (`UXR-SCR-007`).
                if (activeCorrection != null) ...<Widget>[
                  const SizedBox(height: ForgeSpacing.lg),
                  _TimeCorrectionNotice(
                    key: ValueKey<String>(
                      'focus-time-correction-${activeCorrection.sessionId}',
                    ),
                    correction: activeCorrection,
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  String _modeLabel(AppLocalizations l10n, FocusSessionView view) {
    if (view.isInterval) {
      final int? planned = view.plannedDurationSec;
      if (planned != null) {
        return '${l10n.focusModeInterval} · '
            '${l10n.focusPlannedOf(_formatDuration(planned))}';
      }
      return l10n.focusModeInterval;
    }
    return l10n.focusModeCountUp;
  }
}

/// The Pause/Resume and End controls. The primary Pause/Resume control is the
/// single dominant control and the reserved Ember accent for active focus
/// (`UXR-MTF-003`, `UXR-SCR-007`). Every control is full-width, keyboard
/// reachable, and meets the 48 dp minimum interactive size (NFR-A11Y-002) with
/// an explicit accessible label (NFR-A11Y-001).
///
/// Both the Pause and Resume states render the same full-width, fixed-height
/// button in the same position, so the dominant control's dimensions do not
/// move as the running/paused state changes (`UXR-SCR-007`).
///
/// While the session runs, the accent **breathes**: the Ember glow behind the
/// dominant control swells and settles on the same one-second cosmetic
/// heartbeat that advances the timer ([ForgeEmberBreath]). The glow is a shadow
/// cast outside the button's box, so neither the control nor the timer above it
/// moves by a single pixel (`UXR-SCR-007`), and a paused session holds a static
/// glow instead of pulsing. Reduced motion keeps the static glow only
/// (`UXR-TKN-007`).
final class _FocusControls extends ConsumerWidget {
  const _FocusControls({required this.view, required this.elapsedSec});

  final FocusSessionView view;

  /// The displayed elapsed seconds, used as the ember breath phase and to
  /// recognise a completed deep-focus block when the session is ended.
  final int elapsedSec;

  /// Whether ending now closes a *completed* timed block — the one genuine
  /// milestone this screen can celebrate (`UXR-MTF-003`).
  bool get _deepBlockComplete {
    final int? planned = view.plannedDurationSec;
    return view.isInterval && planned != null && elapsedSec >= planned;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final FocusController controller = ref.read(
      focusControllerProvider.notifier,
    );
    // On compact the shell already reserves the single dominant Ember element
    // for the global capture FAB (`UXR-MTF-003`); the active-focus accent is
    // therefore non-dominant there to keep at most one dominant Ember per
    // viewport. On medium+ there is no FAB, so active focus is the one dominant
    // Ember element.
    final bool isCompact =
        MediaQuery.sizeOf(context).width < ForgeBreakpoints.compact;

    final ButtonStyle fullWidthOutlined = OutlinedButton.styleFrom(
      minimumSize: const Size.fromHeight(
        ForgeSizes.minimumInteractiveDimension,
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        ForgeEmberAccent(
          purpose: ForgeEmberPurpose.activeFocus,
          dominant: !isCompact,
          builder: (BuildContext context, Color background, Color foreground) {
            final ButtonStyle emberFullWidth = FilledButton.styleFrom(
              backgroundColor: background,
              foregroundColor: foreground,
              minimumSize: const Size.fromHeight(
                ForgeSizes.minimumInteractiveDimension,
              ),
            );
            return ForgeEmberBreath(
              breathing: view.isRunning,
              phaseSeconds: elapsedSec,
              child: view.isRunning
                  ? Semantics(
                      button: true,
                      label: l10n.focusPause,
                      child: FilledButton.icon(
                        key: const ValueKey<String>('focus-pause'),
                        style: emberFullWidth,
                        onPressed: () => _run(context, controller.pause),
                        icon: const Icon(Icons.pause),
                        label: Text(l10n.focusPause),
                      ),
                    )
                  : Semantics(
                      button: true,
                      label: l10n.focusResume,
                      child: FilledButton.icon(
                        key: const ValueKey<String>('focus-resume'),
                        style: emberFullWidth,
                        onPressed: () => _run(context, controller.resume),
                        icon: const Icon(Icons.play_arrow),
                        label: Text(l10n.focusResume),
                      ),
                    ),
            );
          },
        ),
        const SizedBox(height: ForgeSpacing.sm),
        Semantics(
          button: true,
          label: l10n.focusEnd,
          child: OutlinedButton.icon(
            key: const ValueKey<String>('focus-end'),
            style: fullWidthOutlined,
            onPressed: () => _run(
              context,
              controller.end,
              // A planned block carried to its end is a genuine milestone, so
              // it — and only it — earns the one-shot moment (`UXR-MTF-003`).
              // An abandoned or open-ended session ends quietly.
              onCommitted: _deepBlockComplete
                  ? (BuildContext context) => ForgeMilestone.show(
                      context,
                      kind: ForgeMilestoneKind.deepFocusBlock,
                      value: _formatDuration(elapsedSec),
                      label: l10n.focusMilestoneDeepBlock,
                    )
                  : null,
            ),
            icon: const Icon(Icons.stop),
            label: Text(l10n.focusEnd),
          ),
        ),
        const SizedBox(height: ForgeSpacing.sm),
        // Discarding is the "this was not real work" escape hatch: it closes the
        // session as cancelled so it is never counted as a completed block. It is
        // deliberately the least prominent control here and asks for confirmation
        // first, because unlike End it throws the tracked time away.
        Semantics(
          button: true,
          label: l10n.focusDiscard,
          child: TextButton.icon(
            key: const ValueKey<String>('focus-discard'),
            style: TextButton.styleFrom(
              minimumSize: const Size.fromHeight(
                ForgeSizes.minimumInteractiveDimension,
              ),
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => _confirmDiscard(context, controller),
            icon: const Icon(Icons.delete_outline),
            label: Text(l10n.focusDiscard),
          ),
        ),
      ],
    );
  }

  /// Confirms before discarding, then runs the previously unreachable
  /// `cancel()` command (R-FOCUS-003). Cancel is the default action, so an
  /// accidental dismissal keeps the session.
  void _confirmDiscard(BuildContext context, FocusController controller) {
    final AppLocalizations l10n = context.l10n;
    unawaited(() async {
      final bool confirmed =
          await showDialog<bool>(
            context: context,
            builder: (BuildContext dialogContext) => AlertDialog(
              title: Text(l10n.focusDiscardTitle),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(l10n.focusDiscardConsequence),
                  const SizedBox(height: ForgeSpacing.sm),
                  Text(l10n.focusDiscardBackupImplication),
                ],
              ),
              actions: <Widget>[
                TextButton(
                  autofocus: true,
                  onPressed: () => Navigator.of(dialogContext).pop(false),
                  child: Text(l10n.dialogCancel),
                ),
                TextButton(
                  key: const ValueKey<String>('focus-discard-confirm'),
                  style: TextButton.styleFrom(
                    foregroundColor: Theme.of(dialogContext).colorScheme.error,
                  ),
                  onPressed: () => Navigator.of(dialogContext).pop(true),
                  child: Text(l10n.focusDiscard),
                ),
              ],
            ),
          ) ??
          false;
      if (!confirmed || !context.mounted) {
        return;
      }
      _run(context, controller.cancel, successMessage: l10n.focusDiscarded);
    }());
  }
}

/// The calm, informational time-correction explanation shown when a device
/// reboot or clock discontinuity left the elapsed time ambiguous (R-FOCUS-002,
/// `UXR-SCR-007`). It explains the ambiguity and states the safe lower-bound
/// elapsed time rather than a fabricated duration. It uses the Info semantic
/// role (never Ember, which is reserved for the active-focus accent, and never
/// the error role, since nothing failed). It can be acknowledged and dismissed.
final class _TimeCorrectionNotice extends StatefulWidget {
  const _TimeCorrectionNotice({required this.correction, super.key});

  final FocusTimeCorrection correction;

  @override
  State<_TimeCorrectionNotice> createState() => _TimeCorrectionNoticeState();
}

class _TimeCorrectionNoticeState extends State<_TimeCorrectionNotice> {
  bool _dismissed = false;

  @override
  Widget build(BuildContext context) {
    if (_dismissed) {
      return const SizedBox.shrink();
    }
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final ForgeSemanticColors semantic = theme
        .extension<ForgeSemanticColors>()!;
    final bool highContrast = MediaQuery.highContrastOf(context);
    final ForgeHighContrastOutline? outline = highContrast
        ? ForgeHighContrastOutline.of(theme.colorScheme)
        : null;
    final String floor = _formatDuration(widget.correction.floorSeconds);

    return Semantics(
      container: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: semantic.infoContainer,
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
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  ExcludeSemantics(
                    child: Icon(Icons.history, color: semantic.onInfoContainer),
                  ),
                  const SizedBox(width: ForgeSpacing.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          l10n.focusTimeCorrectionTitle,
                          style: theme.textTheme.titleSmall?.copyWith(
                            color: semantic.onInfoContainer,
                          ),
                        ),
                        const SizedBox(height: ForgeSpacing.xxs),
                        Text(
                          l10n.focusTimeCorrectionBody(floor),
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: semantic.onInfoContainer,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: ForgeSpacing.xs),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton(
                  key: const ValueKey<String>('focus-time-correction-dismiss'),
                  style: TextButton.styleFrom(
                    foregroundColor: semantic.onInfoContainer,
                    minimumSize: const Size(
                      ForgeSizes.minimumInteractiveDimension,
                      ForgeSizes.minimumInteractiveDimension,
                    ),
                  ),
                  onPressed: () => setState(() => _dismissed = true),
                  child: Text(l10n.focusTimeCorrectionDismiss),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Runs a command intent and surfaces a failure near the control (ux-design
/// Error Handling). Success is reflected by the reloaded session state.
///
/// [onCommitted] runs only after the command durably committed and while the
/// context is still mounted, so a celebration can never fire for work that did
/// not happen.
void _run(
  BuildContext context,
  Future<Result<CommittedCommandResult>> Function() action, {
  void Function(BuildContext context)? onCommitted,
  String? successMessage,
}) {
  unawaited(() async {
    final Result<CommittedCommandResult> result = await action();
    if (!context.mounted) {
      return;
    }
    if (result is Failed<CommittedCommandResult>) {
      final Failure failure = result.failure;
      // The shared failure mapper now resolves `focus.session_already_open` to
      // its own message, so no special case is needed here.
      showForgeFailure(context, failure);
      return;
    }
    if (successMessage != null) {
      showForgeMessage(context, successMessage);
    }
    onCommitted?.call(context);
  }());
}

String? _linkLabel(AppLocalizations l10n, String? wire) {
  return switch (wire) {
    'task' => l10n.focusLinkTask,
    'course' => l10n.focusLinkCourse,
    'goal' => l10n.focusLinkGoal,
    'habit' => l10n.focusLinkHabit,
    _ => null,
  };
}

String _formatDuration(int totalSec) {
  final int hours = totalSec ~/ 3600;
  final int minutes = (totalSec % 3600) ~/ 60;
  final int seconds = totalSec % 60;
  String two(int value) => value.toString().padLeft(2, '0');
  if (hours > 0) {
    return '${two(hours)}:${two(minutes)}:${two(seconds)}';
  }
  return '${two(minutes)}:${two(seconds)}';
}
