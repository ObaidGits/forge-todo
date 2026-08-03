/// Durable [SyncContentKeyStore] over the profile-owned `settings` table
/// (R-SYNC-002, R-SYNC-007).
///
/// The envelope set is cached locally so unlocking works offline and a relaunch
/// does not require the passphrase again the moment connectivity drops.
///
/// ## Why this is a settings row and not a new table
///
/// It needs one blob per profile with no query surface beyond "fetch it", which is
/// exactly what the existing key/value `settings` table provides. Adding a Drift
/// table for it would mean a schema-version bump, a migration step, regenerated
/// codegen and a `lib/core/database/` index change — real risk, for no capability
/// the settings row does not already give. The same whole-row idempotent upsert
/// pattern as `SettingsAppearancePreferencesStore` is used, so it never enqueues
/// outbox work.
///
/// ## Why `is_encrypted` is 0
///
/// Every member of the envelope set is **already ciphertext** — the wrapped
/// content key, useless without the passphrase or recovery code — and the set
/// deliberately carries no verifier that would let a guess be tested cheaply. So
/// this row holds no plaintext secret. It is not user content either, so it stays
/// in the local-only class: `settings_device_private` semantics, never replicated.
///
/// The **unwrapped** content key never comes near this store. That belongs in the
/// hardened `KeyVault`/secure key store, which is built for key material; this is
/// a cache of something that is safe at rest.
library;

import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/domain/crypto/content_key_wrap.dart';

final class SettingsSyncContentKeyStore implements SyncContentKeyStore {
  /// Positional, matching `SettingsAppearancePreferencesStore` and the other
  /// stores over this table, so the settings-backed stores read alike.
  SettingsSyncContentKeyStore(this._db, this._clock, this._profileId);

  final ForgeSchemaDatabase _db;
  final Clock _clock;
  final ProfileId _profileId;

  static const String settingKey = 'sync.content_key.envelopes.v1';
  static const int _schemaVersion = 1;

  @override
  Future<ContentKeyEnvelopeSet?> load() async {
    final List<QueryRow> rows = await _db
        .customSelect(
          'SELECT value FROM settings WHERE profile_id = ? AND setting_key = ?',
          variables: <Variable<Object>>[
            Variable<String>(_profileId.value),
            const Variable<String>(settingKey),
          ],
        )
        .get();
    if (rows.isEmpty) {
      return null;
    }
    final String? raw = rows.single.data['value'] as String?;
    if (raw == null || raw.isEmpty) {
      return null;
    }
    // A corrupt row must not read as "sealing was never enabled": that would let
    // the client silently fall back to pushing plaintext for an account that
    // believes it is sealed. Surfacing the corruption is the safe outcome.
    return ContentKeyEnvelopeSet.decode(raw);
  }

  @override
  Future<void> save(ContentKeyEnvelopeSet envelopes) async {
    await _db.customStatement(
      'INSERT INTO settings '
      '(profile_id, setting_key, schema_version, is_encrypted, value, '
      'updated_at_utc) VALUES (?, ?, ?, 0, ?, ?) '
      'ON CONFLICT(profile_id, setting_key) DO UPDATE SET '
      'value = excluded.value, schema_version = excluded.schema_version, '
      'updated_at_utc = excluded.updated_at_utc',
      <Object?>[
        _profileId.value,
        settingKey,
        _schemaVersion,
        envelopes.encode(),
        _clock.utcNow().microsecondsSinceEpoch,
      ],
    );
  }

  @override
  Future<void> clear() async {
    await _db.customStatement(
      'DELETE FROM settings WHERE profile_id = ? AND setting_key = ?',
      <Object?>[_profileId.value, settingKey],
    );
  }
}
