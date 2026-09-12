/// Drift-backed [AccountAvatarStore] over the local `profiles` row.
library;

import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/account_avatar_store.dart';

/// Updates only the display-identity columns of `profiles` for one profile.
final class DriftAccountAvatarStore implements AccountAvatarStore {
  const DriftAccountAvatarStore(this._db, this._clock);

  final ForgeSchemaDatabase _db;
  final Clock _clock;

  @override
  Future<void> setAvatarUrl(ProfileId profileId, String? avatarUrl) =>
      _update('avatar_url', avatarUrl, profileId);

  @override
  Future<void> setDisplayName(ProfileId profileId, String displayName) {
    final String trimmed = displayName.trim();
    if (trimmed.isEmpty) {
      // `display_name` is NOT NULL and the chrome derives initials from it, so an
      // empty provider name must leave the existing value alone rather than blank
      // the profile.
      return Future<void>.value();
    }
    return _update('display_name', trimmed, profileId);
  }

  /// Updates one named column. The column name comes from this file's own call
  /// sites, never from input, so interpolating it cannot inject; the value and the
  /// profile id are bound as variables.
  ///
  /// `customUpdate` with an explicit `updates` set, **not** `customStatement`: a
  /// raw statement does not tell Drift which tables changed, so no stream query
  /// watching `profiles` is notified. [DriftProfileIdentityReader] declares
  /// `readsFrom: {profiles}` and drives the account chrome, so writing through a
  /// raw statement left the header showing the previous account until the app was
  /// relaunched — the write had landed, only the notification was missing.
  Future<void> _update(String column, String? value, ProfileId profileId) {
    // An UPDATE, never an upsert: this must not be able to bring a profile row
    // into existence. A store with no profile is a bootstrap problem, and
    // inventing a row here would produce one with no locale or timezone.
    return _db.customUpdate(
      'UPDATE profiles SET $column = ?, updated_at_utc = ? WHERE id = ?',
      variables: <Variable<Object>>[
        // `Variable<T extends Object>` holds a nullable `value`, so this is how a
        // NULL is bound — which is what clearing the avatar on sign-out needs.
        Variable<String>(value),
        Variable<int>(_clock.utcNow().microsecondsSinceEpoch),
        Variable<String>(profileId.value),
      ],
      updates: <TableInfo<Table, Object?>>{_db.profiles},
    );
  }
}
