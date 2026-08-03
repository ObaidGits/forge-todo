/// Wrapping the content key so it can be recovered on another device
/// (R-SYNC-007, R-SEC-004).
///
/// The content key (CEK) is random and never derived from a secret directly. It
/// is **wrapped** — encrypted — under a key-encryption key (KEK) derived from a
/// user secret, and each wrap is an independent recovery path:
///
/// ```
///   passphrase ──Argon2id──▶ KEK_p ──AES-GCM──▶ wrapped CEK (path: passphrase)
///                                                      │
///   recovery code ─Argon2id─▶ KEK_r ─AES-GCM──▶ wrapped CEK (path: recoveryCode)
///                                                      │
///                                          both decrypt to the SAME 32-byte CEK
/// ```
///
/// Two consequences follow from wrapping rather than deriving:
///
///  * **Changing the passphrase is cheap.** It re-wraps 32 bytes. Deriving the
///    CEK from the passphrase would mean re-encrypting every row the account has
///    ever synced.
///  * **Two secrets, one key.** Either secret recovers the same CEK, so a
///    forgotten passphrase does not strand the account. Neither wrap reveals
///    anything about the other, so both may be stored server-side.
///
/// Pure domain: parameters, the wrapped-blob value, the envelope set and its
/// codec, plus the ports. No Argon2, no AES, no storage.
library;

import 'dart:convert';

import 'package:forge/features/sync/domain/crypto/sync_content_cipher.dart';
import 'package:forge/features/sync/domain/crypto/sync_key_recovery.dart';

/// Raised when a wrapped key blob or envelope set is malformed, or when an
/// unwrap is refused. Never carries key material or a secret.
final class ContentKeyWrapException implements Exception {
  const ContentKeyWrapException(this.reason);

  final String reason;

  @override
  String toString() => 'ContentKeyWrapException: $reason';
}

/// Argon2id cost parameters and salt for one KEK derivation.
///
/// The parameters are stored **with** the wrapped blob rather than assumed,
/// because they must stay whatever they were when the blob was written. Raising
/// the defaults later must not make an existing blob unopenable — a new wrap gets
/// the new cost, an old wrap keeps its own.
final class ContentKeyKdfParameters {
  ContentKeyKdfParameters({
    required this.salt,
    this.memoryKiB = defaultMemoryKiB,
    this.iterations = defaultIterations,
    this.parallelism = defaultParallelism,
  }) {
    if (salt.length < minimumSaltLength) {
      throw ContentKeyWrapException(
        'Salt must be at least $minimumSaltLength bytes.',
      );
    }
    if (memoryKiB <= 0 || iterations <= 0 || parallelism <= 0) {
      throw const ContentKeyWrapException(
        'Argon2id cost parameters must all be positive.',
      );
    }
  }

  /// Matches the FBC1 backup container's Argon2id cost, so the two
  /// passphrase-protected artifacts in the product resist an offline attack
  /// equally rather than one quietly being the weak link.
  static const int defaultMemoryKiB = 64 * 1024;
  static const int defaultIterations = 3;
  static const int defaultParallelism = 1;

  /// 16 bytes, the Argon2 recommendation.
  static const int minimumSaltLength = 16;

  /// Per-wrap random salt. Each path gets its **own** salt, so an attacker
  /// cannot amortise one Argon2id grind across both wraps.
  final List<int> salt;
  final int memoryKiB;
  final int iterations;
  final int parallelism;

  Map<String, Object?> toJson() => <String, Object?>{
    'salt': base64Url.encode(salt).replaceAll('=', ''),
    'm': memoryKiB,
    't': iterations,
    'p': parallelism,
  };

  static ContentKeyKdfParameters fromJson(Map<String, Object?> json) {
    final Object? salt = json['salt'];
    final Object? memory = json['m'];
    final Object? iterations = json['t'];
    final Object? parallelism = json['p'];
    if (salt is! String ||
        memory is! int ||
        iterations is! int ||
        parallelism is! int) {
      throw const ContentKeyWrapException(
        'KDF parameters are missing a required member.',
      );
    }
    return ContentKeyKdfParameters(
      salt: _unb64(salt),
      memoryKiB: memory,
      iterations: iterations,
      parallelism: parallelism,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ContentKeyKdfParameters &&
      other.memoryKiB == memoryKiB &&
      other.iterations == iterations &&
      other.parallelism == parallelism &&
      _bytesEqual(other.salt, salt);

  @override
  int get hashCode =>
      Object.hash(memoryKiB, iterations, parallelism, Object.hashAll(salt));
}

/// One wrapped copy of the content key, recoverable by one secret.
final class WrappedContentKey {
  const WrappedContentKey({
    required this.path,
    required this.kdf,
    required this.nonce,
    required this.ciphertext,
    this.algorithm = algorithmA256Gcm,
  });

  /// The only wrap algorithm V1 emits.
  static const String algorithmA256Gcm = 'A256GCM';

  /// Which secret opens this wrap.
  final ContentKeyUnwrapPath path;

  /// The Argon2id parameters this wrap's KEK was derived with.
  final ContentKeyKdfParameters kdf;

  final List<int> nonce;

  /// The wrapped CEK with its authentication tag appended. A wrong secret fails
  /// the tag check, which is what lets "wrong passphrase" be detected without
  /// storing any verifier for the passphrase itself.
  final List<int> ciphertext;

  final String algorithm;

  Map<String, Object?> toJson() => <String, Object?>{
    'path': path.name,
    'alg': algorithm,
    'kdf': kdf.toJson(),
    'iv': base64Url.encode(nonce).replaceAll('=', ''),
    'ct': base64Url.encode(ciphertext).replaceAll('=', ''),
  };

  static WrappedContentKey fromJson(Map<String, Object?> json) {
    final Object? path = json['path'];
    final Object? algorithm = json['alg'];
    final Object? kdf = json['kdf'];
    final Object? nonce = json['iv'];
    final Object? ciphertext = json['ct'];
    if (path is! String ||
        algorithm is! String ||
        kdf is! Map<String, Object?> ||
        nonce is! String ||
        ciphertext is! String) {
      throw const ContentKeyWrapException(
        'Wrapped key is missing a required member.',
      );
    }
    if (algorithm != algorithmA256Gcm) {
      throw ContentKeyWrapException('Unsupported wrap algorithm: $algorithm.');
    }
    final ContentKeyUnwrapPath? resolved = ContentKeyUnwrapPath.values
        .where((ContentKeyUnwrapPath candidate) => candidate.name == path)
        .firstOrNull;
    if (resolved == null) {
      throw ContentKeyWrapException('Unknown unwrap path: $path.');
    }
    return WrappedContentKey(
      path: resolved,
      kdf: ContentKeyKdfParameters.fromJson(kdf),
      nonce: _unb64(nonce),
      ciphertext: _unb64(ciphertext),
      algorithm: algorithm,
    );
  }
}

/// Every wrapped copy of one content key, plus the id that names it.
///
/// This is the artifact a new device fetches: it is safe to store server-side
/// because each member is useless without its secret, and it carries no verifier
/// that would let an attacker test a guess without doing the Argon2id work.
final class ContentKeyEnvelopeSet {
  ContentKeyEnvelopeSet({
    required this.keyId,
    required List<WrappedContentKey> wraps,
    this.version = currentVersion,
    this.sealedOverExistingSync = false,
  }) : wraps = List<WrappedContentKey>.unmodifiable(wraps) {
    if (keyId.isEmpty) {
      throw const ContentKeyWrapException('Key id must not be empty.');
    }
    if (this.wraps.isEmpty) {
      throw const ContentKeyWrapException(
        'A content key must carry at least one unwrap path.',
      );
    }
    final Set<ContentKeyUnwrapPath> seen = <ContentKeyUnwrapPath>{};
    for (final WrappedContentKey wrap in this.wraps) {
      if (!seen.add(wrap.path)) {
        throw ContentKeyWrapException(
          'Duplicate unwrap path: ${wrap.path.name}.',
        );
      }
    }
  }

  static const int currentVersion = 1;

  final int version;
  final String keyId;
  final List<WrappedContentKey> wraps;

  /// Whether the account had **already synced** when sealing was switched on, so
  /// the server still holds cleartext rows that sealing did not reach.
  ///
  /// Recorded here rather than inferred later, because the moment sealing is
  /// enabled is the only moment this is cheaply knowable: afterwards the client
  /// would have to inventory the server to tell "sealed from the very first push"
  /// apart from "sealed over existing history", and guessing wrong in the
  /// optimistic direction means telling the user their content is protected when
  /// their whole history is readable.
  ///
  /// Cleared once a re-seal bootstrap has replaced the server generation.
  final bool sealedOverExistingSync;

  /// The wrap for [path], or null when that path was never issued.
  WrappedContentKey? wrapFor(ContentKeyUnwrapPath path) =>
      wraps.where((WrappedContentKey wrap) => wrap.path == path).firstOrNull;

  /// Whether every path the model promises is present.
  ///
  /// A set missing the recovery path is *usable* but not *complete*: the account
  /// then has a single point of failure, which is the situation the recovery code
  /// exists to prevent. Enabling must not finish in this state.
  bool get hasEveryPath => ContentKeyUnwrapPath.values.every(
    (ContentKeyUnwrapPath path) => wrapFor(path) != null,
  );

  /// A copy with [sealedOverExistingSync] cleared, for after a re-seal bootstrap
  /// has replaced the server generation with sealed rows.
  ContentKeyEnvelopeSet markReSealed() => ContentKeyEnvelopeSet(
    version: version,
    keyId: keyId,
    wraps: wraps,
    sealedOverExistingSync: false,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'version': version,
    'kid': keyId,
    'sealed_over_existing_sync': sealedOverExistingSync,
    'wraps': wraps
        .map((WrappedContentKey wrap) => wrap.toJson())
        .toList(growable: false),
  };

  String encode() => jsonEncode(toJson());

  static ContentKeyEnvelopeSet decode(String raw) {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      throw const ContentKeyWrapException(
        'Content key envelope set is not valid JSON.',
      );
    }
    if (decoded is! Map<String, Object?>) {
      throw const ContentKeyWrapException(
        'Content key envelope set must be a JSON object.',
      );
    }
    final Object? version = decoded['version'];
    if (version is! int) {
      throw const ContentKeyWrapException('Missing envelope set version.');
    }
    if (version > currentVersion) {
      throw ContentKeyWrapException(
        'Envelope set version $version is newer than this build understands '
        '($currentVersion). Refusing to guess at its contents.',
      );
    }
    final Object? keyId = decoded['kid'];
    final Object? wraps = decoded['wraps'];
    if (keyId is! String || wraps is! List) {
      throw const ContentKeyWrapException(
        'Envelope set is missing a required member.',
      );
    }
    return ContentKeyEnvelopeSet(
      version: version,
      keyId: keyId,
      // Absent reads as `true`: a set written before this field existed cannot say
      // whether history was sealed, and the conservative answer is the one that
      // warns rather than the one that reassures.
      sealedOverExistingSync:
          decoded['sealed_over_existing_sync'] as bool? ?? true,
      wraps: wraps
          .map(
            (Object? wrap) =>
                WrappedContentKey.fromJson(wrap as Map<String, Object?>),
          )
          .toList(growable: false),
    );
  }
}

/// Derives a KEK from a user secret and wraps/unwraps the content key with it.
///
/// Implementations MUST use a memory-hard KDF (Argon2id) so an offline attack on
/// a stolen envelope set is expensive, and MUST fail closed on a wrong secret
/// rather than returning arbitrary bytes as a key.
abstract interface class ContentKeyWrapper {
  /// Wraps [key] under a KEK derived from [secret] for [path].
  WrappedContentKey wrap({
    required SyncContentKey key,
    required List<int> secret,
    required ContentKeyUnwrapPath path,
    ContentKeyKdfParameters? kdf,
  });

  /// Unwraps [wrapped] with [secret], returning the content key named [keyId].
  ///
  /// Throws [ContentKeyWrapException] when the secret is wrong. The GCM tag is
  /// what detects that, so no separate passphrase verifier is stored — and there
  /// is therefore nothing an attacker can test a guess against offline more
  /// cheaply than doing the full Argon2id derivation.
  SyncContentKey unwrap({
    required WrappedContentKey wrapped,
    required List<int> secret,
    required String keyId,
  });

  /// Fresh cryptographically random bytes, used for salts, nonces, the content
  /// key itself, and the recovery code payload.
  List<int> randomBytes(int length);
}

/// Persists the envelope set locally so unlock works offline.
///
/// The blobs are already ciphertext, so this is not a secret store — it is a
/// cache of something safe to hold. The unwrapped content key belongs in the
/// hardened `KeyVault`/secure key store, never here.
abstract interface class SyncContentKeyStore {
  /// The stored envelope set, or null when the account has not enabled sealing.
  Future<ContentKeyEnvelopeSet?> load();

  /// Replaces the stored envelope set.
  Future<void> save(ContentKeyEnvelopeSet envelopes);

  /// Removes the stored envelope set (sealing disabled, or account unlinked).
  Future<void> clear();
}

Uint8ListLike _unb64(String value) {
  final int remainder = value.length % 4;
  final String padded = remainder == 0 ? value : value + '=' * (4 - remainder);
  try {
    return base64Url.decode(padded);
  } on FormatException {
    throw const ContentKeyWrapException('Value is not valid base64url.');
  }
}

/// Alias kept local so the domain does not export `dart:typed_data` types in its
/// public signatures; callers see plain `List<int>`.
typedef Uint8ListLike = List<int>;

bool _bytesEqual(List<int> a, List<int> b) {
  if (a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i += 1) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}
