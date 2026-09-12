/// Whether a physical keyboard is actually available to the user
/// (NFR-A11Y-003, `UXR-A11Y-005`).
///
/// Forge binds its shortcuts on every platform, which is correct — an Android
/// tablet in a keyboard folio and an iPad with a Magic Keyboard both use them.
/// What was wrong is that the app also *advertised* them everywhere: the
/// keyboard-shortcuts cheatsheet action, the shortcut remap tile, and the
/// "Press Control or Command + Z to undo" hint were rendered unconditionally.
///
/// On a phone that is clutter, and in one place it is an accessibility defect:
/// the undo hint is part of an accessible description, so TalkBack read out an
/// instruction to press a key that does not exist on the device.
///
/// Platform alone is the wrong test (it would hide the hints from a tablet that
/// really does have a keyboard) and so is "is this a touch device" (desktops have
/// touchscreens). This detects the capability instead:
///
///  * Desktop targets are treated as keyboard-capable immediately — the shortcut
///    is the primary interaction there and must be discoverable before the user
///    has pressed anything.
///  * Elsewhere it starts false and latches true the first time a real key event
///    arrives from a physical keyboard, or when one is already being held.
///
/// Latching is deliberate: hints must not flicker away between keystrokes, and a
/// keyboard that was present once is almost certainly still present.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Publishes [available] to the subtree. Read it with
/// [ForgeKeyboardCapability.of].
final class ForgeKeyboardCapability extends InheritedWidget {
  const ForgeKeyboardCapability({
    required this.available,
    required super.child,
    super.key,
  });

  /// Whether a physical keyboard is available.
  final bool available;

  /// Whether a physical keyboard is available to the subtree.
  ///
  /// Defaults to `true` when no [ForgeKeyboardCapabilityScope] is mounted, so a
  /// surface rendered in isolation (a widget test, the component gallery) keeps
  /// showing shortcut affordances rather than silently losing them.
  static bool of(BuildContext context) {
    final ForgeKeyboardCapability? scope = context
        .dependOnInheritedWidgetOfExactType<ForgeKeyboardCapability>();
    return scope?.available ?? true;
  }

  @override
  bool updateShouldNotify(ForgeKeyboardCapability oldWidget) =>
      oldWidget.available != available;
}

/// Detects physical-keyboard availability and publishes it via
/// [ForgeKeyboardCapability].
///
/// Mount once, above the app shell.
final class ForgeKeyboardCapabilityScope extends StatefulWidget {
  const ForgeKeyboardCapabilityScope({
    required this.child,
    this.platformOverride,
    super.key,
  });

  final Widget child;

  /// Overrides the ambient platform. Tests use it to exercise the mobile branch
  /// deterministically; production callers omit it.
  final TargetPlatform? platformOverride;

  @override
  State<ForgeKeyboardCapabilityScope> createState() =>
      _ForgeKeyboardCapabilityScopeState();
}

class _ForgeKeyboardCapabilityScopeState
    extends State<ForgeKeyboardCapabilityScope> {
  late bool _available;
  bool _handlerAdded = false;

  @override
  void initState() {
    super.initState();
    _available = _assumedAvailable;
    if (!_available) {
      // A key already held at startup (for example, launching via a keyboard
      // shortcut) is proof enough without waiting for the next press.
      if (HardwareKeyboard.instance.physicalKeysPressed.isNotEmpty) {
        _available = true;
      } else {
        HardwareKeyboard.instance.addHandler(_onKey);
        _handlerAdded = true;
      }
    }
  }

  /// Desktop targets are keyboard-first, so their shortcuts must be advertised
  /// before any key is pressed.
  bool get _assumedAvailable {
    final TargetPlatform platform =
        widget.platformOverride ?? defaultTargetPlatform;
    return platform == TargetPlatform.linux ||
        platform == TargetPlatform.macOS ||
        platform == TargetPlatform.windows;
  }

  /// Never consumes the event — this only observes. Returning true here would
  /// swallow every keystroke in the app.
  bool _onKey(KeyEvent event) {
    if (!_available && event is KeyDownEvent) {
      _removeHandler();
      if (mounted) {
        setState(() => _available = true);
      } else {
        _available = true;
      }
    }
    return false;
  }

  void _removeHandler() {
    if (_handlerAdded) {
      HardwareKeyboard.instance.removeHandler(_onKey);
      _handlerAdded = false;
    }
  }

  @override
  void dispose() {
    _removeHandler();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      ForgeKeyboardCapability(available: _available, child: widget.child);
}
