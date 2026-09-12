/// Drift-backed [ProfileIdentityReader] over the installation-root `profiles`
/// table.
library;

import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/core/application/profile_identity.dart';

/// Reads the active local profile's display name reactively.
///
/// Read-only by construction: it issues a single `SELECT` and owns no write
/// path, so it cannot bypass the writer lock / command bus that every mutation
/// goes through.
final class DriftProfileIdentityReader implements ProfileIdentityReader {
  const DriftProfileIdentityReader(this._db);

  final ForgeSchemaDatabase _db;

  @override
  Stream<ProfileIdentity?> watchActive() {
    // Declaring `readsFrom` is what makes this reactive: Drift re-runs the
    // query when `profiles` is written, which is how a display name projected
    // by a sync pull reaches the header without a relaunch.
    return _db
        .customSelect(
          'SELECT display_name, avatar_url FROM profiles '
          'WHERE is_active = 1 LIMIT 1',
          readsFrom: <ResultSetImplementation<HasResultSet, dynamic>>{
            _db.profiles,
          },
        )
        .watch()
        .map((List<QueryRow> rows) {
          if (rows.isEmpty) {
            return null;
          }
          return ProfileIdentity(
            displayName: rows.first.read<String>('display_name'),
            avatarUrl: rows.first.readNullable<String>('avatar_url'),
          );
        })
        .distinct();
  }
}
