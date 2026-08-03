/// Flutter/Riverpod wiring for the global Quick Capture shortcut
/// (`UXR-CAP-011`).
///
/// The pure policy lives in
/// [package:forge/core/ui/global_capture_shortcut.dart]; this
/// adapter supplies everything platform-shaped:
///
///  * the platform default chord (`Ctrl+N` on Linux/Windows, `Cmd+N` on Apple);
///  * the mapping from a [CaptureChord] to Flutter [ShortcutActivator]s so the
///    in-app `Shortcuts` map can bind the resolved chord;
///  * the seed of other Forge command bindings used for duplicate rejection;
///  * the [GlobalCaptureShortcutController] that resolves the state at startup
///    and on settings changes, and drives the desktop-guarded system
///    registration seam.
///
/// The system-wide (works-when-backgrounded) registration is expressed as the
/// [CaptureShortcutRegistrar] seam. The default [NoopCaptureShortcutRegistrar]
/// keeps tests/headless/mobile safe; a desktop composition root can supply a
/// concrete registrar that forwards to the existing `hotkey_manager` binding
/// (see `lib/app/desktop/desktop_bindings.dart`). The in-app `Shortcuts` map is
/// always wired regardless, so Quick Capture responds to the chord whenever the
/// app has focus even when no system registrar is installed.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/ui/global_capture_shortcut.dart';

/// Builds a [CaptureChord] from a Flutter [LogicalKeyboardKey] and modifiers.
CaptureChord captureChordFrom(
  LogicalKeyboardKey key, {
  Set<CaptureModifier> modifiers = const <CaptureModifier>{},
  String? label,
}) => CaptureChord(
  keyId: key.keyId,
  keyLabel: label ?? _defaultKeyLabel(key),
  modifiers: modifiers,
);

String _defaultKeyLabel(LogicalKeyboardKey key) {
  final String name = key.keyLabel;
  if (name.isNotEmpty) {
    return name.toUpperCase();
  }
  final String? debug = key.debugName;
  return debug == null || debug.isEmpty ? 'Key' : debug;
}

/// The platform family used to choose the default primary modifier.
CapturePlatform capturePlatformFor(TargetPlatform platform) =>
    switch (platform) {
      TargetPlatform.macOS || TargetPlatform.iOS => CapturePlatform.apple,
      _ => CapturePlatform.other,
    };

/// The default capture chord: `Cmd+N` on Apple, `Ctrl+N` elsewhere
/// (`UXR-CAP-011`).
CaptureChord defaultCaptureChord(CapturePlatform platform) => captureChordFrom(
  LogicalKeyboardKey.keyN,
  label: 'N',
  modifiers: <CaptureModifier>{
    platform == CapturePlatform.apple
        ? CaptureModifier.meta
        : CaptureModifier.control,
  },
);

/// Every Flutter [ShortcutActivator] that expresses [chord]. A single chord
/// maps to a single activator; the list shape keeps the call site uniform with
/// the multi-binding shell map.
List<ShortcutActivator> captureActivatorsFor(CaptureChord chord) =>
    <ShortcutActivator>[
      SingleActivator(
        LogicalKeyboardKey(chord.keyId),
        control: chord.modifiers.contains(CaptureModifier.control),
        meta: chord.modifiers.contains(CaptureModifier.meta),
        alt: chord.modifiers.contains(CaptureModifier.alt),
        shift: chord.modifiers.contains(CaptureModifier.shift),
      ),
    ];

/// The other Forge command bindings, seeded from the canonical shell shortcuts
/// so a reassignment onto one of them is rejected as a duplicate
/// (`UXR-CAP-011`). Both the `Ctrl` and `Cmd` variants are registered so the
/// duplicate check holds on either desktop family.
List<ForgeCommandBinding> defaultForgeCommandBindings() =>
    <ForgeCommandBinding>[
      ForgeCommandBinding(
        commandId: 'search',
        label: 'Search',
        chord: captureChordFrom(
          LogicalKeyboardKey.keyK,
          label: 'K',
          modifiers: const <CaptureModifier>{CaptureModifier.control},
        ),
      ),
      ForgeCommandBinding(
        commandId: 'search.meta',
        label: 'Search',
        chord: captureChordFrom(
          LogicalKeyboardKey.keyK,
          label: 'K',
          modifiers: const <CaptureModifier>{CaptureModifier.meta},
        ),
      ),
      ForgeCommandBinding(
        commandId: 'commandPalette',
        label: 'Command palette',
        chord: captureChordFrom(
          LogicalKeyboardKey.keyP,
          label: 'P',
          modifiers: const <CaptureModifier>{
            CaptureModifier.control,
            CaptureModifier.shift,
          },
        ),
      ),
      ForgeCommandBinding(
        commandId: 'commandPalette.meta',
        label: 'Command palette',
        chord: captureChordFrom(
          LogicalKeyboardKey.keyP,
          label: 'P',
          modifiers: const <CaptureModifier>{
            CaptureModifier.meta,
            CaptureModifier.shift,
          },
        ),
      ),
      ForgeCommandBinding(
        commandId: 'newNote',
        label: 'New note',
        chord: captureChordFrom(
          LogicalKeyboardKey.keyN,
          label: 'N',
          modifiers: const <CaptureModifier>{
            CaptureModifier.control,
            CaptureModifier.shift,
          },
        ),
      ),
      ForgeCommandBinding(
        commandId: 'newNote.meta',
        label: 'New note',
        chord: captureChordFrom(
          LogicalKeyboardKey.keyN,
          label: 'N',
          modifiers: const <CaptureModifier>{
            CaptureModifier.meta,
            CaptureModifier.shift,
          },
        ),
      ),
    ];

/// The desktop-guarded system-registration seam for the global capture chord.
///
/// A system (works-when-backgrounded) hotkey needs a native channel that does
/// not exist on mobile/web and is best-effort on desktop (Wayland cannot always
/// grab a global shortcut). The default [NoopCaptureShortcutRegistrar] reports
/// unavailable so tests/headless/mobile are safe; a desktop composition root
/// swaps in a concrete registrar that forwards to `hotkey_manager`.
abstract interface class CaptureShortcutRegistrar {
  /// Registers [chord] to invoke [onPressed] system-wide. Returns false when
  /// the platform/build cannot grab a global shortcut.
  Future<bool> register(CaptureChord chord, Future<void> Function() onPressed);

  /// Removes the registration for [chord], if any.
  Future<void> unregister(CaptureChord chord);
}

/// The default registrar: registers nothing and reports unavailable. The in-app
/// `Shortcuts` binding still handles the chord while the app has focus.
final class NoopCaptureShortcutRegistrar implements CaptureShortcutRegistrar {
  const NoopCaptureShortcutRegistrar();

  @override
  Future<bool> register(
    CaptureChord chord,
    Future<void> Function() onPressed,
  ) async => false;

  @override
  Future<void> unregister(CaptureChord chord) async {}
}

/// The resolver seeded with the current platform's other Forge commands.
/// [reserved] is the (optionally overridden) set of OS-reserved /
/// higher-priority bindings; empty by default so the platform default binds.
final Provider<GlobalCaptureShortcutResolver>
globalCaptureShortcutResolverProvider = Provider<GlobalCaptureShortcutResolver>(
  (Ref ref) => GlobalCaptureShortcutResolver(
    forgeCommands: defaultForgeCommandBindings(),
    reserved: ref.watch(reservedCaptureBindingsProvider),
  ),
);

/// OS-reserved / higher-priority bindings consulted during resolution. Empty by
/// default (the platform default binds); a platform integration or a test
/// overrides this to inject a detected conflict.
final Provider<List<ForgeCommandBinding>> reservedCaptureBindingsProvider =
    Provider<List<ForgeCommandBinding>>(
      (Ref ref) => const <ForgeCommandBinding>[],
    );

/// The system-registration seam. Overridden by the desktop composition root.
final Provider<CaptureShortcutRegistrar> captureShortcutRegistrarProvider =
    Provider<CaptureShortcutRegistrar>(
      (Ref ref) => const NoopCaptureShortcutRegistrar(),
    );

/// The resolved global capture shortcut state (`UXR-CAP-011`). Startup
/// resolution uses the platform default chord against the reserved set; the
/// notifier drives reassignment with duplicate rejection.
final NotifierProvider<GlobalCaptureShortcutController, GlobalCaptureShortcut>
globalCaptureShortcutProvider =
    NotifierProvider<GlobalCaptureShortcutController, GlobalCaptureShortcut>(
      GlobalCaptureShortcutController.new,
    );

/// Owns the resolved capture-shortcut state, performs startup/settings conflict
/// detection, and drives the desktop-guarded registration seam (`UXR-CAP-011`).
final class GlobalCaptureShortcutController
    extends Notifier<GlobalCaptureShortcut> {
  /// The last reassignment outcome, exposed so the settings surface can show a
  /// duplicate-rejection message that names the clash without changing state.
  CaptureReassignOutcome? get lastOutcome => _lastOutcome;
  CaptureReassignOutcome? _lastOutcome;

  @override
  GlobalCaptureShortcut build() {
    final CaptureChord defaults = defaultCaptureChord(
      capturePlatformFor(defaultTargetPlatform),
    );
    return ref.read(globalCaptureShortcutResolverProvider).resolve(defaults);
  }

  /// Re-resolves the current chord against the reserved set. Called on a
  /// settings change (or when the platform reports a new OS-reserved binding)
  /// so an existing higher-priority binding wins and Quick Capture becomes
  /// "Not assigned" rather than shadowing it.
  void refreshResolution() {
    final CaptureChord chord =
        state.chord ??
        defaultCaptureChord(capturePlatformFor(defaultTargetPlatform));
    state = ref.read(globalCaptureShortcutResolverProvider).resolve(chord);
  }

  /// Attempts to reassign the capture chord. Duplicate chords (already owned by
  /// another Forge command) are rejected before saving and leave the state
  /// unchanged; an OS-reserved chord resolves to "Not assigned"; otherwise the
  /// chord is bound. Returns the outcome so the caller can message the user.
  CaptureReassignOutcome reassign(CaptureChord chord) {
    final CaptureReassignOutcome outcome = ref
        .read(globalCaptureShortcutResolverProvider)
        .reassign(chord);
    _lastOutcome = outcome;
    final GlobalCaptureShortcut? resolved = outcome.resolved;
    if (resolved != null) {
      state = resolved;
    }
    return outcome;
  }

  /// Resets the capture shortcut to the platform default and re-resolves it.
  CaptureReassignOutcome resetToDefault() =>
      reassign(defaultCaptureChord(capturePlatformFor(defaultTargetPlatform)));
}
