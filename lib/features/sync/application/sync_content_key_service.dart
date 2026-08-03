/// Enabling, unlocking and rotating the sync content key (R-SYNC-007).
///
/// This is the whole lifecycle of the sealed-content trust model, in one place:
///
/// ```
///   enable(passphrase)  ──▶ mints a random CEK, wraps it twice,
///                           returns the recovery code ONCE
///   unlockWithPassphrase ─┐
///   unlockWithRecoveryCode┴▶ recovers the same CEK on any device
///   rotatePassphrase     ──▶ re-wraps 32 bytes; content is untouched
///   disable              ──▶ forgets the key; server rows stay sealed
/// ```
///
/// Every operation returns a [Result] rather than throwing, so a wrong passphrase
/// is an ordinary outcome the UI renders — not an exception path.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:forge/core/domain/result.dart';
import 'package:forge/features/sync/application/sync_content_sealer.dart';
import 'package:forge/features/sync/domain/crypto/content_key_ports.dart';
import 'package:forge/features/sync/domain/crypto/content_key_wrap.dart';
import 'package:forge/features/sync/domain/crypto/sync_content_cipher.dart';
import 'package:forge/features/sync/domain/crypto/sync_key_recovery.dart';

/// The outcome of enabling sealing: the live key plus the recovery code, which is
/// shown **once** and never recoverable afterwards.
///
/// The code is returned rather than stored on purpose. Persisting it would defeat
/// its function: a code sitting in the same database as the wrapped blobs is not a
/// second, independent recovery path.
final class ContentSealingEnabled {
  const ContentSealingEnabled({
    required this.key,
    required this.recoveryCode,
    required this.envelopes,
  });

  final SyncContentKey key;

  /// Show this to the user once, then drop it.
  final SyncRecoveryCode recoveryCode;

  final ContentKeyEnvelopeSet envelopes;
}

/// Why a content-key operation failed. Stable codes so the UI can respond without
/// matching on prose.
abstract final class SyncContentKeyFailures {
  static const String notEnabled = 'sync.content_key.not_enabled';
  static const String alreadyEnabled = 'sync.content_key.already_enabled';
  static const String wrongSecret = 'sync.content_key.wrong_secret';
  static const String pathUnavailable = 'sync.content_key.path_unavailable';
  static const String weakPassphrase = 'sync.content_key.weak_passphrase';
  static const String malformedRecoveryCode =
      'sync.content_key.malformed_recovery_code';
  static const String corruptEnvelopes = 'sync.content_key.corrupt_envelopes';
}

/// Manages the content key's lifecycle over a [ContentKeyWrapper] and a
/// [SyncContentKeyStore].
final class SyncContentKeyService {
  const SyncContentKeyService({
    required this.wrapper,
    required this.store,
    required this.cipher,
    this.keyCache,
    this.gateway,
    this.minimumPassphraseLength = defaultMinimumPassphraseLength,
  });

  /// A floor, not a policy theatre: the passphrase guards an offline-attackable
  /// blob, so length is the only property that reliably helps. Composition rules
  /// are deliberately absent — they push users toward predictable substitutions
  /// without adding real entropy.
  static const int defaultMinimumPassphraseLength = 12;

  final ContentKeyWrapper wrapper;
  final SyncContentKeyStore store;

  /// The AEAD used to seal field values.
  ///
  /// Held here so [sealerFor] can build a sealer without the caller reaching for a
  /// concrete cipher. That matters for layering: the presentation controller that
  /// unlocks the key would otherwise have to import the `pointycastle` adapter
  /// directly, which the architecture gate correctly forbids.
  final SyncContentCipher cipher;

  /// Remembers the unwrapped key between launches, when a secret store is
  /// available. Null means the passphrase is required every session.
  final SecureContentKeyCache? keyCache;

  /// Publishes the envelope set so another device can recover the account. Null
  /// means recovery works only on devices that already hold the local cache.
  final ContentKeyEnvelopeGateway? gateway;

  final int minimumPassphraseLength;

  /// Whether this account has enabled sealing.
  Future<bool> get isEnabled async => await store.load() != null;

  /// Whether sealing was switched on over an account that had already synced, so
  /// the server still holds cleartext rows.
  ///
  /// Reads the fact recorded at enable time. Defaults to `false` when sealing is
  /// not enabled, since there is nothing to warn about.
  Future<bool> get sealedOverExistingSync async =>
      (await store.load())?.sealedOverExistingSync ?? false;

  /// Forgets the cached key without disabling sealing, so the next push blocks.
  Future<void> forgetCachedKey() => _clearCache();

  /// A sealer over [key], ready to hand to the sealing gate.
  SyncContentSealer sealerFor(SyncContentKey key) =>
      SyncContentSealer(cipher: cipher, key: key);

  /// The cached key from a previous session, or null when none is available.
  ///
  /// Returns null rather than throwing when the secret store is unreachable: a
  /// keyring outage should degrade to "ask for the passphrase", never to "sealing
  /// was not enabled". The caller keeps the gate marked as sealed either way, so a
  /// failed restore blocks pushing instead of downgrading it.
  Future<SyncContentKey?> restoreCachedKey() async {
    final SecureContentKeyCache? cache = keyCache;
    final ContentKeyEnvelopeSet? envelopes = await store.load();
    if (cache == null || envelopes == null) {
      return null;
    }
    try {
      return await cache.read(envelopes.keyId);
    } on Object {
      // Deliberately broad: any secret-store failure means "no cached key", which
      // is a safe answer. Distinguishing them would change nothing the caller does.
      return null;
    }
  }

  /// Fetches the account's envelope set from the backend and adopts it locally.
  ///
  /// This is what makes a **second device** possible: without it the wrapped key
  /// only exists on the device that enabled sealing, and the recovery code has
  /// nothing to unwrap. Returns false when no gateway is wired or the account has
  /// no published set.
  ///
  /// A locally stored set is **not** overwritten. The local copy is the one whose
  /// key may already be cached and in active use; replacing it with a server copy
  /// mid-session could swap the key out from under sealed rows written moments ago.
  Future<bool> adoptPublishedEnvelopes() async {
    final ContentKeyEnvelopeGateway? remote = gateway;
    if (remote == null || await store.load() != null) {
      return false;
    }
    final ContentKeyEnvelopeSet? published = await remote.fetch();
    if (published == null) {
      return false;
    }
    await store.save(published);
    return true;
  }

  /// Mints a new content key and wraps it under both paths.
  ///
  /// Fails when sealing is already enabled: silently replacing the key would
  /// orphan every row already sealed under the old one.
  /// [accountHasSyncedBefore] is the caller's **measurement**, not a guess: the
  /// moment sealing is switched on is the only cheap opportunity to know whether
  /// the server already holds cleartext rows. It is recorded in the envelope set so
  /// the surface can later warn honestly instead of inferring, and so
  /// "sealed from the first push" stays distinguishable from "sealed over existing
  /// history".
  Future<Result<ContentSealingEnabled>> enable({
    required String passphrase,
    required bool accountHasSyncedBefore,
  }) async {
    if (await store.load() != null) {
      return _fail(
        SyncContentKeyFailures.alreadyEnabled,
        'Content sealing is already enabled for this account.',
      );
    }
    if (passphrase.length < minimumPassphraseLength) {
      return _fail(
        SyncContentKeyFailures.weakPassphrase,
        'Passphrase must be at least $minimumPassphraseLength characters.',
      );
    }

    final SyncContentKey key = SyncContentKey(
      keyId: _mintKeyId(),
      material: Uint8List.fromList(
        wrapper.randomBytes(SyncContentKey.requiredLength),
      ),
    );
    final SyncRecoveryCode recoveryCode = _mintRecoveryCode();

    final ContentKeyEnvelopeSet envelopes = ContentKeyEnvelopeSet(
      keyId: key.keyId,
      sealedOverExistingSync: accountHasSyncedBefore,
      wraps: <WrappedContentKey>[
        wrapper.wrap(
          key: key,
          secret: utf8.encode(passphrase),
          path: ContentKeyUnwrapPath.passphrase,
        ),
        wrapper.wrap(
          key: key,
          secret: utf8.encode(recoveryCode.normalized),
          path: ContentKeyUnwrapPath.recoveryCode,
        ),
      ],
    );
    // Both paths must exist before this is persisted; an account with one path has
    // a single point of failure, which is exactly what the recovery code prevents.
    assert(envelopes.hasEveryPath, 'Enabling must issue every unwrap path.');

    // Local first. The local copy is what this device unlocks from, so it must
    // survive even if the backend is unreachable — otherwise enabling while offline
    // would mint a key the device cannot use.
    await store.save(envelopes);
    await _cache(key);
    await _publish(envelopes);
    return Success<ContentSealingEnabled>(
      ContentSealingEnabled(
        key: key,
        recoveryCode: recoveryCode,
        envelopes: envelopes,
      ),
    );
  }

  /// Recovers the content key from the user's passphrase.
  Future<Result<SyncContentKey>> unlockWithPassphrase(String passphrase) =>
      _unlock(
        path: ContentKeyUnwrapPath.passphrase,
        secret: utf8.encode(passphrase),
      );

  /// Recovers the content key from the one-time recovery code.
  ///
  /// The code is normalized first, so the separators, case and confusable glyphs a
  /// human introduces when copying it off paper do not cause a false rejection.
  Future<Result<SyncContentKey>> unlockWithRecoveryCode(String input) async {
    final SyncRecoveryCode code;
    try {
      code = SyncRecoveryCode.parse(input);
    } on RecoveryCodeException catch (error) {
      // The checksum catches a mistyped code before the deliberately slow KDF
      // runs, so "you mistyped it" costs nothing.
      return _fail(
        SyncContentKeyFailures.malformedRecoveryCode,
        'That recovery code is not valid (${error.rejection.name}).',
      );
    }
    return _unlock(
      path: ContentKeyUnwrapPath.recoveryCode,
      secret: utf8.encode(code.normalized),
    );
  }

  /// Replaces the passphrase, keeping the same content key.
  ///
  /// This re-wraps 32 bytes. Nothing already sealed is re-encrypted, which is the
  /// whole reason the CEK is random rather than derived from the passphrase.
  Future<Result<ContentKeyEnvelopeSet>> rotatePassphrase({
    required String currentPassphrase,
    required String newPassphrase,
  }) async {
    if (newPassphrase.length < minimumPassphraseLength) {
      return _fail(
        SyncContentKeyFailures.weakPassphrase,
        'Passphrase must be at least $minimumPassphraseLength characters.',
      );
    }
    final Result<SyncContentKey> unlocked = await unlockWithPassphrase(
      currentPassphrase,
    );
    return switch (unlocked) {
      Failed<SyncContentKey>(:final Failure failure) =>
        Failed<ContentKeyEnvelopeSet>(failure),
      Success<SyncContentKey>(value: final SyncContentKey key) =>
        await _rewrapPassphrase(key: key, newPassphrase: newPassphrase),
    };
  }

  /// Issues a fresh recovery code, invalidating the previous one.
  ///
  /// Needed after the code has been shown, written down and possibly exposed — and
  /// because a user who has lost the code but still knows the passphrase would
  /// otherwise be left with one path.
  Future<Result<SyncRecoveryCode>> reissueRecoveryCode({
    required String passphrase,
  }) async {
    final Result<SyncContentKey> unlocked = await unlockWithPassphrase(
      passphrase,
    );
    return switch (unlocked) {
      Failed<SyncContentKey>(:final Failure failure) =>
        Failed<SyncRecoveryCode>(failure),
      Success<SyncContentKey>(value: final SyncContentKey key) =>
        await _reissue(key),
    };
  }

  /// Forgets the content key locally.
  ///
  /// Rows already sealed on the server stay sealed: this does not and cannot
  /// unseal them, and pretending otherwise would be the dangerous version of this
  /// operation. Re-reading them later needs the passphrase or recovery code again.
  ///
  /// The published envelope set is deliberately **kept** unless [forgetRemotely] is
  /// set. Deleting it is the one irreversible step here — with the set gone, no
  /// passphrase or recovery code can ever open the rows the server still holds, so
  /// it must be an explicit choice rather than a side effect of turning a switch
  /// off.
  Future<void> disable({bool forgetRemotely = false}) async {
    await store.clear();
    await _clearCache();
    if (forgetRemotely) {
      await _deleteRemote();
    }
  }

  /// Records that a re-seal bootstrap has replaced the server generation, so the
  /// surface may stop warning about cleartext history.
  Future<void> markReSealed() async {
    final ContentKeyEnvelopeSet? existing = await store.load();
    if (existing == null || !existing.sealedOverExistingSync) {
      return;
    }
    final ContentKeyEnvelopeSet updated = existing.markReSealed();
    await store.save(updated);
    await _publish(updated);
  }

  Future<Result<ContentKeyEnvelopeSet>> _rewrapPassphrase({
    required SyncContentKey key,
    required String newPassphrase,
  }) async {
    final ContentKeyEnvelopeSet? existing = await store.load();
    if (existing == null) {
      return _fail(
        SyncContentKeyFailures.notEnabled,
        'Content sealing is not enabled for this account.',
      );
    }
    final WrappedContentKey? recoveryWrap = existing.wrapFor(
      ContentKeyUnwrapPath.recoveryCode,
    );
    final ContentKeyEnvelopeSet updated = ContentKeyEnvelopeSet(
      keyId: existing.keyId,
      sealedOverExistingSync: existing.sealedOverExistingSync,
      wraps: <WrappedContentKey>[
        // A fresh salt, not the old one: reusing it would let an attacker who
        // captured the previous blob amortise work against the new passphrase.
        wrapper.wrap(
          key: key,
          secret: utf8.encode(newPassphrase),
          path: ContentKeyUnwrapPath.passphrase,
        ),
        ?recoveryWrap,
      ],
    );
    await store.save(updated);
    await _cache(key);
    await _publish(updated);
    return Success<ContentKeyEnvelopeSet>(updated);
  }

  Future<Result<SyncRecoveryCode>> _reissue(SyncContentKey key) async {
    final ContentKeyEnvelopeSet? existing = await store.load();
    if (existing == null) {
      return _fail(
        SyncContentKeyFailures.notEnabled,
        'Content sealing is not enabled for this account.',
      );
    }
    final SyncRecoveryCode code = _mintRecoveryCode();
    final WrappedContentKey? passphraseWrap = existing.wrapFor(
      ContentKeyUnwrapPath.passphrase,
    );
    final ContentKeyEnvelopeSet updated = ContentKeyEnvelopeSet(
      keyId: existing.keyId,
      sealedOverExistingSync: existing.sealedOverExistingSync,
      wraps: <WrappedContentKey>[
        ?passphraseWrap,
        wrapper.wrap(
          key: key,
          secret: utf8.encode(code.normalized),
          path: ContentKeyUnwrapPath.recoveryCode,
        ),
      ],
    );
    await store.save(updated);
    await _publish(updated);
    return Success<SyncRecoveryCode>(code);
  }

  Future<Result<SyncContentKey>> _unlock({
    required ContentKeyUnwrapPath path,
    required List<int> secret,
  }) async {
    final ContentKeyEnvelopeSet? envelopes = await store.load();
    if (envelopes == null) {
      return _fail(
        SyncContentKeyFailures.notEnabled,
        'Content sealing is not enabled for this account.',
      );
    }
    final WrappedContentKey? wrapped = envelopes.wrapFor(path);
    if (wrapped == null) {
      return _fail(
        SyncContentKeyFailures.pathUnavailable,
        'No ${path.name} recovery path was issued for this account.',
      );
    }
    try {
      final SyncContentKey key = wrapper.unwrap(
        wrapped: wrapped,
        secret: secret,
        keyId: envelopes.keyId,
      );
      // Warm the cache so the next launch does not ask again. A cache failure must
      // not fail the unlock: the key is already recovered and usable this session.
      await _cache(key);
      return Success<SyncContentKey>(key);
    } on ContentKeyWrapException {
      // Wrong secret and tampered blob are not distinguished — telling them apart
      // would be an oracle.
      return _fail(
        SyncContentKeyFailures.wrongSecret,
        'That secret did not unlock the content key.',
      );
    }
  }

  /// A random, non-guessable key id. Not secret, but not derived from anything
  /// user-visible either, so it leaks nothing about the account.
  String _mintKeyId() =>
      base64Url.encode(wrapper.randomBytes(16)).replaceAll('=', '');

  SyncRecoveryCode _mintRecoveryCode() {
    // Rejection-free mapping: each random byte is reduced modulo the alphabet
    // size. The alphabet is 32 symbols and 256 is a whole multiple of 32, so the
    // modulo introduces **no** bias — worth stating, because the same pattern over
    // a non-power-of-two alphabet silently would.
    final List<int> bytes = wrapper.randomBytes(SyncRecoveryCode.payloadLength);
    final StringBuffer payload = StringBuffer();
    for (final int byte in bytes) {
      payload.write(
        SyncRecoveryCode.alphabet[byte % SyncRecoveryCode.alphabet.length],
      );
    }
    return SyncRecoveryCode.fromPayload(payload.toString());
  }

  /// Best-effort cache write. A secret-store outage must never fail an operation
  /// that has already succeeded — the cost is only that the next launch asks for
  /// the passphrase again.
  Future<void> _cache(SyncContentKey key) async {
    final SecureContentKeyCache? cache = keyCache;
    if (cache == null) {
      return;
    }
    try {
      await cache.write(key);
    } on Object {
      // Intentionally swallowed; see above.
    }
  }

  Future<void> _clearCache() async {
    final SecureContentKeyCache? cache = keyCache;
    if (cache == null) {
      return;
    }
    try {
      await cache.clear();
    } on Object {
      // Intentionally swallowed.
    }
  }

  /// Best-effort publish. The local set is already saved, so a backend outage
  /// leaves this device fully working and only delays multi-device recovery; the
  /// surface reports the unpublished state separately rather than failing the
  /// enable.
  Future<void> _publish(ContentKeyEnvelopeSet envelopes) async {
    final ContentKeyEnvelopeGateway? remote = gateway;
    if (remote == null) {
      return;
    }
    try {
      await remote.publish(envelopes);
    } on Object {
      // Intentionally swallowed; see above.
    }
  }

  Future<void> _deleteRemote() async {
    final ContentKeyEnvelopeGateway? remote = gateway;
    if (remote == null) {
      return;
    }
    try {
      await remote.delete();
    } on Object {
      // Intentionally swallowed.
    }
  }

  static Failed<T> _fail<T>(String code, String message) => Failed<T>(
    Failure(
      kind: FailureKind.validation,
      code: code,
      safeMessageKey: 'error.sync.content_key',
      retryable: false,
      redactedCause: message,
    ),
  );
}
