/// The global Quick Capture shortcut model and its pure conflict-resolution
/// policy (`UXR-CAP-011`).
///
/// This layer is deliberately platform-free: it contains no Flutter or plugin
/// imports so the whole resolution/duplicate/reassign policy is unit-testable
/// without a window, a keyboard, or a native hotkey channel. The Flutter
/// mapping (chord → `ShortcutActivator`) and the desktop-guarded system
/// registration seam live in the presentation/infrastructure adapters that
/// consume this model.
///
/// The requirement (`UXR-CAP-011`) is:
///
///  * the default capture shortcut is `Ctrl+N` (Linux/Windows) / `Cmd+N`
///    (Apple);
///  * when an OS-reserved or higher-priority user-command binding already owns
///    the chord (detected at startup or on a settings change), the *existing*
///    binding wins and Quick Capture becomes **unbound** — presented as
///    "Not assigned" with a **Reassign** action — rather than shadowing it;
///  * reassignment rejects a chord that duplicates another Forge command
///    *before* saving, naming the conflicting command;
///  * the app-bar / menu / command-palette / FAB paths remain available
///    regardless of the shortcut state (those paths never depend on the key
///    binding, so an unbound shortcut never removes a way to capture).
library;

/// A modifier key that can participate in a capture chord.
///
/// `control` and `meta` are kept distinct (rather than collapsed into a single
/// "primary" modifier) so the platform default is explicit and so a conflict
/// check compares exactly what the OS would grab.
enum CaptureModifier { control, meta, alt, shift }

/// The platform family that decides the default primary modifier: Apple uses
/// `Cmd` (meta); every other desktop uses `Ctrl` (control).
enum CapturePlatform { apple, other }

/// An immutable keyboard chord: a single logical key plus an unordered set of
/// modifiers.
///
/// Identity is `(keyId, modifiers)`. `keyId` mirrors Flutter's
/// `LogicalKeyboardKey.keyId` so the presentation adapter can rebuild a
/// `ShortcutActivator` from it, but the domain never depends on Flutter to
/// compare two chords.
final class CaptureChord {
  CaptureChord({
    required this.keyId,
    required this.keyLabel,
    required Set<CaptureModifier> modifiers,
  }) : modifiers = Set<CaptureModifier>.unmodifiable(modifiers);

  /// The stable logical-key identifier (matches `LogicalKeyboardKey.keyId`).
  final int keyId;

  /// A short, human-readable label for the key (e.g. `N`), used to build the
  /// disclosure chord label without a reverse key lookup.
  final String keyLabel;

  /// The unordered modifier set held down with [keyId].
  final Set<CaptureModifier> modifiers;

  /// Two chords conflict when they are the same logical key held with the same
  /// set of modifiers — i.e. they would grab the identical combination.
  bool conflictsWith(CaptureChord other) =>
      keyId == other.keyId && _setEquals(modifiers, other.modifiers);

  /// A compact label such as `Ctrl+N` or `Cmd+Shift+N` for disclosure copy.
  String get label {
    final List<String> parts = <String>[
      if (modifiers.contains(CaptureModifier.control)) 'Ctrl',
      if (modifiers.contains(CaptureModifier.meta)) 'Cmd',
      if (modifiers.contains(CaptureModifier.alt)) 'Alt',
      if (modifiers.contains(CaptureModifier.shift)) 'Shift',
      keyLabel,
    ];
    return parts.join('+');
  }

  @override
  bool operator ==(Object other) =>
      other is CaptureChord &&
      other.keyId == keyId &&
      _setEquals(other.modifiers, modifiers);

  @override
  int get hashCode => Object.hash(keyId, _unorderedHash(modifiers));

  @override
  String toString() => 'CaptureChord($label)';
}

/// A named command that already owns a chord. Used both for OS-reserved /
/// higher-priority bindings (conflict → Quick Capture unbound) and for other
/// Forge commands (duplicate → reassignment rejected).
final class ForgeCommandBinding {
  const ForgeCommandBinding({
    required this.commandId,
    required this.label,
    required this.chord,
  });

  /// A stable, non-localized identifier for the command.
  final String commandId;

  /// The human-readable command name, surfaced when naming a conflict.
  final String label;

  /// The chord this command currently occupies.
  final CaptureChord chord;
}

/// The resolved state of the global capture shortcut.
sealed class GlobalCaptureShortcut {
  const GlobalCaptureShortcut();

  /// The bound chord, or null when the shortcut is not assigned.
  CaptureChord? get chord => switch (this) {
    CaptureShortcutAssigned(:final CaptureChord chord) => chord,
    CaptureShortcutNotAssigned() => null,
  };

  /// Whether Quick Capture currently has a key binding.
  bool get isAssigned => this is CaptureShortcutAssigned;
}

/// Quick Capture is bound to [chord].
final class CaptureShortcutAssigned extends GlobalCaptureShortcut {
  const CaptureShortcutAssigned(this.chord);

  @override
  final CaptureChord chord;

  @override
  bool operator ==(Object other) =>
      other is CaptureShortcutAssigned && other.chord == chord;

  @override
  int get hashCode => chord.hashCode;

  @override
  String toString() => 'CaptureShortcutAssigned(${chord.label})';
}

/// Quick Capture is unbound because a higher-priority binding won the chord.
/// The app-bar / menu / palette / FAB paths remain available; the UI shows
/// "Not assigned" plus a Reassign action.
final class CaptureShortcutNotAssigned extends GlobalCaptureShortcut {
  const CaptureShortcutNotAssigned({this.conflictingCommand});

  /// The name of the command that took precedence, when known, so the UI can
  /// explain *why* the shortcut is unbound.
  final String? conflictingCommand;

  @override
  bool operator ==(Object other) =>
      other is CaptureShortcutNotAssigned &&
      other.conflictingCommand == conflictingCommand;

  @override
  int get hashCode => conflictingCommand.hashCode;

  @override
  String toString() =>
      'CaptureShortcutNotAssigned(conflict: ${conflictingCommand ?? '—'})';
}

/// The outcome of a reassignment attempt.
sealed class CaptureReassignOutcome {
  const CaptureReassignOutcome();

  /// The resulting shortcut state to apply when the outcome is not a rejection.
  /// Null for [CaptureReassignRejectedDuplicate], where nothing is saved.
  GlobalCaptureShortcut? get resolved => switch (this) {
    CaptureReassignAssigned(:final CaptureChord chord) =>
      CaptureShortcutAssigned(chord),
    CaptureReassignNotAssigned(:final String? conflictingCommand) =>
      CaptureShortcutNotAssigned(conflictingCommand: conflictingCommand),
    CaptureReassignRejectedDuplicate() => null,
  };

  bool get accepted => this is CaptureReassignAssigned;
  bool get rejected => this is CaptureReassignRejectedDuplicate;
}

/// The new chord was accepted and Quick Capture is now bound to it.
final class CaptureReassignAssigned extends CaptureReassignOutcome {
  const CaptureReassignAssigned(this.chord);
  final CaptureChord chord;
}

/// The new chord was rejected before saving because it duplicates another
/// Forge command; nothing changes and [conflictingCommand] names the clash.
final class CaptureReassignRejectedDuplicate extends CaptureReassignOutcome {
  const CaptureReassignRejectedDuplicate(this.conflictingCommand);
  final String conflictingCommand;
}

/// The new chord was accepted but immediately unbound because an OS-reserved /
/// higher-priority binding owns it; Quick Capture becomes "Not assigned".
final class CaptureReassignNotAssigned extends CaptureReassignOutcome {
  const CaptureReassignNotAssigned({this.conflictingCommand});
  final String? conflictingCommand;
}

/// The pure conflict-resolution policy for the global capture shortcut
/// (`UXR-CAP-011`).
///
/// It is seeded with two disjoint binding sets:
///
///  * [reserved] — OS-reserved and higher-priority user-command bindings. A
///    candidate that collides with any of these loses: Quick Capture becomes
///    "Not assigned" rather than shadowing the existing binding.
///  * [forgeCommands] — other Forge commands (search, command palette, new
///    note, …). A reassignment that duplicates one of these is rejected before
///    saving, naming the clash.
final class GlobalCaptureShortcutResolver {
  const GlobalCaptureShortcutResolver({
    this.reserved = const <ForgeCommandBinding>[],
    this.forgeCommands = const <ForgeCommandBinding>[],
  });

  /// OS-reserved / higher-priority bindings that win a chord (conflict →
  /// unbound).
  final List<ForgeCommandBinding> reserved;

  /// Other Forge command bindings, used for duplicate rejection on reassign.
  final List<ForgeCommandBinding> forgeCommands;

  /// Resolves the shortcut state for [candidate] at startup or on a settings
  /// change: the existing higher-priority binding always wins, so a reserved
  /// conflict yields "Not assigned"; otherwise the candidate is bound.
  GlobalCaptureShortcut resolve(CaptureChord candidate) {
    final ForgeCommandBinding? conflict = _firstConflict(reserved, candidate);
    if (conflict != null) {
      return CaptureShortcutNotAssigned(conflictingCommand: conflict.label);
    }
    return CaptureShortcutAssigned(candidate);
  }

  /// Attempts to reassign the capture shortcut to [candidate].
  ///
  /// Duplicate rejection runs first (`UXR-CAP-011`): a chord already owned by
  /// another Forge command is rejected before saving and names the clash.
  /// Otherwise the reserved set is consulted exactly as at startup, so a
  /// reassignment onto an OS-reserved chord resolves to "Not assigned" rather
  /// than shadowing it.
  CaptureReassignOutcome reassign(CaptureChord candidate) {
    final ForgeCommandBinding? duplicate = _firstConflict(
      forgeCommands,
      candidate,
    );
    if (duplicate != null) {
      return CaptureReassignRejectedDuplicate(duplicate.label);
    }
    final ForgeCommandBinding? reservedConflict = _firstConflict(
      reserved,
      candidate,
    );
    if (reservedConflict != null) {
      return CaptureReassignNotAssigned(
        conflictingCommand: reservedConflict.label,
      );
    }
    return CaptureReassignAssigned(candidate);
  }

  static ForgeCommandBinding? _firstConflict(
    List<ForgeCommandBinding> bindings,
    CaptureChord candidate,
  ) {
    for (final ForgeCommandBinding binding in bindings) {
      if (binding.chord.conflictsWith(candidate)) {
        return binding;
      }
    }
    return null;
  }
}

bool _setEquals(Set<CaptureModifier> a, Set<CaptureModifier> b) {
  if (identical(a, b)) {
    return true;
  }
  if (a.length != b.length) {
    return false;
  }
  for (final CaptureModifier value in a) {
    if (!b.contains(value)) {
      return false;
    }
  }
  return true;
}

int _unorderedHash(Set<CaptureModifier> modifiers) {
  int hash = 0;
  for (final CaptureModifier modifier in modifiers) {
    hash ^= modifier.hashCode;
  }
  return hash;
}
