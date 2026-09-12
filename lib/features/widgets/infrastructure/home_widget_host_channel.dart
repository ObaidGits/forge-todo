/// The production [WidgetHostChannel] backed by the `home_widget` plugin
/// (R-WIDGET-002, task 11.2).
///
/// This is the mobile transport that publishes the redacted, versioned snapshot
/// into the OS-shared container the native home-screen widgets read WITHOUT
/// ever opening the encrypted database. It serializes each snapshot through the
/// SAME canonical codec the in-memory/method-channel hosts use, writes it under
/// the SAME storage key the native providers read
/// ([WidgetPlatformContract.snapshotStorageKey]), and asks the plugin to nudge
/// the affected native widget to re-render.
///
/// `package:home_widget` is imported ONLY here. Every call is bounded and
/// defensive: a missing widget host (no widget pinned, plugin unavailable)
/// degrades gracefully because [ForgeWidgetBridge] already retains the snapshot
/// in the local store and swallows a failed push — a widgetless device never
/// crashes or blocks the local-first app.
///
/// ## Both platforms are addressed on every call
///
/// The two platforms locate the shared container and the re-render differently,
/// and getting either half wrong fails **silently** — the write succeeds, the
/// widget just never shows it. So both are always supplied:
///
///   * **iOS container.** `home_widget` writes to the App Group
///     `UserDefaults` suite only when it is told the group id; with no group id
///     it falls back to *standard* `UserDefaults`, which is a different
///     container from the one the WidgetKit extension reads. Every call
///     therefore passes [WidgetPlatformContract.iosAppGroup] explicitly
///     ([_appGroupId]) rather than relying on a `setAppGroupId` call having run
///     earlier — there is no initialization order to get wrong, and the value
///     comes from the same shared contract the extension's entitlement uses.
///   * **iOS re-render.** WidgetKit reloads a timeline by widget *kind*. The
///     extension registers each widget with `kind` equal to the surface wire
///     name, so the wire name is passed as the iOS widget name.
///   * **Android re-render.** The `AppWidgetProvider` is addressed by its
///     fully-qualified class name ([_androidProviderForSurface]).
///
/// The unused argument for the other platform is ignored by the plugin, so one
/// call correctly serves both.
library;

import 'package:forge/features/widgets/application/widget_bridge.dart';
import 'package:forge/features/widgets/domain/widget_platform_contract.dart';
import 'package:forge/features/widgets/domain/widget_snapshot.dart';
import 'package:forge/features/widgets/domain/widget_surface.dart';
import 'package:home_widget/home_widget.dart';

final class HomeWidgetHostChannel implements WidgetHostChannel {
  const HomeWidgetHostChannel();

  /// The App Group that backs the iOS shared container, taken from the shared
  /// contract so the app and the extension entitlement cannot drift.
  static const String _appGroupId = WidgetPlatformContract.iosAppGroup;

  /// Fully-qualified Android provider class for each surface, so the plugin can
  /// broadcast an update to exactly the widgets that render that surface.
  static const Map<String, String>
  _androidProviderForSurface = <String, String>{
    'today_tasks': 'app.forge.forge.widgets.TodayTasksWidgetProvider',
    'habit_checklist': 'app.forge.forge.widgets.HabitChecklistWidgetProvider',
    'quick_note': 'app.forge.forge.widgets.QuickNoteWidgetProvider',
    'study_focus_countdown': 'app.forge.forge.widgets.StudyFocusWidgetProvider',
    'roadmap_progress': 'app.forge.forge.widgets.RoadmapProgressWidgetProvider',
  };

  @override
  Future<void> publish(WidgetSnapshot snapshot) async {
    await HomeWidget.saveWidgetData<String>(
      WidgetPlatformContract.snapshotStorageKey(
        WidgetSurface.fromWire(snapshot.surfaceWire) ??
            WidgetSurface.todayTasks,
      ),
      WidgetSnapshotCodec.encode(snapshot),
      appGroupId: _appGroupId,
    );
    await _requestUpdate(snapshot.surfaceWire);
  }

  @override
  Future<void> clear(WidgetSurface surface) async {
    await HomeWidget.saveWidgetData<String>(
      WidgetPlatformContract.snapshotStorageKey(surface),
      null,
      // These keys only ever hold canonical snapshot JSON, never a
      // plugin-managed file path, so the plugin's delete-the-backing-file probe
      // has nothing to find. Skipping it keeps `clear` a pure container removal.
      deleteFile: false,
      appGroupId: _appGroupId,
    );
    await _requestUpdate(surface.wireName);
  }

  /// Publishes the shared bridge [secret] so the native container can sign
  /// outbound widget intents. Called on unlock; the secret is local-only and is
  /// written to the same shared container the snapshots use.
  Future<void> publishSecret(String secret) async {
    await HomeWidget.saveWidgetData<String>(
      WidgetPlatformContract.secretStorageKey,
      secret,
      appGroupId: _appGroupId,
    );
  }

  @override
  Future<String?> takeStagedCapture(String stagingKey) async {
    final String key = WidgetPlatformContract.stagedCaptureStorageKey(
      stagingKey,
    );
    final String? staged = await HomeWidget.getWidgetData<String>(
      key,
      appGroupId: _appGroupId,
    );
    if (staged == null) {
      return null;
    }
    // Consume before returning. If the append fails the text is gone, which is
    // the correct trade: a key that survives a failure is a key a retried
    // broadcast appends twice, and the user can see immediately that nothing
    // landed. Losing one line beats silently duplicating it.
    await HomeWidget.saveWidgetData<String>(
      key,
      null,
      deleteFile: false,
      appGroupId: _appGroupId,
    );
    return staged;
  }

  @override
  Future<void> setPendingAction(
    WidgetSurface surface,
    String? targetEntityId,
  ) async {
    await HomeWidget.saveWidgetData<String>(
      WidgetPlatformContract.pendingActionStorageKey(surface),
      targetEntityId,
      deleteFile: false,
      appGroupId: _appGroupId,
    );
    await _requestUpdate(surface.wireName);
  }

  /// Hands the OS a handle to [callback], the Dart entry point a widget action
  /// broadcast wakes up.
  ///
  /// Without this registration the native receiver starts a Flutter engine and
  /// then has no callback to invoke, so every widget action silently does
  /// nothing — which is indistinguishable, from the home screen, from the widget
  /// being broken. Registered on every launch because the saved handle is only
  /// valid for the build that saved it.
  ///
  /// Kept here so `package:home_widget` stays imported in exactly one file.
  Future<void> registerActionCallback(
    Future<void> Function(Uri? uri) callback,
  ) async {
    await HomeWidget.registerInteractivityCallback(callback);
  }

  /// Asks the OS to re-render the widgets for [surfaceWire] on both platforms.
  ///
  /// An unknown surface wire still requests the iOS reload: the wire name IS the
  /// WidgetKit kind, so it needs no local lookup table to stay correct, whereas
  /// the Android provider class does.
  Future<void> _requestUpdate(String surfaceWire) async {
    await HomeWidget.updateWidget(
      // WidgetKit reloads by widget kind, which the extension sets to the
      // surface wire name.
      iOSName: surfaceWire,
      qualifiedAndroidName: _androidProviderForSurface[surfaceWire],
    );
  }
}
