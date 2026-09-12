/// The actionable notification-permission banner (R-NOTIFY-002).
///
/// ## What was wrong before
///
/// A blocked permission produced one line of red text under a reminder row and
/// nothing else — no button, no route to system settings, no explanation of what
/// to do. Since Android stops presenting the permission dialog after repeated
/// denial, a user who declined once had a permanently dead feature and no way to
/// discover why.
///
/// ## The rule this widget follows
///
/// It renders whatever action it is handed and never decides one itself. The
/// decision lives in `resolveNotificationPermission`, so "can the OS still prompt,
/// or must the user go to settings?" is answered in one place with tests, rather
/// than re-derived by each surface — which is how an inert "Allow" button appears.
///
/// A granted state renders **nothing at all**: an empty box, not a green success
/// banner. Reminders working is the expected case and does not deserve permanent
/// screen real estate.
library;

import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/notifications/application/notification_permission.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

final class NotificationPermissionBanner extends StatelessWidget {
  const NotificationPermissionBanner({
    required this.view,
    required this.onRequest,
    required this.onOpenSettings,
    this.busy = false,
    this.message,
    super.key,
  });

  final NotificationPermissionView view;

  /// Triggers the OS prompt. Only invoked when the resolved action is `request`.
  final Future<void> Function() onRequest;

  /// Opens system notification settings. Only invoked when the resolved action is
  /// `openSettings`.
  final Future<void> Function() onOpenSettings;

  /// Disables the action while a request or navigation is in flight, so the OS
  /// prompt cannot be triggered twice.
  final bool busy;

  /// A transient outcome to show under the banner, e.g. that the user returned
  /// from settings without granting.
  final String? message;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);

    // Two independent reasons a reminder may not arrive. They are rendered
    // separately because they need different actions: one is fixable by the user,
    // the other is a property of the platform.
    final bool showBlocked = view.blocking;
    final bool showRunningNote = view.requiresAppRunning;
    if (!showBlocked && !showRunningNote) {
      return const SizedBox.shrink();
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: ForgeSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (showBlocked)
            Container(
              key: const Key('notification-permission-blocked'),
              padding: const EdgeInsets.all(ForgeSpacing.md),
              decoration: BoxDecoration(
                color: theme.colorScheme.errorContainer,
                borderRadius: BorderRadius.circular(ForgeRadii.card),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Icon(
                        Icons.notifications_off_outlined,
                        color: theme.colorScheme.onErrorContainer,
                        size: 20,
                      ),
                      const SizedBox(width: ForgeSpacing.xs),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              l10n.permissionNotificationsBlockedTitle,
                              style: theme.textTheme.titleSmall?.copyWith(
                                color: theme.colorScheme.onErrorContainer,
                              ),
                            ),
                            const SizedBox(height: ForgeSpacing.xxs),
                            Text(
                              l10n.permissionNotificationsBlockedBody,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: theme.colorScheme.onErrorContainer,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: ForgeSpacing.sm),
                  _action(context, l10n, theme),
                  if (message != null) ...<Widget>[
                    const SizedBox(height: ForgeSpacing.xs),
                    Text(
                      message!,
                      key: const Key('notification-permission-message'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onErrorContainer,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          if (showRunningNote)
            Padding(
              padding: showBlocked
                  ? const EdgeInsets.only(top: ForgeSpacing.xs)
                  : EdgeInsets.zero,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Icon(
                    Icons.info_outline,
                    size: 18,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: ForgeSpacing.xs),
                  Expanded(
                    child: Text(
                      l10n.permissionRemindersNeedAppOpen,
                      key: const Key('notification-permission-app-open-note'),
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _action(
    BuildContext context,
    AppLocalizations l10n,
    ThemeData theme,
  ) => switch (view.action) {
    // Rendered, never decided here. The absence of a `request` branch for
    // permanently-denied is the whole point: that button could not work.
    PermissionAction.request => Align(
      alignment: Alignment.centerLeft,
      child: FilledButton(
        key: const Key('notification-permission-allow'),
        onPressed: busy ? null : () => onRequest(),
        child: Text(
          busy ? l10n.permissionRequestingLabel : l10n.permissionAllow,
        ),
      ),
    ),
    PermissionAction.openSettings => Align(
      alignment: Alignment.centerLeft,
      child: FilledButton.icon(
        key: const Key('notification-permission-open-settings'),
        onPressed: busy ? null : () => onOpenSettings(),
        icon: const Icon(Icons.settings_outlined, size: 18),
        label: Text(l10n.permissionOpenSettings),
      ),
    ),
    // No button at all: written instructions, because this platform has no screen
    // to send the user to and a button would be theatre.
    PermissionAction.instructOnly => Text(
      l10n.permissionBlockedManualHint,
      key: const Key('notification-permission-manual-hint'),
      style: theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.onErrorContainer,
      ),
    ),
    PermissionAction.none => const SizedBox.shrink(),
  };
}
