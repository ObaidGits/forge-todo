/// Fetch-once, cache-on-disk access to the account avatar image.
///
/// The whole point of this port is *when* the network is touched. Rendering an
/// avatar straight from a provider URL would contact that provider on every paint
/// of the app chrome, which turns an app that boots with zero network egress into
/// one that reports every app-open — and every navigation — to the identity
/// provider. Fetching once per device and serving the cached bytes afterwards
/// keeps the visible result identical while reducing that to a single request.
///
/// Failure is always "no image", never an error surfaced to the user: provider
/// avatar URLs rotate and expire, so a miss is an expected steady state and the
/// caller falls back to initials.
///
/// It lives in `core/domain/` as a port interface — pure Dart, no framework, no
/// `dart:io` — because the widget that consumes it is a shared `core/ui`
/// component, and the presentation boundary permits only `core/domain` and
/// `core/ui` imports there. The HTTP + filesystem implementation sits in
/// `features/sync/infrastructure/`, where `package:http` is confined.
library;

import 'dart:typed_data';

/// Resolves an avatar URL to locally cached image bytes.
abstract interface class AvatarImageCache {
  /// Returns the cached bytes for [url], fetching once if not yet cached.
  ///
  /// Returns null when [url] is null, when the fetch fails, or when the response
  /// is not a usable image. Implementations must not throw: the caller renders
  /// initials for null and has no other recovery to offer.
  Future<Uint8List?> load(String? url);
}

/// An [AvatarImageCache] that never fetches and never has anything cached.
///
/// The default in every build that has not wired a real cache, and in tests. Its
/// existence means the widget layer has one code path — "ask the cache, fall back
/// to initials" — instead of a nullable cache plus a null check at each use.
final class NullAvatarImageCache implements AvatarImageCache {
  const NullAvatarImageCache();

  @override
  Future<Uint8List?> load(String? url) async => null;
}
