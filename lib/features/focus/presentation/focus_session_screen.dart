import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/core/ui/components/state_view.dart';
import 'package:forge/core/ui/forge_messenger.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/focus/application/focus_session_read_contract.dart';
import 'package:forge/features/focus/presentation/focus_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// A read-only detail surface for one focus session (R-FOCUS-002, R-FOCUS-003).
///
/// It re-projects the durable session facts — visible status, mode, accumulated
/// work time, optional planned length and linked entity, and the projected
/// work/pause intervals — from the local generation, so the detail is available
/// offline (R-GEN-001). Status is conveyed by both an icon and a text label,
/// never colour alone (NFR-A11Y-003). It offers no duration corrections.
///
/// Elapsed time is **derived** from the session's durable anchors
/// ([FocusSessionDetail.elapsedSecAt]) and advances once per second while the
/// session is running (R-FOCUS-002). It previously rendered
/// `accumulatedDurationSec` alone, which stays zero until the first pause — so
/// this screen, the one Today navigates to, showed "Running" beside a frozen
/// `00:00`. Nothing here is persisted: the durable anchors are untouched.
///
/// A session that is still open can also be stopped from here, so opening the
/// detail is not a dead end.
final class FocusSessionScreen extends ConsumerWidget {
  const FocusSessionScreen({required this.sessionId, super.key});

  final String sessionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final AsyncValue<FocusSessionDetail?> detail = ref.watch(
      focusSessionDetailProvider(sessionId),
    );

    return detail.when(
      loading: () => StateView(
        state: StateViewState(
          kind: StateViewKind.loading,
          title: l10n.focusSessionTitle,
          explanation: l10n.focusElapsedLabel,
        ),
        intents: const _InertStateIntents(),
      ),
      error: (Object error, StackTrace _) => StateView(
        state: StateViewState(
          kind: StateViewKind.error,
          title: l10n.errorTitle,
          explanation: l10n.errorUnexpected,
        ),
        intents: const _InertStateIntents(),
      ),
      data: (FocusSessionDetail? data) {
        if (data == null) {
          return StateView(
            state: StateViewState(
              kind: StateViewKind.empty,
              title: l10n.focusSessionTitle,
              explanation: l10n.focusSessionNotFound,
            ),
            intents: const _InertStateIntents(),
          );
        }
        return _Detail(detail: data);
      },
    );
  }
}

/// A no-op [StateViewIntents] for the read-only detail's no-content states.
final class _InertStateIntents implements StateViewIntents {
  const _InertStateIntents();

  @override
  void primaryActionInvoked() {}

  @override
  void secondaryActionInvoked() {}
}

final class _Detail extends ConsumerWidget {
  const _Detail({required this.detail});

  final FocusSessionDetail detail;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final String statusLabel = _statusLabel(l10n, detail.statusWire);
    // A running session advances once per second from its durable wall anchor;
    // any other status is a settled value that needs no ticker (R-FOCUS-002).
    if (detail.isRunning) {
      ref.watch<AsyncValue<int>>(focusTickerProvider);
    }
    final String elapsed = _formatDuration(
      detail.elapsedSecAt(
        ref.read(focusClockProvider).utcNow().microsecondsSinceEpoch,
      ),
    );
    final String? link = _linkLabel(l10n, detail.linkLabel);

    return FocusTraversalGroup(
      child: ListView(
        restorationId: 'content-focus-session-${detail.sessionId}',
        padding: const EdgeInsets.all(ForgeSpacing.lg),
        children: <Widget>[
          ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: ForgeSizes.readableContentMaxWidth,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Semantics(
                  header: true,
                  child: Text(
                    l10n.focusSessionTitle,
                    style: theme.textTheme.headlineSmall,
                  ),
                ),
                const SizedBox(height: ForgeSpacing.sm),
                // Status carried by an icon plus a text label (NFR-A11Y-003).
                Row(
                  children: <Widget>[
                    Icon(_statusIcon(detail.statusWire), size: 20),
                    const SizedBox(width: ForgeSpacing.xs),
                    Text(statusLabel, style: theme.textTheme.titleMedium),
                  ],
                ),
                const SizedBox(height: ForgeSpacing.xxs),
                Text(
                  _modeLabel(l10n, detail),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                if (link != null) ...<Widget>[
                  const SizedBox(height: ForgeSpacing.xxs),
                  Text(
                    l10n.focusLinkedTo(link),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
                const SizedBox(height: ForgeSpacing.md),
                Semantics(
                  label: '${l10n.focusElapsedLabel}: $elapsed',
                  child: Card(
                    margin: EdgeInsets.zero,
                    child: Padding(
                      padding: const EdgeInsets.all(ForgeSpacing.md),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            l10n.focusElapsedLabel,
                            style: theme.textTheme.labelLarge,
                          ),
                          const SizedBox(height: ForgeSpacing.xxs),
                          ExcludeSemantics(
                            child: Text(
                              elapsed,
                              style: theme.textTheme.headlineMedium?.copyWith(
                                fontFeatures: const <FontFeature>[
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: ForgeSpacing.xs),
                Text(
                  l10n.focusStartedOn(_formatDateTime(detail.startedAtUtc)),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                // An open session can be stopped from the surface Today links
                // to. Without this, a user who opened the detail had no way back
                // out of a running timer except finding the Focus route.
                if (detail.isRunning || detail.isPaused) ...<Widget>[
                  const SizedBox(height: ForgeSpacing.md),
                  Semantics(
                    button: true,
                    label: l10n.focusEnd,
                    child: OutlinedButton.icon(
                      key: const ValueKey<String>('focus-session-end'),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(
                          ForgeSizes.minimumInteractiveDimension,
                        ),
                      ),
                      onPressed: () => _endSession(context, ref),
                      icon: const Icon(Icons.stop),
                      label: Text(l10n.focusEnd),
                    ),
                  ),
                ],
                const SizedBox(height: ForgeSpacing.lg),
                Semantics(
                  header: true,
                  child: Text(
                    l10n.focusIntervalsLabel,
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                const SizedBox(height: ForgeSpacing.xs),
                if (detail.intervals.isEmpty)
                  Text(
                    l10n.focusNoIntervals,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  )
                else
                  for (int i = 0; i < detail.intervals.length; i++)
                    _IntervalTile(
                      key: ValueKey<String>('focus-interval-$i'),
                      interval: detail.intervals[i],
                    ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Ends the open session and refreshes this detail so the surface immediately
  /// reflects the new terminal state (R-HOME-005).
  void _endSession(BuildContext context, WidgetRef ref) {
    unawaited(() async {
      final Result<CommittedCommandResult> result = await ref
          .read(focusControllerProvider.notifier)
          .end();
      if (!context.mounted) {
        return;
      }
      if (result is Failed<CommittedCommandResult>) {
        showForgeFailure(context, result.failure);
        return;
      }
      ref.invalidate(focusSessionDetailProvider(detail.sessionId));
      showForgeMessage(context, context.l10n.focusEnded);
    }());
  }

  String _modeLabel(AppLocalizations l10n, FocusSessionDetail detail) {
    if (detail.isInterval) {
      final int? planned = detail.plannedDurationSec;
      if (planned != null) {
        return '${l10n.focusModeInterval} · '
            '${l10n.focusPlannedOf(_formatDuration(planned))}';
      }
      return l10n.focusModeInterval;
    }
    return l10n.focusModeCountUp;
  }
}

final class _IntervalTile extends StatelessWidget {
  const _IntervalTile({required this.interval, super.key});

  final FocusIntervalView interval;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final String kind = interval.kindWire == 'pause'
        ? l10n.focusIntervalPause
        : l10n.focusIntervalWork;
    final String duration = _formatDuration(interval.durationSec);
    final IconData icon = interval.kindWire == 'pause'
        ? Icons.pause_circle_outline
        : Icons.timelapse;
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: ForgeSizes.minimumInteractiveDimension,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: ForgeSpacing.xxs),
        child: Row(
          children: <Widget>[
            Icon(icon, size: 20),
            const SizedBox(width: ForgeSpacing.xs),
            Expanded(child: Text(l10n.focusIntervalLine(kind, duration))),
          ],
        ),
      ),
    );
  }
}

String _statusLabel(AppLocalizations l10n, String statusWire) {
  return switch (statusWire) {
    'running' => l10n.focusStatusRunning,
    'paused' => l10n.focusStatusPaused,
    'completed' => l10n.focusStatusCompleted,
    'cancelled' => l10n.focusStatusCancelled,
    _ => statusWire,
  };
}

IconData _statusIcon(String statusWire) {
  return switch (statusWire) {
    'running' => Icons.timelapse,
    'paused' => Icons.pause_circle_outline,
    'completed' => Icons.check_circle_outline,
    'cancelled' => Icons.cancel_outlined,
    _ => Icons.help_outline,
  };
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

String _formatDateTime(int utcMicros) {
  final DateTime dt = DateTime.fromMicrosecondsSinceEpoch(
    utcMicros,
    isUtc: true,
  );
  String two(int value) => value.toString().padLeft(2, '0');
  return '${dt.year}-${two(dt.month)}-${two(dt.day)} '
      '${two(dt.hour)}:${two(dt.minute)}';
}
