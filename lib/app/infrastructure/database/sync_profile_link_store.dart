/// Drift-backed [SyncProfileLinkStore] over `sync_profile_links`.
///
/// The table and the port both already existed; nothing implemented the port, so
/// the account binding lived only in memory (`SyncProfileLinkHolder`) and was
/// rebuilt from scratch on every sign-in. That is what made an account switch
/// undetectable: `SupabaseAuthStateMachine.adoptSession` compares the incoming
/// account against the **stored tokens**, and sign-out clears those tokens — so
/// signing out and back in as someone else walked straight past the account-swap
/// guard and silently merged two accounts into one local store.
///
/// A durable row is what makes "this device's data belongs to account A" a fact
/// the app can check across a sign-out and a relaunch.
library;

import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/bootstrap/bootstrap_ports.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';

/// Persists one `(local_profile_id, backend)` link row per installation.
final class DriftSyncProfileLinkStore implements SyncProfileLinkStore {
  const DriftSyncProfileLinkStore(this._db, this._clock, this._backend);

  final ForgeSchemaDatabase _db;
  final Clock _clock;

  /// The backend the link belongs to. Part of the primary key, so a future
  /// self-hosted backend can be linked independently of the hosted one.
  final String _backend;

  @override
  Future<SyncProfileLink?> read(ProfileId localProfile) async {
    final List<QueryRow> rows = await _db
        .customSelect(
          'SELECT owner_user_id, remote_profile_id, state, account_fingerprint '
          'FROM sync_profile_links WHERE local_profile_id = ? AND backend = ?',
          variables: <Variable<Object>>[
            Variable<String>(localProfile.value),
            Variable<String>(_backend),
          ],
        )
        .get();
    if (rows.isEmpty) {
      return null;
    }
    final QueryRow row = rows.first;
    return SyncProfileLink(
      localProfileId: localProfile,
      backend: _backend,
      ownerUserId: OwnerUserId(row.read<String>('owner_user_id')),
      remoteProfileId: RemoteProfileId(row.read<String>('remote_profile_id')),
      state: _stateFrom(row.read<String>('state')),
      accountFingerprint: row.readNullable<String>('account_fingerprint'),
    );
  }

  @override
  Future<void> save(SyncProfileLink link) async {
    final int now = _clock.utcNow().microsecondsSinceEpoch;
    await _db.customUpdate(
      'INSERT INTO sync_profile_links '
      '(local_profile_id, backend, owner_user_id, remote_profile_id, state, '
      'account_fingerprint, linked_at_utc, updated_at_utc) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?) '
      // Upsert rather than insert: re-signing in to the SAME account must be
      // idempotent. `linked_at_utc` is preserved on conflict so it keeps meaning
      // "when this device first linked to this account".
      'ON CONFLICT(local_profile_id, backend) DO UPDATE SET '
      'owner_user_id = excluded.owner_user_id, '
      'remote_profile_id = excluded.remote_profile_id, '
      'state = excluded.state, '
      'account_fingerprint = excluded.account_fingerprint, '
      'updated_at_utc = excluded.updated_at_utc',
      variables: <Variable<Object>>[
        Variable<String>(link.localProfileId.value),
        Variable<String>(link.backend),
        Variable<String>(link.ownerUserId.value),
        Variable<String>(link.remoteProfileId.value),
        Variable<String>(link.state.name),
        Variable<String>(link.accountFingerprint),
        Variable<int>(now),
        Variable<int>(now),
      ],
      updates: <TableInfo<Table, Object?>>{_db.syncProfileLinks},
    );
  }

  @override
  Future<void> delete(ProfileId localProfile) async {
    await _db.customUpdate(
      'DELETE FROM sync_profile_links '
      'WHERE local_profile_id = ? AND backend = ?',
      variables: <Variable<Object>>[
        Variable<String>(localProfile.value),
        Variable<String>(_backend),
      ],
      updates: <TableInfo<Table, Object?>>{_db.syncProfileLinks},
    );
  }

  /// Maps the stored state name back to the enum.
  ///
  /// An unrecognised value degrades to [SyncLinkState.linked] rather than
  /// throwing: the row's *presence* is what the account-change check depends on,
  /// and refusing to read it would silently reopen the hole this store closes.
  static SyncLinkState _stateFrom(String name) =>
      SyncLinkState.values.firstWhere(
        (SyncLinkState state) => state.name == name,
        orElse: () => SyncLinkState.linked,
      );
}
