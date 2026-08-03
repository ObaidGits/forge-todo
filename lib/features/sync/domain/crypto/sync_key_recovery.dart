/// The content-key recovery model (R-SYNC-007, R-SYNC-008, NFR-SEC-002).
///
/// Sealing content raises the question that blocked this work: **what happens when
/// the user forgets the passphrase?** For most end-to-end encrypted products the
/// answer is "the data is gone", which is why the decision is usually agonised
/// over.
///
/// Forge is not in that position, and this is the crux of the design:
///
/// > **Losing the sync passphrase never loses data.** The local database is the
/// > source of truth and is encrypted by a *different*, independent key held by
/// > the `KeyVault`. The content key protects only the copy the server holds. Lose
/// > it and the account loses the ability to read the *server's* copy — which is
/// > recoverable by re-sealing from any device that still has local data.
///
/// So the failure mode is "re-upload from this device", not "your notes are
/// gone". That is only true because Forge is local-first, and it is what makes a
/// passphrase-based model safe to adopt here when it would not be elsewhere.
///
/// ## Two independent unwrap paths
///
/// The content key is random and is never derived from the passphrase directly.
/// It is **wrapped twice**, so either secret alone recovers it:
///
///  1. a passphrase-derived KEK — what the user types on a new device; and
///  2. a recovery-code-derived KEK — a high-entropy code shown once at setup.
///
/// Both wrapped blobs may be stored server-side: each is useless without its
/// secret, and neither reveals anything about the other. The indirection also
/// makes a passphrase change cheap — it re-wraps 32 bytes rather than re-encrypting
/// every row the account has ever synced.
///
/// A recovery code exists because a passphrase is the thing humans lose, and
/// because without a second path the *only* remedy is the re-upload above, which
/// silently discards anything that reached the server from a device the user no
/// longer has.
///
/// Pure domain: the code alphabet, formatting, checksum and unwrap-path model. No
/// KDF, no cipher, no storage.
library;

/// Which secret unwrapped (or is being used to unwrap) the content key.
enum ContentKeyUnwrapPath {
  /// The user's sync passphrase.
  passphrase,

  /// The one-time recovery code issued at setup.
  recoveryCode,
}

/// Why a recovery code was rejected. Distinguished so the UI can say something
/// actionable ("check the code" vs "that code is not for this account") without
/// revealing whether a *correct-looking* code would have worked.
enum RecoveryCodeRejection {
  /// Wrong length once formatting is stripped.
  malformedLength,

  /// Contains a character outside the alphabet.
  invalidCharacter,

  /// Well-formed but its checksum does not match, so it was mistyped.
  checksumMismatch,
}

/// Raised when a recovery code cannot be parsed.
final class RecoveryCodeException implements Exception {
  const RecoveryCodeException(this.rejection);

  final RecoveryCodeRejection rejection;

  @override
  String toString() => 'RecoveryCodeException(${rejection.name})';
}

/// A validated, human-transcribable recovery code.
///
/// The code is what stands between a forgotten passphrase and re-uploading
/// everything, so it is optimised for being written on paper and typed back
/// correctly months later.
final class SyncRecoveryCode {
  const SyncRecoveryCode._(this.normalized);

  /// The code without separators or case variation: [totalLength] characters
  /// drawn from [alphabet].
  final String normalized;

  /// Crockford base32 minus the ambiguous glyphs.
  ///
  /// `I`, `L`, `O` and `U` are excluded: the first three are misread as `1`/`0`,
  /// and `U` is dropped so the code cannot accidentally spell an offensive word.
  /// A 28-character code over this 32-symbol alphabet carries 5 bits per
  /// character.
  static const String alphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';

  /// Characters of random payload, before the checksum.
  static const int payloadLength = 27;

  /// One trailing checksum character catches the overwhelming majority of
  /// single-character typos and transpositions before a KDF is ever run — which
  /// matters because the KDF is deliberately slow, so "you mistyped it" should not
  /// cost the user seconds of grinding.
  static const int checksumLength = 1;

  static const int totalLength = payloadLength + checksumLength;

  /// Characters per display group in the formatted form.
  static const int groupSize = 4;

  /// Entropy of the random payload: 27 characters x 5 bits = 135 bits.
  static const int entropyBits = payloadLength * 5;

  /// Builds a code from [payload], appending the checksum.
  ///
  /// [payload] must be exactly [payloadLength] characters from [alphabet]; the
  /// caller supplies cryptographically random characters.
  static SyncRecoveryCode fromPayload(String payload) {
    if (payload.length != payloadLength) {
      throw const RecoveryCodeException(RecoveryCodeRejection.malformedLength);
    }
    final String upper = payload.toUpperCase();
    for (final int unit in upper.codeUnits) {
      if (!alphabet.contains(String.fromCharCode(unit))) {
        throw const RecoveryCodeException(
          RecoveryCodeRejection.invalidCharacter,
        );
      }
    }
    return SyncRecoveryCode._('$upper${_checksumOf(upper)}');
  }

  /// Parses a user-entered code, tolerating the formatting a human introduces.
  ///
  /// Separators, whitespace and case are all normalized away, because a code read
  /// off paper arrives with hyphens or spaces in unpredictable places and
  /// rejecting that would be hostile for no security gain.
  static SyncRecoveryCode parse(String input) {
    final String normalized = normalize(input);
    if (normalized.length != totalLength) {
      throw const RecoveryCodeException(RecoveryCodeRejection.malformedLength);
    }
    for (final int unit in normalized.codeUnits) {
      if (!alphabet.contains(String.fromCharCode(unit))) {
        throw const RecoveryCodeException(
          RecoveryCodeRejection.invalidCharacter,
        );
      }
    }
    final String payload = normalized.substring(0, payloadLength);
    if (normalized.substring(payloadLength) != _checksumOf(payload)) {
      throw const RecoveryCodeException(RecoveryCodeRejection.checksumMismatch);
    }
    return SyncRecoveryCode._(normalized);
  }

  /// Whether [input] parses as a valid code.
  static bool isValid(String input) {
    try {
      parse(input);
      return true;
    } on RecoveryCodeException {
      return false;
    }
  }

  /// Strips separators/whitespace and upper-cases, mapping the glyphs users
  /// commonly substitute for excluded alphabet characters.
  static String normalize(String input) {
    final StringBuffer out = StringBuffer();
    for (final int unit in input.toUpperCase().codeUnits) {
      final String char = String.fromCharCode(unit);
      if (char == '-' || char == ' ' || char == '\t' || char == '\n') {
        continue;
      }
      // Ambiguity is resolved toward the digit, matching Crockford base32: a
      // handwritten O is almost always a zero, and I/L are almost always one.
      out.write(switch (char) {
        'O' => '0',
        'I' || 'L' => '1',
        _ => char,
      });
    }
    return out.toString();
  }

  /// The grouped display form, e.g. `A1B2-C3D4-...`, which is markedly easier to
  /// transcribe accurately than an unbroken run of 28 characters.
  String get formatted {
    final List<String> groups = <String>[];
    for (int i = 0; i < normalized.length; i += groupSize) {
      groups.add(
        normalized.substring(
          i,
          (i + groupSize).clamp(0, normalized.length).toInt(),
        ),
      );
    }
    return groups.join('-');
  }

  /// A position-weighted modular checksum over the alphabet.
  ///
  /// Weighting by position is what makes a transposition detectable; an unweighted
  /// sum would accept `AB` in place of `BA`, which is among the most common
  /// transcription errors.
  static String _checksumOf(String payload) {
    int sum = 0;
    for (int i = 0; i < payload.length; i += 1) {
      final int value = alphabet.indexOf(payload[i]);
      sum = (sum + value * (i + 1)) % alphabet.length;
    }
    return alphabet[sum];
  }

  /// Never leak the code through interpolation or a log line.
  @override
  String toString() => 'SyncRecoveryCode(<redacted>)';

  @override
  bool operator ==(Object other) =>
      other is SyncRecoveryCode && other.normalized == normalized;

  @override
  int get hashCode => normalized.hashCode;
}

/// The consequence of losing every unwrap path, stated so the UI cannot imply
/// something worse — or something better — than the truth.
abstract final class ContentKeyLossOutcome {
  /// Local data is unaffected: it is encrypted under the independent KeyVault
  /// key, not the content key.
  static const bool localDataLost = false;

  /// The server's existing sealed copy becomes unreadable.
  static const bool serverCopyUnreadable = true;

  /// Recovery is to re-seal from a device that still holds local data.
  static const bool recoverableByReSealingFromLocalData = true;

  /// The one genuine loss: anything that reached the server *only* from a device
  /// the user no longer has cannot be recovered, because no remaining device
  /// holds its plaintext. This is exactly the gap the recovery code exists to
  /// close, and the reason issuing one is not optional.
  static const bool orphanedRemoteOnlyDataLost = true;
}
