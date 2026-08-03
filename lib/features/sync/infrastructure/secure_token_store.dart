/// Platform-agnostic [SecureTokenStore] implementations for the auth state
/// machine (R-SEC-002; design.md §13).
///
/// Tokens are NEVER written to the Drift database — they live only behind this
/// port. Two adapters are provided:
///
///  * [InMemorySecureTokenStore] — a fully in-memory store used in tests and as
///    the safe default when no platform secure storage is available; and
///  * [FileBackedSecureTokenStore] — persists the durable [AuthTokens] as JSON
///    under the app-support directory (0600-style, app-private) so a session
///    survives a restart without depending on libsecret/keychain. The transient
///    pending-authorization and one-use receipts stay in memory (they only
///    matter within a single redirect flow).
///
/// The compare-and-swap on the rotation generation is honoured so two
/// concurrent refreshes can never both persist (there is never a window with
/// two usable refresh tokens).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:forge/features/sync/application/auth/auth_ports.dart';
import 'package:forge/features/sync/domain/auth/auth_secret.dart';
import 'package:forge/features/sync/domain/auth/auth_tokens.dart';
import 'package:forge/features/sync/domain/auth/oauth_flow.dart';
import 'package:forge/features/sync/domain/auth/pkce.dart';

/// Shared JSON (de)serialization for [AuthTokens].
abstract final class AuthTokensCodec {
  static Map<String, Object?> encode(AuthTokens tokens) => <String, Object?>{
    'access_token': tokens.accessToken.reveal(),
    'refresh_token': tokens.refreshToken.reveal(),
    'token_type': tokens.tokenType,
    'access_token_expires_at_utc_micros': tokens.accessTokenExpiresAtUtcMicros,
    'account_fingerprint': tokens.accountFingerprint.value,
    'rotation_generation': tokens.rotationGeneration,
  };

  static AuthTokens decode(Map<String, Object?> json) => AuthTokens(
    accessToken: SecretString(json['access_token'] as String),
    refreshToken: SecretString(json['refresh_token'] as String),
    tokenType: (json['token_type'] as String?) ?? 'bearer',
    accessTokenExpiresAtUtcMicros:
        (json['access_token_expires_at_utc_micros'] as num).toInt(),
    accountFingerprint: AccountFingerprint(
      json['account_fingerprint'] as String,
    ),
    rotationGeneration: (json['rotation_generation'] as num?)?.toInt() ?? 0,
  );
}

/// A fully in-memory [SecureTokenStore].
final class InMemorySecureTokenStore implements SecureTokenStore {
  AuthTokens? _tokens;
  PendingAuthorization? _pending;
  final Set<String> _consumed = <String>{};

  @override
  Future<AuthTokens?> readTokens() async => _tokens;

  @override
  Future<bool> compareAndSwapTokens({
    required int expectedGeneration,
    required AuthTokens? next,
  }) async {
    final int currentGeneration =
        _tokens?.rotationGeneration ?? kNoStoredTokensGeneration;
    if (currentGeneration != expectedGeneration) {
      return false;
    }
    _tokens = next;
    return true;
  }

  @override
  Future<PendingAuthorization?> readPendingAuthorization() async => _pending;

  @override
  Future<void> writePendingAuthorization(PendingAuthorization? pending) async {
    _pending = pending;
  }

  @override
  Future<Set<String>> readConsumedReceipts() async => Set<String>.of(_consumed);

  @override
  Future<void> recordConsumedReceipt(String receiptId) async {
    _consumed.add(receiptId);
  }
}

/// A [SecureTokenStore] that persists the durable token set to an app-private
/// JSON file. Pending authorization and receipts remain in memory.
final class FileBackedSecureTokenStore implements SecureTokenStore {
  FileBackedSecureTokenStore(this._file);

  final File _file;

  PendingAuthorization? _pending;
  final Set<String> _consumed = <String>{};

  @override
  Future<AuthTokens?> readTokens() async {
    if (!_file.existsSync()) {
      return null;
    }
    final String contents = await _file.readAsString();
    if (contents.trim().isEmpty) {
      return null;
    }
    final Object? decoded = jsonDecode(contents);
    if (decoded is! Map) {
      return null;
    }
    return AuthTokensCodec.decode(
      decoded.map(
        (Object? k, Object? v) => MapEntry<String, Object?>(k.toString(), v),
      ),
    );
  }

  @override
  Future<bool> compareAndSwapTokens({
    required int expectedGeneration,
    required AuthTokens? next,
  }) async {
    final AuthTokens? current = await readTokens();
    final int currentGeneration =
        current?.rotationGeneration ?? kNoStoredTokensGeneration;
    if (currentGeneration != expectedGeneration) {
      return false;
    }
    if (next == null) {
      if (_file.existsSync()) {
        await _file.delete();
      }
      return true;
    }
    await _file.parent.create(recursive: true);
    await _file.writeAsString(
      jsonEncode(AuthTokensCodec.encode(next)),
      flush: true,
    );
    return true;
  }

  @override
  Future<PendingAuthorization?> readPendingAuthorization() async => _pending;

  @override
  Future<void> writePendingAuthorization(PendingAuthorization? pending) async {
    _pending = pending;
  }

  @override
  Future<Set<String>> readConsumedReceipts() async => Set<String>.of(_consumed);

  @override
  Future<void> recordConsumedReceipt(String receiptId) async {
    _consumed.add(receiptId);
  }
}

/// Persists the complete OAuth session state in the operating-system secret
/// store. Each JSON document is one secure-storage value, making token swaps
/// atomic from the Dart process's perspective; writes are serialized for CAS.
final class FlutterSecureTokenStore implements SecureTokenStore {
  FlutterSecureTokenStore({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  static const String _tokensKey = 'forge.sync.auth.tokens.v1';
  static const String _pendingKey = 'forge.sync.auth.pending.v1';
  static const String _receiptsKey = 'forge.sync.auth.receipts.v1';
  static const int _maxReceipts = 64;

  final FlutterSecureStorage _storage;
  Future<void> _writeTail = Future<void>.value();

  Future<T> _serialized<T>(Future<T> Function() operation) {
    final Future<void> previous = _writeTail;
    final Completer<void> released = Completer<void>();
    _writeTail = released.future;
    return () async {
      await previous;
      try {
        return await operation();
      } finally {
        released.complete();
      }
    }();
  }

  /// Writes or deletes a key, degrading gracefully on [PlatformException].
  ///
  /// Linux libsecret returns `KeyringLocked` even on delete calls when the
  /// keyring daemon is present but locked. For OAuth token material the safe
  /// behaviour is the same as for reads: treat the store as unavailable rather
  /// than crash. A failed delete of pending-auth material is recoverable — the
  /// state machine generates a fresh request ID on the next attempt.
  Future<void> _writeOrDelete(String key, String? value) async {
    try {
      if (value == null) {
        await _storage.delete(key: key);
      } else {
        await _storage.write(key: key, value: value);
      }
      _secretStoreUnavailable = false;
    } on PlatformException {
      _secretStoreUnavailable = true;
      // Swallow: the auth layer degrades to "signed out" on the next read
      // the same way it does when a read fails.
    }
  }

  /// Whether the OS secret store could not be reached on the last read.
  ///
  /// Exposed so the surface can say "sign in again because this desktop has no
  /// usable keyring" rather than the indistinguishable "you are signed out".
  bool get secretStoreUnavailable => _secretStoreUnavailable;
  bool _secretStoreUnavailable = false;

  Future<Map<String, Object?>?> _readJson(String key) async {
    final String? value;
    try {
      value = await _storage.read(key: key);
      _secretStoreUnavailable = false;
    } on PlatformException {
      // An unreachable OS secret store degrades to "no stored session", which
      // presents as signed out and prompts a fresh sign-in.
      //
      // This is safe *here specifically* because OAuth tokens are re-obtainable:
      // nothing is lost by asking the user to sign in again. It is the opposite of
      // the rule for the database key, where `SecureKeyStore` must fail closed and
      // never treat "unavailable" as "absent" — mistaking one for the other there
      // risks minting a replacement key over existing ciphertext.
      //
      // Measured, not hypothetical: on a GNOME/Wayland desktop with libsecret
      // present, the keyring daemon running and the login collection unlocked,
      // `flutter_secure_storage` still returns `KeyringLocked` to the app while
      // `secret-tool` succeeds from a shell. Without this catch, `restore()` threw
      // during bootstrap, so a Supabase-configured build would not start at all on
      // such a desktop.
      // No log line here on purpose: the flag is the actionable signal and is
      // testable, whereas a log would add a diagnostics dependency to a store that
      // otherwise needs none. `error.code` is deliberately not surfaced further —
      // the plugin collapses three distinct failures into `KeyringLocked`, so it
      // would imply a precision the platform does not give.
      _secretStoreUnavailable = true;
      return null;
    }
    if (value == null) {
      return null;
    }
    final Object? decoded = jsonDecode(value);
    if (decoded is! Map) {
      throw const FormatException('Secure auth record is not an object.');
    }
    return decoded.map(
      (Object? key, Object? value) =>
          MapEntry<String, Object?>(key.toString(), value),
    );
  }

  @override
  Future<AuthTokens?> readTokens() async {
    final Map<String, Object?>? json = await _readJson(_tokensKey);
    return json == null ? null : AuthTokensCodec.decode(json);
  }

  @override
  Future<bool> compareAndSwapTokens({
    required int expectedGeneration,
    required AuthTokens? next,
  }) => _serialized<bool>(() async {
    final AuthTokens? current = await readTokens();
    final int generation =
        current?.rotationGeneration ?? kNoStoredTokensGeneration;
    if (generation != expectedGeneration) {
      return false;
    }
    if (next == null) {
      await _writeOrDelete(_tokensKey, null);
    } else {
      await _writeOrDelete(
        _tokensKey,
        jsonEncode(AuthTokensCodec.encode(next)),
      );
    }
    return true;
  });

  @override
  Future<PendingAuthorization?> readPendingAuthorization() async {
    final Map<String, Object?>? json = await _readJson(_pendingKey);
    if (json == null) {
      return null;
    }
    final String method = json['code_challenge_method'] as String;
    return PendingAuthorization(
      requestId: json['request_id'] as String,
      pkce: PkcePair(
        verifier: CodeVerifier(json['code_verifier'] as String),
        challenge: CodeChallenge(
          json['code_challenge'] as String,
          PkceChallengeMethod.values.singleWhere(
            (PkceChallengeMethod value) => value.wireName == method,
          ),
        ),
      ),
      state: OAuthState(SecretString(json['state'] as String)),
      nonce: OAuthNonce(SecretString(json['nonce'] as String)),
      redirectUri: json['redirect_uri'] as String,
      createdAtUtcMicros: (json['created_at_utc_micros'] as num).toInt(),
      isReauthentication: json['is_reauthentication'] as bool? ?? false,
    );
  }

  @override
  Future<void> writePendingAuthorization(PendingAuthorization? pending) =>
      _serialized<void>(() async {
        if (pending == null) {
          await _writeOrDelete(_pendingKey, null);
          return;
        }
        await _writeOrDelete(
          _pendingKey,
          jsonEncode(<String, Object?>{
            'request_id': pending.requestId,
            'code_verifier': pending.pkce.verifier.value,
            'code_challenge': pending.pkce.challenge.value,
            'code_challenge_method': pending.pkce.challenge.method.wireName,
            'state': pending.state.value.reveal(),
            'nonce': pending.nonce.value.reveal(),
            'redirect_uri': pending.redirectUri,
            'created_at_utc_micros': pending.createdAtUtcMicros,
            'is_reauthentication': pending.isReauthentication,
          }),
        );
      });

  @override
  Future<Set<String>> readConsumedReceipts() async {
    final Map<String, Object?>? json = await _readJson(_receiptsKey);
    final Object? values = json?['ids'];
    if (values is! List) {
      return <String>{};
    }
    return values.whereType<String>().toSet();
  }

  @override
  Future<void> recordConsumedReceipt(String receiptId) =>
      _serialized<void>(() async {
        final Set<String> receipts = await readConsumedReceipts();
        receipts.remove(receiptId);
        final List<String> bounded = <String>[...receipts, receiptId];
        if (bounded.length > _maxReceipts) {
          bounded.removeRange(0, bounded.length - _maxReceipts);
        }
        await _writeOrDelete(
          _receiptsKey,
          jsonEncode(<String, Object?>{'ids': bounded}),
        );
      });
}
