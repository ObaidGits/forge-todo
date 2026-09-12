import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/settings/portable_settings_writers.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/fitness/application/water_tracking_settings.dart';

/// Durable [WaterTrackingSettings] backed by the profile-owned `settings` table
/// (R-FIT-003, R-GEN-001).
///
/// The preference is a single area-free setting row keyed by [_settingKey]. It
/// is a local device preference, not sync-eligible domain data, so it is
/// written with a plain idempotent upsert rather than through the command bus
/// (mirrors the Today layout and saved-filters stores). A missing row means the
/// default: disabled. The value is stored as the literal string `'1'`/`'0'` so
/// it is fully reconstructible on startup.
final class SettingsWaterTrackingStore implements WaterTrackingSettings {
  SettingsWaterTrackingStore(this._db, this._clock, {this.writer});

  final ForgeSchemaDatabase _db;
  final Clock _clock;

  /// How the row is persisted. Null keeps the original device-local upsert, so a
  /// build with no sync configured — and every test that constructs this store
  /// with two arguments — behaves exactly as before. The composition root supplies
  /// the replicating writer, which commits the row and its outbox entry in one
  /// transaction (R-SYNC-002).
  final PortableSettingsWriter? writer;

  static const String _settingKey = 'fitness.water_tracking.enabled.v1';
  static const int _schemaVersion = 1;

  @override
  Future<bool> isEnabled(ProfileId profileId) async {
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
      // Disabled by default (R-FIT-003).
      return false;
    }
    return rows.single.data['value'] == '1';
  }

  @override
  Future<void> setEnabled(ProfileId profileId, {required bool enabled}) async {
    await (writer ?? DirectPortableSettingsWriter(_db, _clock)).write(
      profileId: profileId,
      settingKey: _settingKey,
      schemaVersion: _schemaVersion,
      value: enabled ? '1' : '0',
    );
  }
}
