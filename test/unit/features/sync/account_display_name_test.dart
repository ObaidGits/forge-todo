import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/infrastructure/gotrue_auth_client.dart';

/// Extracting the account display name from a GoTrue `user` object (R-SYNC-001).
///
/// ## Why this exists at all
///
/// Bootstrap seeds the local profile with the placeholder `'You'`, and **nothing
/// in the app ever updated it**. So a signed-in "Zeeshan" was rendered as `Y` —
/// the initials of the placeholder — for the life of the install, and it looked
/// like the avatar had failed when in fact the name had never arrived.
///
/// A provider name is arbitrary user-controlled text that reaches the database and
/// the single-line app chrome, so it is normalised and bounded rather than trusted.
void main() {
  Map<String, Object?> user(Map<String, Object?>? metadata) =>
      <String, Object?>{'id': 'user-1', 'user_metadata': ?metadata};

  group('accepted', () {
    test("reads Google's `name` claim", () {
      expect(
        GoTrueAuthClient.displayNameFrom(
          user(<String, Object?>{'name': 'Zeeshan'}),
        ),
        'Zeeshan',
      );
    });

    test('reads the normalised `full_name` key', () {
      expect(
        GoTrueAuthClient.displayNameFrom(
          user(<String, Object?>{'full_name': 'Arman Mallick'}),
        ),
        'Arman Mallick',
      );
    });

    test('prefers `name` when both are present', () {
      expect(
        GoTrueAuthClient.displayNameFrom(
          user(<String, Object?>{'name': 'Zeeshan', 'full_name': 'Z. Testing'}),
        ),
        'Zeeshan',
      );
    });

    test('falls through to `full_name` when `name` is blank', () {
      expect(
        GoTrueAuthClient.displayNameFrom(
          user(<String, Object?>{'name': '   ', 'full_name': 'Arman Mallick'}),
        ),
        'Arman Mallick',
      );
    });

    test('keeps a non-Latin name intact', () {
      expect(
        GoTrueAuthClient.displayNameFrom(
          user(<String, Object?>{'name': 'उबैद ज़ीशान'}),
        ),
        'उबैद ज़ीशान',
      );
    });
  });

  group('normalisation', () {
    test('trims surrounding whitespace', () {
      expect(
        GoTrueAuthClient.displayNameFrom(
          user(<String, Object?>{'name': '  Zeeshan  '}),
        ),
        'Zeeshan',
      );
    });

    test('collapses newlines and control characters to single spaces', () {
      // A name carrying a newline would break the single-line chrome it renders
      // in, and a control character has no business reaching the database.
      expect(
        GoTrueAuthClient.displayNameFrom(
          user(<String, Object?>{'name': 'Arman\n\tMallick'}),
        ),
        'Arman Mallick',
      );
      expect(
        GoTrueAuthClient.displayNameFrom(
          user(<String, Object?>{'name': 'Ze\u0000eshan'}),
        ),
        'Ze eshan',
      );
    });

    test('collapses a long whitespace run', () {
      expect(
        GoTrueAuthClient.displayNameFrom(
          user(<String, Object?>{'name': 'Arman     Mallick'}),
        ),
        'Arman Mallick',
      );
    });
  });

  group('bounded', () {
    test('an absurdly long name is truncated to the ceiling', () {
      final String long = 'a' * 500;
      final String? result = GoTrueAuthClient.displayNameFrom(
        user(<String, Object?>{'name': long}),
      );
      expect(
        result!.length,
        GoTrueAuthClient.maxDisplayNameLength,
        reason: 'an unbounded provider value must not be stored or laid out',
      );
    });

    test('truncation counts runes, not code units', () {
      // Cutting at a code-unit boundary would leave an unpaired surrogate, which
      // renders as a replacement glyph.
      final String emoji = '😀' * 200;
      final String? result = GoTrueAuthClient.displayNameFrom(
        user(<String, Object?>{'name': emoji}),
      );
      expect(result!.runes.length, GoTrueAuthClient.maxDisplayNameLength);
      expect(result.runes.every((int r) => r == 0x1F600), isTrue);
    });

    test('a name exactly at the ceiling is untouched', () {
      final String exact = 'b' * GoTrueAuthClient.maxDisplayNameLength;
      expect(
        GoTrueAuthClient.displayNameFrom(
          user(<String, Object?>{'name': exact}),
        ),
        exact,
      );
    });
  });

  group('absent or unusable', () {
    test('missing user_metadata yields null', () {
      expect(GoTrueAuthClient.displayNameFrom(user(null)), isNull);
    });

    test('a whitespace-only name yields null, never an empty string', () {
      // `display_name` is NOT NULL and the chrome derives initials from it, so an
      // empty result must be indistinguishable from "the provider had none".
      expect(
        GoTrueAuthClient.displayNameFrom(
          user(<String, Object?>{'name': '  \n\t '}),
        ),
        isNull,
      );
    });

    test('a non-string value yields null', () {
      expect(
        GoTrueAuthClient.displayNameFrom(user(<String, Object?>{'name': 42})),
        isNull,
      );
    });

    test('a non-map user_metadata yields null instead of throwing', () {
      expect(
        GoTrueAuthClient.displayNameFrom(<String, Object?>{
          'id': 'user-1',
          'user_metadata': 'not-a-map',
        }),
        isNull,
      );
    });
  });
}
