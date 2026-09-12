import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/forge_intensity.dart';
import 'package:forge/features/settings/domain/appearance_preferences.dart';

/// Durable persistence port for the device-local [AppearancePreferences]
/// (`G1`, `G2`).
///
/// The stored value is a device-local presentation preference: it is never
/// synced, never leaves the device, and reads/writes involve no network. It is
/// written through a plain settings-table upsert rather than the sync-eligible
/// command bus, so — like the Today layout preference, the pane widths, and the
/// redesign flag state — it participates in no outbox group and produces no
/// replicated tombstone (R-SYNC-002 local-only class). A missing preference
/// resolves to [AppearancePreferences.defaults] (dark theme, Forge intensity).
abstract interface class AppearancePreferencesStore {
  Future<AppearancePreferences> load(ProfileId profileId);

  Future<void> save(ProfileId profileId, AppearancePreferences preferences);
}

/// Compact, stable, forward-compatible serialization of an
/// [AppearancePreferences].
///
/// Format: `theme=<wire>;intensity=<wire>`.
///
/// Decoding is *total* and never throws: an absent, empty, or arbitrarily
/// malformed payload decodes to [AppearancePreferences.defaults], and any
/// single unknown/unparseable field falls back to its own default while the
/// other field is still honored. This mirrors the corrupt-value behavior proven
/// for the typed preference store, so a bad row can only ever return the app to
/// its dark-first defaults — never to an unrepresentable state.
abstract final class AppearancePreferencesCodec {
  static const String _themeKey = 'theme';
  static const String _intensityKey = 'intensity';
  static const String _advancedNotesKey = 'advanced_notes';

  static String encode(AppearancePreferences preferences) =>
      '$_themeKey=${preferences.themeChoice.wire};'
      '$_intensityKey=${preferences.intensity.wire};'
      '$_advancedNotesKey=${preferences.advancedNoteFormatting}';

  static AppearancePreferences decode(String? raw) {
    if (raw == null || raw.isEmpty) {
      return AppearancePreferences.defaults;
    }

    ForgeThemeChoice? theme;
    ForgeIntensity? intensity;
    bool? advancedNotes;
    for (final String part in raw.split(';')) {
      final int eq = part.indexOf('=');
      if (eq < 0) {
        continue;
      }
      final String key = part.substring(0, eq);
      final String value = part.substring(eq + 1);
      switch (key) {
        case _themeKey:
          theme = ForgeThemeChoice.tryParse(value);
        case _intensityKey:
          intensity = ForgeIntensity.tryParse(value);
        case _advancedNotesKey:
          // Only an explicit "true" enables it. A row written by an older build
          // has no such key at all, and must decode to the simple editor rather
          // than to whatever a loose parse would make of a missing value.
          advancedNotes = value == 'true';
      }
    }

    return AppearancePreferences(
      themeChoice: theme ?? AppearancePreferences.defaults.themeChoice,
      intensity: intensity ?? AppearancePreferences.defaults.intensity,
      advancedNoteFormatting:
          advancedNotes ??
          AppearancePreferences.defaults.advancedNoteFormatting,
    );
  }
}

/// A volatile store used as a safe default and in unit tests. Not durable; the
/// production composition binds the settings-backed store.
final class InMemoryAppearancePreferencesStore
    implements AppearancePreferencesStore {
  final Map<String, AppearancePreferences> _byProfile =
      <String, AppearancePreferences>{};

  @override
  Future<AppearancePreferences> load(ProfileId profileId) async =>
      _byProfile[profileId.value] ?? AppearancePreferences.defaults;

  @override
  Future<void> save(
    ProfileId profileId,
    AppearancePreferences preferences,
  ) async {
    _byProfile[profileId.value] = preferences;
  }
}
