import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/focus/presentation/focus_providers.dart';
import 'package:forge/features/goals/domain/goal.dart';
import 'package:forge/features/goals/presentation/goal_labels.dart';
import 'package:forge/features/goals/presentation/goal_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// The Post-V1 desktop companion tabs (Roadmap Progress and Focus Timer,
/// R-WIDGET-005), assembled at the desktop composition root.
///
/// These surfaces read another feature's presentation providers (goals, focus)
/// directly, which is only sanctioned from the composition layer. The compact
/// `DesktopWidgetView` therefore never imports goals/focus presentation itself;
/// the app injects these widgets into its Roadmap/Focus slots (design.md
/// §4/§17). They read through existing providers in the one shared engine and
/// never open the encrypted database (R-WIDGET-002).

/// The Roadmap Progress tab: the active goals with their transparent
/// derived-or-manual progress (R-GOAL-004). Reuses the goals list + detail
/// providers directly (same engine); no path opens the encrypted database
/// (R-WIDGET-002).
final class DesktopRoadmapTab extends ConsumerWidget {
  const DesktopRoadmapTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    if (!ref.watch(goalsConfiguredProvider)) {
      return _EmptyHint(text: l10n.desktopWidgetRoadmapUnavailable);
    }
    final AsyncValue<List<Goal>> goals = ref.watch(goalListProvider);
    return goals.when(
      loading: () => const Center(child: CircularProgressIndicator.adaptive()),
      error: (Object e, StackTrace _) =>
          _EmptyHint(text: l10n.desktopWidgetRoadmapUnavailable),
      data: (List<Goal> all) {
        if (all.isEmpty) {
          return _EmptyHint(text: l10n.desktopWidgetRoadmapEmpty);
        }
        return ListView(
          padding: const EdgeInsets.symmetric(vertical: ForgeSpacing.xxs),
          children: <Widget>[
            for (final Goal goal in all)
              _GoalProgressRow(goalId: goal.id.value),
          ],
        );
      },
    );
  }
}

/// One goal's progress line. Watches the goal detail projection (which exposes
/// the transparent manual-or-derived progress surface, R-GOAL-004) and renders
/// a non-color-only bar plus a percentage / "not started" label.
class _GoalProgressRow extends ConsumerWidget {
  const _GoalProgressRow({required this.goalId});

  final String goalId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final AsyncValue<GoalDetailView?> detail = ref.watch(
      goalDetailProvider(goalId),
    );
    return detail.maybeWhen(
      data: (GoalDetailView? view) {
        if (view == null) {
          return const SizedBox.shrink();
        }
        final String progressLabel = GoalLabels.progressValue(
          l10n,
          view.progress,
        );
        return Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: ForgeSpacing.sm,
            vertical: ForgeSpacing.xxs,
          ),
          child: Semantics(
            label: l10n.desktopWidgetGoalProgressSemantics(
              view.goal.title,
              progressLabel,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        view.goal.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium,
                      ),
                    ),
                    const SizedBox(width: ForgeSpacing.xs),
                    ExcludeSemantics(
                      child: Text(
                        progressLabel,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: ForgeSpacing.xxs),
                ExcludeSemantics(
                  child: LinearProgressIndicator(
                    value: view.progress.value ?? 0,
                    minHeight: 6,
                  ),
                ),
              ],
            ),
          ),
        );
      },
      orElse: () => const SizedBox.shrink(),
    );
  }
}

/// The Focus Timer tab: the single open focus session with a live cosmetic
/// elapsed time and Pause/Resume/End, or a start affordance when idle
/// (R-FOCUS-001..004). Reuses the focus providers directly; the displayed time
/// is a cosmetic projection and nothing here is persisted (R-FOCUS-002).
final class DesktopFocusTab extends ConsumerWidget {
  const DesktopFocusTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    if (!ref.watch(focusConfiguredProvider)) {
      return _EmptyHint(text: l10n.desktopWidgetFocusUnavailable);
    }
    final AsyncValue<FocusSessionView?> session = ref.watch(
      focusControllerProvider,
    );
    return session.when(
      loading: () => const Center(child: CircularProgressIndicator.adaptive()),
      error: (Object e, StackTrace _) =>
          _EmptyHint(text: l10n.desktopWidgetFocusUnavailable),
      data: (FocusSessionView? view) =>
          view == null ? const _FocusStart() : _FocusActive(view: view),
    );
  }
}

/// The idle state: a calm hint plus a count-up start. Start is disabled when no
/// default Life Area is available, so it degrades honestly.
class _FocusStart extends ConsumerWidget {
  const _FocusStart();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final bool canStart = ref.watch(focusDefaultAreaProvider) != null;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(ForgeSpacing.md),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            _EmptyHint(text: l10n.desktopWidgetFocusStartHint),
            const SizedBox(height: ForgeSpacing.sm),
            FilledButton.icon(
              onPressed: canStart
                  ? () => unawaited(
                      ref.read(focusControllerProvider.notifier).startCountUp(),
                    )
                  : null,
              icon: const Icon(Icons.play_arrow),
              label: Text(l10n.focusStartCountUp),
            ),
          ],
        ),
      ),
    );
  }
}

/// The active-session state: a live cosmetic elapsed time (R-FOCUS-002) plus
/// Pause/Resume and End. Status is conveyed by both an icon and a text label,
/// never by color alone (NFR-A11Y-003).
class _FocusActive extends ConsumerWidget {
  const _FocusActive({required this.view});

  final FocusSessionView view;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final FocusController controller = ref.read(
      focusControllerProvider.notifier,
    );

    // Cosmetic one-second tick; the durable state is untouched (R-FOCUS-002).
    ref.watch<AsyncValue<int>>(focusTickerProvider);
    final int elapsedSec = view.displayedElapsedSec(
      ref.read(focusClockProvider).utcNow(),
    );
    final String elapsed = _formatDuration(elapsedSec);
    final String statusLabel = view.isRunning
        ? l10n.focusStatusRunning
        : l10n.focusStatusPaused;

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(ForgeSpacing.md),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Icon(
                  view.isRunning ? Icons.timelapse : Icons.pause_circle_outline,
                  size: 18,
                ),
                const SizedBox(width: ForgeSpacing.xs),
                Text(statusLabel, style: theme.textTheme.labelLarge),
              ],
            ),
            const SizedBox(height: ForgeSpacing.xs),
            // The elapsed value ticks every second; it is NOT a live region so
            // routine timer ticks never announce (`UXR-A11Y-005`,
            // `UXR-FBK-001`). Only the running/paused transition announces, via
            // the dedicated live region below whose label omits the elapsed
            // value and therefore changes solely on those transitions.
            Semantics(
              label: l10n.focusElapsedSemantics(elapsed, statusLabel),
              child: ExcludeSemantics(
                child: Text(
                  elapsed,
                  style: theme.textTheme.headlineMedium?.copyWith(
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                  ),
                ),
              ),
            ),
            Semantics(
              liveRegion: true,
              label: statusLabel,
              child: const SizedBox.shrink(),
            ),
            const SizedBox(height: ForgeSpacing.sm),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                if (view.isRunning)
                  OutlinedButton.icon(
                    onPressed: () => unawaited(controller.pause()),
                    icon: const Icon(Icons.pause),
                    label: Text(l10n.focusPause),
                  )
                else
                  FilledButton.icon(
                    onPressed: () => unawaited(controller.resume()),
                    icon: const Icon(Icons.play_arrow),
                    label: Text(l10n.focusResume),
                  ),
                const SizedBox(width: ForgeSpacing.sm),
                OutlinedButton.icon(
                  onPressed: () => unawaited(controller.end()),
                  icon: const Icon(Icons.stop),
                  label: Text(l10n.focusEnd),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Formats whole seconds as `mm:ss` (or `hh:mm:ss` past an hour) for the
/// compact timer.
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

class _EmptyHint extends StatelessWidget {
  const _EmptyHint({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(ForgeSpacing.md),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}
