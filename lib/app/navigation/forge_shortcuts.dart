import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge/app/capture/global_capture_shortcut_providers.dart';
import 'package:forge/core/ui/global_capture_shortcut.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

// ---------------------------------------------------------------------------
// Shell intents. One shared definition so the app-shell Shortcuts map, the
// desktop menu bar, and the shortcuts help dialog never drift (ux-design §4,
// R-SEARCH-004: quick capture reachable from every main route).
// ---------------------------------------------------------------------------

final class SearchIntent extends Intent {
  const SearchIntent();
}

final class QuickCaptureIntent extends Intent {
  const QuickCaptureIntent();
}

final class NewNoteIntent extends Intent {
  const NewNoteIntent();
}

final class ShowShortcutsIntent extends Intent {
  const ShowShortcutsIntent();
}

final class CommandPaletteIntent extends Intent {
  const CommandPaletteIntent();
}

/// The non-capture shell shortcuts, bound on every platform.
///
/// Both the Control (Windows/Linux) and Meta/Command (macOS) chords are
/// registered for each action so the same shell works across desktop platforms
/// without per-platform branching. The Quick Capture chord is *not* included
/// here: it is resolved at runtime (`UXR-CAP-011`) so a conflicting binding can
/// leave capture "Not assigned" without removing the other shortcuts.
const Map<ShortcutActivator, Intent> _baseForgeShortcuts =
    <ShortcutActivator, Intent>{
      SingleActivator(LogicalKeyboardKey.keyK, control: true): SearchIntent(),
      SingleActivator(LogicalKeyboardKey.keyK, meta: true): SearchIntent(),
      SingleActivator(LogicalKeyboardKey.keyN, control: true, shift: true):
          NewNoteIntent(),
      SingleActivator(LogicalKeyboardKey.keyN, meta: true, shift: true):
          NewNoteIntent(),
      SingleActivator(LogicalKeyboardKey.slash, shift: true):
          ShowShortcutsIntent(),
      SingleActivator(LogicalKeyboardKey.keyP, control: true, shift: true):
          CommandPaletteIntent(),
      SingleActivator(LogicalKeyboardKey.keyP, meta: true, shift: true):
          CommandPaletteIntent(),
    };

/// The canonical desktop shortcut map with Quick Capture bound to the default
/// `Ctrl+N` / `Cmd+N` chord on both desktop families (`UXR-CAP-011`). Used as
/// the default when no resolved capture state is supplied.
const Map<ShortcutActivator, Intent>
forgeShortcuts = <ShortcutActivator, Intent>{
  ..._baseForgeShortcuts,
  SingleActivator(LogicalKeyboardKey.keyN, control: true): QuickCaptureIntent(),
  SingleActivator(LogicalKeyboardKey.keyN, meta: true): QuickCaptureIntent(),
};

/// Builds the shell shortcut map for a resolved capture-shortcut state
/// (`UXR-CAP-011`).
///
/// When Quick Capture is assigned, its chord is bound to [QuickCaptureIntent].
/// When it is "Not assigned" (an OS-reserved / higher-priority binding won the
/// chord), no capture key binding is added — the app-bar action, desktop File
/// menu, command palette, and compact FAB remain the always-available capture
/// paths, so no way to capture is removed.
Map<ShortcutActivator, Intent> forgeShortcutsFor(
  GlobalCaptureShortcut capture,
) {
  final Map<ShortcutActivator, Intent> shortcuts =
      Map<ShortcutActivator, Intent>.of(_baseForgeShortcuts);
  final CaptureChord? chord = capture.chord;
  if (chord != null) {
    for (final ShortcutActivator activator in captureActivatorsFor(chord)) {
      shortcuts[activator] = const QuickCaptureIntent();
    }
  }
  return shortcuts;
}

/// The ordered, human-readable shortcut lines shown in the Help ▸ Keyboard
/// shortcuts dialog. Discoverability is a WCAG obligation (NFR-A11Y-003:
/// "shortcut discoverability ... SHALL be tested").
///
/// When a resolved [capture] state is supplied, the Quick Capture line reflects
/// the resolved chord — including the "Not assigned" state when a
/// higher-priority binding won the chord (`UXR-CAP-011`) — instead of the
/// static default label.
List<String> forgeShortcutHelpEntries(
  AppLocalizations l10n, {
  GlobalCaptureShortcut? capture,
}) => <String>[
  l10n.shortcutSearch,
  _quickCaptureHelpLine(l10n, capture),
  l10n.shortcutCommandPalette,
  l10n.shortcutNote,
  l10n.shortcutNavigate,
  l10n.shortcutActivate,
  l10n.shortcutToggle,
  l10n.shortcutSelectAll,
  l10n.shortcutHelp,
];

/// The Quick Capture help line for the resolved [capture] state (`UXR-CAP-011`).
String _quickCaptureHelpLine(
  AppLocalizations l10n,
  GlobalCaptureShortcut? capture,
) {
  switch (capture) {
    case null:
      return l10n.shortcutQuickCapture;
    case CaptureShortcutAssigned(:final CaptureChord chord):
      return '${l10n.actionQuickCapture} — ${chord.label}';
    case CaptureShortcutNotAssigned():
      return '${l10n.actionQuickCapture} — ${l10n.shortcutQuickCaptureNotAssigned}';
  }
}
