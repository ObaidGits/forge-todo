/// Transaction-scoped write access to the `settings` table for **portable**
/// settings only (R-SYNC-002, `settings_portable`).
///
/// Lives in app infrastructure beside the other cross-feature tables because
/// `settings` is owned by no feature: appearance, saved filters, the Today
/// layout, notification preferences and fitness toggles all keep rows in it. A
/// feature-owned repository would force four features to depend on the fifth.
///
/// ## It refuses a non-portable key rather than trusting the caller
///
/// Every method checks [SettingsReplication] and throws on a key that is not
/// classified portable. That is not belt-and-braces: this repository is reachable
/// from the pull path, so a payload naming
/// `sync.content_key.envelopes.v1` — a real settings row holding **wrapped key
/// material** — would otherwise let a malicious or buggy server overwrite local
/// key material with a value of its choosing. The classification is the security
/// boundary, so the boundary is enforced where the write happens rather than only
/// where it is decided.
///
/// The feature stores keep their own local write paths. This exists for the two
/// replication directions: reading a row to enqueue it, and applying a row the
/// server already accepted.
library;

import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/transaction_scope.dart';
import 'package:forge/features/settings/domain/settings_replication.dart';

/// One `settings` row, as replication sees it.
final class PortableSettingRow {
  const PortableSettingRow({
    required this.settingKey,
    required this.schemaVersion,
    required this.value,
    required this.updatedAtUtc,
  });

  final String settingKey;
  final int schemaVersion;

  /// The plain value. Portable rows are never `is_encrypted`: an encrypted row is
  /// wrapped under a device key the other device does not have, so replicating
  /// one would ship bytes nobody can open.
  final String value;

  final int updatedAtUtc;
}

/// Raised when a caller tries to replicate a key that is not portable.
final class PortableSettingRefused implements Exception {
  const PortableSettingRefused(this.reason);

  /// A stable, redaction-safe reason. Never carries the value.
  final String reason;

  @override
  String toString() => 'PortableSettingRefused($reason)';
}

/// Reads and applies portable `settings` rows.
final class PortableSettingsWriteRepository {
  PortableSettingsWriteRepository(this.db, this.scope);

  final ForgeSchemaDatabase db;
  final TransactionScope scope;

  /// Reads one portable row, or null when it does not exist.
  ///
  /// Throws [PortableSettingRefused] for a key that is not classified portable,
  /// so a caller cannot use this to read a device-private row into a payload.
  Future<PortableSettingRow?> read({
    required String profileId,
    required String settingKey,
  }) async {
    _requirePortable(settingKey);
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT schema_version, is_encrypted, value, updated_at_utc '
          'FROM settings WHERE profile_id = ? AND setting_key = ?',
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            Variable<String>(settingKey),
          ],
        )
        .get();
    if (rows.isEmpty) {
      return null;
    }
    final QueryRow row = rows.first;
    if (row.read<bool>('is_encrypted')) {
      // Encrypted rows are device-wrapped by definition. Refusing is the only
      // honest outcome: shipping the ciphertext would give the other device bytes
      // it cannot open, and shipping the plaintext is not available here.
      throw const PortableSettingRefused('encrypted_row_is_not_portable');
    }
    final String? value = row.read<String?>('value');
    if (value == null) {
      return null;
    }
    return PortableSettingRow(
      settingKey: settingKey,
      schemaVersion: row.read<int>('schema_version'),
      value: value,
      updatedAtUtc: row.read<int>('updated_at_utc'),
    );
  }

  /// Applies a replicated portable row.
  ///
  /// Idempotent whole-row upsert on `(profile_id, setting_key)`, matching how
  /// every local settings store already writes, so a replayed page changes
  /// nothing.
  ///
  /// [updatedAtUtc] is the server sequence rather than a local clock, so two
  /// devices applying the same change compute identical rows.
  Future<void> applyReplicated({
    required String profileId,
    required String settingKey,
    required int schemaVersion,
    required String value,
    required int updatedAtUtc,
  }) async {
    _requirePortable(settingKey);
    scope.ensureActive();
    await _upsert(
      profileId: profileId,
      settingKey: settingKey,
      schemaVersion: schemaVersion,
      value: value,
      updatedAtUtc: updatedAtUtc,
    );
  }

  void _requirePortable(String settingKey) {
    if (!SettingsReplication.isPortable(settingKey)) {
      // The key name is a stable identifier, not user content, so naming it makes
      // the refusal actionable without leaking anything.
      throw PortableSettingRefused('not_portable:$settingKey');
    }
  }

  /// Writes a row **without** replicating it, for any key that is not portable.
  ///
  /// Deliberately a separate method rather than a flag on [applyReplicated]: a
  /// boolean parameter on the replicating write is exactly the shape that gets
  /// passed the wrong way round once, and the wrong way round here means uploading
  /// key material. Two named methods cannot be confused at a call site.
  Future<void> writeDevicePrivate({
    required String profileId,
    required String settingKey,
    required int schemaVersion,
    required String value,
    required int updatedAtUtc,
  }) async {
    scope.ensureActive();
    await _upsert(
      profileId: profileId,
      settingKey: settingKey,
      schemaVersion: schemaVersion,
      value: value,
      updatedAtUtc: updatedAtUtc,
    );
  }

  /// The profile's current sync snapshot epoch, for stamping an outbox group.
  ///
  /// Zero when no epoch row exists yet — the pre-sync default, which is what an
  /// unlinked device legitimately has.
  Future<int> currentEpoch(String profileId) async {
    scope.ensureActive();
    // Same source the reminder and task repositories read, so an outbox group
    // from a settings write is stamped with the identical epoch as one from any
    // other entity in the same session.
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT COALESCE(MAX(epoch), 0) AS e FROM sync_cursors '
          'WHERE profile_id = ?',
          variables: <Variable<Object>>[Variable<String>(profileId)],
        )
        .get();
    return rows.single.data['e'] as int;
  }

  Future<void> _upsert({
    required String profileId,
    required String settingKey,
    required int schemaVersion,
    required String value,
    required int updatedAtUtc,
  }) async {
    await db.customUpdate(
      'INSERT INTO settings '
      '(profile_id, setting_key, schema_version, is_encrypted, value, '
      'encrypted_value, updated_at_utc) VALUES (?, ?, ?, 0, ?, NULL, ?) '
      'ON CONFLICT(profile_id, setting_key) DO UPDATE SET '
      'schema_version = excluded.schema_version, '
      'is_encrypted = 0, '
      'value = excluded.value, '
      'encrypted_value = NULL, '
      'updated_at_utc = excluded.updated_at_utc',
      variables: <Variable<Object>>[
        Variable<String>(profileId),
        Variable<String>(settingKey),
        Variable<int>(schemaVersion),
        Variable<String>(value),
        Variable<int>(updatedAtUtc),
      ],
      updates: <TableInfo<Table, Object?>>{db.settings},
    );
  }
}
