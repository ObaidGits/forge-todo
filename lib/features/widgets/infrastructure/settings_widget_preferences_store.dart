/// Durable [WidgetPreferencesStore] over the profile-owned `settings` table
/// (R-WIDGET-001, R-GEN-001).
///
/// Mirrors `SettingsHomeLayoutStore`: one area-free settings row, written with an
/// idempotent upsert rather than through the command bus because it is a
/// preference rather than sync-eligible domain data. Using the existing row
/// mechanism is also why this needed no schema change.
///
/// Classified **portable** (`settings_replication.dart`): how many rows a widget
/// shows is the user's choice, like the Today layout, not a measurement of one
/// device's screen.
library;

import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/settings/portable_settings_writers.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/widgets/application/widget_preferences_store.dart';
import 'package:forge/features/widgets/domain/widget_preferences.dart';

final class SettingsWidgetPreferencesStore implements WidgetPreferencesStore {
  SettingsWidgetPreferencesStore(this._db, this._clock, {this.writer});

  final ForgeSchemaDatabase _db;
  final Clock _clock;

  /// How the row is persisted. Null keeps a device-local upsert so a build with
  /// no sync configured behaves identically; the composition root supplies the
  /// replicating writer, which commits the row and its outbox entry in one
  /// transaction (R-SYNC-002).
  final PortableSettingsWriter? writer;

  static const String settingKey = 'widgets.preferences.v1';
  static const int _schemaVersion = 1;

  @override
  Future<WidgetPreferences> load(ProfileId profileId) async {
    final List<QueryRow> rows = await _db
        .customSelect(
          'SELECT value FROM settings WHERE profile_id = ? AND setting_key = ?',
          variables: <Variable<Object>>[
            Variable<String>(profileId.value),
            const Variable<String>(settingKey),
          ],
        )
        .get();
    if (rows.isEmpty) {
      return WidgetPreferences.defaults;
    }
    return WidgetPreferencesCodec.decode(rows.single.data['value'] as String?);
  }

  @override
  Future<void> save(ProfileId profileId, WidgetPreferences prefs) async {
    await (writer ?? DirectPortableSettingsWriter(_db, _clock)).write(
      profileId: profileId,
      settingKey: settingKey,
      schemaVersion: _schemaVersion,
      value: WidgetPreferencesCodec.encode(prefs),
    );
  }
}
