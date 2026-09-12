/// Composition seams for the account identity shown in the app chrome.
///
/// Like the Life Area seams, these are null/empty-by-default providers that the
/// composition root overrides once the encrypted runtime is open. They live in
/// `lib/app/` because the chrome that reads them (`ForgeScaffold`) is an app-layer
/// surface and the profile row they project is an installation-root concern, not
/// a feature's.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/application/profile_identity.dart';
import 'package:forge/core/domain/avatar_image_cache.dart';

/// The active profile identity reader. Null until the composition root wires it,
/// which is also the state in tests and before the store is open.
final Provider<ProfileIdentityReader?> profileIdentityReaderProvider =
    Provider<ProfileIdentityReader?>((Ref ref) => null);

/// The active profile's identity, or null when unknown.
///
/// Resolves to `AsyncValue.data(null)` — not a loading state — when no reader is
/// wired, so chrome that depends on it renders its "no identity" form
/// immediately instead of holding a spinner forever in a build with no store.
final StreamProvider<ProfileIdentity?> profileIdentityProvider =
    StreamProvider<ProfileIdentity?>((Ref ref) {
      final ProfileIdentityReader? reader = ref.watch(
        profileIdentityReaderProvider,
      );
      if (reader == null) {
        return Stream<ProfileIdentity?>.value(null);
      }
      return reader.watchActive();
    });

/// Resolves the account avatar URL to cached bytes.
///
/// Defaults to [NullAvatarImageCache], so a build that has not wired a cache
/// renders initials — identical to the behaviour before avatars existed — rather
/// than falling back to a per-paint network fetch.
final Provider<AvatarImageCache> avatarImageCacheProvider =
    Provider<AvatarImageCache>((Ref ref) => const NullAvatarImageCache());

/// The account avatar URL to render, or null when there is none.
final Provider<String?> profileAvatarUrlProvider = Provider<String?>((Ref ref) {
  final ProfileIdentity? identity = switch (ref.watch(
    profileIdentityProvider,
  )) {
    AsyncData<ProfileIdentity?>(:final ProfileIdentity? value) => value,
    _ => null,
  };
  return identity?.avatarUrl;
});

/// The display name to render, or null when there is none to render.
///
/// Collapses the async and empty cases into one question the chrome can ask
/// without branching on [AsyncValue]: an error or a missing/blank name all mean
/// "show the signed-out form". A failed profile read must not surface as an
/// error banner over the whole shell — the name is decoration, not content.
final Provider<String?> profileDisplayNameProvider = Provider<String?>((
  Ref ref,
) {
  // Matched explicitly rather than via a convenience getter so the loading and
  // error cases are visibly folded into "no name" instead of relying on a
  // nullable-value accessor whose error behaviour is easy to misread.
  final ProfileIdentity? identity = switch (ref.watch(
    profileIdentityProvider,
  )) {
    AsyncData<ProfileIdentity?>(:final ProfileIdentity? value) => value,
    _ => null,
  };
  if (identity == null || !identity.hasDisplayName) {
    return null;
  }
  return identity.displayName.trim();
});
