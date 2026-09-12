import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/auth/auth_secret.dart';
import 'package:forge/features/sync/domain/auth/oauth_flow.dart';
import 'package:forge/features/sync/infrastructure/oauth_crypto.dart';
import 'package:forge/features/sync/infrastructure/supabase_oauth.dart';

AuthorizationRequest _request() => AuthorizationRequest(
  responseType: 'code',
  redirectUri: forgeOAuthRedirectUri,
  codeChallenge: 'challenge',
  codeChallengeMethod: 'S256',
  state: const OAuthState(SecretString('state-secret')),
  nonce: const OAuthNonce(SecretString('nonce-secret')),
  scopes: const <String>[],
);

void main() {
  test('production OAuth crypto generates entropy and SHA-256', () {
    final PlatformSecureRandomSource random = PlatformSecureRandomSource();
    final Uint8List first = random.nextBytes(32);
    final Uint8List second = random.nextBytes(32);
    expect(first, hasLength(32));
    expect(second, isNot(orderedEquals(first)));
    expect(() => random.nextBytes(0), throwsArgumentError);

    final Uint8List digest = const PointyCastleSha256Hasher().digest(
      Uint8List.fromList(utf8.encode('abc')),
    );
    expect(
      digest,
      orderedEquals(<int>[
        186,
        120,
        22,
        191,
        143,
        1,
        207,
        234,
        65,
        65,
        64,
        222,
        93,
        174,
        34,
        35,
        176,
        3,
        97,
        163,
        150,
        23,
        122,
        156,
        180,
        16,
        255,
        97,
        242,
        0,
        21,
        173,
      ]),
    );
  });

  test('builds the exact Supabase hosted Google PKCE URL', () {
    final SupabaseGoogleAuthorizationLauncher launcher =
        SupabaseGoogleAuthorizationLauncher(
          baseUrl: Uri.parse('https://project.supabase.co'),
          launch: (Uri _) async => true,
        );

    final Uri uri = launcher.authorizationUri(_request());
    expect(uri.path, '/auth/v1/authorize');
    expect(uri.queryParameters['provider'], 'google');
    expect(uri.queryParameters['redirect_to'], forgeOAuthRedirectUri);
    expect(uri.queryParameters['flow_type'], 'pkce');
    expect(uri.queryParameters['code_challenge'], 'challenge');
    expect(uri.queryParameters['code_challenge_method'], 's256');
    expect(uri.queryParameters, isNot(contains('state')));
    expect(uri.queryParameters, isNot(contains('nonce')));
    expect(uri.queryParameters, isNot(contains('code_verifier')));
  });

  test('always asks Google for the account chooser', () {
    // Without `prompt` Google reuses the browser's existing session and returns
    // it without asking, so a user with two accounts could never sign in as the
    // second one — the browser flow completed as the first account every time,
    // even straight after signing out of Forge.
    final SupabaseGoogleAuthorizationLauncher launcher =
        SupabaseGoogleAuthorizationLauncher(
          baseUrl: Uri.parse('https://project.supabase.co'),
          launch: (Uri _) async => true,
        );

    expect(
      launcher.authorizationUri(_request()).queryParameters['prompt'],
      'select_account',
    );
  });

  test('launches only the constructed external authorization URI', () async {
    Uri? opened;
    final SupabaseGoogleAuthorizationLauncher launcher =
        SupabaseGoogleAuthorizationLauncher(
          baseUrl: Uri.parse('https://project.supabase.co'),
          launch: (Uri uri) async {
            opened = uri;
            return true;
          },
        );

    expect(await launcher.launchGoogle(_request()), isTrue);
    expect(opened?.queryParameters['provider'], 'google');
  });

  test('accepts only the exact Forge auth callback target', () {
    final AppLinksOAuthCallbackSource source = AppLinksOAuthCallbackSource();

    expect(source.accepts(Uri.parse('forge://auth/callback?code=abc')), isTrue);
    expect(
      source.accepts(Uri.parse('forge://auth/callback?error=access_denied')),
      isTrue,
    );
    expect(source.accepts(Uri.parse('forge://auth/callback')), isFalse);
    expect(
      source.accepts(Uri.parse('forge://auth/callback/evil?code=x')),
      isFalse,
    );
    expect(source.accepts(Uri.parse('forge://evil/callback?code=x')), isFalse);
    expect(source.accepts(Uri.parse('https://auth/callback?code=x')), isFalse);
    expect(source.accepts(Uri.parse('forge://auth/callback#code=x')), isFalse);
  });
}
