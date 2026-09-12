import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/settings/application/developer_options_store.dart';
import 'package:forge/features/settings/domain/developer_options.dart';

/// Durable [DeveloperOptionsStore] backed by the profile-owned `settings` table
/// (R-GEN-001).
///
/// One area-free device-local row keyed by [_settingKey], written with the same
/// idempotent whole-row upsert as `SettingsAppearancePreferencesStore` and the
/// other typed preference stores — never through the sync-eligible command bus,
/// so it enqueues no outbox group and is never replicated.
///
/// `is_encrypted` is 0: the value is a single boolean about what the UI shows,
/// never user content.
final class SettingsDeveloperOptionsStore implements DeveloperOptionsStore {
  SettingsDeveloperOptionsStore(this._db, this._clock);

  final ForgeSchemaDatabase _db;
  final Clock _clock;

  static const String _settingKey = 'settings.developer_options.v1';
  static const int _schemaVersion = 1;

  @override
  Future<DeveloperOptions> load(ProfileId profileId) async {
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
      return DeveloperOptions.defaults;
    }
    return DeveloperOptionsCodec.decode(rows.single.data['value'] as String?);
  }

  @override
  Future<void> save(ProfileId profileId, DeveloperOptions options) async {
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
        DeveloperOptionsCodec.encode(options),
        now,
      ],
    );
  }
}
