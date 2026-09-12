/// The read side of the local profile's identity, as the account surface needs
/// it.
///
/// The installation root owns exactly one active profile row. Its display name
/// is the only identity field that legitimately reaches presentation, and it is
/// also the one field remote profile metadata may project onto the existing
/// local profile — so it is the same value on every linked device with nothing
/// extra to replicate.
///
/// This is a narrow read port on purpose. It exposes a name and nothing else:
/// no profile id, no locale, no timezone, no settings. A header that only needs
/// to greet the user must not be given a handle that can reach the rest of the
/// profile row.
library;

/// The presentation-safe identity of the active local profile.
final class ProfileIdentity {
  const ProfileIdentity({required this.displayName, this.avatarUrl});

  /// The profile's display name. Never empty in a provisioned store (bootstrap
  /// seeds a default), but presentation still treats an empty string as "no
  /// name" rather than trusting the invariant.
  final String displayName;

  /// The account avatar URL recorded at sign-in, or null.
  ///
  /// A URL, not image bytes. It is resolved through [AvatarImageCache] — fetched
  /// once per device and served from disk afterwards — never by handing it to a
  /// network image widget, which would contact the identity provider on every
  /// paint of the app chrome.
  final String? avatarUrl;

  /// Whether the name is usable for display.
  bool get hasDisplayName => displayName.trim().isNotEmpty;

  @override
  bool operator ==(Object other) =>
      other is ProfileIdentity &&
      other.displayName == displayName &&
      other.avatarUrl == avatarUrl;

  @override
  int get hashCode => Object.hash(displayName, avatarUrl);
}

/// Watches the active local profile's identity.
///
/// The stream is the reactive form because the display name can change without
/// any UI interaction on this device: remote profile metadata projects onto it
/// during a pull. A one-shot read taken at bootstrap would render a stale name
/// until the next launch.
abstract interface class ProfileIdentityReader {
  /// Emits the active profile's identity, and again whenever it changes.
  ///
  /// Emits null while no active profile exists (before provisioning completes,
  /// or in a build with no encrypted runtime open).
  Stream<ProfileIdentity?> watchActive();
}
