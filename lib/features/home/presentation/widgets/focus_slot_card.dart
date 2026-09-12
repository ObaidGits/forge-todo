import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/core/ui/forge_messenger.dart';
import 'package:forge/core/ui/forge_surfaces.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/focus/application/focus_commands.dart';
import 'package:forge/features/home/application/home_content.dart';
import 'package:forge/features/home/presentation/home_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// The Today focus slot rendered by Home (R-HOME-001, R-HOME-003, R-FOCUS-001).
///
/// When a session is open it shows the running/paused state with a **live**
/// elapsed time and can stop the session in place; when none is open it offers
/// to start a count-up session without leaving Today (R-HOME-003). Home owns
/// this widget and drives it through the focus *application* command contract
/// only (design.md §4/§16).
///
/// The elapsed value is derived every second from the slot's durable anchors via
/// [FocusSlot.elapsedSecAt] (R-FOCUS-002). It previously rendered
/// `accumulatedDurationSec` directly, which is zero until the first pause — so a
/// freshly started session sat at `00:00` while the card said "Running".
final class FocusSlotCard extends ConsumerWidget {
  const FocusSlotCard({required this.focus, super.key});

  /// The active focus session, or null when none is open.
  final FocusSlot? focus;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final FocusSlot? active = focus;
    if (active != null) {
      // Subscribe to the cosmetic ticker so the elapsed time advances each
      // second while running. Nothing is persisted and no read is re-issued:
      // the value is re-derived from the anchor this slot already carries
      // (R-FOCUS-002). A paused session needs no ticker, so none is watched.
      if (active.isRunning) {
        ref.watch<AsyncValue<int>>(focusSlotTickerProvider);
      }
      final int elapsedSec = active.elapsedSecAt(
        ref.read(homeClockProvider).utcNow().microsecondsSinceEpoch,
      );
      final String statusLabel = active.isRunning
          ? l10n.homeFocusRunning
          : l10n.homeFocusPaused;
      return ForgeMetalCardBody(
        child: ListTile(
          key: const ValueKey<String>('focus-active-tile'),
          leading: Icon(
            active.isRunning ? Icons.timelapse : Icons.pause_circle_outline,
          ),
          title: Text(statusLabel),
          // The ticking value carries a stable semantic label and the raw text is
          // excluded, mirroring the Focus screen's timer: the elapsed time stays
          // explorable on demand but is NOT a live region, so a screen reader is
          // never told a new number every second (`UXR-A11Y-005`). Tabular
          // figures keep the digits from reflowing as they change.
          subtitle: Semantics(
            label: l10n.focusElapsedSemantics(
              _elapsedLabel(active, elapsedSec),
              statusLabel,
            ),
            child: ExcludeSemantics(
              child: Text(
                _elapsedLabel(active, elapsedSec),
                style: const TextStyle(
                  fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              // Stopping is reachable from the surface that started the session
              // (R-HOME-003). "End" keeps the recorded work; discarding a
              // session is a separate, deliberate action on the Focus screen.
              IconButton(
                key: const ValueKey<String>('focus-stop-button'),
                icon: const Icon(Icons.stop_circle_outlined),
                tooltip: l10n.homeFocusStop,
                constraints: const BoxConstraints(
                  minWidth: ForgeSizes.minimumInteractiveDimension,
                  minHeight: ForgeSizes.minimumInteractiveDimension,
                ),
                onPressed: () => _stop(context, ref, active.sessionId),
              ),
              const Icon(Icons.chevron_right),
            ],
          ),
          onTap: () => context.push('/focus/${active.sessionId}'),
        ),
      );
    }

    final LifeAreaId? area = ref.watch(quickCaptureAreaProvider);
    return ForgeMetalCardBody(
      child: ListTile(
        key: const ValueKey<String>('focus-start-tile'),
        leading: const Icon(Icons.play_circle_outline),
        title: Text(l10n.homeFocusStart),
        trailing: FilledButton(
          onPressed: area == null ? null : () => _start(context, ref, area),
          child: Text(l10n.homeFocusStart),
        ),
      ),
    );
  }

  /// Starts a session and *reports the outcome*. The result used to be discarded
  /// entirely, so a rejected start (most often the one-open constraint) was
  /// completely silent on Today.
  void _start(BuildContext context, WidgetRef ref, LifeAreaId area) {
    unawaited(() async {
      final Result<CommittedCommandResult> result = await ref
          .read(homeControllerProvider.notifier)
          .startFocus(lifeAreaId: area);
      if (!context.mounted || result is! Failed<CommittedCommandResult>) {
        return;
      }
      final Failure failure = result.failure;
      if (failure.code == focusSessionAlreadyOpenCode) {
        // Specific and actionable: a session is already running, and here is the
        // way to it. The generic "conflicting changes that need review" copy is
        // wrong for a purely local uniqueness guard and points nowhere.
        showForgeFailure(
          context,
          failure,
          message: context.l10n.focusAlreadyRunning,
          actionLabel: context.l10n.focusViewRunningSession,
          onAction: () => context.push('/focus'),
        );
        return;
      }
      showForgeFailure(context, failure);
    }());
  }

  void _stop(BuildContext context, WidgetRef ref, String sessionId) {
    unawaited(() async {
      final Result<CommittedCommandResult> result = await ref
          .read(homeControllerProvider.notifier)
          .endFocus(sessionId: sessionId);
      if (!context.mounted) {
        return;
      }
      if (result is Failed<CommittedCommandResult>) {
        showForgeFailure(context, result.failure);
        return;
      }
      showForgeMessage(context, context.l10n.homeFocusStopped);
    }());
  }

  String _elapsedLabel(FocusSlot slot, int elapsedSec) {
    final int minutes = elapsedSec ~/ 60;
    final int seconds = elapsedSec % 60;
    final String mmss =
        '${minutes.toString().padLeft(2, '0')}:'
        '${seconds.toString().padLeft(2, '0')}';
    if (slot.linkLabel != null) {
      return '$mmss · ${slot.linkLabel}';
    }
    return mmss;
  }
}
