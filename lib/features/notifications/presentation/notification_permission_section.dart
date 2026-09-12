/// Connects the permission banner to the controller (R-NOTIFY-002).
///
/// Kept separate from [NotificationPermissionBanner] so the banner stays a pure
/// function of its state and can be tested at every permission state without a
/// provider scope. This half owns the side effects: requesting, opening settings,
/// and re-reading afterwards.
///
/// ## Re-reading after settings is the point
///
/// Sending a user to system settings is only useful if the app notices what they
/// did there. On return the view is re-read, so the banner disappears when they
/// granted and says so plainly when they did not — instead of persisting with no
/// explanation, which reads as the button having failed.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/notifications/application/notification_permission.dart';
import 'package:forge/features/notifications/presentation/notification_permission_banner.dart';
import 'package:forge/features/notifications/presentation/reminder_providers.dart';

final class NotificationPermissionSection extends ConsumerStatefulWidget {
  const NotificationPermissionSection({super.key});

  @override
  ConsumerState<NotificationPermissionSection> createState() =>
      _NotificationPermissionSectionState();
}

class _NotificationPermissionSectionState
    extends ConsumerState<NotificationPermissionSection>
    with WidgetsBindingObserver {
  bool _busy = false;
  String? _message;

  /// True once the user has been sent to system settings, so the next resume can
  /// report the outcome rather than silently re-rendering the same banner.
  bool _awaitingSettingsReturn = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Permission can only change outside the app, so resume is the only moment
    // worth re-reading. Without this the banner would keep telling a user who has
    // just allowed notifications that they are blocked.
    if (state == AppLifecycleState.resumed) {
      ref.invalidate(notificationPermissionViewProvider);
      if (_awaitingSettingsReturn) {
        _awaitingSettingsReturn = false;
        unawaited(_reportSettingsOutcome());
      }
    }
  }

  Future<void> _reportSettingsOutcome() async {
    final NotificationPermissionController? controller = ref.read(
      notificationPermissionControllerProvider,
    );
    if (controller == null) {
      return;
    }
    final NotificationPermissionView view = await controller.read();
    if (!mounted) {
      return;
    }
    setState(() {
      // Silence on success: the banner vanishing is its own confirmation, and a
      // lingering "granted" message would be noise.
      _message = view.blocking ? context.l10n.permissionStillBlocked : null;
    });
  }

  Future<void> _request() async {
    final NotificationPermissionController? controller = ref.read(
      notificationPermissionControllerProvider,
    );
    if (controller == null || _busy) {
      return;
    }
    setState(() {
      _busy = true;
      _message = null;
    });
    final NotificationPermissionView view = await controller.request();
    if (!mounted) {
      return;
    }
    setState(() {
      _busy = false;
      _message = view.blocking
          ? null
          : context.l10n.permissionGrantedConfirmation;
    });
    ref.invalidate(notificationPermissionViewProvider);
  }

  Future<void> _openSettings() async {
    final NotificationPermissionController? controller = ref.read(
      notificationPermissionControllerProvider,
    );
    if (controller == null || _busy) {
      return;
    }
    setState(() {
      _busy = true;
      _message = null;
    });
    final bool opened = await controller.openSettings();
    if (!mounted) {
      return;
    }
    setState(() {
      _busy = false;
      // Only wait for a return if a screen actually opened; otherwise fall back
      // to the written instruction rather than promising an outcome.
      _awaitingSettingsReturn = opened;
      _message = opened ? null : context.l10n.permissionBlockedManualHint;
    });
  }

  @override
  Widget build(BuildContext context) {
    final AsyncValue<NotificationPermissionView?> view = ref.watch(
      notificationPermissionViewProvider,
    );
    // While loading, and when reminders are not composed at all, render nothing:
    // a placeholder about permissions would be noise on a screen that may turn
    // out to have no problem to report.
    final NotificationPermissionView? resolved = view.value;
    if (resolved == null) {
      return const SizedBox.shrink();
    }
    return NotificationPermissionBanner(
      view: resolved,
      busy: _busy,
      message: _message,
      onRequest: _request,
      onOpenSettings: _openSettings,
    );
  }
}
