import 'dart:math';
import 'dart:typed_data';

import 'package:forge/features/sync/domain/auth/pkce.dart';
import 'package:pointycastle/export.dart' as pc;

/// Cryptographically secure randomness for PKCE and OAuth anti-forgery values.
final class PlatformSecureRandomSource implements SecureRandomSource {
  PlatformSecureRandomSource({Random? random})
    : _random = random ?? Random.secure();

  final Random _random;

  @override
  Uint8List nextBytes(int count) {
    if (count < 1) {
      throw ArgumentError.value(count, 'count', 'Must be positive.');
    }
    return Uint8List.fromList(
      List<int>.generate(count, (_) => _random.nextInt(256), growable: false),
    );
  }
}

/// Production SHA-256 adapter over the already-vetted PointyCastle dependency.
final class PointyCastleSha256Hasher implements Sha256Hasher {
  const PointyCastleSha256Hasher();

  @override
  Uint8List digest(Uint8List input) => pc.SHA256Digest().process(input);
}
