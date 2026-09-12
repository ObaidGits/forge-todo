/// The credentials one attachment transfer needs (R-NOTE-006).
///
/// Deliberately narrower than the sync session it is usually adapted from, and
/// deliberately owned by this feature: `features/notes` may not import
/// `features/sync/infrastructure`, and it should not want to — an attachment
/// transfer needs a bearer token and an owner path segment, not sync's identity
/// types, its cursor, or its link state.
///
/// The composition root adapts whatever the account layer holds into this. Both
/// values are null when signed out or unlinked, and a transfer refuses rather than
/// inventing a path the server must reject.
library;

abstract interface class AttachmentTransportSession {
  /// The current account access token, or null when signed out.
  String? get accessToken;

  /// The first segment of every object path: the remote profile that owns these
  /// files. Null when unlinked.
  ///
  /// This is not a naming convention. Migration 0011's row-level security reads
  /// this exact segment and requires it to be a profile owned by `auth.uid()`, so
  /// the path *is* the authorization check.
  String? get ownerPathSegment;
}
