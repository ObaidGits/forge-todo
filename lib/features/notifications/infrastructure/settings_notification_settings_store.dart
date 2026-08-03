import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/features/notifications/application/notification_settings_writer.dart';
import 'package:forge/features/notifications/domain/notification_settings.dart';
import 'package:forge/features/notifications/infrastructure/notification_settings_codec.dart';

/// Durable [MutableNotificationSettingsStore] backed by the profile-owned
/// `settings` table (R-NOTIFY-006, R-GEN-001).
///
/// Quiet hours and per-category enablement are a single area-free setting row
/// keyed by [_settingKey]. They are device-local operational preferences, not
/// sync-eligible domain data, so they are written with a plain idempotent
/// upsert rather than through the command bus (`is_encrypted = 0`, never
/// synced; R-SYNC-002 local-only class). The active local generation remains
/// the source of truth and the value is fully reconstructible on startup.
final class SettingsNotificationSettingsStore
    implements MutableNotificationSettingsStore {
  SettingsNotificationSettingsStore(this._db, this._clock);

  final ForgeSchemaDatabase _db;
  final Clock _clock;

  static const String _settingKey = 'notifications.settings.v1';

  @override
  Future<NotificationSettings> load(String profileId) async {
    final List<QueryRow> rows = await _db
        .customSelect(
          'SELECT value FROM settings WHERE profile_id = ? AND setting_key = ?',
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            const Variable<String>(_settingKey),
          ],
        )
        .get();
    if (rows.isEmpty) {
      return NotificationSettings.defaults();
    }
    return NotificationSettingsCodec.decode(
      rows.single.data['value'] as String?,
    );
  }

  @override
  Future<void> save(String profileId, NotificationSettings settings) async {
    final int now = _clock.utcNow().microsecondsSinceEpoch;
    await _db.customStatement(
      'INSERT INTO settings '
      '(profile_id, setting_key, schema_version, is_encrypted, value, '
      'updated_at_utc) VALUES (?, ?, ?, 0, ?, ?) '
      'ON CONFLICT(profile_id, setting_key) DO UPDATE SET '
      'value = excluded.value, schema_version = excluded.schema_version, '
      'updated_at_utc = excluded.updated_at_utc',
      <Object?>[
        profileId,
        _settingKey,
        NotificationSettingsCodec.schemaVersion,
        NotificationSettingsCodec.encode(settings),
        now,
      ],
    );
  }
}
