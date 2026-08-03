import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/desktop/desktop_bindings.dart';

/// Unit tests for the [DesktopShell] global-hotkey wiring (task §6).
///
/// These exercise the [GlobalHotkeyBinder] abstraction directly (no plugins,
/// no real window/tray) so they run headless on the Dart VM: the shell must
/// register the toggle hotkey, route it to `onToggleWidget`, honor the
/// enable/disable Settings preference, and degrade without crashing when the
/// platform refuses the global grab.
void main() {
  // start() attaches the tray/window listeners, which register plugin
  // method-call handlers; the test binding provides the binary messenger those
  // need. The plugin calls themselves are best-effort and no-op under test.
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DesktopShell global hotkey', () {
    late _FakeHotkeyBinder binder;
    late DesktopShell shell;
    late int toggleCount;
    late int captureCount;

    DesktopShellActions actions() => DesktopShellActions(
      onOpenFull: () async {},
      onToggleWidget: () async => toggleCount++,
      onQuickAdd: () async {},
      onCapture: () async => captureCount++,
      onClose: () async {},
      onQuit: () async {},
    );

    setUp(() {
      toggleCount = 0;
      captureCount = 0;
      binder = _FakeHotkeyBinder();
      shell = DesktopShell(hotkeys: binder);
      shell.bind(actions());
    });

    test(
      'given_enabled_when_applied_then_registers_and_routes_toggle',
      () async {
        await shell.applyHotkeyEnabled(true);

        expect(binder.registerCalls, 1);
        expect(binder.onToggle, isNotNull);

        await binder.onToggle!();
        expect(toggleCount, 1);
      },
    );

    test('given_disabled_when_applied_then_unregisters', () async {
      await shell.applyHotkeyEnabled(true);
      await shell.applyHotkeyEnabled(false);

      expect(binder.unregisterCalls, 1);
    });

    test(
      'given_already_registered_when_enabled_again_then_no_duplicate',
      () async {
        await shell.applyHotkeyEnabled(true);
        await shell.applyHotkeyEnabled(true);

        expect(binder.registerCalls, 1);
      },
    );

    test(
      'given_registration_fails_when_enabled_then_degrades_and_retries',
      () async {
        binder.succeed = false;
        await shell.applyHotkeyEnabled(true);
        expect(binder.registerCalls, 1);

        // Not registered, so a later enable retries rather than short-circuiting.
        binder.succeed = true;
        await shell.applyHotkeyEnabled(true);
        expect(binder.registerCalls, 2);

        await binder.onToggle!();
        expect(toggleCount, 1);
      },
    );

    test('given_binder_throws_when_enabled_then_never_crashes', () async {
      binder.throwOnRegister = true;
      await expectLater(shell.applyHotkeyEnabled(true), completes);
    });

    test(
      'given_capture_conflict_when_remapped_then_rejected_and_binding_unchanged',
      () async {
        // The shared registry owns both hotkeys; remapping capture onto the
        // toggle combination must be rejected, not silently applied (R13.7).
        final HotkeyChord captureBefore = shell.registry.captureChord;

        final HotkeyRemapResult result = await shell.remap(
          HotkeyRole.capture,
          shell.registry.toggleChord,
        );

        expect(result.accepted, isFalse);
        expect(result.conflictingRole, HotkeyRole.toggle);
        expect(shell.registry.captureChord, captureBefore);
      },
    );

    test(
      'given_started_when_capture_pressed_then_registers_and_routes',
      () async {
        await shell.start();

        // The capture hotkey is registered once at startup (R13.1) on its own
        // combination, distinct from the toggle.
        expect(shell.captureHotkeyRegistered, isTrue);
        final Future<void> Function()? onCapture = binder.callbackFor(
          shell.registry.captureChord,
        );
        expect(onCapture, isNotNull);

        await onCapture!();
        expect(captureCount, 1);
        // The capture press does not toggle the widget.
        expect(toggleCount, 0);
      },
    );

    test(
      'given_capture_grab_refused_when_started_then_reports_unavailable',
      () async {
        // Model Wayland / no-keybinder: the grab is refused for every chord. The
        // capability is reported unavailable and nothing crashes (R13.6).
        binder.succeed = false;
        await expectLater(shell.start(), completes);

        expect(shell.captureHotkeyRegistered, isFalse);
        expect(shell.toggleHotkeyRegistered, isFalse);
      },
    );
  });
}

/// A plugin-free [GlobalHotkeyBinder] test double that records calls per chord
/// and lets the test drive the registered callbacks.
final class _FakeHotkeyBinder implements GlobalHotkeyBinder {
  bool succeed = true;
  bool throwOnRegister = false;
  int unregisterCalls = 0;
  final Map<HotkeyChord, Future<void> Function()> _callbacks =
      <HotkeyChord, Future<void> Function()>{};

  /// The number of times the toggle chord was (re)registered.
  int get registerCalls =>
      _registerCalls[SharedHotkeyRegistry.defaultToggleChord] ?? 0;
  final Map<HotkeyChord, int> _registerCalls = <HotkeyChord, int>{};

  /// The currently registered toggle callback (null when not registered).
  Future<void> Function()? get onToggle =>
      _callbacks[SharedHotkeyRegistry.defaultToggleChord];

  /// The callback registered for an arbitrary [chord] (null when not bound).
  Future<void> Function()? callbackFor(HotkeyChord chord) => _callbacks[chord];

  @override
  Future<bool> register(
    HotkeyChord chord,
    Future<void> Function() onPressed,
  ) async {
    _registerCalls[chord] = (_registerCalls[chord] ?? 0) + 1;
    if (throwOnRegister) {
      throw StateError('register failed');
    }
    if (succeed) {
      _callbacks[chord] = onPressed;
    }
    return succeed;
  }

  @override
  Future<void> unregister(HotkeyChord chord) async {
    unregisterCalls++;
    _callbacks.remove(chord);
  }
}
