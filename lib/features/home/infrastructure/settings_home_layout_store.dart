import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/settings/portable_settings_writers.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/home/application/home_layout_store.dart';
import 'package:forge/features/home/domain/home_layout.dart';

/// Durable [HomeLayoutStore] backed by the profile-owned `settings` table
/// (R-HOME-002, R-GEN-001).
///
/// The preference is a single area-free setting row keyed by
/// [_settingKey]. It is not sync-eligible domain data, so it is written with a
/// plain idempotent upsert rather than through the command bus; the active
/// local generation remains the source of truth and the value is fully
/// reconstructible on startup (R-HOME-005).
final class SettingsHomeLayoutStore implements HomeLayoutStore {
  SettingsHomeLayoutStore(this._db, this._clock, {this.writer});

  final ForgeSchemaDatabase _db;
  final Clock _clock;

  /// How the row is persisted. Null keeps the original device-local upsert, so a
  /// build with no sync configured — and every test that constructs this store
  /// with two arguments — behaves exactly as before. The composition root supplies
  /// the replicating writer, which commits the row and its outbox entry in one
  /// transaction (R-SYNC-002).
  final PortableSettingsWriter? writer;

  static const String _settingKey = 'home.layout.v1';
  static const int _schemaVersion = 1;

  @override
  Future<HomeLayout> load(ProfileId profileId) async {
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
      return HomeLayout.defaultLayout;
    }
    return HomeLayoutCodec.decode(rows.single.data['value'] as String?);
  }

  @override
  Future<void> save(ProfileId profileId, HomeLayout layout) async {
    await (writer ?? DirectPortableSettingsWriter(_db, _clock)).write(
      profileId: profileId,
      settingKey: _settingKey,
      schemaVersion: _schemaVersion,
      value: HomeLayoutCodec.encode(layout),
    );
  }
}
