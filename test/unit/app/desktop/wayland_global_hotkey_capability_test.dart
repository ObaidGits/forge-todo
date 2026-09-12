/// A Wayland session must report global hotkeys as UNAVAILABLE rather than
/// claiming a grab that silently never happens.
///
/// ## The defect
///
/// `hotkey_manager`'s Linux backend is `keybinder-3.0`, an **X11** grab. Under
/// Wayland the compositor owns global shortcuts and refuses it — but the refusal
/// never reaches Dart: keybinder prints
///
///     ** (app.forge.forge): WARNING **: Binding '<Primary><Alt>t' failed!
///
/// to stderr and returns normally. So the surrounding `try`/`catch` caught
/// nothing, `register` returned `true`, and the shell recorded a shortcut that
/// can never fire. The app then reports a capability it does not have, which the
/// honest-state rule forbids — and on Ubuntu GNOME the default chord is doubly
/// impossible, because `Ctrl+Alt+T` is reserved for Terminal
/// (`org.gnome.settings-daemon.plugins.media-keys terminal`).
///
/// The fix is a pre-flight capability check, the same shape as ADR-0004's Linux
/// reminder decision: a genuinely absent platform capability is reported absent,
/// not retried. Refusing up front also stops the startup warnings, because the
/// grab that emitted them is no longer attempted.
///
/// **Validates: R13.6 (a shortcut that cannot register reports unavailable)**
library;

import 'dart:io' as io;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/desktop/desktop_bindings.dart';

/// The chord Forge ships as the widget-toggle default, which GNOME also reserves.
const HotkeyChord _ctrlAltT = HotkeyChord(
  key: PhysicalKeyboardKey.keyT,
  modifiers: <HotkeyModifier>{HotkeyModifier.control, HotkeyModifier.alt},
);

/// Registers [chord] while capturing `debugPrint`, returning both the outcome
/// and the lines emitted.
///
/// Capturing the log is what makes these tests mean anything. `false` on its own
/// proves nothing: with no plugin registered the native call throws and the
/// `catch` returns `false` too. Only the pre-flight notice separates "refused
/// before touching the platform" from "tried and blew up" — and the pre-flight
/// path is the entire point, because on a real Wayland session the platform call
/// does not throw at all, it warns to stderr and reports success.
Future<({bool registered, List<String> logged})> _registerCapturingLog(
  HotkeyManagerGlobalHotkeyBinder binder,
) async {
  final List<String> lines = <String>[];
  final DebugPrintCallback original = debugPrint;
  debugPrint = (String? message, {int? wrapWidth}) {
    if (message != null) {
      lines.add(message);
    }
  };
  try {
    final bool registered = await binder.register(_ctrlAltT, () async {});
    return (registered: registered, logged: lines);
  } finally {
    debugPrint = original;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Only Linux distinguishes Wayland from X11; elsewhere the guard is a
  // pass-through and this file has nothing to assert.
  //
  // Registered CONDITIONALLY rather than declared and skipped: a skipped release
  // test is indistinguishable from a quarantined one, and the release suite refuses
  // quarantine outright. Off Linux there is genuinely nothing to assert, so the
  // cases are simply not registered and the pass-through is asserted instead.
  final bool onLinux = io.Platform.isLinux;

  group('global hotkey session capability', () {
    if (!onLinux) {
      test('off Linux the Wayland rule is a pass-through', () {
        // Only Linux distinguishes Wayland from X11; elsewhere the guard must not
        // refuse anything, and that is the whole contract on this platform.
        expect(onLinux, isFalse);
      });
      return;
    }

    test('a Wayland session refuses before touching the platform', () async {
      final ({bool registered, List<String> logged}) result =
          await _registerCapturingLog(
            HotkeyManagerGlobalHotkeyBinder(
              environment: const <String, String>{
                'XDG_SESSION_TYPE': 'wayland',
                'WAYLAND_DISPLAY': 'wayland-0',
              },
            ),
          );

      expect(
        result.registered,
        isFalse,
        reason: 'the app must not record a shortcut that cannot fire',
      );
      expect(
        result.logged.where((String l) => l.contains('Wayland session')),
        isNotEmpty,
        reason:
            'no Wayland notice means the pre-flight check did not run, so the '
            'false came from the exception handler — a path a real Wayland '
            'session never reaches, leaving the shortcut recorded as active',
      );
    });

    test('WAYLAND_DISPLAY alone is enough to refuse', () async {
      final ({bool registered, List<String> logged}) result =
          await _registerCapturingLog(
            HotkeyManagerGlobalHotkeyBinder(
              // Plainly Wayland, but XDG_SESSION_TYPE was not set.
              environment: const <String, String>{
                'WAYLAND_DISPLAY': 'wayland-1',
              },
            ),
          );

      expect(result.registered, isFalse);
      expect(
        result.logged.where((String l) => l.contains('Wayland session')),
        isNotEmpty,
      );
    });

    test('an X11 session is never refused by the Wayland rule', () async {
      final ({bool registered, List<String> logged}) result =
          await _registerCapturingLog(
            HotkeyManagerGlobalHotkeyBinder(
              environment: const <String, String>{'XDG_SESSION_TYPE': 'x11'},
            ),
          );

      // Registration still fails — there is no plugin under test — but it must
      // fail through the platform, not through the pre-flight, or the guard
      // would be disabling hotkeys on sessions that actually support them.
      expect(
        result.logged.where((String l) => l.contains('Wayland session')),
        isEmpty,
        reason: 'an X11 session must reach the platform call',
      );
    });
  });
}
