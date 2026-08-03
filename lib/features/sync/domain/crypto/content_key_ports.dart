/// The two ports that make sealing usable across launches and across devices
/// (R-SYNC-007, R-SEC-004).
///
/// Without them the feature is technically complete and practically unusable: the
/// user retypes a passphrase on every launch, and a second device can never read
/// the account at all.
///
/// Pure domain: ports only.
library;

import 'package:forge/features/sync/domain/crypto/content_key_wrap.dart';
import 'package:forge/features/sync/domain/crypto/sync_content_cipher.dart';

/// Remembers the **unwrapped** content key between launches.
///
/// ## Why caching the key at rest is the right trade here
///
/// Requiring the passphrase on every launch sounds stricter, and in practice is
/// worse: a background sync cannot then run at all, so the user is pushed toward a
/// short, memorable passphrase — the one property that actually weakens the scheme,
/// since the passphrase is what an offline attack targets.
///
/// The cache is only sound because it targets the **OS secret store**, which is
/// already the custodian for the local database key. So the content key gains no
/// weaker a resting place than the data it protects: an attacker who can read this
/// cache can already read the local database directly, and does not need the sync
/// copy at all. Storing it anywhere less protected — a settings row, a plain file —
/// would be a genuine downgrade, and is why this is a distinct port rather than a
/// reuse of the envelope store.
///
/// Implementations MUST distinguish "reachable but empty" (`null`) from "the store
/// is unavailable" (throw), because collapsing the two would make a keyring outage
/// look like a fresh install and silently demand the passphrase — or worse, look
/// like sealing was never enabled.
abstract interface class SecureContentKeyCache {
  /// The cached key for [keyId], or null when nothing is cached for it.
  ///
  /// [keyId] is checked so a stale cache from a previous content key is never
  /// returned as the current one; that would decrypt everything to garbage while
  /// authenticating nothing.
  Future<SyncContentKey?> read(String keyId);

  /// Caches [key] for future launches.
  Future<void> write(SyncContentKey key);

  /// Forgets any cached key. Called on lock, sign-out and disable.
  Future<void> clear();
}

/// Raised when the envelope set cannot be published to or fetched from the
/// backend. Carries no secret material.
final class ContentKeyGatewayException implements Exception {
  const ContentKeyGatewayException(this.reason);

  final String reason;

  @override
  String toString() => 'ContentKeyGatewayException: $reason';
}

/// Publishes and fetches the wrapped-key envelope set so a **second device** can
/// recover the account.
///
/// ## Why it is safe to hand these blobs to the server
///
/// Every member of the set is ciphertext under a KEK derived from a secret the
/// server never sees, and the set deliberately carries no verifier — so there is
/// nothing an operator can test a passphrase guess against more cheaply than
/// running the full Argon2id derivation. The server's copy is what turns "you can
/// recover on this device" into "you can recover on any device".
///
/// The server MUST still scope the row to its owner. Not because the blobs are
/// readable, but because letting any account fetch any other account's set would
/// hand an attacker an unlimited supply of offline targets. That is enforced by
/// row-level security, not by the client.
abstract interface class ContentKeyEnvelopeGateway {
  /// Uploads [envelopes] for the authenticated account, replacing any previous
  /// set. Idempotent.
  Future<void> publish(ContentKeyEnvelopeSet envelopes);

  /// The account's stored set, or null when it has never enabled sealing.
  Future<ContentKeyEnvelopeSet?> fetch();

  /// Removes the account's set. Used when sealing is disabled for good.
  Future<void> delete();
}
