/// The GoTrue (Supabase Auth) REST adapter (R-SYNC-001, R-SEC-002; design.md
/// §13).
///
/// It provides two authentication surfaces over `/auth/v1`:
///
///  * an email + password sign-up / sign-in / refresh flow used for LOCAL
///    end-to-end testing and for backends where password auth is enabled; and
///  * an [OAuthGateway] implementation (PKCE code exchange, refresh-token
///    rotation, revocation) so the existing [SupabaseAuthStateMachine] redirect
///    flow works unchanged against real cloud providers.
///
/// It never persists anything — persistence is the state machine's job through
/// [SecureTokenStore]. All `package:http` usage stays behind infrastructure.
library;

// Named constructor parameters bind to private fields; the initializing-formal
// form would leak underscored parameter names into the public API.
// ignore_for_file: prefer_initializing_formals

import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/account_avatar_store.dart'
    show AccountDisplayIdentity;
import 'package:forge/features/sync/application/auth/auth_ports.dart';
import 'package:forge/features/sync/domain/auth/auth_secret.dart';
import 'package:forge/features/sync/domain/auth/auth_tokens.dart';
import 'package:forge/features/sync/domain/auth/pkce.dart';
import 'package:http/http.dart' as http;

/// A resolved GoTrue session: the tokens plus the authenticated user id, which
/// is the sync `owner_user_id` and the remote-profile id a first device adopts.
final class GoTrueSession {
  GoTrueSession({
    required this.accessToken,
    required this.refreshToken,
    required this.userId,
    required this.expiresIn,
    required this.tokenType,
    this.avatarUrl,
  });

  final SecretString accessToken;
  final SecretString refreshToken;

  /// The authenticated subject (`auth.uid()`), i.e. the sync owner user id.
  final String userId;
  final Duration expiresIn;
  final String tokenType;

  /// The account avatar URL from the provider's `user_metadata`, or null.
  ///
  /// Not a secret and not an identifier the security model depends on — it is
  /// display metadata. Null whenever the provider omits it, which includes every
  /// email/password sign-in.
  final String? avatarUrl;

  /// The account fingerprint used by the auth state machine to detect swaps.
  AccountFingerprint get accountFingerprint => AccountFingerprint(userId);

  OAuthTokenResponse toOAuthTokenResponse({String idTokenNonce = ''}) =>
      OAuthTokenResponse(
        accessToken: accessToken,
        refreshToken: refreshToken,
        tokenType: tokenType,
        expiresIn: expiresIn,
        idTokenNonce: idTokenNonce,
        accountFingerprint: accountFingerprint,
      );
}

/// The GoTrue REST adapter.
final class GoTrueAuthClient implements OAuthGateway {
  GoTrueAuthClient({
    required Uri baseUrl,
    required String anonKey,
    http.Client? client,
  }) : _baseUrl = baseUrl,
       _anonKey = anonKey,
       _client = client ?? http.Client();

  final Uri _baseUrl;
  final String _anonKey;
  final http.Client _client;

  // --- Email + password (the locally-tested path) --------------------------

  /// Registers a new account. When email confirmation is disabled (as in the
  /// local dev backend) the response already carries a usable session.
  Future<GoTrueSession> signUpWithPassword({
    required String email,
    required String password,
  }) async {
    final Map<String, Object?> json = await _post(
      _baseUrl.resolve('/auth/v1/signup'),
      body: <String, Object?>{'email': email, 'password': password},
    );
    return _sessionFrom(json);
  }

  /// Signs in with an existing email + password, returning a fresh session.
  Future<GoTrueSession> signInWithPassword({
    required String email,
    required String password,
  }) async {
    final Map<String, Object?> json = await _post(
      _baseUrl.resolve('/auth/v1/token?grant_type=password'),
      body: <String, Object?>{'email': email, 'password': password},
    );
    return _sessionFrom(json);
  }

  /// Rotates a session with a refresh token (single-use rotation).
  Future<GoTrueSession> refreshSession(String refreshToken) async {
    final Map<String, Object?> json = await _post(
      _baseUrl.resolve('/auth/v1/token?grant_type=refresh_token'),
      body: <String, Object?>{'refresh_token': refreshToken},
    );
    return _sessionFrom(json);
  }

  /// Reads the signed-in account's display name and avatar URL.
  ///
  /// A separate request rather than fields threaded through the token exchange.
  /// The OAuth callback path returns an [OAuthTokenResponse] and then an
  /// `AuthStatus`, neither of which carries provider metadata — and they should
  /// not: those are the security-critical auth types, and widening them to move
  /// display data would put it inside the model that decides whether a session is
  /// trusted.
  ///
  /// Best-effort by contract: returns an empty identity on any failure rather than
  /// throwing. This is decoration, so a failed lookup must not be able to fail a
  /// sign-in that otherwise succeeded.
  Future<AccountDisplayIdentity> fetchDisplayIdentity(
    String accessToken,
  ) async {
    try {
      final Map<String, Object?> json = await _get(
        _baseUrl.resolve('/auth/v1/user'),
        accessToken: accessToken,
      );
      return AccountDisplayIdentity(
        displayName: displayNameFrom(json),
        avatarUrl: avatarUrlFrom(json),
      );
    } on Object {
      return const AccountDisplayIdentity();
    }
  }

  /// Extracts the account display name from a GoTrue `user` object, or null.
  ///
  /// Providers disagree on the key: Google's OIDC claim is `name`, while GoTrue
  /// normalises some providers to `full_name`. Both are read, in that order.
  ///
  /// A name is arbitrary user-controlled text, so it is bounded and stripped of
  /// control characters before it can reach the database and the app chrome. It is
  /// never treated as an identifier.
  @visibleForTesting
  static String? displayNameFrom(Map<String, Object?> user) {
    final Object? metadata = user['user_metadata'];
    if (metadata is! Map) {
      return null;
    }
    for (final String key in const <String>['name', 'full_name']) {
      final Object? value = metadata[key];
      if (value is! String) {
        continue;
      }
      // Collapse any whitespace/control run to a single space: a provider name
      // carrying a newline would break the single-line chrome it renders in.
      final String cleaned = value
          .replaceAll(RegExp(r'[\p{C}\s]+', unicode: true), ' ')
          .trim();
      if (cleaned.isEmpty) {
        continue;
      }
      // Bounded so an absurd provider value cannot be stored or laid out.
      // Counted in runes, not code units, so a non-BMP name is never truncated
      // mid-character into an unpaired surrogate.
      final List<int> runes = cleaned.runes.toList(growable: false);
      return runes.length <= maxDisplayNameLength
          ? cleaned
          : String.fromCharCodes(runes.take(maxDisplayNameLength));
    }
    return null;
  }

  /// Ceiling on a stored provider display name, in characters.
  static const int maxDisplayNameLength = 64;

  /// Signs out server-side (best-effort revocation).
  Future<void> signOut(String accessToken) async {
    await _post(
      _baseUrl.resolve('/auth/v1/logout'),
      body: const <String, Object?>{},
      accessToken: accessToken,
      expectJson: false,
    );
  }

  // --- OAuthGateway (redirect/PKCE flow for cloud providers) ---------------

  @override
  Future<OAuthTokenResponse> exchangeAuthorizationCode({
    required SecretString code,
    required CodeVerifier codeVerifier,
    required String redirectUri,
    required DeviceId deviceId,
  }) async {
    final Map<String, Object?> json = await _post(
      _baseUrl.resolve('/auth/v1/token?grant_type=pkce'),
      body: <String, Object?>{
        'auth_code': code.reveal(),
        'code_verifier': codeVerifier.value,
      },
    );
    return _tokenResponseFrom(json);
  }

  @override
  Future<OAuthTokenResponse> refresh({
    required SecretString refreshToken,
    required DeviceId deviceId,
  }) async {
    final Map<String, Object?> json = await _post(
      _baseUrl.resolve('/auth/v1/token?grant_type=refresh_token'),
      body: <String, Object?>{'refresh_token': refreshToken.reveal()},
    );
    return _tokenResponseFrom(json);
  }

  @override
  Future<void> revoke({
    required SecretString refreshToken,
    required DeviceId deviceId,
  }) async {
    // GoTrue logout revokes by access token; a refresh-token-only revoke is a
    // best-effort no-op locally. Callers clear local tokens regardless.
  }

  // --- Mapping -------------------------------------------------------------

  GoTrueSession _sessionFrom(Map<String, Object?> json) {
    final Map<String, Object?> user = _asMap(json['user'], 'user');
    return GoTrueSession(
      accessToken: SecretString(
        _asString(json['access_token'], 'access_token'),
      ),
      refreshToken: SecretString(
        _asString(json['refresh_token'], 'refresh_token'),
      ),
      userId: _asString(user['id'], 'user.id'),
      expiresIn: Duration(seconds: _asInt(json['expires_in'], 'expires_in')),
      tokenType: (json['token_type'] as String?) ?? 'bearer',
      avatarUrl: avatarUrlFrom(user),
    );
  }

  /// Extracts the account avatar URL from a GoTrue `user` object, or null.
  ///
  /// Providers disagree on the key: Google's OIDC claim is `picture`, while
  /// GoTrue normalises some providers to `avatar_url`. Both are read, in that
  /// order, so this works across providers without a per-provider branch.
  ///
  /// Only absolute `https` URLs are accepted. An avatar URL is fetched later by
  /// the image cache, so admitting `http` would downgrade that request to
  /// cleartext, and admitting a non-absolute or unparseable string would push a
  /// malformed value into the database for a display-only field. Anything else is
  /// treated as "no avatar", which every reader already handles by falling back
  /// to initials.
  @visibleForTesting
  static String? avatarUrlFrom(Map<String, Object?> user) {
    final Object? metadata = user['user_metadata'];
    if (metadata is! Map) {
      return null;
    }
    for (final String key in const <String>['picture', 'avatar_url']) {
      final Object? value = metadata[key];
      if (value is! String || value.isEmpty) {
        continue;
      }
      final Uri? parsed = Uri.tryParse(value);
      if (parsed != null && parsed.isAbsolute && parsed.scheme == 'https') {
        return value;
      }
    }
    return null;
  }

  OAuthTokenResponse _tokenResponseFrom(Map<String, Object?> json) {
    final Map<String, Object?> user = _asMap(json['user'], 'user');
    final String userId = _asString(user['id'], 'user.id');
    return OAuthTokenResponse(
      accessToken: SecretString(
        _asString(json['access_token'], 'access_token'),
      ),
      refreshToken: SecretString(
        _asString(json['refresh_token'], 'refresh_token'),
      ),
      tokenType: (json['token_type'] as String?) ?? 'bearer',
      expiresIn: Duration(seconds: _asInt(json['expires_in'], 'expires_in')),
      // Supabase's hosted OAuth response does not expose Google's ID-token
      // nonce. GoTrue verifies that provider-facing nonce; Forge binds the app
      // callback independently with a one-use authorization code and PKCE.
      idTokenNonce: '',
      accountFingerprint: AccountFingerprint(userId),
    );
  }

  // --- HTTP ----------------------------------------------------------------

  /// Authenticated GET returning a JSON object.
  ///
  /// Only used for the display-metadata read, which is best-effort, so this
  /// deliberately does not reproduce [_post]'s error taxonomy: every non-success
  /// is one [OAuthGatewayErrorKind.invalidRequest] that the single caller
  /// converts to null.
  Future<Map<String, Object?>> _get(
    Uri uri, {
    required String accessToken,
  }) async {
    final http.Response response;
    try {
      response = await _client
          .get(
            uri,
            headers: <String, String>{
              'apikey': _anonKey,
              'Authorization': 'Bearer $accessToken',
            },
          )
          .timeout(const Duration(seconds: 20));
    } on Object catch (error) {
      throw OAuthGatewayException(
        OAuthGatewayErrorKind.network,
        cause: error.runtimeType.toString(),
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw OAuthGatewayException(
        OAuthGatewayErrorKind.invalidRequest,
        cause: 'status=${response.statusCode}',
      );
    }
    final Object? decoded = jsonDecode(response.body);
    if (decoded is! Map) {
      throw const OAuthGatewayException(
        OAuthGatewayErrorKind.invalidRequest,
        cause: 'expected object response',
      );
    }
    return decoded.map(
      (Object? k, Object? v) => MapEntry<String, Object?>(k.toString(), v),
    );
  }

  Future<Map<String, Object?>> _post(
    Uri uri, {
    required Map<String, Object?> body,
    String? accessToken,
    bool expectJson = true,
  }) async {
    final http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: <String, String>{
              'apikey': _anonKey,
              'Content-Type': 'application/json',
              if (accessToken != null) 'Authorization': 'Bearer $accessToken',
            },
            body: jsonEncode(body),
          )
          // Fail fast on a stalled connection/TLS handshake rather than hanging
          // the sign-in UI indefinitely; surfaces as a diagnosable network kind.
          .timeout(const Duration(seconds: 20));
    } on Object catch (error) {
      throw OAuthGatewayException(
        OAuthGatewayErrorKind.network,
        // The runtime type distinguishes the real failure without leaking
        // secrets: SocketException (DNS/connectivity), HandshakeException
        // (TLS/cert), TimeoutException (stalled), ClientException (other).
        cause: error.runtimeType.toString(),
      );
    }
    final int status = response.statusCode;
    if (status == 400 || status == 401 || status == 403 || status == 422) {
      throw OAuthGatewayException(
        OAuthGatewayErrorKind.invalidGrant,
        cause: 'status=$status',
      );
    }
    if (status >= 500) {
      throw OAuthGatewayException(
        OAuthGatewayErrorKind.server,
        cause: 'status=$status',
      );
    }
    if (status < 200 || status >= 300) {
      throw OAuthGatewayException(
        OAuthGatewayErrorKind.invalidRequest,
        cause: 'status=$status',
      );
    }
    if (!expectJson || response.body.isEmpty) {
      return const <String, Object?>{};
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(response.body);
    } on FormatException {
      throw const OAuthGatewayException(
        OAuthGatewayErrorKind.server,
        cause: 'malformed JSON',
      );
    }
    return _asMap(decoded, 'response');
  }

  static Map<String, Object?> _asMap(Object? value, String field) {
    if (value is Map<String, Object?>) {
      return value;
    }
    if (value is Map) {
      return value.map(
        (Object? k, Object? v) => MapEntry<String, Object?>(k.toString(), v),
      );
    }
    throw OAuthGatewayException(
      OAuthGatewayErrorKind.server,
      cause: 'expected object for $field',
    );
  }

  static int _asInt(Object? value, String field) {
    if (value is int) {
      return value;
    }
    if (value is String) {
      final int? parsed = int.tryParse(value);
      if (parsed != null) {
        return parsed;
      }
    }
    throw OAuthGatewayException(
      OAuthGatewayErrorKind.server,
      cause: 'expected integer for $field',
    );
  }

  static String _asString(Object? value, String field) {
    if (value is String) {
      return value;
    }
    throw OAuthGatewayException(
      OAuthGatewayErrorKind.server,
      cause: 'expected string for $field',
    );
  }
}
