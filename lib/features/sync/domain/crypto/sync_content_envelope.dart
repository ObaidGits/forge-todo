/// The on-the-wire form of a sealed field value (R-SYNC-007).
///
/// A sealed value is replaced on the wire by a self-describing envelope rather
/// than by bare ciphertext, so a reader can always tell a sealed value from a
/// plaintext one and can fail closed on a version it does not understand instead
/// of guessing.
///
/// ```json
/// {
///   "__forge_sealed__": 1,
///   "alg": "A256GCM",
///   "kid": "3f2a...",
///   "iv":  "<base64url nonce>",
///   "ct":  "<base64url ciphertext||tag>"
/// }
/// ```
///
/// ## Why the envelope is a map and not a string
///
/// A sealed value must be distinguishable from a legitimate user string that
/// merely looks like base64. A JSON object under a reserved key cannot be
/// mistaken for user content, because [sentinelKey] is rejected as a field name
/// everywhere else, and it leaves room to carry the key id and algorithm needed
/// for rotation without a second lookup.
///
/// ## What the envelope deliberately does not carry
///
/// No field name, no entity type, and no plaintext length beyond what the
/// ciphertext's own size implies. The field name and entity type are bound as
/// **associated data** instead: they are authenticated but not stored, so moving
/// a sealed value from one field to another — or replaying it onto a different
/// entity — fails authentication rather than silently decrypting into the wrong
/// place. That is the difference between confidentiality and integrity here, and
/// only binding gives the second one.
///
/// Pure domain: no crypto implementation, no Drift, no Flutter.
library;

import 'dart:convert';

/// Raised when a sealed envelope cannot be parsed or is not one this build
/// understands. Always fails closed — never degrades to plaintext.
final class SyncContentEnvelopeException implements Exception {
  const SyncContentEnvelopeException(this.reason);

  final String reason;

  @override
  String toString() => 'SyncContentEnvelopeException: $reason';
}

/// A sealed field value as it appears on the wire.
final class SyncContentEnvelope {
  const SyncContentEnvelope({
    required this.algorithm,
    required this.keyId,
    required this.nonce,
    required this.ciphertext,
    this.version = currentVersion,
  });

  /// The reserved key that marks a JSON object as a sealed value.
  ///
  /// Double-underscored and namespaced so it cannot collide with a schema field.
  /// [isEnvelope] keys off it, and the sealer refuses to seal a payload that
  /// already contains it, so a crafted payload cannot smuggle a fake envelope.
  static const String sentinelKey = '__forge_sealed__';

  /// The envelope format version. A reader that meets a higher version fails
  /// closed rather than attempting to interpret unknown bytes.
  static const int currentVersion = 1;

  /// The only algorithm identifier V1 emits: AES-256-GCM with a 96-bit nonce and
  /// a 128-bit tag appended to the ciphertext.
  static const String algorithmA256Gcm = 'A256GCM';

  final int version;

  /// The AEAD algorithm identifier. Carried per envelope so a future algorithm
  /// change is a readable migration rather than a silent reinterpretation.
  final String algorithm;

  /// Identifies which content key sealed this value, so a rotation can leave
  /// older values readable instead of requiring one atomic re-seal of everything.
  final String keyId;

  /// The AEAD nonce, base64url without padding.
  final String nonce;

  /// Ciphertext with the authentication tag appended, base64url without padding.
  final String ciphertext;

  /// Whether [value] is a sealed envelope rather than a plaintext value.
  static bool isEnvelope(Object? value) =>
      value is Map && value.containsKey(sentinelKey);

  Map<String, Object?> toJson() => <String, Object?>{
    sentinelKey: version,
    'alg': algorithm,
    'kid': keyId,
    'iv': nonce,
    'ct': ciphertext,
  };

  /// Parses [value] as an envelope, or throws [SyncContentEnvelopeException].
  ///
  /// Strict on purpose: a malformed or newer envelope must never fall back to
  /// treating the value as plaintext, because that would turn a decrypt failure
  /// into silent data corruption in the local database.
  static SyncContentEnvelope fromJson(Object? value) {
    if (value is! Map) {
      throw const SyncContentEnvelopeException(
        'A sealed value must be a JSON object.',
      );
    }
    final Object? version = value[sentinelKey];
    if (version is! int) {
      throw const SyncContentEnvelopeException(
        'Missing or non-integer envelope version.',
      );
    }
    if (version > currentVersion) {
      throw SyncContentEnvelopeException(
        'Envelope version $version is newer than this build understands '
        '($currentVersion). Refusing to guess at its contents.',
      );
    }
    final Object? algorithm = value['alg'];
    final Object? keyId = value['kid'];
    final Object? nonce = value['iv'];
    final Object? ciphertext = value['ct'];
    if (algorithm is! String ||
        keyId is! String ||
        nonce is! String ||
        ciphertext is! String) {
      throw const SyncContentEnvelopeException(
        'Envelope is missing a required string member.',
      );
    }
    if (algorithm != algorithmA256Gcm) {
      throw SyncContentEnvelopeException(
        'Unsupported sealed-value algorithm: $algorithm.',
      );
    }
    return SyncContentEnvelope(
      version: version,
      algorithm: algorithm,
      keyId: keyId,
      nonce: nonce,
      ciphertext: ciphertext,
    );
  }

  /// The associated data that binds a sealed value to its exact location.
  ///
  /// Authenticated but not transmitted. Because the entity type, entity id and
  /// field name are all bound, a sealed value lifted from one row or field and
  /// replanted in another fails its tag check instead of decrypting into the
  /// wrong place — so the operator cannot rearrange readable-to-them structure to
  /// move content around, even without the key.
  static List<int> associatedData({
    required String entityType,
    required String entityId,
    required String field,
    required int envelopeVersion,
  }) => utf8.encode(
    'forge.sync.sealed.v$envelopeVersion|$entityType|$entityId|$field',
  );

  @override
  bool operator ==(Object other) =>
      other is SyncContentEnvelope &&
      other.version == version &&
      other.algorithm == algorithm &&
      other.keyId == keyId &&
      other.nonce == nonce &&
      other.ciphertext == ciphertext;

  @override
  int get hashCode => Object.hash(version, algorithm, keyId, nonce, ciphertext);
}
