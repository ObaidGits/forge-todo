import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/redesign/application/redesign_flag_store.dart';
import 'package:forge/features/redesign/domain/foundry_release_manifest.dart';
import 'package:forge/features/redesign/domain/redesign_flag_state.dart';

/// Durable [RedesignFlagStore] backed by the profile-owned `settings` table
/// (`UXR-ROL-002`, `UXR-ROL-006`).
///
/// The flag state is a single area-free device-local setting row keyed by
/// [_settingKey]. It is written with a plain idempotent whole-row upsert — the
/// same atomic pattern proven in `test/database/settings/typed_preference_store_proof_test.dart`
/// — so a reader never observes a blended/partial state. The row's
/// `schema_version` is sourced from the checked-in manifest's
/// [FoundryReleaseManifest.preferenceSchemaVersion], tying the durable
/// preference schema to the release artifact.
///
/// This store is strictly device-local: it reads and writes only SQLite and
/// never performs any network, sync, or remote-config exchange
/// (`is_encrypted` is 0 because the value carries only opaque route shapes and
/// diagnosable provenance, never content).
final class SettingsRedesignFlagStore implements RedesignFlagStore {
  SettingsRedesignFlagStore(
    this._db,
    this._clock, {
    FoundryReleaseManifest? manifest,
  }) : _schemaVersion = (manifest ?? FoundryReleaseManifest.checkedIn)
           .preferenceSchemaVersion;

  final ForgeSchemaDatabase _db;
  final Clock _clock;
  final int _schemaVersion;

  static const String _settingKey = 'redesign.flags.v1';

  @override
  Future<RedesignFlagState> load(ProfileId profileId) async {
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
      return RedesignFlagState.oldOnly;
    }
    return RedesignFlagStateCodec.decode(rows.single.data['value'] as String?);
  }

  @override
  Future<void> save(ProfileId profileId, RedesignFlagState state) async {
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
        RedesignFlagStateCodec.encode(state),
        now,
      ],
    );
  }
}
