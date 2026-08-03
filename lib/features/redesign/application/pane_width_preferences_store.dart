import 'package:forge/core/domain/id.dart';
import 'package:forge/features/redesign/domain/pane_width_preferences.dart';

/// Durable persistence port for the device-local [PaneWidthPreferences]
/// (`UXR-SHL-006`).
///
/// The stored value is a device-local presentation preference: it is never
/// synced, never leaves the device, and reads/writes involve no network. It is
/// written through a plain settings-table upsert rather than the sync-eligible
/// command bus, so — like the Today layout preference and the redesign flag
/// state — it participates in no outbox group and produces no replicated
/// tombstone (R-SYNC-002 local-only class). A missing preference resolves to
/// the [PaneWidthPreferences.defaults].
abstract interface class PaneWidthPreferencesStore {
  Future<PaneWidthPreferences> load(ProfileId profileId);

  Future<void> save(ProfileId profileId, PaneWidthPreferences preferences);
}

/// Compact, stable, forward-compatible serialization of a
/// [PaneWidthPreferences].
///
/// Format: `context=<num>;inspector=<num>`. Decoding is *total* and never
/// throws: an absent, empty, or arbitrarily malformed payload decodes to
/// [PaneWidthPreferences.defaults], and any missing/unparseable field falls
/// back to its default before clamping. A stored out-of-range width is clamped
/// on decode, so a reader can never observe an invalid width.
abstract final class PaneWidthPreferencesCodec {
  static const String _contextKey = 'context';
  static const String _inspectorKey = 'inspector';

  static String encode(PaneWidthPreferences preferences) =>
      '$_contextKey=${preferences.contextSidebar};'
      '$_inspectorKey=${preferences.inspector}';

  static PaneWidthPreferences decode(String? raw) {
    if (raw == null || raw.isEmpty) {
      return PaneWidthPreferences.defaults;
    }

    double? context;
    double? inspector;
    for (final String part in raw.split(';')) {
      final int eq = part.indexOf('=');
      if (eq < 0) {
        continue;
      }
      final String key = part.substring(0, eq);
      final String value = part.substring(eq + 1);
      switch (key) {
        case _contextKey:
          context = double.tryParse(value);
        case _inspectorKey:
          inspector = double.tryParse(value);
      }
    }

    // A missing/unparseable field falls back to the default; the factory then
    // clamps any out-of-range stored value into range.
    return PaneWidthPreferences(
      contextSidebar: context ?? PaneWidthPreferences.defaults.contextSidebar,
      inspector: inspector ?? PaneWidthPreferences.defaults.inspector,
    );
  }
}

/// A volatile store used as a safe default and in unit tests. Not durable; the
/// production composition binds the settings-backed store.
final class InMemoryPaneWidthPreferencesStore
    implements PaneWidthPreferencesStore {
  final Map<String, PaneWidthPreferences> _byProfile =
      <String, PaneWidthPreferences>{};

  @override
  Future<PaneWidthPreferences> load(ProfileId profileId) async =>
      _byProfile[profileId.value] ?? PaneWidthPreferences.defaults;

  @override
  Future<void> save(
    ProfileId profileId,
    PaneWidthPreferences preferences,
  ) async {
    _byProfile[profileId.value] = preferences;
  }
}
