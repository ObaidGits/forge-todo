/// A keyed-hash widget intent signer (spoof-resistance foundation,
/// R-WIDGET-003).
///
/// This is the Dart-side foundation for widget-intent authentication. It
/// derives a fixed-length tag over the canonical payload using a secret shared
/// between the app and the native widget container, in an HMAC-style two-pass
/// construction over multiple independent hash lanes. Without the secret an
/// adversary cannot produce a tag that verifies, and any change to the payload
/// changes the tag, so a spoofed or tampered intent is rejected.
///
/// The construction uses pure-Dart 64-bit lanes rather than a platform crypto
/// primitive so the contract is dependency-free and deterministically testable;
/// the concrete platform build (task 11.2) may substitute a
/// stronger [WidgetIntentSigner] behind the same port.
///
/// ## The tag is a wire format shared with native code
///
/// The native widget containers sign taps with the Kotlin and Swift mirrors of
/// this class, and *this* class is the verifier — so the rendered tag is a wire
/// format, and a rendering difference is indistinguishable from a forgery. The
/// agreed encoding is **4 lanes x 16 lowercase hex characters, unsigned, no
/// separator: exactly [KeyedHashWidgetIntentSigner.tagLength] characters**.
/// `_hex64` documents why that needs stating explicitly. Known-answer vectors in
/// `test/fixtures/widgets/widget_intent_signer_vectors.json` pin the agreement,
/// and `tool/widgets/check_signer_vectors.py` proves the native copies match
/// them without needing a device.
library;

import 'dart:convert';

import 'package:forge/features/widgets/application/widget_bridge.dart';

final class KeyedHashWidgetIntentSigner implements WidgetIntentSigner {
  KeyedHashWidgetIntentSigner({required String secret})
    : _secret = _requireSecret(secret);

  final String _secret;

  static String _requireSecret(String secret) {
    if (secret.length < 16) {
      throw ArgumentError.value(
        secret,
        'secret',
        'Widget bridge secret must be at least 16 characters.',
      );
    }
    return secret;
  }

  // Distinct FNV-1a offset seeds; each lane contributes 64 bits of tag.
  static const List<int> _laneSeeds = <int>[
    0xcbf29ce484222325,
    0x84222325cbf29ce4,
    0x9e3779b97f4a7c15,
    0xff51afd7ed558ccd,
  ];
  static const int _fnvPrime = 0x100000001b3;

  /// Hex characters per lane, and therefore the length of one lane's rendering.
  /// Four lanes give a [tagLength]-character tag.
  static const int _hexPerLane = 16;

  /// The exact length of a well-formed tag: 4 lanes x 16 lowercase hex chars.
  static const int tagLength = 4 * _hexPerLane;

  @override
  String sign(String canonicalPayload) {
    final List<int> keyBytes = utf8.encode(_secret);
    final List<int> ipad = <int>[for (final int b in keyBytes) b ^ 0x36];
    final List<int> opad = <int>[for (final int b in keyBytes) b ^ 0x5c];
    final List<int> message = utf8.encode(canonicalPayload);

    final StringBuffer tag = StringBuffer();
    for (final int seed in _laneSeeds) {
      final int inner = _hash(seed, <int>[...ipad, ...message]);
      final int outer = _hash(seed, <int>[...opad, ..._toBytes(inner)]);
      tag.write(_hex64(outer));
    }
    return tag.toString();
  }

  @override
  bool verify(String canonicalPayload, String token) =>
      _constantTimeEquals(sign(canonicalPayload), token);

  static int _hash(int seed, List<int> bytes) {
    int hash = seed;
    for (final int b in bytes) {
      hash = hash ^ b;
      // Dart VM `int` is 64-bit two's complement and multiplication wraps mod
      // 2^64, which is exactly the lane arithmetic this construction wants. A
      // `& 0xffffffffffffffff` here would be a no-op — that literal IS -1 as a
      // signed 64-bit int — so it is deliberately absent rather than present
      // and misleading.
      hash = hash * _fnvPrime;
    }
    return hash;
  }

  /// Renders one lane as fixed-width, unsigned, lowercase 64-bit hex.
  ///
  /// This is load-bearing for cross-platform agreement, not cosmetics. A lane
  /// hash lands negative about half the time, and `int.toRadixString(16)` on a
  /// negative Dart int emits a **signed** form — `-1616e623805a029e`, 17
  /// characters, which `padLeft(16, '0')` cannot repair. The Kotlin and Swift
  /// signers accumulate into an unsigned 64-bit type and render
  /// `ULong.toString(16).padStart(16, '0')`, so they emit `e9e919dc7fa5fd62`
  /// for the same bits. The two therefore disagreed on any tag containing a
  /// negative lane, and every natively signed widget tap that hit one was
  /// rejected by the verifier as a forgery.
  ///
  /// Splitting into two unsigned 32-bit halves reproduces the unsigned
  /// rendering exactly: `>>>` is a logical shift, so the high half carries the
  /// top 32 bits of the bit pattern with no sign extension, and masking yields
  /// the low half. The underlying bits were always correct — only this
  /// rendering was wrong.
  static String _hex64(int value) {
    final String high = (value >>> 32).toRadixString(16).padLeft(8, '0');
    final String low = (value & 0xffffffff).toRadixString(16).padLeft(8, '0');
    return '$high$low';
  }

  static List<int> _toBytes(int value) => <int>[
    for (int shift = 56; shift >= 0; shift -= 8) (value >> shift) & 0xff,
  ];

  /// Length-independent, content constant-time comparison. Avoids leaking where
  /// two equal-length tags first diverge.
  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) {
      return false;
    }
    int diff = 0;
    for (int i = 0; i < a.length; i += 1) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }
}
