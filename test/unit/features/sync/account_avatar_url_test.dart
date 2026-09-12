import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/infrastructure/gotrue_auth_client.dart';

/// Unit coverage for extracting the account avatar URL from a GoTrue `user`
/// object (R-SYNC-001).
///
/// This value ends up in the database and is later fetched over the network, so
/// what it admits matters: an `http` URL would downgrade that fetch to cleartext,
/// and a malformed string would be stored for a display-only field. The
/// extraction is the only gate, because the value arrives from a third party.
void main() {
  Map<String, Object?> user(Map<String, Object?>? metadata) =>
      <String, Object?>{'id': 'user-1', 'user_metadata': ?metadata};

  group('accepted', () {
    test("reads Google's OIDC `picture` claim", () {
      expect(
        GoTrueAuthClient.avatarUrlFrom(
          user(<String, Object?>{'picture': 'https://lh3.example.test/a=s96'}),
        ),
        'https://lh3.example.test/a=s96',
      );
    });

    test('reads the normalised `avatar_url` key', () {
      // GoTrue normalises some providers to `avatar_url` rather than `picture`,
      // so both are read and neither provider needs a branch.
      expect(
        GoTrueAuthClient.avatarUrlFrom(
          user(<String, Object?>{
            'avatar_url': 'https://cdn.example.test/x.png',
          }),
        ),
        'https://cdn.example.test/x.png',
      );
    });

    test('prefers `picture` when both are present', () {
      expect(
        GoTrueAuthClient.avatarUrlFrom(
          user(<String, Object?>{
            'picture': 'https://a.example.test/1.png',
            'avatar_url': 'https://b.example.test/2.png',
          }),
        ),
        'https://a.example.test/1.png',
      );
    });

    test('falls through to `avatar_url` when `picture` is unusable', () {
      expect(
        GoTrueAuthClient.avatarUrlFrom(
          user(<String, Object?>{
            'picture': 'http://insecure.example.test/1.png',
            'avatar_url': 'https://b.example.test/2.png',
          }),
        ),
        'https://b.example.test/2.png',
      );
    });
  });

  group('rejected', () {
    test('an http URL is refused', () {
      // The stored URL is fetched later; admitting http would make that request
      // cleartext.
      expect(
        GoTrueAuthClient.avatarUrlFrom(
          user(<String, Object?>{'picture': 'http://example.test/a.png'}),
        ),
        isNull,
      );
    });

    test('a relative or scheme-less value is refused', () {
      for (final String value in <String>[
        '/avatar.png',
        'example.test/a.png',
        '//example.test/a.png',
      ]) {
        expect(
          GoTrueAuthClient.avatarUrlFrom(
            user(<String, Object?>{'picture': value}),
          ),
          isNull,
          reason: 'accepted "$value"',
        );
      }
    });

    test('a data or file URL is refused', () {
      for (final String value in <String>[
        'data:image/png;base64,AAAA',
        'file:///etc/passwd',
      ]) {
        expect(
          GoTrueAuthClient.avatarUrlFrom(
            user(<String, Object?>{'picture': value}),
          ),
          isNull,
          reason: 'accepted "$value"',
        );
      }
    });

    test('an empty string is refused', () {
      expect(
        GoTrueAuthClient.avatarUrlFrom(user(<String, Object?>{'picture': ''})),
        isNull,
      );
    });

    test('a non-string value is refused', () {
      expect(
        GoTrueAuthClient.avatarUrlFrom(user(<String, Object?>{'picture': 42})),
        isNull,
      );
    });
  });

  group('absent metadata', () {
    test('missing user_metadata yields null', () {
      // The ordinary email/password sign-in: no provider, no picture.
      expect(GoTrueAuthClient.avatarUrlFrom(user(null)), isNull);
    });

    test('empty user_metadata yields null', () {
      expect(
        GoTrueAuthClient.avatarUrlFrom(user(const <String, Object?>{})),
        isNull,
      );
    });

    test('a non-map user_metadata yields null instead of throwing', () {
      expect(
        GoTrueAuthClient.avatarUrlFrom(<String, Object?>{
          'id': 'user-1',
          'user_metadata': 'not-a-map',
        }),
        isNull,
      );
    });
  });
}
