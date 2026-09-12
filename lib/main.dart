import 'dart:async';
import 'dart:io' as io;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:forge/app/appearance/appearance_providers.dart';
import 'package:forge/app/bootstrap.dart';
import 'package:forge/app/capture/capture_undo_providers.dart';
import 'package:forge/app/composition/account_identity_seams.dart';
import 'package:forge/app/composition_root.dart';
import 'package:forge/app/desktop/autostart_controller.dart';
import 'package:forge/app/desktop/close_behavior.dart';
import 'package:forge/app/desktop/desktop_bindings.dart';
import 'package:forge/app/desktop/desktop_providers.dart';
import 'package:forge/app/desktop/desktop_settings_store.dart';
import 'package:forge/app/desktop/desktop_shell_binder.dart';
import 'package:forge/app/desktop/desktop_window_manager.dart';
import 'package:forge/app/desktop/presentation/desktop_companion_tabs.dart';
import 'package:forge/app/desktop/presentation/desktop_widget_host.dart';
import 'package:forge/app/desktop/window_state.dart';
import 'package:forge/app/developer/developer_options_providers.dart';
import 'package:forge/app/infrastructure/database/command/after_commit_dispatcher.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/app/infrastructure/database/recovery_mode.dart';
import 'package:forge/app/infrastructure/security/local_auth_biometric_authenticator.dart';
import 'package:forge/app/routing/canonical_route.dart';
import 'package:forge/app/widgets/widget_preferences_providers.dart';
import 'package:forge/config/app_config.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/security/app_lock.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/areas/application/life_area_query_service.dart';
import 'package:forge/features/areas/presentation/area_providers.dart';
import 'package:forge/features/backup/application/automatic_backup_scheduler.dart';
import 'package:forge/features/backup/infrastructure/platform_document_transfer.dart';
import 'package:forge/features/backup/presentation/backup_providers.dart';
import 'package:forge/features/fitness/presentation/fitness_providers.dart';
import 'package:forge/features/focus/application/focus_today_contract.dart';
import 'package:forge/features/focus/presentation/focus_providers.dart';
import 'package:forge/features/focus/presentation/focus_resume_binder.dart';
import 'package:forge/features/goals/domain/goal.dart';
import 'package:forge/features/goals/domain/goal_repository.dart';
import 'package:forge/features/goals/domain/roadmap.dart';
import 'package:forge/features/goals/presentation/goal_providers.dart';
import 'package:forge/features/habits/presentation/habit_providers.dart';
import 'package:forge/features/home/infrastructure/global_shortcut_capture_port.dart';
import 'package:forge/features/home/infrastructure/share_intent_capture_port.dart';
import 'package:forge/features/home/presentation/home_providers.dart';
import 'package:forge/features/home/presentation/inbound_capture_providers.dart';
import 'package:forge/features/insights/presentation/dashboard_providers.dart';
import 'package:forge/features/insights/presentation/insights_providers.dart';
import 'package:forge/features/learning/presentation/learning_providers.dart';
import 'package:forge/features/notes/application/attachments/attachment_transfer_driver.dart';
import 'package:forge/features/notes/domain/note.dart';
import 'package:forge/features/notes/domain/note_entity_link.dart';
import 'package:forge/features/notes/domain/note_repository.dart';
import 'package:forge/features/notes/infrastructure/attachment_repository.dart';
import 'package:forge/features/notes/infrastructure/repository_note_quick_capture_service.dart';
import 'package:forge/features/notes/infrastructure/repository_note_recent_read_service.dart';
import 'package:forge/features/notes/presentation/attachment_providers.dart';
import 'package:forge/features/notes/presentation/note_link_providers.dart';
import 'package:forge/features/notes/presentation/note_providers.dart';
import 'package:forge/features/notifications/domain/reminder_reconciliation.dart';
import 'package:forge/features/notifications/domain/scheduler_capability.dart';
import 'package:forge/features/notifications/presentation/reminder_providers.dart';
import 'package:forge/features/onboarding/domain/onboarding_view_state.dart';
import 'package:forge/features/onboarding/presentation/onboarding_providers.dart';
import 'package:forge/features/planner/domain/planning_reference_type.dart';
import 'package:forge/features/planner/presentation/planner_providers.dart';
import 'package:forge/features/redesign/presentation/presentation_performance_host.dart';
import 'package:forge/features/search/application/search_filter_options.dart';
import 'package:forge/features/search/domain/search_document.dart';
import 'package:forge/features/search/presentation/search_providers.dart';
import 'package:forge/features/security/presentation/app_lock_providers.dart';
import 'package:forge/features/security/presentation/pin_entry_screen.dart';
import 'package:forge/features/security/presentation/pin_providers.dart';
import 'package:forge/features/security/presentation/recovery_mode_screen.dart';
import 'package:forge/features/sync/application/sync_runtime_host.dart';
import 'package:forge/features/sync/domain/sync_trigger.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_service.dart';
import 'package:forge/features/sync/presentation/content_sealing_providers.dart';
import 'package:forge/features/sync/presentation/sync_providers.dart';
import 'package:forge/features/tasks/application/task_detail.dart';
import 'package:forge/features/tasks/application/task_query_service.dart';
import 'package:forge/features/tasks/application/task_views.dart';
import 'package:forge/features/tasks/domain/task_relation.dart';
import 'package:forge/features/tasks/presentation/task_providers.dart';
import 'package:forge/features/tasks/presentation/task_relation_picker.dart';
import 'package:forge/features/widgets/application/forge_widget_bridge.dart';
import 'package:forge/features/widgets/application/widget_bridge.dart';
import 'package:forge/features/widgets/application/widget_intent_verifier.dart';
import 'package:forge/features/widgets/application/widget_link_dispatcher.dart';
import 'package:forge/features/widgets/application/widget_preferences_store.dart';
import 'package:forge/features/widgets/application/widget_publisher.dart';
import 'package:forge/features/widgets/application/widget_snapshot_builder.dart';
import 'package:forge/features/widgets/domain/widget_intent.dart';
import 'package:forge/features/widgets/domain/widget_platform_contract.dart';
import 'package:forge/features/widgets/domain/widget_surface.dart';
import 'package:forge/features/widgets/infrastructure/focus_widget_command_handler.dart';
import 'package:forge/features/widgets/infrastructure/habit_widget_command_handler.dart';
import 'package:forge/features/widgets/infrastructure/home_widget_host_channel.dart';
import 'package:forge/features/widgets/infrastructure/in_memory_widget_snapshot_store.dart';
import 'package:forge/features/widgets/infrastructure/keyed_hash_widget_intent_signer.dart';
import 'package:forge/features/widgets/infrastructure/quick_note_widget_command_handler.dart';
import 'package:forge/features/widgets/infrastructure/task_widget_command_handler.dart';
import 'package:forge/features/widgets/presentation/widget_providers.dart';
import 'package:forge/forge_app.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:url_launcher/url_launcher.dart';

/// True on the desktop targets that run the sticky-widget + desktop
/// integration shell: Windows and Linux (supported), plus macOS as a
/// preview/unsigned, non-supported target (design.md §17). The `macos/` runner
/// added in Wave 13 makes this guard live on macOS so `_DesktopIntegration`
/// wires the window manager, tray, launch-at-startup, and shared hotkey
/// registry on a best-effort basis. Never true on Android/iOS or web.
bool get _isDesktopPlatform =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.linux ||
        defaultTargetPlatform == TargetPlatform.macOS);

/// True only on the macOS preview/unsigned target (design.md §17). Used to
/// offer the `local_auth` biometric app-lock capability (Touch ID / device
/// credential) when the machine supports it — best-effort and preview-only,
/// with no change to Windows/Linux (which keep the unavailable default). On
/// failure or cancellation the existing `AppLockController` keeps the session
/// locked; when no factor is available the biometric surface hides/disables.
bool get _isMacOSPreview =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

/// True on the desktops that cannot place a reminder with the OS and therefore
/// surface due reminders in Forge's in-app list instead (design §17,
/// R-NOTIFY-003).
///
/// Windows by deliberate scope decision (task 14.14); Linux because
/// `flutter_local_notifications_linux` implements no `zonedSchedule`, so a
/// placement throws however it is called (ADR 0004). Kept as one predicate
/// because the user-visible consequence is identical — the divergent *reason* is
/// carried on the capability's evidence id, not here.
bool get _remindersAreInAppOnly =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.linux);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Desktop-only: bring up the frameless-capable window and autostart launcher
  // before the first frame. Guarded so mobile is entirely unaffected.
  if (_isDesktopPlatform) {
    try {
      await initializeDesktopWindowManager();
      LaunchAtStartupAutostartController.setup();
    } on Object catch (error) {
      debugPrint('[forge.desktop] window init skipped: $error');
    }
  }
  final AppConfig config = AppConfig.fromEnvironment();
  runApp(ForgeBootstrap(config: config));
}

/// Applies a widget tap in a **headless** isolate, with no UI and no app launch
/// (R-WIDGET-003).
///
/// ## Why this function exists
///
/// Widget actions used to be delivered to `MainActivity` as a deep link, so the
/// only way to tick a task from the home screen was to watch Forge cold-start,
/// route somewhere, and sit there. The native side now broadcasts the signed link
/// instead, and the OS starts a Flutter engine that runs exactly this function.
/// Nothing is drawn; the process does one write and exits.
///
/// ## Trust is unchanged
///
/// The link arriving here is untrusted. It is parsed, then re-verified in full by
/// [ForgeWidgetBridge] — signature, profile binding, freshness — before any
/// command runs, exactly as it was when it arrived through the activity. A forged
/// or replayed tap resolves to nothing. Being headless removes a UI, not a check.
///
/// ## When it cannot run
///
/// The encrypted database is guarded by a file-based writer lock, so if the app
/// itself is alive and holding it, this isolate cannot open the store. That is the
/// lock doing its job, not a bug: two writers would be worse. The tap is dropped
/// and the in-flight marker cleared, so the row stops claiming to be working —
/// the user's next tap, or the app's own resume publish, puts things right.
///
/// `@pragma('vm:entry-point')` is required: nothing in Dart references this
/// function, so the AOT compiler would otherwise remove it and the callback
/// handle the native side saved would point at nothing.
@pragma('vm:entry-point')
Future<void> forgeWidgetBackgroundCallback(Uri? uri) async {
  if (uri == null || !WidgetLinkDispatcher.isWidgetLink(uri)) {
    return;
  }
  BootstrapResult? result;
  _MobileIntegration? integration;
  try {
    result = await bootstrapForge(config: AppConfig.fromEnvironment());
    if (result is! BootstrapReady) {
      return;
    }
    final BootstrapReady ready = result;
    integration = _MobileIntegration.build(ready);
    final WidgetLinkResolution resolution = WidgetLinkDispatcher(
      bridge: integration.widgetBridge,
    ).resolve(uri);
    final WidgetIntent? intent = resolution.intent;
    if (intent != null) {
      await integration.widgetBridge.execute(intent);
    }
    // Republish regardless of the outcome. A rejected or stale tap still needs
    // the widget to show what is actually true now, and the fresh snapshot is
    // what clears the in-flight marker honestly.
    await integration.widgetPublisher.publishAll(ready.profileId);
  } on Object catch (error) {
    debugPrint('[forge.widget] background action skipped: $error');
  } finally {
    await _clearWidgetPending(integration, uri);
    integration?.dispose();
    if (result is BootstrapReady) {
      await result.runtime.dispose();
    }
  }
}

/// Clears the in-flight marker for the surface [uri] named.
///
/// Runs on every path, including failure: a marker left set renders a spinner
/// forever on a row nothing is working on, which is the one state worse than no
/// feedback at all.
Future<void> _clearWidgetPending(
  _MobileIntegration? integration,
  Uri uri,
) async {
  final WidgetSurface? surface = WidgetSurface.fromWire(
    uri.queryParameters[WidgetPlatformContract.paramSurface],
  );
  if (integration == null || surface == null) {
    return;
  }
  try {
    await integration.widgetChannel.setPendingAction(surface, null);
  } on Object {
    // Best effort; the next publish overwrites the container anyway.
  }
}

/// Owns the asynchronous production bootstrap: it opens the encrypted database,
/// wires feature services, and swaps in either the wired app, the Recovery-Mode
/// surface, or a calm loading indicator (design.md §6, R-SEC-001).
final class ForgeBootstrap extends StatefulWidget {
  const ForgeBootstrap({required this.config, super.key});

  final AppConfig config;

  @override
  State<ForgeBootstrap> createState() => _ForgeBootstrapState();
}

class _ForgeBootstrapState extends State<ForgeBootstrap> {
  late Future<BootstrapResult> _bootstrap;

  @override
  void initState() {
    super.initState();
    _bootstrap = bootstrapForge(config: widget.config);
  }

  void _retry() {
    setState(() {
      _bootstrap = bootstrapForge(config: widget.config);
    });
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<BootstrapResult>(
      future: _bootstrap,
      builder: (BuildContext context, AsyncSnapshot<BootstrapResult> snapshot) {
        if (snapshot.hasError) {
          return _ShellApp(
            config: widget.config,
            child: RecoveryModeScreen(
              info: const RecoveryModeInfo(reason: RecoveryReason.openFailed),
              onRetry: _retry,
            ),
          );
        }
        final BootstrapResult? result = snapshot.data;
        if (result == null) {
          return _ShellApp(
            config: widget.config,
            child: const _BootstrapLoading(),
          );
        }
        return switch (result) {
          BootstrapReady() => _WiredApp(config: widget.config, ready: result),
          BootstrapRecovery(:final info) => _ShellApp(
            config: widget.config,
            child: RecoveryModeScreen(
              info: info,
              onRetry: _retry,
              onStartFresh: info.isLikelyStaleInstall
                  ? () async {
                      // `result` is narrowed to BootstrapRecovery by the
                      // switch pattern above; but the outer variable is typed
                      // as BootstrapResult. Rather than cast, bind locally.
                      if (result case final BootstrapRecovery recovery) {
                        await recovery.clearStaleData();
                      }
                      _retry();
                    }
                  : null,
            ),
          ),
        };
      },
    );
  }
}

/// The wired application: a ProviderScope that overrides the encrypted runtime
/// factory and every Home composition seam with the constructed feature
/// services, then hosts [ForgeApp] (design.md §6, R-HOME-001..005).
///
/// It also drives the R-NOTIFY-004 lifecycle triggers for real OS reminders:
/// it reconciles the rolling horizon once on launch and again on every app
/// resume. Reconciliation is best-effort and fire-and-forget — offline, a
/// missing notification daemon, or denied permission degrade to visible
/// diagnostics (recorded on reminder rows) and never block or crash the UI.
final class _WiredApp extends StatefulWidget {
  const _WiredApp({required this.config, required this.ready});

  final AppConfig config;
  final BootstrapReady ready;

  @override
  State<_WiredApp> createState() => _WiredAppState();
}

class _WiredAppState extends State<_WiredApp> with WidgetsBindingObserver {
  /// Mobile-only platform integration (home-screen widgets, biometric app-lock,
  /// share-intent capture). Null on desktop so those builds are unaffected.
  _MobileIntegration? _mobile;

  /// Desktop-only sticky-widget integration (frameless widget mode, tray,
  /// global hotkey, autostart). Null on mobile so those builds are unaffected.
  _DesktopIntegration? _desktop;

  bool _syncForegroundActive = true;

  /// Drives automatic backup (R-BACKUP-001, R-BACKUP-003). Lives here rather than
  /// in the composition root so that a test which bootstraps the app does not
  /// inherit a live timer — bootstrap builds the policy, production starts it.
  TimerAutomaticBackupDriver? _backupDriver;

  /// Moves attachment bytes after a sync pass. Started here for the same reason as
  /// the backup driver: bootstrap builds the policy, production starts the timer.
  AttachmentTransferDriver? _attachmentTransfers;
  VoidCallback? _attachmentSyncListener;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _startAutomaticBackup();
    _startAttachmentTransfers();
    // Compose the mobile platform adapters behind their existing ports. Guarded
    // by platform so desktop/Linux is entirely unaffected; a missing capability
    // degrades gracefully and never blocks the local-first app.
    if (_isMobilePlatform) {
      _mobile = _MobileIntegration.build(widget.ready);
      _mobile?.onLaunch();
    }
    // Compose the desktop sticky-widget shell behind its existing desktop ports.
    // Guarded so Android/iOS is entirely unaffected.
    if (_isDesktopPlatform) {
      _desktop = _DesktopIntegration.build();
    }
    // Bootstrap already restored any linked session. Launch therefore reaches
    // only an exchange-capable host and maps to one push-and-pull reconcile.
    final SyncRuntimeHost? runtimeHost = widget.ready.syncService?.runtimeHost;
    runtimeHost?.setForegroundActive(true);
    runtimeHost?.trigger(SyncTriggerSource.appLaunch);
    // Launch trigger: reconcile once the first frame is scheduled so bootstrap
    // completion never waits on the OS scheduler (R-NOTIFY-004).
    _triggerReconcile(ReconciliationTrigger.launch);
  }

  @override
  void dispose() {
    unawaited(_stopAttachmentTransfers());
    _backupDriver?.dispose();
    _backupDriver = null;
    widget.ready.syncService?.dispose();
    _mobile?.dispose();
    _desktop?.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final SyncRuntimeHost? runtimeHost = widget.ready.syncService?.runtimeHost;
    if (state == AppLifecycleState.resumed) {
      if (!_syncForegroundActive) {
        _syncForegroundActive = true;
        runtimeHost?.setForegroundActive(true);
        runtimeHost?.trigger(SyncTriggerSource.appResume);
      }
      // Resume trigger: the horizon may have shifted (time passed, timezone or
      // permission changed) while backgrounded (R-NOTIFY-004).
      _triggerReconcile(ReconciliationTrigger.resume);
      // Refresh the home-screen widget surfaces from the latest local state.
      _mobile?.onResume();
      // A resume is the cheapest moment to notice a backup has come due: the app
      // is foreground, the user is present, and the interval/change rules decide
      // whether anything actually runs.
      _tickAutomaticBackup();
      return;
    }
    if (_syncForegroundActive) {
      _syncForegroundActive = false;
      // Background execution stays best-effort. Fixed connectivity/fallback
      // cadence is disabled before one capability-dependent flush request.
      runtimeHost?.setForegroundActive(false);
      runtimeHost?.trigger(SyncTriggerSource.appBackground);
    }
  }

  static bool get _isMobilePlatform =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  /// Android hosts the Storage Access Framework document bridge.
  static bool get _isAndroidPlatform =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Fire-and-forget reconciliation. Errors are swallowed here because the
  /// service already maps OS/transport failures to diagnostics on reminder
  /// rows; a launch/resume reconcile must never surface as an unhandled error.
  void _triggerReconcile(ReconciliationTrigger trigger) {
    unawaited(
      widget.ready.reminderService
          .reconcile(widget.ready.profileId.value, trigger)
          .then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
  }

  /// Starts the automatic-backup timer and asks the policy once immediately.
  ///
  /// The immediate ask matters: a device that was off for a week would otherwise
  /// wait out a full tick interval before its first backup, which is exactly the
  /// window in which a user is most likely to be recovering from something.
  void _startAutomaticBackup() {
    final AutomaticBackupScheduler? scheduler =
        widget.ready.automaticBackupScheduler;
    if (scheduler == null) {
      return;
    }
    final TimerAutomaticBackupDriver driver = TimerAutomaticBackupDriver(
      scheduler: scheduler,
    );
    _backupDriver = driver;
    driver.start();
    _tickAutomaticBackup();
  }

  /// Starts attachment byte transfers and links them to sync's outcome.
  ///
  /// Sync carries an attachment's METADATA; the file itself moves separately, so a
  /// row can land here before its bytes exist. This is what closes that gap — with
  /// it unstarted, a second device shows an attachment with no file behind it.
  ///
  /// The listener reads sync's own "last success" instant and the driver triggers
  /// only when it advances, so a status emission that reports no new progress
  /// costs nothing.
  void _startAttachmentTransfers() {
    final AttachmentTransferDriver? driver = widget.ready.attachmentTransfers;
    if (driver == null) {
      return;
    }
    _attachmentTransfers = driver;
    driver.start();
    final SupabaseSyncService? sync = widget.ready.syncService;
    if (sync == null) {
      return;
    }
    void onStatus() =>
        driver.onSyncSucceeded(sync.status.value.lastSuccessAtUtcMicros);
    sync.status.addListener(onStatus);
    _attachmentSyncListener = onStatus;
  }

  Future<void> _stopAttachmentTransfers() async {
    final VoidCallback? listener = _attachmentSyncListener;
    if (listener != null) {
      widget.ready.syncService?.status.removeListener(listener);
      _attachmentSyncListener = null;
    }
    await _attachmentTransfers?.dispose();
    _attachmentTransfers = null;
  }

  /// Asks the backup policy whether anything is due. Fire-and-forget: a declined
  /// or failed tick must never surface as an error on a screen the user did not
  /// ask about, and the previous backups are untouched either way.
  void _tickAutomaticBackup() {
    final AutomaticBackupScheduler? scheduler =
        widget.ready.automaticBackupScheduler;
    if (scheduler == null) {
      return;
    }
    unawaited(scheduler.backupIfDue());
  }

  /// The route the app opens on: the retained first-run/onboarding flow on a
  /// genuine first launch, otherwise the surface a widget tap asked for, else
  /// the usable zero-config Today.
  ///
  /// A COLD start from a widget tap arrives as the platform's initial route
  /// (`forge://widget/open?surface=…`), not through the router's exception path,
  /// and `overridePlatformDefaultLocation` deliberately discards it. Reading it
  /// here is what makes a tap work when Forge was not already running — the more
  /// common case in real use, since the point of a widget is to not open the app.
  String get _initialLocation {
    if (widget.ready.wasSeeded) {
      return '/onboarding';
    }
    return _coldStartWidgetRoute() ?? '/today';
  }

  /// The surface route named by the platform's initial route, when a widget tap
  /// launched the app. Never throws on a malformed route.
  String? _coldStartWidgetRoute() {
    final String initial =
        WidgetsBinding.instance.platformDispatcher.defaultRouteName;
    if (initial.isEmpty || initial == '/') {
      return null;
    }
    final Uri? uri = Uri.tryParse(initial);
    if (uri == null || !WidgetLinkDispatcher.isWidgetLink(uri)) {
      return null;
    }
    return _widgetLinkDispatcher.resolve(uri).route;
  }

  /// Resolves widget taps that arrive while Forge is already running, and starts
  /// the signed command a check-off tap carries.
  ///
  /// Navigation happens immediately and the command settles behind it: the
  /// bridge re-verifies signature, profile binding and freshness, so a forged
  /// link opens a screen and writes nothing.
  String? _resolveWidgetLink(Uri uri) {
    final WidgetLinkResolution resolution = _widgetLinkDispatcher.resolve(uri);
    final WidgetIntent? intent = resolution.intent;
    if (intent != null) {
      unawaited(_widgetLinkDispatcher.execute(intent));
    }
    return resolution.route;
  }

  WidgetLinkDispatcher get _widgetLinkDispatcher =>
      WidgetLinkDispatcher(bridge: _mobile?.widgetBridge);

  @override
  Widget build(BuildContext context) {
    final BootstrapReady ready = widget.ready;
    final AppConfig config = widget.config;
    return ProviderScope(
      overrides: [
        databaseRuntimeFactoryProvider.overrideWithValue(ready.runtimeFactory),
        activeProfileProvider.overrideWithValue(ready.profileId),

        // Account chrome identity: the reactive display-name read behind the
        // app-bar account chip. Reactive because a sync pull can project a new
        // display name onto the local profile with no interaction on this
        // device.
        profileIdentityReaderProvider.overrideWithValue(ready.profileIdentity),
        avatarImageCacheProvider.overrideWithValue(ready.avatarImageCache),

        quickCaptureAreaProvider.overrideWithValue(ready.quickCaptureAreaId),
        homeClockProvider.overrideWithValue(ready.clock),
        homeLayoutStoreProvider.overrideWithValue(ready.layoutStore),

        // Appearance preferences (`G1`, `G2`): theme mode (Light/Dark/System)
        // and visual intensity (Calm/Forge). Device-local presentation
        // preferences persisted in the profile-owned `settings` table and never
        // synced, so two devices may legitimately render differently.
        appearanceProfileProvider.overrideWithValue(ready.profileId),
        appearancePreferencesStoreProvider.overrideWithValue(
          ready.appearanceStore,
        ),
        // Developer options: off by default, so every surface stays
        // plain-language until the user turns it on in Settings.
        developerOptionsProfileProvider.overrideWithValue(ready.profileId),
        developerOptionsStoreProvider.overrideWithValue(
          ready.developerOptionsStore,
        ),
        taskQueryServiceProvider.overrideWithValue(ready.taskQuery),
        taskCommandServiceProvider.overrideWithValue(ready.taskCommands),
        learningResumeContractProvider.overrideWithValue(ready.learningResume),
        homeLearningActivityProvider.overrideWithValue(ready.learningActivity),
        homeHabitQueryServiceProvider.overrideWithValue(ready.habitQuery),
        homeHabitCommandServiceProvider.overrideWithValue(ready.habitCommands),
        homeFocusContractProvider.overrideWithValue(ready.focusContract),
        homeFocusActivityProvider.overrideWithValue(ready.focusActivity),
        homeFocusCommandServiceProvider.overrideWithValue(ready.focusCommands),
        homeFitnessActivityProvider.overrideWithValue(ready.fitnessActivity),

        // Focus tab (R-FOCUS-*): active-session read + durable commands.
        focusProfileProvider.overrideWithValue(ready.profileId),
        focusContractProvider.overrideWithValue(ready.focusContract),
        focusSessionReadProvider.overrideWithValue(ready.focusSessionRead),
        focusCommandServiceProvider.overrideWithValue(ready.focusCommands),
        focusClockProvider.overrideWithValue(ready.clock),
        focusResumeReconcilerProvider.overrideWithValue(
          ready.focusResumeReconciler,
        ),
        focusDefaultAreaProvider.overrideWithValue(ready.quickCaptureAreaId),

        // Tasks tab (R-TASK-*): list, detail, recurrence, trash + purge.
        tasksProfileProvider.overrideWithValue(ready.profileId),
        tasksQueryServiceProvider.overrideWithValue(ready.taskQuery),
        tasksCommandServiceProvider.overrideWithValue(ready.taskCommands),
        tasksRecurrenceServiceProvider.overrideWithValue(ready.taskRecurrence),
        tasksDeletionServiceProvider.overrideWithValue(ready.taskDeletion),
        tasksPurgePreviewServiceProvider.overrideWithValue(
          ready.taskPurgePreview,
        ),
        // Quick Capture success feedback (`UXR-CAP-007`): the canonical
        // superseding command that reverses a just-created task is the same
        // soft-delete kernel the tasks feature uses.
        captureDeletionServiceProvider.overrideWithValue(ready.taskDeletion),
        tasksClockProvider.overrideWithValue(ready.clock),
        tasksDefaultAreaProvider.overrideWithValue(ready.quickCaptureAreaId),

        // Goals tab (R-GOAL-*): goals + roadmap read/write.
        goalsProfileProvider.overrideWithValue(ready.profileId),
        goalsRepositoryProvider.overrideWithValue(ready.goalRepository),
        roadmapRepositoryProvider.overrideWithValue(ready.roadmapRepository),
        goalsCommandServiceProvider.overrideWithValue(ready.goalCommands),
        roadmapCommandServiceProvider.overrideWithValue(ready.roadmapCommands),
        goalsDefaultAreaProvider.overrideWithValue(ready.quickCaptureAreaId),

        // Notes tab (R-NOTE-*): read, commands, trash. The draft journal seam
        // stays at its safe default when unwired (no production draft cipher).
        notesProfileProvider.overrideWithValue(ready.profileId),
        notesRepositoryProvider.overrideWithValue(ready.noteRepository),
        notesCommandServiceProvider.overrideWithValue(ready.noteCommands),
        notesDeletionServiceProvider.overrideWithValue(ready.noteDeletion),
        if (ready.noteDraftJournal != null)
          notesDraftJournalProvider.overrideWithValue(ready.noteDraftJournal),
        notesClockProvider.overrideWithValue(ready.clock),
        notesDefaultAreaProvider.overrideWithValue(ready.quickCaptureAreaId),
        // Note→entity linking + backlinks (R-NOTE-002): the additive read
        // facade and profile-scoped candidate search. Roadmaps are resolved
        // through the roadmap repository because they are not search-indexed.
        noteLinkReadServiceProvider.overrideWithValue(ready.noteLinkReads),
        noteLinkTargetSearchProvider.overrideWithValue(
          _noteLinkTargetSearch(ready),
        ),

        // Learn tab (R-LEARN-*): resource read + durable commands.
        learningProfileProvider.overrideWithValue(ready.profileId),
        learningRepositoryProvider.overrideWithValue(ready.learningRepository),
        learningCommandServiceProvider.overrideWithValue(
          ready.learningCommands,
        ),
        learningClockProvider.overrideWithValue(ready.clock),
        learningDefaultAreaProvider.overrideWithValue(ready.quickCaptureAreaId),

        // Planner tab (R-PLAN-*): daily record read + durable commands.
        plannerProfileProvider.overrideWithValue(ready.profileId),
        plannerRepositoryProvider.overrideWithValue(ready.plannerRepository),
        plannerCommandServiceProvider.overrideWithValue(ready.plannerCommands),
        plannerClockProvider.overrideWithValue(ready.clock),
        plannerDefaultAreaProvider.overrideWithValue(ready.quickCaptureAreaId),
        plannerReferenceTitleProvider.overrideWithValue(
          _plannerReferenceTitle(ready),
        ),

        // Habits tab (R-HABIT-*): reuses the Today-wired habit services.
        habitsProfileProvider.overrideWithValue(ready.profileId),
        habitsQueryServiceProvider.overrideWithValue(ready.habitQuery),
        habitsCommandServiceProvider.overrideWithValue(ready.habitCommands),
        habitsClockProvider.overrideWithValue(ready.clock),

        // Search tab (R-SEARCH-*): unified search + saved filters + the
        // R-SEARCH-006 filter engine and option sources.
        searchProfileProvider.overrideWithValue(ready.profileId),
        searchServiceProvider.overrideWithValue(ready.searchService),
        searchFilterEngineProvider.overrideWithValue(ready.searchFilterEngine),
        searchFilterOptionsProvider.overrideWithValue(
          ready.searchFilterOptions,
        ),
        savedFiltersStoreProvider.overrideWithValue(ready.savedFilters),

        // The task editor's tag vocabulary, resolved through the search
        // feature's filter-options application contract (which already returns
        // only live, non-archived tags). The editor stores the ids it is given
        // here, so a selected tag always resolves to a real row — the previous
        // free-text field persisted typed names as ids and they were dropped by
        // the `INSERT OR IGNORE` attach.
        // The task editor's Life Area options, read through the areas feature's
        // application contract. Without this the editor hid the field entirely,
        // so a task's Life Area could be set on creation but never changed.
        // Archived areas are excluded: offering one would let a task be filed
        // into an area the rest of the app treats as retired.
        tasksAreaOptionsLoaderProvider.overrideWithValue(() async {
          final List<LifeAreaSummary> areas = await ready.areaQuery.list(
            ready.profileId,
            includeArchived: false,
          );
          return <TaskAreaOption>[
            for (final LifeAreaSummary area in areas)
              TaskAreaOption(id: area.id, name: area.name),
          ];
        }),
        // The task editor's relation pickers. Candidates are searched by title
        // and an empty query lists recent items, so the picker is useful the
        // moment it opens; the id travels internally and is never rendered.
        taskRelationSearchProvider.overrideWithValue(
          _taskRelationSearch(ready),
        ),
        taskRelationTitleProvider.overrideWithValue(_taskRelationTitle(ready)),
        tasksTagOptionsLoaderProvider.overrideWithValue(() async {
          final List<SearchFilterOption> tags = await ready.searchFilterOptions
              .tags(ready.profileId);
          return <TaskTagOption>[
            for (final SearchFilterOption tag in tags)
              TaskTagOption(id: tag.id, name: tag.label),
          ];
        }),

        // Life Areas tab (R-GEN-002): query + command services.
        areasProfileProvider.overrideWithValue(ready.profileId),
        lifeAreaQueryServiceProvider.overrideWithValue(ready.areaQuery),
        lifeAreaCommandServiceProvider.overrideWithValue(ready.areaCommands),

        // Fitness screen (R-FIT-*): reached from Settings (no nav-rail tab).
        // Read + durable commands; water tracking stays off by default.
        fitnessProfileProvider.overrideWithValue(ready.profileId),
        fitnessQueryServiceProvider.overrideWithValue(ready.fitnessQuery),
        fitnessCommandServiceProvider.overrideWithValue(ready.fitnessCommands),
        fitnessClockProvider.overrideWithValue(ready.clock),
        fitnessDefaultAreaProvider.overrideWithValue(ready.quickCaptureAreaId),

        // Insights screen (R-INSIGHT-*): reached from Settings (no nav-rail
        // tab). Weekly/monthly comparisons computed from the local factual
        // closes, scoped to the default Life Area.
        insightsProfileProvider.overrideWithValue(ready.profileId),
        insightsServiceProvider.overrideWithValue(ready.insightsService),
        insightsClockProvider.overrideWithValue(ready.clock),
        insightsLifeAreaProvider.overrideWithValue(ready.quickCaptureAreaId),

        // Dashboard (R-INSIGHT-006): derived goal progress aggregated with the
        // period metrics, reused from the Insights seams above. No composite
        // score; no user configuration required to show content.
        goalProgressServiceProvider.overrideWithValue(
          ready.goalProgressMetricsService,
        ),

        // Reminders UI (R-NOTIFY-001/002/003/006): the durable command surface,
        // the read projection, the settings store, and the scheduling service
        // (for post-commit permission + reconciliation). Reachable from task/
        // habit/workout/study/deadline flows and the Settings hub.
        remindersProfileProvider.overrideWithValue(ready.profileId),
        reminderCommandServiceProvider.overrideWithValue(
          ready.reminderCommands,
        ),
        reminderReadServiceProvider.overrideWithValue(
          ready.reminderReadService,
        ),
        notificationSettingsStoreProvider.overrideWithValue(
          ready.notificationSettingsStore,
        ),
        reminderServiceProvider.overrideWithValue(ready.reminderService),
        // The first-run reminders step. Its provider defaulted to `unsupported`
        // and was never overridden, so the onboarding permission step existed,
        // rendered, and always reported that reminders were unavailable — the OS
        // prompt was never reached. This is the up-front ask.
        onboardingReminderPermissionProvider.overrideWithValue(() async {
          final PermissionStatus status = await ready.reminderService.transport
              .requestPermission();
          return switch (status) {
            PermissionStatus.granted => OnboardingPermissionOutcome.granted,
            PermissionStatus.denied || PermissionStatus.permanentlyDenied =>
              OnboardingPermissionOutcome.denied,
            // Not yet determined after an explicit request means the platform
            // never presented a prompt, which is a capability fact rather than a
            // refusal — reported as unsupported so the step offers the honest
            // alternative instead of blaming the user.
            PermissionStatus.notDetermined =>
              OnboardingPermissionOutcome.unsupported,
          };
        }),
        remindersClockProvider.overrideWithValue(ready.clock),
        // Windows and Linux cannot place a reminder with the OS, so due
        // reminders are shown in Forge's in-app list; Android/iOS/macOS keep OS
        // notifications and this stays false (design §17, R-NOTIFY-003).
        remindersInAppOnlyProvider.overrideWithValue(_remindersAreInAppOnly),

        // Recovery Center (R-BACKUP-003, R-BACKUP-004): reached from Settings
        // (no nav-rail tab). The seam stays at its safe default when unwired
        // (no production FBC1 backend in this build), so the surface shows an
        // honest empty state; restore always goes through the existing
        // non-destructive staged generation restore.
        if (ready.recoveryCenter != null)
          recoveryCenterProvider.overrideWithValue(ready.recoveryCenter),

        // Backup export (R-BACKUP-001): the other half of the Recovery Center.
        // Without it the restore surface lists archives the app gives no way to
        // create.
        if (ready.backupExport != null)
          backupExportServiceProvider.overrideWithValue(ready.backupExport),

        // The document bridge that lets an archive leave — and come back to —
        // storage the app does not own. Android hosts the Storage Access
        // Framework plugin; every other platform keeps the unsupported default
        // and simply does not offer the affordance. On desktop the export
        // directory is already a normal, user-reachable folder, so nothing is
        // lost there.
        if (_isAndroidPlatform)
          documentTransferProvider.overrideWithValue(
            const PlatformDocumentTransfer(),
          ),

        // Managed attachments (R-NOTE-006). Until this override existed the
        // provider stayed null and `noteAttachmentsConfiguredProvider` hid the
        // attachment UI entirely — the feature was built, tested and unreachable.
        // Delete data & reset (R-BACKUP-004). Without these the surface renders
        // but every action is inert, which is the honest default: a reset needs a
        // durable record, and a backup deletion needs the service that owns the
        // escrow.
        if (ready.automaticBackup != null)
          automaticBackupServiceProvider.overrideWithValue(
            ready.automaticBackup,
          ),
        if (ready.backupFolder != null)
          backupFolderGrantProvider.overrideWithValue(ready.backupFolder!),
        if (ready.pendingResets != null)
          pendingResetStoreProvider.overrideWithValue(ready.pendingResets),
        resetCloudAvailableProvider.overrideWithValue(
          ready.syncService != null,
        ),
        if (ready.attachmentStore != null)
          noteAttachmentStoreProvider.overrideWithValue(ready.attachmentStore),
        // The two platform capabilities the notes feature deliberately does not
        // own: choosing a file, and handing one to the OS. Without these the
        // attachment UI appears and every button silently does nothing.
        noteAttachmentPickerProvider.overrideWithValue(_pickAttachmentSource),
        noteAttachmentOpenerProvider.overrideWithValue(
          _openAttachmentExternally,
        ),
        if (ready.attachmentReads != null) ...<Override>[
          noteAttachmentReaderProvider.overrideWithValue(
            (ProfileId profileId, NoteId noteId) =>
                ready.attachmentReads!.publishedForNote(
                  profileId: profileId.value,
                  noteId: noteId.value,
                ),
          ),
          noteAttachmentUsageProvider.overrideWithValue((
            ProfileId profileId,
          ) async {
            final AttachmentTotals totals = await ready.attachmentReads!
                .publishedTotals(profileId.value);
            return AttachmentUsage(bytes: totals.bytes, count: totals.count);
          }),
        ],

        // Optional cloud sync (R-SYNC-001/005/007): the "Account & sync"
        // surface and its Settings tile appear only when a backend is
        // configured, so the default local-first build is unchanged.
        if (ready.syncService != null)
          supabaseSyncServiceProvider.overrideWithValue(ready.syncService),

        // Content encryption (R-SYNC-007). Wired regardless of whether a backend
        // is configured in this build: the content key can be provisioned before
        // an account is ever linked, and the gate must already know the account is
        // sealed so a locked session blocks pushing rather than uploading
        // cleartext. Both push and pull share this one gate instance, so a single
        // unlock makes the two directions agree.
        contentKeyServiceProvider.overrideWithValue(ready.contentKeyService),
        contentSealingGateProvider.overrideWithValue(ready.sealingGate),

        // Mobile platform capabilities (Android/iOS only): home-screen widgets,
        // biometric app-lock, and share-intent capture — each behind its
        // existing port so desktop is unaffected.
        if (_mobile != null)
          appLockGateProvider.overrideWithValue(_mobile!.lockGate),
        // The PIN surfaces read the same shared session gate through their own
        // security-owned seam, so they never import the home gate provider.
        if (_mobile != null)
          pinAppLockGateProvider.overrideWithValue(_mobile!.lockGate),
        if (_mobile != null)
          biometricAuthenticatorProvider.overrideWithValue(_mobile!.biometric),
        if (_mobile != null)
          inboundCapturePortProvider.overrideWithValue(_mobile!.sharePort),
        if (_mobile != null)
          widgetBridgeProvider.overrideWithValue(_mobile!.widgetBridge),
        if (_mobile != null)
          widgetPublisherProvider.overrideWithValue(_mobile!.widgetPublisher),
        if (_mobile != null)
          // Lets the Widgets screen republish every surface on demand, and tells
          // it the bridge is genuinely wired.
          widgetProfileProvider.overrideWithValue(widget.ready.profileId),
        if (_mobile != null)
          widgetSnapshotStoreProvider.overrideWithValue(_mobile!.snapshotStore),
        if (_mobile != null)
          widgetPreferencesStoreProvider.overrideWithValue(
            _mobile!.preferencesStore,
          ),

        // macOS preview biometric app-lock (R-SEC-003, design.md §17): offer
        // the `local_auth` Touch ID / device-credential capability on the macOS
        // preview target only. When no factor is available the authenticator
        // reports unavailable and the biometric surface hides/disables; on
        // failure or cancel the AppLockController keeps the session locked and
        // retains state. Windows/Linux keep the unavailable default unchanged.
        if (_isMacOSPreview)
          biometricAuthenticatorProvider.overrideWithValue(
            LocalAuthBiometricAuthenticator(),
          ),

        // Desktop sticky-widget platform bindings (Windows/Linux/macOS only):
        // real window manager, tray, autostart, and a durable local settings
        // store — each behind its existing desktop port so mobile is unaffected.
        if (_desktop != null)
          desktopSettingsStoreProvider.overrideWithValue(_desktop!.settings),
        if (_desktop != null)
          windowControllerProvider.overrideWithValue(
            _desktop!.windowController,
          ),
        if (_desktop != null)
          desktopWindowManagerProvider.overrideWithValue(
            _desktop!.windowManager,
          ),
        if (_desktop != null)
          trayControllerProvider.overrideWithValue(_desktop!.tray),
        if (_desktop != null)
          autostartControllerProvider.overrideWithValue(_desktop!.autostart),
      ],
      // The PIN app-lock gate is presented full-screen, outside the shell,
      // mirroring the Recovery-Mode surface (R-SEC-006). It passes the app
      // through unchanged unless a machine-backed vault is configured and its
      // key is not released, so the default local-first build is unaffected.
      // On a genuine first launch (the run that seeded the default Life Areas)
      // present the retained first-run/onboarding flow; otherwise open straight
      // to Today (`UXR-SCR-010`).
      // Wire the shared presentation performance recorder to real engine frame
      // timings (`UXR-PRF-001`, task 7.3). It is a pass-through host that adds
      // no behavior; it only lets the frame p99 budget be measured in
      // production and read by the performance evidence matrix.
      // Publish the chosen visual intensity (`G2`) above every MaterialApp in
      // the session — the routed shell, the full-screen PIN/Recovery shell, and
      // the compact desktop widget — so any widget can read the resolved
      // Calm/Forge value (combined with the OS reduce-motion setting, which is
      // always respected) without knowing where the preference is stored.
      child: ForgeIntensityHost(
        // Reconciles a running focus session's elapsed time against a fresh
        // clock reading on launch and on every resume (R-FOCUS-002). Mounted
        // above the app on every platform, so a reboot or clock change is
        // explained rather than silently trusted.
        child: FocusResumeBinder(
          child: PresentationPerformanceHost(
            child: _SyncRuntimeLockBinder(
              runtimeHost: widget.ready.syncService?.runtimeHost,
              child: AppLockGateHost(
                child: _desktop == null
                    ? ForgeApp(
                        config: config,
                        initialLocation: _initialLocation,
                        onWidgetLink: _resolveWidgetLink,
                      )
                    : DesktopShellBinder(
                        shell: _desktop!.shell,
                        capturePort: _desktop!.capturePort,
                        child: DesktopWidgetHost(
                          fullApp: ForgeApp(
                            config: config,
                            initialLocation: _initialLocation,
                            onWidgetLink: _resolveWidgetLink,
                          ),
                          roadmapTab: const DesktopRoadmapTab(),
                          focusTab: const DesktopFocusTab(),
                        ),
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Mirrors the reactive PIN/key lock into the sync runtime without giving
/// presentation any timer or transport ownership. Riverpod owns this listener;
/// [SyncRuntimeHost] owns and settles all generation-scoped subscriptions.
final class _SyncRuntimeLockBinder extends ConsumerStatefulWidget {
  const _SyncRuntimeLockBinder({
    required this.runtimeHost,
    required this.child,
  });

  final SyncRuntimeHost? runtimeHost;
  final Widget child;

  @override
  ConsumerState<_SyncRuntimeLockBinder> createState() =>
      _SyncRuntimeLockBinderState();
}

final class _SyncRuntimeLockBinderState
    extends ConsumerState<_SyncRuntimeLockBinder> {
  @override
  void initState() {
    super.initState();
    _apply(ref.read(pinLockControllerProvider));
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<PinLockState>(pinLockControllerProvider, (
      PinLockState? previous,
      PinLockState next,
    ) {
      _apply(next);
    });
    return widget.child;
  }

  void _apply(PinLockState state) {
    final SyncRuntimeHost? runtimeHost = widget.runtimeHost;
    if (runtimeHost == null) {
      return;
    }
    final bool unlocked = switch (state.phase) {
      PinLockPhase.locked ||
      PinLockPhase.retryLimited ||
      PinLockPhase.recovery => false,
      PinLockPhase.unavailable ||
      PinLockPhase.notConfigured ||
      PinLockPhase.unlocked => true,
    };
    unawaited(
      runtimeHost
          .setUnlocked(unlocked)
          .then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
  }
}

/// The composed mobile-only platform integration: the three additive adapters
/// wired behind the app's existing ports (R-WIDGET-002/003/004, R-SEC-003,
/// R-SEARCH-004). Constructed once per wired session and torn down on dispose.
///
/// Everything here is defensive: a device with no widget host, no biometric
/// hardware, or no share source degrades gracefully and never crashes or blocks
/// the local-first app.
final class _MobileIntegration {
  _MobileIntegration._({
    required this.ready,
    required this.lockGate,
    required this.biometric,
    required this.sharePort,
    required this.widgetChannel,
    required this.snapshotStore,
    required this.preferencesStore,
    required this.widgetBridge,
    required this.widgetPublisher,
    required this.widgetSecret,
  });

  factory _MobileIntegration.build(BootstrapReady ready) {
    // Presentation/session lock gate (R-SEC-003). Shared across the biometric
    // controller, inbound-capture gating, and the widget publisher's redaction.
    final AppLockGate lockGate = AppLockGate(elapsed: () => Duration.zero);

    // (1) Biometric app-lock capability over `local_auth`, behind the
    //     BiometricAuthenticator port.
    final LocalAuthBiometricAuthenticator biometric =
        LocalAuthBiometricAuthenticator();

    // (2) Share-intent capture over `receive_sharing_intent`, behind the
    //     InboundCapturePort.
    final ShareIntentCapturePort sharePort = ShareIntentCapturePort();

    // (3) Home-screen widget bridge over `home_widget`, behind the
    //     WidgetHostChannel / WidgetBridge ports.
    final HomeWidgetHostChannel widgetChannel = const HomeWidgetHostChannel();
    // Retained so the Widgets screen can preview the snapshot each surface last
    // published. Previewing a mock would have hidden the very bug that shipped:
    // three surfaces whose snapshot was never written at all.
    final InMemoryWidgetSnapshotStore snapshotStore =
        InMemoryWidgetSnapshotStore();
    // A deterministic, local-only bridge secret shared with the native signer.
    final String widgetSecret = 'forge-widget-secret-${ready.profileId.value}';
    final KeyedHashWidgetIntentSigner signer = KeyedHashWidgetIntentSigner(
      secret: widgetSecret,
    );
    final ForgeWidgetBridge widgetBridge = ForgeWidgetBridge(
      verifier: WidgetIntentVerifier(
        signer: signer,
        clock: ready.clock,
        activeProfileId: ready.profileId,
      ),
      handlers: <WidgetCommandHandler>[
        TaskWidgetCommandHandler(ready.taskCommands),
        HabitWidgetCommandHandler(ready.habitCommands, ready.clock),
        // Focus is operable from the widget itself: start, pause/resume, stop.
        FocusWidgetCommandHandler(
          commands: ready.focusCommands,
          today: ready.focusContract,
          defaultLifeAreaId: ready.quickCaptureAreaId,
        ),
        // Home-screen capture appends to the single "Quick Note" note. The text
        // is staged in the private container, never carried in the intent.
        QuickNoteWidgetCommandHandler(
          capture: RepositoryNoteQuickCaptureService(
            notes: ready.noteRepository,
            commands: ready.noteCommands,
            defaultLifeAreaId: ready.quickCaptureAreaId,
          ),
          channel: widgetChannel,
        ),
      ],
      channel: widgetChannel,
      snapshots: snapshotStore,
    );
    // Every surface gets a real projection. Before this, only Today's tasks and
    // an empty habits shell were ever published, so the Quick Note, Focus and
    // Roadmap widgets could never show anything at all.
    final WidgetPublisher widgetPublisher = WidgetPublisher(
      bridge: widgetBridge,
      builder: WidgetSnapshotBuilder(clock: ready.clock),
      clock: ready.clock,
      taskQuery: ready.taskQuery,
      lock: lockGate,
      habits: ready.habitQuery,
      notes: RepositoryNoteRecentReadService(notes: ready.noteRepository),
      goals: ready.goalProgressRead,
      focus: (ProfileId profileId) =>
          _focusReadingFor(ready, profileId: profileId),
    );

    return _MobileIntegration._(
      snapshotStore: snapshotStore,
      preferencesStore: ready.widgetPreferencesStore,
      ready: ready,
      lockGate: lockGate,
      biometric: biometric,
      sharePort: sharePort,
      widgetChannel: widgetChannel,
      widgetBridge: widgetBridge,
      widgetPublisher: widgetPublisher,
      widgetSecret: widgetSecret,
    );
  }

  final BootstrapReady ready;
  final AppLockGate lockGate;
  final LocalAuthBiometricAuthenticator biometric;
  final ShareIntentCapturePort sharePort;
  final HomeWidgetHostChannel widgetChannel;

  /// The last-published snapshot per surface, read by the Widgets screen.
  final InMemoryWidgetSnapshotStore snapshotStore;

  /// Durable per-surface row limits.
  final WidgetPreferencesStore preferencesStore;
  final ForgeWidgetBridge widgetBridge;
  final WidgetPublisher widgetPublisher;
  final String widgetSecret;

  /// Launch-time initialization: publish the local-only bridge secret so the
  /// native container can authenticate widget taps, then publish an initial
  /// snapshot for every surface. Best-effort and non-throwing.
  void onLaunch() {
    debugPrint(
      '[forge.mobile] mobile adapters initialized: '
      'home_widget bridge, local_auth biometric, share-intent capture',
    );
    // Hand the OS a handle to the headless entry point. Without this a widget
    // action broadcast has nowhere to go: the native receiver starts an engine
    // and then cannot find a callback, so every tap silently does nothing.
    unawaited(
      widgetChannel
          .registerActionCallback(forgeWidgetBackgroundCallback)
          .then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
    unawaited(
      widgetChannel
          .publishSecret(widgetSecret)
          .then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
    bindAfterCommitRefresh();
    _publishWidgets();
  }

  /// Resume-time refresh of the widget surfaces.
  void onResume() => _publishWidgets();

  /// Coalesces the republish that follows a committed change.
  ///
  /// One command can emit several projection hints, and a burst (completing three
  /// tasks, an import) emits many. Publishing per hint would rebuild five
  /// snapshots per hint and hammer the launcher with update broadcasts, so hints
  /// inside one short window collapse into a single publish.
  Timer? _publishDebounce;

  /// Attaches the after-commit republish. Called once, from the composition root.
  ///
  /// Without this the widget only ever caught up on launch or resume: a task
  /// completed in the app stayed on the home screen until Forge was backgrounded
  /// and reopened, which reads exactly like a broken widget.
  void bindAfterCommitRefresh() {
    ready.afterCommit.register(
      CallbackAfterCommitHandler(
        kinds: const <String>{'projection', kSyncOutboxCommittedHintKind},
        callback: (AfterCommitHint _) {
          _publishDebounce?.cancel();
          _publishDebounce = Timer(
            const Duration(milliseconds: 400),
            _publishWidgets,
          );
          return Future<void>.value();
        },
      ),
    );
  }

  void _publishWidgets() {
    unawaited(
      widgetPublisher
          .publishAll(ready.profileId)
          .then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
  }

  void dispose() {
    _publishDebounce?.cancel();
    unawaited(sharePort.dispose());
  }
}

/// The composed desktop-only sticky-widget integration: the concrete
/// `window_manager` / `tray_manager` / `launch_at_startup` adapters behind the
/// app's existing desktop ports, plus a durable local settings store and the
/// [DesktopShell] that owns the tray, global hotkey, and window-close listener.
///
/// Constructed once per wired session on desktop and torn down on dispose.
/// Everything is defensive: a headless session, a missing tray host, or a
/// compositor that ignores always-on-top degrades gracefully and never crashes
/// or blocks the single-engine app.
final class _DesktopIntegration {
  _DesktopIntegration._({
    required this.settings,
    required this.windowController,
    required this.windowManager,
    required this.tray,
    required this.autostart,
    required this.shell,
    required this.capturePort,
  });

  factory _DesktopIntegration.build() {
    // A durable, device-local settings file under the same app-support base as
    // the encrypted database (never synced; R-SYNC-002 local-only class).
    final DesktopSettingsStore settings = FileDesktopSettingsStore(
      io.File(
        '${_desktopAppSupportDirectory()}${io.Platform.pathSeparator}'
        'desktop_settings.json',
      ),
    );
    // The single shared registry owns BOTH global hotkeys (widget-toggle and
    // quick capture) and rejects a conflicting binding (R13.1, R13.7).
    final DesktopShell shell = DesktopShell(
      hotkeys: HotkeyManagerGlobalHotkeyBinder(),
    );
    // The global-shortcut capture adapter: each capture-hotkey press opens+
    // focuses quick capture and emits exactly one CaptureSource.globalShortcut
    // request (R13.2, R13.3, R-SEARCH-004). The surface-open effect is bound to
    // the live controller inside the wired ProviderScope (DesktopShellBinder).
    final GlobalShortcutCapturePort capturePort = GlobalShortcutCapturePort();
    return _DesktopIntegration._(
      settings: settings,
      windowController: const WindowManagerWindowController(),
      windowManager: const WindowManagerDesktopWindowManager(),
      tray: const TrayManagerTrayController(),
      autostart: const LaunchAtStartupAutostartController(),
      shell: shell,
      capturePort: capturePort,
    );
  }

  final DesktopSettingsStore settings;
  final WindowController windowController;
  final DesktopWindowManager windowManager;
  final TrayController tray;
  final AutostartController autostart;
  final DesktopShell shell;
  final GlobalShortcutCapturePort capturePort;

  void dispose() {
    unawaited(shell.stop());
    unawaited(capturePort.dispose());
  }
}

/// Resolves the per-OS application-support directory for desktop, mirroring the
/// dependency-free environment lookup the bootstrap uses for the encrypted
/// store so desktop preferences live beside the database.
String _desktopAppSupportDirectory() {
  final Map<String, String> env = io.Platform.environment;
  final String sep = io.Platform.pathSeparator;
  String base;
  if (io.Platform.isWindows) {
    base = env['APPDATA'] ?? env['LOCALAPPDATA'] ?? io.Directory.current.path;
  } else if (io.Platform.isMacOS) {
    final String home = env['HOME'] ?? io.Directory.current.path;
    base = '$home${sep}Library${sep}Application Support';
  } else {
    final String? xdg = env['XDG_DATA_HOME'];
    base = (xdg != null && xdg.isNotEmpty)
        ? xdg
        : '${env['HOME'] ?? io.Directory.current.path}$sep.local${sep}share';
  }
  return '$base${sep}forge';
}

/// A minimal localized MaterialApp shell used for the loading and Recovery-Mode
/// surfaces, before the routed shell is available.
final class _ShellApp extends StatelessWidget {
  const _ShellApp({required this.config, required this.child});

  final AppConfig config;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // This shell renders *before* the encrypted database is open (loading,
    // open-failure, Recovery Mode), so the stored appearance preference cannot
    // be read yet — the scope here resolves the appearance providers to their
    // dark-first defaults (`G1`, `G2`). The binding is still the real one: the
    // shell reads the same `forgeThemeModeProvider` the wired app does, so
    // `themeMode` has a single source across the codebase.
    return ProviderScope(
      child: ForgeIntensityHost(
        child: Consumer(
          builder: (BuildContext context, WidgetRef ref, _) => MaterialApp(
            debugShowCheckedModeBanner:
                config.environment != ForgeEnvironment.production,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            onGenerateTitle: (BuildContext context) =>
                AppLocalizations.of(context).appName,
            theme: ForgeTheme.light(),
            darkTheme: ForgeTheme.dark(),
            highContrastTheme: ForgeTheme.light(highContrast: true),
            highContrastDarkTheme: ForgeTheme.dark(highContrast: true),
            themeMode: ref.watch(forgeThemeModeProvider),
            home: child,
          ),
        ),
      ),
    );
  }
}

final class _BootstrapLoading extends StatelessWidget {
  const _BootstrapLoading();

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      body: Center(child: CircularProgressIndicator.adaptive()),
    );
  }
}

/// Builds the candidate-target search seam for the note→entity link picker
/// (R-NOTE-002) over the unified search index. Each recognized target type maps
/// to its search projector's entity type; roadmaps have no projector, so they
/// yield no candidates. Search is profile-scoped, so only same-profile targets
/// surface — a cross-profile id can never appear (R-GEN-002).
NoteLinkTargetSearch _noteLinkTargetSearch(BootstrapReady ready) {
  return (NoteLinkTargetQuery request) async {
    final String query = request.query.trim();
    if (request.targetType == NoteEntityTargetType.roadmap) {
      return _roadmapLinkCandidates(ready, query);
    }
    final String? searchType = switch (request.targetType) {
      NoteEntityTargetType.task => CanonicalEntityType.task,
      NoteEntityTargetType.goal => CanonicalEntityType.goal,
      NoteEntityTargetType.learningResource =>
        CanonicalEntityType.learningResourceSearch,
      NoteEntityTargetType.habit => CanonicalEntityType.habit,
      NoteEntityTargetType.workout => CanonicalEntityType.workout,
      _ => null,
    };
    if (searchType == null) {
      return const <NoteLinkTargetCandidate>[];
    }
    if (query.isEmpty) {
      // Recents, not nothing. The picker used to render a bare prompt inside a
      // fixed 220 dp box on open, which gave the user no candidate to act on and
      // no way to tell whether the feature was broken or simply had no data.
      return _noteLinkRecents(ready, request.targetType);
    }
    final SearchResults results = await ready.searchService.search(
      ready.profileId,
      query,
      types: <String>{searchType},
      prefix: true,
      limit: 20,
    );
    return <NoteLinkTargetCandidate>[
      for (final SearchResultGroup group in results.groups)
        for (final SearchHit hit in group.hits)
          NoteLinkTargetCandidate(
            targetType: request.targetType,
            targetId: hit.entityId,
            title: hit.title,
          ),
    ];
  };
}

/// Builds the task-editor relation candidate search (R-TASK-003, R-NOTE-002).
///
/// Two behaviours, both deliberate:
///
///  * A non-empty query searches the unified index by title, so the user finds a
///    target by the name they know it by rather than by an identifier.
///  * An **empty** query lists recent items. A picker that opens onto a blank box
///    gives the user nothing to act on and no way to tell whether the feature is
///    broken, has no data, or is waiting for input.
///
/// Both paths are profile-scoped, so a cross-profile target can never surface
/// (R-GEN-002); the writing transaction rejects a stale id regardless.
TaskRelationSearch _taskRelationSearch(BootstrapReady ready) {
  return (TaskRelationQuery request) async {
    final String query = request.query.trim();
    if (query.isEmpty) {
      return _taskRelationRecents(ready, request.kind);
    }
    final String searchType = switch (request.kind) {
      TaskRelationKind.parentTask => CanonicalEntityType.task,
      TaskRelationKind.linkedNote => CanonicalEntityType.note,
    };
    final SearchResults results = await ready.searchService.search(
      ready.profileId,
      query,
      types: <String>{searchType},
      prefix: true,
      limit: 20,
    );
    return <TaskRelationCandidate>[
      for (final SearchResultGroup group in results.groups)
        for (final SearchHit hit in group.hits)
          TaskRelationCandidate(id: hit.entityId, title: hit.title),
    ];
  };
}

/// The most recently relevant candidates of [kind], used as the picker's opening
/// state. Read straight from the owning feature's read model, so no new index or
/// projection is introduced.
Future<List<TaskRelationCandidate>> _taskRelationRecents(
  BootstrapReady ready,
  TaskRelationKind kind,
) async {
  const int limit = 10;
  switch (kind) {
    case TaskRelationKind.parentTask:
      // Live tasks a subtask would plausibly hang under: today's set first, and
      // the inbox behind it when today is sparse.
      final List<TaskSummary> today = await ready.taskQuery.list(
        profileId: ready.profileId,
        view: TaskListView.inbox,
      );
      return <TaskRelationCandidate>[
        for (final TaskSummary task in today.take(limit))
          TaskRelationCandidate(id: task.id, title: task.title),
      ];
    case TaskRelationKind.linkedNote:
      // `NoteViewKind.all` is documented as pinned first, then by recency —
      // exactly the ordering a "recent notes" list wants.
      // `view` takes no limit, so the window is applied here; the read is
      // already ordered pinned-then-recency.
      final List<Note> notes = await ready.noteRepository.view(
        ready.profileId,
        NoteViewKind.all,
      );
      return <TaskRelationCandidate>[
        for (final Note note in notes.take(limit))
          TaskRelationCandidate(id: note.id.value, title: note.title),
      ];
  }
}

/// Resolves a relation target's display title from its id, so an already-set
/// relation is shown by name. Returns null when the target no longer exists, in
/// which case the row says the item is unavailable rather than printing the id.
TaskRelationTitle _taskRelationTitle(BootstrapReady ready) {
  return (TaskRelationKind kind, String id) async {
    try {
      switch (kind) {
        case TaskRelationKind.parentTask:
          final TaskDetail? detail = await ready.taskQuery.detail(
            profileId: ready.profileId,
            taskId: TaskId(id),
          );
          return detail?.title;
        case TaskRelationKind.linkedNote:
          final Note? note = await ready.noteRepository.findById(
            ready.profileId,
            NoteId(id),
          );
          return note?.title;
      }
    } on FormatException {
      // A stored value that is not a well-formed id cannot name anything.
      return null;
    }
  };
}

/// Resolves planner references to human-readable titles while keeping the
/// planner independent of each owning feature. Missing targets return null so
/// the presentation can show its explicit unavailable fallback.
PlannerReferenceTitleResolver _plannerReferenceTitle(BootstrapReady ready) {
  return (PlanningReferenceType type, String id) async {
    try {
      switch (type) {
        case PlanningReferenceType.task:
          return (await ready.taskQuery.detail(
            profileId: ready.profileId,
            taskId: TaskId(id),
          ))?.title;
        case PlanningReferenceType.goal:
          return (await ready.goalRepository.findById(
            ready.profileId,
            GoalId(id),
          ))?.title;
        case PlanningReferenceType.habit:
          return (await ready.habitQuery.summary(
            profileId: ready.profileId,
            habitId: HabitId(id),
          ))?.title;
        case PlanningReferenceType.note:
          return (await ready.noteRepository.findById(
            ready.profileId,
            NoteId(id),
          ))?.title;
      }
    } on FormatException {
      return null;
    }
  };
}

/// The recent link candidates of [targetType] shown when the note link picker
/// opens with an empty query (R-NOTE-002).
///
/// Read from each owning feature's existing read model, so no new index or
/// projection is introduced. Types without a cheap recency read return empty and
/// the picker falls back to its prompt — honest, and still better than the old
/// behaviour where *every* type showed nothing.
Future<List<NoteLinkTargetCandidate>> _noteLinkRecents(
  BootstrapReady ready,
  String targetType,
) async {
  const int limit = 8;
  List<NoteLinkTargetCandidate> wrap(Iterable<(String, String)> rows) =>
      <NoteLinkTargetCandidate>[
        for (final (String id, String title) in rows.take(limit))
          NoteLinkTargetCandidate(
            targetType: targetType,
            targetId: id,
            title: title,
          ),
      ];

  switch (targetType) {
    case NoteEntityTargetType.task:
      // Inbox first: an unscheduled task is the one most likely to want a note.
      final List<TaskSummary> tasks = await ready.taskQuery.list(
        profileId: ready.profileId,
        view: TaskListView.inbox,
      );
      return wrap(tasks.map((TaskSummary t) => (t.id, t.title)));
    case NoteEntityTargetType.goal:
      final List<Goal> goals = await ready.goalRepository.view(
        ready.profileId,
        GoalViewKind.active,
      );
      return wrap(goals.map((Goal g) => (g.id.value, g.title)));
    case NoteEntityTargetType.roadmap:
      final List<Goal> goals = await ready.goalRepository.view(
        ready.profileId,
        GoalViewKind.active,
      );
      final List<(String, String)> roadmaps = <(String, String)>[];
      for (final Goal goal in goals) {
        final Roadmap? roadmap = await ready.roadmapRepository.findByGoal(
          ready.profileId,
          goal.id,
        );
        if (roadmap != null) {
          roadmaps.add((roadmap.id.value, roadmap.title));
        }
      }
      return wrap(roadmaps);
    default:
      // habit / workout / course have no recency read on the ready surface; the
      // picker shows its prompt and as-you-type search still works.
      return const <NoteLinkTargetCandidate>[];
  }
}

/// Roadmaps are goal-owned and intentionally have no independent search
/// projector. Searching the small active-goal set keeps note linking useful
/// without adding a second index that could drift from the roadmap read model.
Future<List<NoteLinkTargetCandidate>> _roadmapLinkCandidates(
  BootstrapReady ready,
  String query,
) async {
  final List<Goal> goals = await ready.goalRepository.view(
    ready.profileId,
    GoalViewKind.active,
  );
  final String normalized = query.toLowerCase();
  final List<NoteLinkTargetCandidate> matches = <NoteLinkTargetCandidate>[];
  for (final Goal goal in goals) {
    final Roadmap? roadmap = await ready.roadmapRepository.findByGoal(
      ready.profileId,
      goal.id,
    );
    if (roadmap == null ||
        (normalized.isNotEmpty &&
            !roadmap.title.toLowerCase().contains(normalized))) {
      continue;
    }
    matches.add(
      NoteLinkTargetCandidate(
        targetType: NoteEntityTargetType.roadmap,
        targetId: roadmap.id.value,
        title: roadmap.title,
      ),
    );
    if (matches.length == 20) {
      break;
    }
  }
  return matches;
}

// ---------------------------------------------------------------------------
// Attachment platform seams (R-NOTE-006, R-SEC-005).
//
// Choosing a file and handing one to the operating system are the two moments the
// attachment feature touches something it does not control, so both live here with
// the other platform glue rather than inside the feature. The feature only calls
// the seams the composition root fills.
//
// They return a PATH, not bytes: the store then opens it and validates the opened
// DESCRIPTOR rather than re-checking the path. That ordering is the TOCTOU defence
// — a path can be swapped between the check and the read, a held descriptor cannot
// — and returning bytes here would move that decision out of the pipeline that
// enforces it.
// ---------------------------------------------------------------------------

/// Opens the platform file chooser, or returns null when the user cancels.
///
/// ## Why this may copy the file
///
/// The import pipeline needs a real filesystem path: it opens the file, validates
/// the OPENED descriptor, and reads it under TOCTOU discipline. On Android,
/// `file_selector` is backed by the Storage Access Framework and `XFile.path` is
/// frequently a `content://` URI or a SAF document path — **not** a filesystem
/// path. `FileSystemEntity.type()` then reports "not a file", the pipeline rejects
/// the import as `notRegularFile`, and the user is told only
/// "Forge couldn't import that attachment".
///
/// So the path is verified before it is trusted, and when it is not a readable
/// regular file the bytes are materialised into Forge's own temp directory and
/// that path is handed on instead. The copy is skipped entirely on desktop, where
/// the picker does return a real path — a 50 MB file is not duplicated for
/// nothing.
Future<AttachmentPick?> _pickAttachmentSource() async {
  final XFile? file = await openFile();
  if (file == null) {
    return null;
  }
  final String? usablePath = await _materialiseForImport(file);
  if (usablePath == null) {
    // Nothing readable came back. Treated as a cancel rather than an error: there
    // is no file, and the user did nothing wrong.
    return null;
  }
  return AttachmentPick(
    sourcePath: usablePath,
    // Display only. Never used as a filesystem path — the store mints its own
    // opaque path token.
    displayName: file.name.isEmpty ? _basenameOf(usablePath) : file.name,
    // Advertised, not trusted: publication re-detects the type from the file's
    // magic bytes. A vague or wrong value here no longer refuses the import.
    declaredMime: file.mimeType ?? '',
  );
}

/// Returns a path the import pipeline can open, copying only when it must.
Future<String?> _materialiseForImport(XFile file) async {
  final String path = file.path;
  if (path.isNotEmpty) {
    try {
      // The fast path: a genuine regular file needs no copy.
      if (await io.FileSystemEntity.isFile(path)) {
        return path;
      }
    } on io.IOException {
      // Fall through and copy; an unreadable path is exactly the case this
      // fallback exists for.
    }
  }
  try {
    final Uint8List bytes = await file.readAsBytes();
    if (bytes.isEmpty) {
      return null;
    }
    // Forge's own temp directory, and a name that cannot collide, so two imports
    // in the same second do not overwrite each other mid-read.
    final io.Directory temp = await io.Directory.systemTemp.createTemp(
      'forge-import-',
    );
    final io.File staged = io.File(
      '${temp.path}${io.Platform.pathSeparator}source.bin',
    );
    await staged.writeAsBytes(bytes, flush: true);
    return staged.path;
  } on Object {
    // A picker that can neither give a path nor bytes has given us nothing.
    return null;
  }
}

/// Hands an already-decrypted temp file to the OS default handler.
///
/// The caller disposes the file immediately afterwards — the least-lived grant.
/// False means no handler is registered, which is not an error worth a dialog.
Future<bool> _openAttachmentExternally(String path) async {
  try {
    return await launchUrl(io.File(path).uri);
  } on Object {
    // A missing handler or a channel failure. Reported as "not accepted" rather
    // than thrown, because an exception here would crash a preview screen.
    return false;
  }
}

String _basenameOf(String path) {
  final int slash = path.lastIndexOf(io.Platform.pathSeparator);
  return slash < 0 ? path : path.substring(slash + 1);
}

/// Reduces the open focus session to the countdown a widget can render.
///
/// An interval session counts DOWN to its planned length; a count-up session has
/// no target, so it reports elapsed time instead. Both are derived from the
/// durable wall anchor rather than a ticking value, so a snapshot published
/// before a reboot still renders the truth (R-FOCUS-002).
Future<WidgetFocusReading?> _focusReadingFor(
  BootstrapReady ready, {
  required ProfileId profileId,
}) async {
  final FocusTodaySnapshot? session = await ready.focusContract.activeSession(
    profileId,
  );
  if (session == null) {
    return null;
  }
  final int nowMicros = ready.clock.utcNow().toUtc().microsecondsSinceEpoch;
  final bool running = session.statusWire == 'running';
  int elapsed = session.accumulatedDurationSec;
  if (running) {
    final int deltaSec = (nowMicros - session.wallAnchorUtc) ~/ 1000000;
    elapsed += deltaSec < 0 ? 0 : deltaSec;
  }
  final int? planned = session.plannedDurationSec;
  final int remaining = planned == null
      ? elapsed
      : (planned - elapsed).clamp(0, planned);
  return WidgetFocusReading(
    label: session.linkLabel ?? 'Focus session',
    remainingSeconds: remaining,
    isRunning: running,
    // An interval session runs down to zero; an open-ended one counts up.
    countsDown: planned != null,
  );
}
