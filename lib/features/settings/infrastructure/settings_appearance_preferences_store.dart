import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/settings/application/appearance_preferences_store.dart';
import 'package:forge/features/settings/domain/appearance_preferences.dart';

/// Durable [AppearancePreferencesStore] backed by the profile-owned `settings`
/// table (`G1`, `G2`, R-GEN-001).
///
/// The preference is a single area-free device-local setting row keyed by
/// [_settingKey]. It is written with a plain idempotent whole-row upsert — the
/// same atomic pattern proven in
/// `test/database/settings/typed_preference_store_proof_test.dart` and reused by
/// `SettingsHomeLayoutStore` / `SettingsPaneWidthPreferencesStore` /
/// `SettingsRedesignFlagStore` — rather than through the sync-eligible command
/// bus, so it never enqueues an outbox group and is never replicated. Theme and
/// intensity travel in the *same row*, so a reader can never observe a blended
/// half-written pair.
///
/// This store is strictly device-local: it reads and writes only SQLite and
/// never performs any network, sync, or remote-config exchange. `is_encrypted`
/// is 0 because the value carries only two opaque presentation tokens — never
/// user content — matching the "safe device preference" local-only class.
final class SettingsAppearancePreferencesStore
    implements AppearancePreferencesStore {
  SettingsAppearancePreferencesStore(this._db, this._clock);

  final ForgeSchemaDatabase _db;
  final Clock _clock;

  static const String _settingKey = 'settings.appearance.v1';
  static const int _schemaVersion = 1;

  @override
  Future<AppearancePreferences> load(ProfileId profileId) async {
    final List<QueryRow> rows = await _db
        .customSelect(
          'SELECT value FROM settings WHERE profile_id = ? AND setting_key = ?',
          variables: <Variable<Object>>[
            Variable<String>(profileId.value),
            const Variable<String>(_settingKey),
          ],
        )
        .get();
    if (rows.isEmpty) {
      return AppearancePreferences.defaults;
    }
    return AppearancePreferencesCodec.decode(
      rows.single.data['value'] as String?,
    );
  }

  @override
  Future<void> save(
    ProfileId profileId,
    AppearancePreferences preferences,
  ) async {
    final int now = _clock.utcNow().microsecondsSinceEpoch;
    await _db.customStatement(
      'INSERT INTO settings '
      '(profile_id, setting_key, schema_version, is_encrypted, value, '
      'updated_at_utc) VALUES (?, ?, ?, 0, ?, ?) '
      'ON CONFLICT(profile_id, setting_key) DO UPDATE SET '
      'value = excluded.value, schema_version = excluded.schema_version, '
      'updated_at_utc = excluded.updated_at_utc',
      <Object?>[
        profileId.value,
        _settingKey,
        _schemaVersion,
        AppearancePreferencesCodec.encode(preferences),
        now,
      ],
    );
  }
}
