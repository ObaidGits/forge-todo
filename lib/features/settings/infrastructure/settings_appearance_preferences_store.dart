import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/settings/portable_settings_writers.dart';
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
  SettingsAppearancePreferencesStore(this._db, this._clock, {this.writer});

  final ForgeSchemaDatabase _db;
  final Clock _clock;

  /// How the row is persisted. Null keeps the original device-local upsert, so a
  /// build with no sync configured — and every test that constructs this store
  /// with two arguments — behaves exactly as before. The composition root supplies
  /// the replicating writer, which commits the row and its outbox entry in one
  /// transaction (R-SYNC-002).
  final PortableSettingsWriter? writer;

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
    await (writer ?? DirectPortableSettingsWriter(_db, _clock)).write(
      profileId: profileId,
      settingKey: _settingKey,
      schemaVersion: _schemaVersion,
      value: AppearancePreferencesCodec.encode(preferences),
    );
  }
}
