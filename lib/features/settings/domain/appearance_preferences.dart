import 'package:forge/core/ui/forge_intensity.dart';

/// The theme the user asked Forge to render in (`G1`).
///
/// [ForgeThemeChoice.system] follows the OS light/dark setting; the other two
/// pin it. Forge's identity is dark-first, so [fallback] — the value a missing
/// or corrupt preference resolves to — is [ForgeThemeChoice.dark].
enum ForgeThemeChoice {
  /// Follow the platform light/dark setting.
  system,

  /// Always light.
  light,

  /// Always dark. The Forge default.
  dark;

  /// The dark-first default when nothing durable has been written.
  static const ForgeThemeChoice fallback = ForgeThemeChoice.dark;

  /// The stable durable token for this choice.
  String get wire => name;

  /// Parses [raw] back into a choice, or null when it is absent/unknown. Total
  /// and never throws so a corrupt preference can fall back safely.
  static ForgeThemeChoice? tryParse(String? raw) {
    if (raw == null || raw.isEmpty) {
      return null;
    }
    for (final ForgeThemeChoice value in ForgeThemeChoice.values) {
      if (value.wire == raw) {
        return value;
      }
    }
    return null;
  }
}

/// The device-local appearance preferences: which theme to render and how
/// intense the presentation should be (`G1`, `G2`).
///
/// This is a *device-local presentation preference*, not user content and not
/// sync-eligible domain data — the same class as the Today layout, the pane
/// widths, and the redesign flag state. It is persisted as a single row in the
/// profile-owned `settings` table by `SettingsAppearancePreferencesStore` and is
/// never replicated, so two devices can legitimately render differently.
///
/// Both fields are non-null and always valid: there is no "unset" state, only
/// [defaults]. That keeps every reader (including the `MaterialApp` that binds
/// `themeMode`) free of null handling.
final class AppearancePreferences {
  const AppearancePreferences({
    required this.themeChoice,
    required this.intensity,
    this.advancedNoteFormatting = false,
  });

  /// The theme the user chose.
  final ForgeThemeChoice themeChoice;

  /// The visual intensity the user chose.
  final ForgeIntensity intensity;

  /// Whether the note editor shows its Markdown formatting controls.
  ///
  /// Off by default, deliberately. A note editor's job is writing, and the
  /// toolbar plus attachment and status chrome had pushed the writing area into
  /// the bottom third of a phone screen. Someone who wants bold, lists, links and
  /// code can turn them on; everyone else gets a plain page.
  ///
  /// Carried on appearance preferences rather than as its own settings row
  /// because it is the same kind of thing — a choice about how dense the UI is —
  /// and appearance already replicates, so the preference follows the user to
  /// their other devices without new plumbing.
  final bool advancedNoteFormatting;

  /// The Forge identity defaults — dark theme, full intensity — and the value a
  /// missing or unreadable preference resolves to.
  /// Returns a copy with [advancedNoteFormatting] replaced.
  AppearancePreferences copyWithAdvancedNoteFormatting(bool enabled) =>
      AppearancePreferences(
        themeChoice: themeChoice,
        intensity: intensity,
        advancedNoteFormatting: enabled,
      );

  static const AppearancePreferences defaults = AppearancePreferences(
    themeChoice: ForgeThemeChoice.fallback,
    intensity: ForgeIntensity.fallback,
  );

  /// Whether these are exactly the [defaults].
  bool get isDefault => this == defaults;

  /// Returns a copy with the theme choice replaced.
  AppearancePreferences withThemeChoice(ForgeThemeChoice choice) =>
      AppearancePreferences(themeChoice: choice, intensity: intensity);

  /// Returns a copy with the visual intensity replaced.
  AppearancePreferences withIntensity(ForgeIntensity value) =>
      AppearancePreferences(themeChoice: themeChoice, intensity: value);

  AppearancePreferences copyWith({
    ForgeThemeChoice? themeChoice,
    ForgeIntensity? intensity,
  }) => AppearancePreferences(
    themeChoice: themeChoice ?? this.themeChoice,
    intensity: intensity ?? this.intensity,
  );

  @override
  bool operator ==(Object other) =>
      other is AppearancePreferences &&
      other.themeChoice == themeChoice &&
      other.intensity == intensity;

  @override
  int get hashCode => Object.hash(themeChoice, intensity);

  @override
  String toString() =>
      'AppearancePreferences(theme: ${themeChoice.wire}, '
      'intensity: ${intensity.wire})';
}
