/// How a settings-backed store persists one row (R-SYNC-002).
///
/// The five stores that keep a *portable* preference — appearance, saved filters,
/// the Today layout, water tracking, notification settings — all wrote the same
/// idempotent whole-row upsert directly against SQLite, deliberately outside the
/// command bus so nothing was ever replicated. Making each of them build an outbox
/// group itself would put five copies of the replication decision in five
/// features, and the first one to drift would silently stop syncing.
///
/// So the write is a port with two implementations, and the store does not know
/// which it has:
///
///  * `DirectPortableSettingsWriter` — the original plain upsert. No outbox row,
///    nothing replicated. This is the default, so a build with no sync configured,
///    and every existing test, behaves exactly as before.
///  * `ReplicatingPortableSettingsWriter` — routes the same write through the
///    command bus so the settings row and its outbox row commit in one transaction.
///
/// ## Why atomicity is the whole point
///
/// The row and the "this needs uploading" record must land together. Written
/// separately, a crash between them leaves one of two broken states: a preference
/// that never uploads, or an upload request for a change that was rolled back. The
/// command bus already guarantees the pairing, which is why the replicating path
/// goes through it rather than writing the outbox row alongside.
///
/// Lives in app infrastructure, not in the settings feature, for the same reason
/// `PortableSettingsWriteRepository` does: the `settings` table is shared by five
/// features, and a cross-feature import of another feature's infrastructure is
/// forbidden by the architecture gate — correctly, since it would make search,
/// home, fitness and notifications all depend on settings' internals.
library;

import 'package:forge/app/infrastructure/database/command/command_bus.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/app/infrastructure/database/repositories/portable_settings_write_repository.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/settings/application/portable_settings_payload.dart';
import 'package:forge/features/settings/domain/settings_replication.dart';

/// Persists one settings row on behalf of a store.
abstract interface class PortableSettingsWriter {
  /// Writes [value] for [settingKey], replicating it when this implementation
  /// does so.
  ///
  /// Implementations must be idempotent at the row level: every caller is a
  /// whole-row upsert keyed on `(profile_id, setting_key)`.
  Future<void> write({
    required ProfileId profileId,
    required String settingKey,
    required int schemaVersion,
    required String value,
  });
}

/// The original device-local write: a plain upsert, never replicated.
final class DirectPortableSettingsWriter implements PortableSettingsWriter {
  const DirectPortableSettingsWriter(this._db, this._clock);

  final ForgeSchemaDatabase _db;
  final Clock _clock;

  @override
  Future<void> write({
    required ProfileId profileId,
    required String settingKey,
    required int schemaVersion,
    required String value,
  }) async {
    await _db.customStatement(
      'INSERT INTO settings '
      '(profile_id, setting_key, schema_version, is_encrypted, value, '
      'updated_at_utc) VALUES (?, ?, ?, 0, ?, ?) '
      'ON CONFLICT(profile_id, setting_key) DO UPDATE SET '
      'value = excluded.value, schema_version = excluded.schema_version, '
      'updated_at_utc = excluded.updated_at_utc',
      <Object?>[
        profileId.value,
        settingKey,
        schemaVersion,
        value,
        _clock.utcNow().microsecondsSinceEpoch,
      ],
    );
  }
}

/// Writes the row and its outbox group atomically through the command bus.
final class ReplicatingPortableSettingsWriter
    implements PortableSettingsWriter {
  ReplicatingPortableSettingsWriter({
    required ForgeCommandBus commandBus,
    required IdGenerator idGenerator,
    required this.clock,
  }) : _bus = commandBus,
       _ids = idGenerator;

  final ForgeCommandBus _bus;
  final IdGenerator _ids;
  final Clock clock;

  static const String _commandType = 'settings.portable.set';
  static const int _payloadVersion = 1;

  @override
  Future<void> write({
    required ProfileId profileId,
    required String settingKey,
    required int schemaVersion,
    required String value,
  }) async {
    // A key that is not classified portable must never produce an outbox row. The
    // write still has to happen, so it degrades to the direct path rather than
    // failing: a store asking to save a device-private preference is doing nothing
    // wrong, it simply must not replicate.
    if (!SettingsReplication.isPortable(settingKey)) {
      await _writeDirect(profileId, settingKey, schemaVersion, value);
      return;
    }

    final String commandId = _ids.uuidV7();
    final Result<CommittedCommandResult> result = await _bus.execute(
      DurableCommand(
        profileId: profileId,
        commandId: CommandId(commandId),
        commandType: _commandType,
        schemaVersion: _payloadVersion,
        // The value is part of the request, so an identical replay is recognised
        // and a different value under a reused id is rejected rather than
        // silently overwriting.
        requestHash: _requestHash(settingKey, schemaVersion, value),
        canonicalPayload: '{"setting_key":"$settingKey"}',
      ),
      (TransactionSession session) async {
        final PortableSettingsWriteRepository repo = session.repositories
            .resolve<PortableSettingsWriteRepository>();
        await repo.applyReplicated(
          profileId: profileId.value,
          settingKey: settingKey,
          schemaVersion: schemaVersion,
          value: value,
          updatedAtUtc: clock.utcNow().microsecondsSinceEpoch,
        );

        final int epoch = await _currentEpoch(session, profileId);
        return SemanticWrite(
          resultCode: 'saved',
          payloadVersion: _payloadVersion,
          outboxGroup: OutboxGroupDraft(
            groupId: _ids.uuidV7(),
            snapshotEpoch: epoch,
            operations: <OutboxOperationDraft>[
              OutboxOperationDraft(
                operationId: _ids.uuidV7(),
                entityType: SettingsReplication.entityType,
                // The settings key IS the entity id: the row has no surrogate id,
                // so two devices editing one preference collide on one entity
                // instead of creating two rows that both survive.
                entityId: settingKey,
                opKind: 'patch',
                payload: _encodePayload(settingKey, schemaVersion, value),
                changedFields: _encodeChangedFields(),
              ),
            ],
          ),
        );
      },
    );

    if (result is Failed<CommittedCommandResult>) {
      // Surfaced rather than swallowed: a settings save that did not commit must
      // not look successful to the caller, or the UI shows a preference the store
      // does not hold.
      throw PortableSettingsWriteFailed(result.failure.code);
    }
  }

  Future<void> _writeDirect(
    ProfileId profileId,
    String settingKey,
    int schemaVersion,
    String value,
  ) async {
    await _bus.unitOfWork.transaction<void>((TransactionSession session) async {
      await session.repositories
          .resolve<PortableSettingsWriteRepository>()
          .writeDevicePrivate(
            profileId: profileId.value,
            settingKey: settingKey,
            schemaVersion: schemaVersion,
            value: value,
            updatedAtUtc: clock.utcNow().microsecondsSinceEpoch,
          );
    }, origin: WriteOrigin.localCommand);
  }

  Future<int> _currentEpoch(
    TransactionSession session,
    ProfileId profileId,
  ) async {
    final PortableSettingsWriteRepository repo = session.repositories
        .resolve<PortableSettingsWriteRepository>();
    return repo.currentEpoch(profileId.value);
  }

  static String _encodePayload(String key, int schemaVersion, String value) =>
      _json(
        PortableSettingsPayload.encode(
          PortableSettingChange(
            settingKey: key,
            schemaVersion: schemaVersion,
            value: value,
          ),
        ),
      );

  static String _encodeChangedFields() =>
      '[${PortableSettingsPayload.changedFields.map(_quote).join(',')}]';

  static String _requestHash(String key, int schemaVersion, String value) =>
      '$key|$schemaVersion|${value.hashCode}';

  static String _json(Map<String, Object?> map) {
    final Iterable<String> parts = map.entries.map(
      (MapEntry<String, Object?> e) => switch (e.value) {
        final String s => '${_quote(e.key)}:${_quote(s)}',
        final Object? v => '${_quote(e.key)}:$v',
      },
    );
    return '{${parts.join(',')}}';
  }

  /// Minimal JSON string escaping. A settings value is opaque encoded text from
  /// the owning feature's codec, so it routinely contains quotes and braces —
  /// emitting it unescaped would produce a payload the server rejects.
  static String _quote(String raw) {
    final String escaped = raw
        .replaceAll(r'\', r'\\')
        .replaceAll('"', r'\"')
        .replaceAll('\n', r'\n')
        .replaceAll('\r', r'\r')
        .replaceAll('\t', r'\t');
    return '"$escaped"';
  }
}

/// Raised when a portable settings write did not commit.
final class PortableSettingsWriteFailed implements Exception {
  const PortableSettingsWriteFailed(this.code);

  /// The command bus failure code. Stable and redaction-safe.
  final String code;

  @override
  String toString() => 'PortableSettingsWriteFailed($code)';
}
