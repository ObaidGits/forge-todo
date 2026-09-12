/// The single transient-message path for the whole app (`UXR-FBK-001`,
/// `UXR-A11Y-005`, R-GEN-003).
///
/// Before this existed, every surface called `ScaffoldMessenger.showSnackBar`
/// directly. None of those call sites set a `duration`, so a failure the user
/// had to read was given the same four seconds as a throwaway confirmation, and
/// only a handful offered any way to act. There was also no `snackBarTheme`, so
/// dismissal was the framework default (`DismissDirection.down`) — which on a
/// compact viewport fights the bottom navigation bar and the capture FAB.
///
/// Messages come in three tiers, and the tier — not the call site — decides how
/// long the message lives:
///
///  * [ForgeMessageTier.transient] — a confirmation the user need not act on.
///  * [ForgeMessageTier.reversible] — a completed action offering Undo. It stays
///    long enough to actually be undone.
///  * [ForgeMessageTier.blocking] — something failed, or must be read. It gets the
///    longest window.
///
/// ## Every message appears at the TOP, and every message can be closed
///
/// Two things were wrong with the previous behaviour, and both were reported as
/// "the alerts are not user friendly":
///
///  * **They appeared at the bottom.** A `SnackBar` always animates in from the
///    bottom of its `Scaffold`, where on a phone it lands on top of the navigation
///    bar and under the user's thumbs.
///  * **Dismissal was inconsistent.** Only the blocking tier drew a close icon,
///    so a confirmation or an Undo offer could be removed only by swiping — an
///    undiscoverable gesture — or by waiting. Meanwhile the blocking tier's
///    "does not auto-dismiss" was implemented as a one-DAY duration, so a failure
///    notice effectively never left on its own.
///
/// So messages are now [MaterialBanner]s, which Material places at the top of the
/// scaffold below the app bar, and **every tier carries a close button and a
/// finite lifetime**. A must-read message gets a long window, not an unbounded
/// one: the user always has both a way out and the certainty it will eventually
/// clear itself.
///
/// Every tier keeps at most one message on screen: the queue is cleared before
/// each show, so two surfaces observing the same state transition cannot stack
/// duplicates on the shared messenger.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/core/ui/forge_error.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';

/// How long a transient confirmation stays visible.
///
/// Matches Flutter's own default so existing confirmations keep their familiar
/// cadence; it is named here so the value is stated once instead of being
/// inherited by accident at 38 call sites.
const Duration kForgeTransientMessage = Duration(seconds: 4);

/// How long a message offering Undo stays visible.
///
/// Deliberately longer than [kForgeTransientMessage]: an offer to reverse an
/// action is worthless if it expires before the user has read it. Mirrors the
/// eight-second active-visibility window the capture Undo notice already uses,
/// so the two undo affordances behave the same way.
const Duration kForgeReversibleMessage = Duration(seconds: 8);

/// How long a must-read message stays visible.
///
/// Long enough to read a failure and act on it, but finite: the previous
/// implementation used one day, which is indistinguishable from never leaving and
/// is what made a failure notice feel stuck to the screen.
const Duration kForgeBlockingMessage = Duration(seconds: 12);

/// The behavioural class of a transient message. See the library docs.
enum ForgeMessageTier {
  /// A confirmation. Auto-dismisses.
  transient,

  /// A completed, reversible action. Auto-dismisses after a longer window and
  /// carries the caller's Undo action.
  reversible,

  /// A failure or a must-read notice. Never auto-dismisses; always closable.
  blocking;

  /// The visible lifetime for this tier. Blocking messages are given a
  /// deliberately long window rather than a literally infinite one so a message
  /// can never be orphaned on screen if its host is torn down mid-flight; the
  /// close affordance is the intended way out.
  Duration get visibility => switch (this) {
    ForgeMessageTier.transient => kForgeTransientMessage,
    ForgeMessageTier.reversible => kForgeReversibleMessage,
    ForgeMessageTier.blocking => kForgeBlockingMessage,
  };

  /// The icon that leads the banner, so severity is not carried by colour alone
  /// (`UXR-A11Y-005`).
  IconData get icon => switch (this) {
    ForgeMessageTier.transient => Icons.check_circle_outline,
    ForgeMessageTier.reversible => Icons.undo,
    ForgeMessageTier.blocking => Icons.error_outline,
  };
}

/// Shows [message] at the top of the nearest [ScaffoldMessenger] under the policy
/// for [tier].
///
/// [actionLabel] and [onAction] must be supplied together; they render as the
/// message's action (typically Undo for [ForgeMessageTier.reversible], or a
/// recovery route for [ForgeMessageTier.blocking]).
///
/// Safe to call from an async continuation: it no-ops when [context] is no longer
/// mounted.
void showForgeMessage(
  BuildContext context,
  String message, {
  ForgeMessageTier tier = ForgeMessageTier.transient,
  String? actionLabel,
  VoidCallback? onAction,
}) {
  assert(
    (actionLabel == null) == (onAction == null),
    'An action needs both a label and a callback.',
  );
  if (!context.mounted) {
    return;
  }
  final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
  final ThemeData theme = Theme.of(context);
  final ColorScheme colors = theme.colorScheme;

  // Replace, never stack: two surfaces observing the same transition must not
  // queue duplicates. The outgoing banner's timer dies with its widget, so it
  // cannot dismiss the incoming one.
  messenger.clearMaterialBanners();

  final bool severe = tier == ForgeMessageTier.blocking;
  final Color background = severe
      ? colors.errorContainer
      : colors.surfaceContainerHigh;
  final Color foreground = severe ? colors.onErrorContainer : colors.onSurface;

  messenger.showMaterialBanner(
    MaterialBanner(
      backgroundColor: background,
      leadingPadding: const EdgeInsets.only(right: ForgeSpacing.sm),
      leading: Icon(tier.icon, color: foreground),
      // The countdown lives INSIDE the banner, so it is cancelled when the banner
      // is removed. A module-level timer outlived the widget tree — which left a
      // pending timer at teardown and, worse, could fire against a messenger whose
      // route had already been popped.
      content: _AutoDismiss(
        after: tier.visibility,
        onElapsed: () => _dismiss(messenger),
        child: Text(message, style: TextStyle(color: foreground)),
      ),
      actions: <Widget>[
        if (actionLabel != null)
          TextButton(
            onPressed: () {
              // Dismiss before running the action: the action may navigate, and a
              // banner left behind on the next screen would be stranded there.
              _dismiss(messenger);
              onAction!();
            },
            child: Text(actionLabel, style: TextStyle(color: foreground)),
          ),
        // Present on EVERY tier. A message the user cannot remove is the whole
        // complaint this replaces; swiping was undiscoverable and the bottom
        // placement put it under their thumbs.
        IconButton(
          key: const Key('forge-message-close'),
          tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
          icon: Icon(Icons.close, color: foreground, size: 20),
          onPressed: () => _dismiss(messenger),
        ),
      ],
    ),
  );
}

/// Removes the current message.
void _dismiss(ScaffoldMessengerState messenger) {
  // Guarded: the messenger's route may already have been popped, and clearing a
  // torn-down messenger would throw from a timer callback where nothing catches.
  try {
    messenger.clearMaterialBanners();
  } on Object {
    // Nothing to clear.
  }
}

/// Clears any message currently on screen. For tests and teardown.
void clearForgeMessages(BuildContext context) {
  if (context.mounted) {
    ScaffoldMessenger.of(context).clearMaterialBanners();
  }
}

/// Wraps banner content and dismisses it after [after].
///
/// Exists so the auto-dismiss is owned by the banner's own element: when the
/// banner goes away — by the close button, by a replacement, or because its route
/// was popped — the timer is cancelled in [dispose] rather than firing later
/// against a widget tree that no longer exists.
final class _AutoDismiss extends StatefulWidget {
  const _AutoDismiss({
    required this.after,
    required this.onElapsed,
    required this.child,
  });

  final Duration after;
  final VoidCallback onElapsed;
  final Widget child;

  @override
  State<_AutoDismiss> createState() => _AutoDismissState();
}

class _AutoDismissState extends State<_AutoDismiss> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(widget.after, () {
      if (mounted) {
        widget.onElapsed();
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _timer = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Shows a [Failure] as a [ForgeMessageTier.blocking] message.
///
/// Failures never auto-dismiss: the user has to be able to read what went wrong.
/// The copy comes from the shared [localizedFailureMessage] mapper unless the
/// caller supplies a more specific [message] — which it should whenever the
/// failure code means something more precise than its generic kind.
///
/// [actionLabel]/[onAction] attach a recovery route, so a failure can point
/// somewhere instead of being a dead end.
void showForgeFailure(
  BuildContext context,
  Failure failure, {
  String? message,
  String? actionLabel,
  VoidCallback? onAction,
}) {
  if (!context.mounted) {
    return;
  }
  showForgeMessage(
    context,
    message ?? localizedFailureMessage(context, failure),
    tier: ForgeMessageTier.blocking,
    actionLabel: actionLabel,
    onAction: onAction,
  );
}

/// Shows [message] with an Undo action under the reversible tier (R-GEN-003).
///
/// The label is the shared `Undo` string, so every reversible confirmation in
/// the app reads and behaves identically.
void showForgeUndoMessage(
  BuildContext context,
  String message, {
  required VoidCallback onUndo,
}) {
  if (!context.mounted) {
    return;
  }
  showForgeMessage(
    context,
    message,
    tier: ForgeMessageTier.reversible,
    actionLabel: context.l10n.actionUndo,
    onAction: onUndo,
  );
}
