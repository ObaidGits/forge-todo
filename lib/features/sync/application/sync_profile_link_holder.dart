/// The single mutable holder of the active account/profile link (R-SYNC-001).
///
/// ## Why this exists
///
/// The remote profile id **cannot be known before sign-in**. A device asks the
/// server to adopt its local profile id, but that is only a preference: on an
/// installation where a different account already linked, that id is taken and
/// the server allocates a fresh one. The authoritative id is whatever
/// `forge.ensure_remote_profile` returns, together with the account subject
/// (`owner_user_id`) the server derived from `auth.uid()`.
///
/// Composition therefore cannot bake a link into the wire boundary. Before this
/// holder existed, the composition root built one statically from the local
/// profile id and a **fabricated** owner, marked `linked` before any sign-in had
/// happened. Push serialized against that guess, so a second account's pushes
/// addressed the first account's profile and were refused by RLS.
///
/// Everything that needs the link reads it through here, so there is exactly one
/// answer to "who are we linked as right now" and it changes in one place.
library;

import 'package:forge/features/sync/domain/sync_identity.dart';

/// Holds the active [SyncProfileLink], or null when signed out.
final class SyncProfileLinkHolder {
  SyncProfileLinkHolder([this._link]);

  SyncProfileLink? _link;

  /// The active link, or null when signed out.
  SyncProfileLink? get link => _link;

  /// Replaces the active link once the server has settled the identity.
  void bind(SyncProfileLink link) => _link = link;

  /// Clears the link on sign-out.
  ///
  /// Leaving a stale link behind would let the wire boundary keep translating
  /// identities for an account that is no longer signed in, so this is not
  /// merely tidy — `SyncIdentityTranslator` refuses to translate without a link,
  /// which is the correct behaviour once signed out.
  void clear() => _link = null;
}
