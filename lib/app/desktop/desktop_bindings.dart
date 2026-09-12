import 'dart:async';
import 'dart:io' as io;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:forge/app/desktop/autostart_controller.dart';
import 'package:forge/app/desktop/close_behavior.dart';
import 'package:forge/app/desktop/desktop_widget_preferences.dart';
import 'package:forge/app/desktop/desktop_window_manager.dart';
import 'package:forge/app/desktop/window_state.dart';
import 'package:hotkey_manager/hotkey_manager.dart';
import 'package:launch_at_startup/launch_at_startup.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

// NOTE (global hotkey, task §6): the summon/toggle hotkey is implemented via
// `hotkey_manager`, whose Linux plugin needs the system `keybinder-3.0`
// development package at build time (now installed here). The hotkey stays
// abstracted behind [GlobalHotkeyBinder]: the default [NoopGlobalHotkeyBinder]
// keeps tests/headless/mobile safe, and the desktop composition root wires the
// real [HotkeyManagerGlobalHotkeyBinder] (Ctrl+Alt+T -> onToggle). Registration
// is best-effort: under Wayland or without a keybinder runtime it is caught and
// degrades to the no-op behavior. Tray + Settings still toggle the widget, so
// the feature is fully usable even when the global hotkey cannot register.

/// Concrete desktop-shell bindings over `window_manager`, `tray_manager`,
/// `hotkey_manager`, and `launch_at_startup`.
///
/// Everything here is desktop-only and MUST NOT be constructed on Android/iOS
/// (the plugin Dart APIs compile everywhere but the native channels do not
/// exist on mobile). Callers guard construction by platform. Each operation is
/// best-effort: a missing capability degrades gracefully and never crashes the
/// single-engine app that owns the encrypted DatabaseRuntime writer lock.

/// Detects the desktop windowing environment so the shell can disclose limited
/// capabilities (e.g. always-on-top under Wayland) rather than pretend.
abstract final class DesktopEnvironment {
  /// True when running under a Wayland session, where a client cannot reliably
  /// force always-on-top or absolute positioning (task platform notes).
  static bool get isWayland {
    if (kIsWeb || !io.Platform.isLinux) {
      return false;
    }
    final Map<String, String> env = io.Platform.environment;
    if ((env['WAYLAND_DISPLAY'] ?? '').isNotEmpty) {
      return true;
    }
    return (env['XDG_SESSION_TYPE'] ?? '').toLowerCase() == 'wayland';
  }
}

/// The tray asset paths (registered in pubspec `assets/tray/`).
abstract final class DesktopTrayAssets {
  static String get iconPath => io.Platform.isWindows
      ? 'assets/tray/forge_tray.ico'
      : 'assets/tray/forge_tray.png';
}

/// Initializes `window_manager` before the first frame: applies the initial
/// titled geometry, prevents the raw OS close so the shell can decide
/// hide-to-tray vs quit, and clears any stale global hotkeys. Safe to call once
/// from `main` on desktop only.
Future<void> initializeDesktopWindowManager() async {
  await windowManager.ensureInitialized();
  final WindowOptions options = WindowOptions(
    size: Size(WindowState.initial.width, WindowState.initial.height),
    minimumSize: const Size(WindowState.minWidth, WindowState.minHeight),
    center: true,
    title: 'Forge',
    titleBarStyle: TitleBarStyle.normal,
  );
  await windowManager.waitUntilReadyToShow(options, () async {
    await windowManager.show();
    await windowManager.focus();
  });
  // Intercept the window-close button so it can hide to tray when the user
  // opted in (WindowListener.onWindowClose fires instead of a hard quit).
  await windowManager.setPreventClose(true);
}

/// A modifier key that can participate in a global-hotkey combination. Kept as
/// a plugin-free enum so [HotkeyChord] and [SharedHotkeyRegistry] are fully
/// unit-testable without touching `hotkey_manager`.
enum HotkeyModifier { control, alt, shift, meta }

/// An immutable global-hotkey combination (a physical key plus its modifiers).
///
/// Value equality (over the key and the *unordered* modifier set) is what lets
/// the [SharedHotkeyRegistry] detect a conflict between the capture and
/// widget-toggle bindings, and lets the concrete binder key its registrations.
@immutable
final class HotkeyChord {
  const HotkeyChord({required this.key, required this.modifiers});

  final PhysicalKeyboardKey key;
  final Set<HotkeyModifier> modifiers;

  /// Two chords conflict when they are the same physical key with the same set
  /// of modifiers — i.e. they would grab the same OS combination.
  bool conflictsWith(HotkeyChord other) =>
      key == other.key && setEquals(modifiers, other.modifiers);

  /// A short human-readable label (e.g. `Ctrl+Alt+T`) for disclosure copy.
  String get label {
    final List<String> parts = <String>[
      if (modifiers.contains(HotkeyModifier.control)) 'Ctrl',
      if (modifiers.contains(HotkeyModifier.alt)) 'Alt',
      if (modifiers.contains(HotkeyModifier.shift)) 'Shift',
      if (modifiers.contains(HotkeyModifier.meta)) 'Meta',
      _keyLabel(key),
    ];
    return parts.join('+');
  }

  static String _keyLabel(PhysicalKeyboardKey key) {
    final String? name = key.debugName;
    if (name == null || name.isEmpty) {
      return 'Key';
    }
    // debugName is like "Key T"; keep the trailing token for a compact label.
    final List<String> tokens = name.split(' ');
    return tokens.isEmpty ? name : tokens.last;
  }

  @override
  bool operator ==(Object other) =>
      other is HotkeyChord &&
      key == other.key &&
      setEquals(modifiers, other.modifiers);

  @override
  int get hashCode => Object.hash(key, Object.hashAllUnordered(modifiers));
}

/// The two logical global hotkeys Forge owns.
enum HotkeyRole {
  /// Toggles the sticky desktop widget (Ctrl+Alt+T by default; task §6).
  toggle,

  /// Opens quick capture from anywhere (Ctrl+Alt+N by default; R13).
  capture,
}

/// The outcome of a remap request against the [SharedHotkeyRegistry].
enum HotkeyRemapStatus { accepted, rejectedConflict }

/// The result of assigning a new chord to a hotkey role.
@immutable
final class HotkeyRemapResult {
  const HotkeyRemapResult(this.status, {this.conflictingRole});

  final HotkeyRemapStatus status;

  /// When [status] is [HotkeyRemapStatus.rejectedConflict], the role already
  /// holding the requested chord (so the UI can name the conflict).
  final HotkeyRole? conflictingRole;

  bool get accepted => status == HotkeyRemapStatus.accepted;
  bool get rejected => status == HotkeyRemapStatus.rejectedConflict;
}

/// The single shared registry that owns BOTH global hotkeys — the widget-toggle
/// and the quick-capture shortcut — and guarantees the two can never be bound
/// to the same combination (R13.1, R13.7).
///
/// It is pure data + policy (no plugins), so the conflict-rejection rule is
/// fully unit-testable. A remap that would collide with the other role's chord
/// is rejected and the current binding is left untouched — the registry never
/// silently overrides an existing binding.
final class SharedHotkeyRegistry {
  SharedHotkeyRegistry({HotkeyChord? toggle, HotkeyChord? capture})
    : _toggle = toggle ?? defaultToggleChord,
      _capture = capture ?? defaultCaptureChord {
    assert(
      !_toggle.conflictsWith(_capture),
      'The toggle and capture hotkeys must not share a combination.',
    );
  }

  /// The default widget-toggle hotkey: Ctrl+Alt+T (task §6).
  static const HotkeyChord defaultToggleChord = HotkeyChord(
    key: PhysicalKeyboardKey.keyT,
    modifiers: <HotkeyModifier>{HotkeyModifier.control, HotkeyModifier.alt},
  );

  /// The default quick-capture hotkey: Ctrl+Alt+N (R13).
  static const HotkeyChord defaultCaptureChord = HotkeyChord(
    key: PhysicalKeyboardKey.keyN,
    modifiers: <HotkeyModifier>{HotkeyModifier.control, HotkeyModifier.alt},
  );

  HotkeyChord _toggle;
  HotkeyChord _capture;

  HotkeyChord get toggleChord => _toggle;
  HotkeyChord get captureChord => _capture;

  HotkeyChord chordFor(HotkeyRole role) =>
      role == HotkeyRole.toggle ? _toggle : _capture;

  /// Assigns [chord] to [role]. Rejects (without changing anything) when the
  /// chord already belongs to the other role, indicating the conflict.
  HotkeyRemapResult remap(HotkeyRole role, HotkeyChord chord) =>
      role == HotkeyRole.toggle ? remapToggle(chord) : remapCapture(chord);

  /// Assigns a new widget-toggle chord, rejecting a conflict with capture.
  HotkeyRemapResult remapToggle(HotkeyChord chord) {
    if (chord.conflictsWith(_capture)) {
      return const HotkeyRemapResult(
        HotkeyRemapStatus.rejectedConflict,
        conflictingRole: HotkeyRole.capture,
      );
    }
    _toggle = chord;
    return const HotkeyRemapResult(HotkeyRemapStatus.accepted);
  }

  /// Assigns a new quick-capture chord, rejecting a conflict with toggle.
  HotkeyRemapResult remapCapture(HotkeyChord chord) {
    if (chord.conflictsWith(_toggle)) {
      return const HotkeyRemapResult(
        HotkeyRemapStatus.rejectedConflict,
        conflictingRole: HotkeyRole.toggle,
      );
    }
    _capture = chord;
    return const HotkeyRemapResult(HotkeyRemapStatus.accepted);
  }
}

/// Binds a global (system-wide) hotkey [HotkeyChord] to a callback. The default
/// is a no-op because the Linux `hotkey_manager` plugin needs `keybinder-3.0`,
/// which is unavailable in some builds (see the note at the top of this file).
/// Swap in a real binder on platforms where the hotkey plugin is available.
abstract interface class GlobalHotkeyBinder {
  /// Registers [chord] to invoke [onPressed]. Best-effort; returns false when
  /// the platform/build cannot register a global shortcut.
  Future<bool> register(HotkeyChord chord, Future<void> Function() onPressed);

  /// Removes the registration for [chord], if any.
  Future<void> unregister(HotkeyChord chord);
}

/// The default global-hotkey binder: does nothing and reports unavailable.
final class NoopGlobalHotkeyBinder implements GlobalHotkeyBinder {
  const NoopGlobalHotkeyBinder();

  @override
  Future<bool> register(
    HotkeyChord chord,
    Future<void> Function() onPressed,
  ) async {
    debugPrint(
      '[forge.desktop] global hotkey unavailable in this build '
      '(no-op binder); use the tray or Settings to toggle.',
    );
    return false;
  }

  @override
  Future<void> unregister(HotkeyChord chord) async {}
}

/// A `hotkey_manager`-backed [GlobalHotkeyBinder] that registers system-wide
/// shortcuts mapped to the widget-mode toggle and quick capture (task §6, R13).
///
/// Desktop-only: [register] is a guarded no-op on web/mobile so the native
/// channels are never touched off desktop. Every step is best-effort — under
/// Wayland (which cannot always grab global shortcuts) or without a
/// `keybinder-3.0` runtime the platform rejects registration; that is caught
/// and degraded to the documented no-op with a logged notice, never a crash.
final class HotkeyManagerGlobalHotkeyBinder implements GlobalHotkeyBinder {
  HotkeyManagerGlobalHotkeyBinder({Map<String, String>? environment})
    : _environment = environment ?? io.Platform.environment;

  /// The process environment, injectable so the Wayland rule is testable
  /// without a compositor.
  final Map<String, String> _environment;

  /// The concrete [HotKey] registered for each chord, kept so it can be
  /// unregistered later ([HotKey] mints a per-instance identifier).
  final Map<HotkeyChord, HotKey> _registered = <HotkeyChord, HotKey>{};

  bool _clearedStale = false;
  bool _loggedUnsupportedSession = false;

  /// True on the desktop platforms Forge ships. Mobile/web must never reach the
  /// hotkey plugin's native channels.
  static bool get _isDesktop {
    if (kIsWeb) {
      return false;
    }
    return io.Platform.isLinux || io.Platform.isWindows || io.Platform.isMacOS;
  }

  /// True when this Linux session cannot support a system-wide key grab.
  ///
  /// `hotkey_manager`'s Linux backend is `keybinder-3.0`, which is an **X11**
  /// grab. Under Wayland the compositor owns global shortcuts and refuses it, so
  /// every registration fails no matter which chord is chosen.
  ///
  /// This has to be a pre-flight capability check rather than an error handler,
  /// because the failure never reaches Dart: keybinder reports it by printing
  /// `Binding '<Primary><Alt>t' failed!` to stderr and returning normally. The
  /// surrounding `try`/`catch` therefore caught nothing, `register` returned
  /// `true`, and the app recorded a shortcut that cannot fire — the app claimed a
  /// capability it did not have, which is the one outcome the honest-state rule
  /// forbids. Refusing up front also removes the startup warnings, since the
  /// grab that produced them is no longer attempted.
  ///
  /// Same shape as ADR-0004's Linux reminder decision: a platform capability that
  /// is genuinely absent is reported absent, not retried.
  bool get _sessionSupportsGlobalGrab {
    if (!io.Platform.isLinux) {
      return true;
    }
    final String sessionType = (_environment['XDG_SESSION_TYPE'] ?? '')
        .toLowerCase();
    final String waylandDisplay = _environment['WAYLAND_DISPLAY'] ?? '';
    return sessionType != 'wayland' && waylandDisplay.isEmpty;
  }

  @override
  Future<bool> register(
    HotkeyChord chord,
    Future<void> Function() onPressed,
  ) async {
    if (!_isDesktop) {
      return false;
    }
    if (!_sessionSupportsGlobalGrab) {
      if (!_loggedUnsupportedSession) {
        _loggedUnsupportedSession = true;
        debugPrint(
          '[forge.desktop] global hotkeys are unavailable on a Wayland '
          'session (keybinder needs an X11 grab); use the tray or Settings.',
        );
      }
      return false;
    }
    try {
      // Clear any stale system registrations (e.g. a previous run that did not
      // shut down cleanly) exactly once, before registering our hotkeys. Doing
      // it once — rather than per register — avoids wiping a sibling hotkey.
      if (!_clearedStale) {
        try {
          await hotKeyManager.unregisterAll();
        } on Object {
          // Nothing to clear or the platform has no session; non-fatal.
        }
        _clearedStale = true;
      }
      final HotKey hotKey = _toHotKey(chord);
      await hotKeyManager.register(
        hotKey,
        keyDownHandler: (HotKey _) => unawaited(onPressed()),
      );
      _registered[chord] = hotKey;
      return true;
    } on Object catch (error) {
      // Wayland or a missing keybinder runtime rejects the grab; degrade to the
      // documented no-op behavior instead of crashing the single-engine app.
      debugPrint(
        '[forge.desktop] global hotkey registration failed ($error); '
        'use the tray or Settings instead.',
      );
      return false;
    }
  }

  @override
  Future<void> unregister(HotkeyChord chord) async {
    if (!_isDesktop) {
      return;
    }
    final HotKey? hotKey = _registered.remove(chord);
    if (hotKey == null) {
      return;
    }
    try {
      await hotKeyManager.unregister(hotKey);
    } on Object {
      // Best-effort: a failed unregister must never crash teardown.
    }
  }

  static HotKey _toHotKey(HotkeyChord chord) => HotKey(
    key: chord.key,
    modifiers: <HotKeyModifier>[
      for (final HotkeyModifier modifier in chord.modifiers)
        _toHotKeyModifier(modifier),
    ],
    scope: HotKeyScope.system,
  );

  static HotKeyModifier _toHotKeyModifier(HotkeyModifier modifier) =>
      switch (modifier) {
        HotkeyModifier.control => HotKeyModifier.control,
        HotkeyModifier.alt => HotKeyModifier.alt,
        HotkeyModifier.shift => HotKeyModifier.shift,
        HotkeyModifier.meta => HotKeyModifier.meta,
      };
}

/// `window_manager`-backed [DesktopWindowManager]: toggles the single window
/// between the full titled app and a small frameless always-on-top sticky.
final class WindowManagerDesktopWindowManager implements DesktopWindowManager {
  const WindowManagerDesktopWindowManager();

  @override
  Future<bool> enterWidgetMode(WidgetWindowSpec spec) async {
    try {
      await windowManager.setMinimumSize(
        const Size(
          DesktopWidgetPreferences.minWidth,
          DesktopWidgetPreferences.minHeight,
        ),
      );
      await windowManager.setTitleBarStyle(
        TitleBarStyle.hidden,
        windowButtonVisibility: false,
      );
      await windowManager.setAsFrameless();
      await windowManager.setSize(Size(spec.width, spec.height));
      await windowManager.setResizable(true);
      await setAlwaysOnTop(spec.alwaysOnTop);
      await setOpacity(spec.opacity);
      await windowManager.setSkipTaskbar(spec.skipTaskbar);
      await windowManager.show();
    } on Object {
      // Best-effort: leave the window as-is if the platform rejected a step.
    }
    // Under Wayland the always-on-top request cannot be honored/verified.
    return !(spec.alwaysOnTop && DesktopEnvironment.isWayland);
  }

  @override
  Future<void> enterFullMode(WindowState restore) async {
    try {
      await windowManager.setAlwaysOnTop(false);
      await windowManager.setOpacity(1.0);
      await windowManager.setTitleBarStyle(TitleBarStyle.normal);
      await windowManager.setSkipTaskbar(false);
      await windowManager.setMinimumSize(
        const Size(WindowState.minWidth, WindowState.minHeight),
      );
      await windowManager.setResizable(true);
      if (restore.x != null && restore.y != null) {
        await windowManager.setBounds(
          Rect.fromLTWH(restore.x!, restore.y!, restore.width, restore.height),
        );
      } else {
        await windowManager.setSize(Size(restore.width, restore.height));
        await windowManager.center();
      }
      await windowManager.show();
      await windowManager.focus();
    } on Object {
      // Best-effort restore.
    }
  }

  @override
  Future<bool> setAlwaysOnTop(bool value) async {
    try {
      await windowManager.setAlwaysOnTop(value);
    } on Object {
      // ignore
    }
    return !(value && DesktopEnvironment.isWayland);
  }

  @override
  Future<void> setOpacity(double opacity) async {
    try {
      await windowManager.setOpacity(opacity);
    } on Object {
      // Opacity is unsupported on some Linux compositors; ignore.
    }
  }

  @override
  Future<void> startResizing() async {
    try {
      // Bottom-right only. A frameless window exposes no OS resize edge, so this
      // is paired with the single grip Forge draws in that corner; offering edges
      // with nothing visible to grab would be a control the user cannot find.
      await windowManager.startResizing(ResizeEdge.bottomRight);
    } on Object {
      // Best-effort: a platform that refuses the grab leaves the size unchanged.
    }
  }

  @override
  Future<void> startDragging() async {
    try {
      await windowManager.startDragging();
    } on Object {
      // ignore
    }
  }

  @override
  Future<void> show() async {
    await windowManager.show();
    await windowManager.focus();
  }

  @override
  Future<void> hide() async => windowManager.hide();

  @override
  Future<bool> isVisible() async {
    try {
      return await windowManager.isVisible();
    } on Object {
      return true;
    }
  }

  @override
  Future<WindowState> currentState() async {
    try {
      final Rect bounds = await windowManager.getBounds();
      return WindowState(
        width: bounds.width,
        height: bounds.height,
        x: bounds.left,
        y: bounds.top,
      );
    } on Object {
      return WindowState.initial;
    }
  }
}

/// `window_manager`-backed [WindowController] for full-window geometry
/// persistence (used by [WindowStateService]).
final class WindowManagerWindowController implements WindowController {
  const WindowManagerWindowController();

  @override
  Future<void> apply(WindowState state) async {
    try {
      if (state.x != null && state.y != null) {
        await windowManager.setBounds(
          Rect.fromLTWH(state.x!, state.y!, state.width, state.height),
        );
      } else {
        await windowManager.setSize(Size(state.width, state.height));
        await windowManager.center();
      }
    } on Object {
      // Best-effort geometry restore.
    }
  }

  @override
  Future<WindowState> current() async {
    try {
      final Rect bounds = await windowManager.getBounds();
      return WindowState(
        width: bounds.width,
        height: bounds.height,
        x: bounds.left,
        y: bounds.top,
      );
    } on Object {
      return WindowState.initial;
    }
  }
}

/// `tray_manager`-backed [TrayController]: manages the system-tray icon and its
/// context menu, and hides/shows/quits the single window. Menu-item routing is
/// handled by the [DesktopShell] listener; this adapter owns icon lifecycle and
/// window visibility so [CloseBehaviorService] can drive it too.
final class TrayManagerTrayController implements TrayController {
  const TrayManagerTrayController();

  @override
  Future<void> ensureVisible() async {
    try {
      await trayManager.setIcon(DesktopTrayAssets.iconPath);
      await trayManager.setToolTip('Forge');
      await trayManager.setContextMenu(buildForgeTrayMenu());
    } on Object {
      // A missing StatusNotifier host (e.g. headless/xvfb) is non-fatal.
    }
  }

  @override
  Future<void> remove() async {
    try {
      await trayManager.destroy();
    } on Object {
      // ignore
    }
  }

  @override
  Future<void> hideWindow() async {
    try {
      await windowManager.setSkipTaskbar(true);
      await windowManager.hide();
    } on Object {
      // ignore
    }
  }

  @override
  Future<void> showWindow() async {
    try {
      await windowManager.setSkipTaskbar(false);
      await windowManager.show();
      await windowManager.focus();
    } on Object {
      // ignore
    }
  }

  @override
  Future<void> quit() async {
    try {
      await trayManager.destroy();
    } on Object {
      // ignore
    }
    await windowManager.setPreventClose(false);
    await windowManager.destroy();
  }
}

/// Stable tray menu-item keys routed by [DesktopShell].
abstract final class TrayMenuKeys {
  static const String openFull = 'open_full';
  static const String toggleWidget = 'toggle_widget';
  static const String quickAdd = 'quick_add';
  static const String quit = 'quit';
}

/// Builds the Forge tray context menu (task §4).
Menu buildForgeTrayMenu() => Menu(
  items: <MenuItem>[
    MenuItem(key: TrayMenuKeys.openFull, label: 'Open Forge'),
    MenuItem(key: TrayMenuKeys.toggleWidget, label: 'Show/Hide widget'),
    MenuItem(key: TrayMenuKeys.quickAdd, label: 'Quick add\u2026'),
    MenuItem.separator(),
    MenuItem(key: TrayMenuKeys.quit, label: 'Quit Forge'),
  ],
);

/// `launch_at_startup`-backed [AutostartController]. Registers Forge to launch
/// at login (Windows registry / `~/.config/autostart` on Linux). Must be
/// [setup] once with the running executable path before use.
final class LaunchAtStartupAutostartController implements AutostartController {
  const LaunchAtStartupAutostartController();

  /// Configures the launcher with the current executable. Call once on desktop
  /// before toggling autostart.
  static void setup() {
    launchAtStartup.setup(
      appName: 'Forge',
      appPath: io.Platform.resolvedExecutable,
    );
  }

  @override
  Future<bool> isEnabled() async {
    try {
      return await launchAtStartup.isEnabled();
    } on Object {
      return false;
    }
  }

  @override
  Future<void> enable() async {
    try {
      await launchAtStartup.enable();
    } on Object {
      // Best-effort; a sandbox may deny autostart registration.
    }
  }

  @override
  Future<void> disable() async {
    try {
      await launchAtStartup.disable();
    } on Object {
      // ignore
    }
  }
}

/// The action callbacks the tray/hotkey/window-close events route to. Set by a
/// widget mounted inside the wired ProviderScope so the shell can reach the
/// Riverpod controllers without owning them.
final class DesktopShellActions {
  const DesktopShellActions({
    required this.onOpenFull,
    required this.onToggleWidget,
    required this.onQuickAdd,
    required this.onCapture,
    required this.onClose,
    required this.onQuit,
  });

  final Future<void> Function() onOpenFull;
  final Future<void> Function() onToggleWidget;
  final Future<void> Function() onQuickAdd;

  /// Handles a global-shortcut capture press: opens+focuses quick capture and
  /// emits exactly one global-shortcut capture request (R13.2, R13.3).
  final Future<void> Function() onCapture;

  /// Handles a window-close request (hide-to-tray vs quit per user preference).
  final Future<void> Function() onClose;
  final Future<void> Function() onQuit;
}

/// Owns the tray listener, the two global hotkeys (widget-toggle and quick
/// capture), and the window-close listener, routing each event to the currently
/// bound [DesktopShellActions].
///
/// Both hotkeys flow through the single shared [SharedHotkeyRegistry], which
/// guarantees they can never collide (R13.1, R13.7). The widget-toggle hotkey
/// defaults to Ctrl+Alt+T (task §6); the quick-capture hotkey to Ctrl+Alt+N
/// (R13). The capture hotkey is registered once at startup.
final class DesktopShell with TrayListener, WindowListener {
  DesktopShell({
    this.hotkeys = const NoopGlobalHotkeyBinder(),
    SharedHotkeyRegistry? registry,
  }) : registry = registry ?? SharedHotkeyRegistry();

  DesktopShellActions? _actions;
  bool _started = false;
  bool _hotkeyRegistered = false;
  bool _captureRegistered = false;

  /// The global-hotkey binder (no-op by default; see the file header note).
  final GlobalHotkeyBinder hotkeys;

  /// The single shared registry owning both global hotkeys and rejecting a
  /// conflicting remap.
  final SharedHotkeyRegistry registry;

  /// Whether the quick-capture global shortcut is currently registered. False
  /// when the platform refused the grab (e.g. Wayland) or the build has no
  /// hotkey plugin — the capability report surfaces this honestly (R13.6).
  bool get captureHotkeyRegistered => _captureRegistered;

  /// Whether the widget-toggle global shortcut is currently registered.
  bool get toggleHotkeyRegistered => _hotkeyRegistered;

  /// Binds the live action callbacks (from the widget tree).
  void bind(DesktopShellActions actions) => _actions = actions;

  void unbind() => _actions = null;

  /// Registers the tray icon+menu, the window listener, and the global hotkey.
  /// Idempotent and best-effort.
  Future<void> start() async {
    if (_started) {
      return;
    }
    _started = true;
    trayManager.addListener(this);
    windowManager.addListener(this);
    try {
      await trayManager.setIcon(DesktopTrayAssets.iconPath);
      await trayManager.setToolTip('Forge');
      await trayManager.setContextMenu(buildForgeTrayMenu());
    } on Object {
      // No StatusNotifier host (headless/xvfb) — tray simply won't appear.
    }
    await _registerHotkey();
    // The quick-capture shortcut registers exactly once at startup (R13.1).
    await _registerCapture();
  }

  Future<void> _registerHotkey() async {
    try {
      _hotkeyRegistered = await hotkeys.register(
        registry.toggleChord,
        () async => _dispatch((DesktopShellActions a) => a.onToggleWidget()),
      );
    } on Object {
      // Global hotkey registration can fail without a session; non-fatal.
      _hotkeyRegistered = false;
    }
  }

  Future<void> _registerCapture() async {
    try {
      _captureRegistered = await hotkeys.register(
        registry.captureChord,
        () async => _dispatch((DesktopShellActions a) => a.onCapture()),
      );
    } on Object {
      // A failed capture grab (e.g. Wayland) degrades to unavailable; the app
      // keeps running and reports the shortcut unavailable (R13.6).
      _captureRegistered = false;
    }
  }

  /// Reconciles the widget-toggle hotkey with the user's Settings preference.
  /// Enabling (re)registers the toggle chord; disabling removes it. Best-effort
  /// and idempotent so a failed grab (e.g. Wayland) simply leaves it inactive.
  Future<void> applyHotkeyEnabled(bool enabled) async {
    if (enabled) {
      if (!_hotkeyRegistered) {
        await _registerHotkey();
      }
    } else {
      try {
        await hotkeys.unregister(registry.toggleChord);
      } on Object {
        // ignore
      }
      _hotkeyRegistered = false;
    }
  }

  /// Reassigns a global hotkey to a new [chord] through the shared registry,
  /// rejecting a combination already held by the other hotkey rather than
  /// silently overriding it (R13.7). On acceptance the OS registration is
  /// moved to the new chord (best-effort); on rejection nothing changes.
  Future<HotkeyRemapResult> remap(HotkeyRole role, HotkeyChord chord) async {
    final HotkeyChord previous = registry.chordFor(role);
    final HotkeyRemapResult result = registry.remap(role, chord);
    if (!result.accepted) {
      return result;
    }
    // Re-register the moved hotkey so the OS grabs the new combination.
    try {
      await hotkeys.unregister(previous);
    } on Object {
      // ignore
    }
    switch (role) {
      case HotkeyRole.toggle:
        if (_hotkeyRegistered) {
          await _registerHotkey();
        }
      case HotkeyRole.capture:
        if (_captureRegistered) {
          await _registerCapture();
        }
    }
    return result;
  }

  Future<void> stop() async {
    trayManager.removeListener(this);
    windowManager.removeListener(this);
    try {
      await hotkeys.unregister(registry.toggleChord);
    } on Object {
      // ignore
    }
    try {
      await hotkeys.unregister(registry.captureChord);
    } on Object {
      // ignore
    }
    _hotkeyRegistered = false;
    _captureRegistered = false;
    _started = false;
  }

  // --- TrayListener ---------------------------------------------------------

  void _dispatch(Future<void> Function(DesktopShellActions actions)? action) {
    final DesktopShellActions? actions = _actions;
    if (actions != null && action != null) {
      unawaited(action(actions));
    }
  }

  @override
  void onTrayIconMouseDown() {
    // Left click summons/toggles the widget.
    _dispatch((DesktopShellActions a) => a.onToggleWidget());
  }

  @override
  void onTrayIconRightMouseDown() {
    unawaited(trayManager.popUpContextMenu());
  }

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    switch (menuItem.key) {
      case TrayMenuKeys.openFull:
        _dispatch((DesktopShellActions a) => a.onOpenFull());
      case TrayMenuKeys.toggleWidget:
        _dispatch((DesktopShellActions a) => a.onToggleWidget());
      case TrayMenuKeys.quickAdd:
        _dispatch((DesktopShellActions a) => a.onQuickAdd());
      case TrayMenuKeys.quit:
        _dispatch((DesktopShellActions a) => a.onQuit());
    }
  }

  // --- WindowListener -------------------------------------------------------

  @override
  void onWindowClose() {
    // preventClose is on; decide hide-to-tray vs quit via the bound action.
    _dispatch((DesktopShellActions a) => a.onClose());
  }
}
