/// The stable app <-> native widget-container contract (R-WIDGET-001/002/003).
///
/// This is the single source of truth for the string constants shared between
/// the Dart app and the native home-screen widgets (Android app widgets and the
/// iOS WidgetKit extension). The native code intentionally hard-codes the SAME
/// literals; changing a value here is a coordinated cross-platform change and
/// MUST be mirrored in:
///
///   * Android: `android/app/src/main/kotlin/app/forge/forge/widgets/`
///   * iOS:     `ios/ForgeWidgets/` and the Runner host plugin
///
/// Keeping the contract in one pure-Dart place lets Dart tests assert the
/// values the native side depends on, so a drift is caught in the fast test
/// tier rather than only on a device (testing.md §10).
library;

import 'package:forge/features/widgets/domain/widget_surface.dart';

/// The stable app <-> native widget contract.
abstract final class WidgetPlatformContract {
  /// The platform method channel the app uses to publish/clear snapshots to the
  /// native shared container. The native host handler listens on this name.
  static const String hostChannel = 'app.forge.forge/widget_host';

  /// Method: publish a canonical snapshot for one surface.
  /// Arguments: `{ 'surface': <wire>, 'payload': <canonical json> }`.
  static const String methodPublish = 'publish';

  /// Method: clear the snapshot for one surface.
  /// Arguments: `{ 'surface': <wire> }`.
  static const String methodClear = 'clear';

  /// Method: publish the shared bridge secret to the native container so it can
  /// sign outbound widget intents. Arguments: `{ 'secret': <string> }`.
  ///
  /// The secret is written to the same private shared storage the snapshots use
  /// and is never synced. Hardening this behind a platform keystore is tracked
  /// as a device follow-up (MANUAL-WIDGET-SECRET).
  static const String methodPublishSecret = 'publishSecret';

  /// Method: read the text a native capture surface staged for one intent, then
  /// forget it. Arguments: `{ 'key': <staging key> }`; returns the text or null.
  ///
  /// Captured text is staged in the app's own private container rather than
  /// carried in the intent URI. A `forge://widget/intent?...` link travels
  /// through a PendingIntent and the OS work queue, so putting the user's words
  /// in it would write note content into places Forge does not control — and
  /// would make the signed canonical payload variable-length. The intent instead
  /// names an opaque one-shot key (R-WIDGET-004 content minimization).
  static const String methodTakeStagedCapture = 'takeStagedCapture';

  /// Method: mark one row of one surface as having a tap in flight, or clear the
  /// marker. Arguments: `{ 'surface': <wire>, 'target': <id>|null }`.
  ///
  /// A widget tap commits through a background worker, which is fast but not
  /// instant. Without this the row looks unchanged and the user taps again. The
  /// marker renders as an explicit in-flight state — never as a completed one,
  /// because the write has not committed yet (R-WIDGET-003 honesty).
  static const String methodSetPendingAction = 'setPendingAction';

  /// The URI scheme every widget-originated deep link uses.
  static const String deepLinkScheme = 'forge';

  /// The URI host that namespaces all widget deep links.
  static const String deepLinkHost = 'widget';

  /// Path for an authenticated widget action (a tap that mutates data).
  static const String deepLinkActionPath = 'intent';

  /// Path for a plain "open this surface in the app" deep link (no mutation),
  /// e.g. tapping the Quick Note widget opens secure capture.
  static const String deepLinkOpenPath = 'open';

  /// Query parameter names, aligned with the intent canonical payload fields.
  static const String paramAction = 'action';
  static const String paramIntentId = 'intent_id';
  static const String paramIssuedAt = 'issued_at_utc_micros';
  static const String paramProfileId = 'profile_id';
  static const String paramSurface = 'surface';
  static const String paramTarget = 'target_entity_id';
  static const String paramToken = 'token';

  /// Storage key for a surface's canonical snapshot, shared with native.
  ///
  /// Android writes this key into the `forge_widgets` `SharedPreferences` file;
  /// iOS writes it into the app-group `UserDefaults` suite. The native readers
  /// use the identical key so a snapshot the app publishes is the snapshot the
  /// widget renders.
  static String snapshotStorageKey(WidgetSurface surface) =>
      'forge.widget.snapshot.${surface.wireName}';

  /// Storage key for the shared bridge secret.
  static const String secretStorageKey = 'forge.widget.secret';

  /// Storage key prefix for text a native capture surface staged for one intent.
  /// The suffix is the opaque staging key the intent carries as its target.
  static String stagedCaptureStorageKey(String stagingKey) =>
      'forge.widget.capture.$stagingKey';

  /// Storage key for the row of [surface] whose tap is currently in flight.
  static String pendingActionStorageKey(WidgetSurface surface) =>
      'forge.widget.pending.${surface.wireName}';

  /// Android private SharedPreferences file backing the shared container.
  static const String androidPreferencesName = 'forge_widgets';

  /// iOS app-group identifier backing the shared container. The app and the
  /// widget extension must both declare this App Group entitlement (device
  /// follow-up MANUAL-WIDGET-IOS-APPGROUP).
  static const String iosAppGroup = 'group.app.forge.forge.widgets';
}
