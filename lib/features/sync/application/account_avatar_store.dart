/// Records the signed-in account's display identity on the local profile
/// (R-SYNC-001).
///
/// A narrow write port: it can set a display name and a nullable avatar URL on
/// the active profile and nothing else. It cannot create or rekey a profile row
/// and cannot touch any other column — so giving the sign-in flow access to it
/// does not give that flow write access to the installation root.
///
/// **Not routed through the command bus, deliberately.** The bus exists so domain
/// mutations serialize and produce receipts, outbox groups, and search
/// projections. These values are none of those things: `profiles` is local-only in
/// the replication manifest, they are derived from the account rather than
/// authored by the user, and every device obtains the identical values from the
/// provider at its own sign-in. It follows the same plain-upsert precedent as the
/// device-local preference stores (see `SettingsHomeLayoutStore`), and is fully
/// reconstructible by signing in again.
library;

import 'package:forge/core/domain/id.dart';

/// The display identity a provider reported for the signed-in account.
final class AccountDisplayIdentity {
  const AccountDisplayIdentity({this.displayName, this.avatarUrl});

  /// The provider's human name for the account, or null when it reported none.
  ///
  /// Bootstrap seeds the local profile with a placeholder (`'You'`), which is
  /// what the account chrome showed for every signed-in user before this existed
  /// — including the initials derived from it, so a signed-in "Zeeshan" rendered
  /// as `Y`.
  final String? displayName;

  /// The provider's avatar URL, or null.
  final String? avatarUrl;

  /// Whether there is anything worth writing.
  bool get isEmpty => displayName == null && avatarUrl == null;
}

/// Writes the account's display identity onto the active local profile.
abstract interface class AccountAvatarStore {
  /// Sets (or, with null, clears) the avatar URL for [profileId].
  ///
  /// Clearing on sign-out is what keeps a signed-out device from continuing to
  /// display an account's face.
  Future<void> setAvatarUrl(ProfileId profileId, String? avatarUrl);

  /// Sets the display name for [profileId].
  ///
  /// Separate from [setAvatarUrl] because the two have different lifetimes: the
  /// avatar is cleared on sign-out (it identifies an account that is no longer
  /// signed in), while the name is **kept**. A name is the least surprising thing
  /// for a local-first app to remember about its own user, and blanking it back to
  /// a placeholder on sign-out would look like data loss.
  Future<void> setDisplayName(ProfileId profileId, String displayName);
}
