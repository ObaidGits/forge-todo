/// Tests for the platform-agnostic [SecureTokenStore] adapters and the shared
/// [AuthTokensCodec] (R-SEC-002, design.md §13).
///
/// Exercises the in-memory and file-backed stores: null/roundtrip token reads,
/// the compare-and-swap rotation guard (success / stale / delete-on-null),
/// transient pending authorization, one-use receipts, and JSON encode/decode.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/application/auth/auth_ports.dart';
import 'package:forge/features/sync/domain/auth/auth_secret.dart';
import 'package:forge/features/sync/domain/auth/auth_tokens.dart';
import 'package:forge/features/sync/domain/auth/oauth_flow.dart';
import 'package:forge/features/sync/domain/auth/pkce.dart';
import 'package:forge/features/sync/infrastructure/secure_token_store.dart';

AuthTokens _tokens({
  int generation = 0,
  String access = 'access-token',
  String refresh = 'refresh-token',
  String tokenType = 'bearer',
  int expiresAt = 1700000000000000,
  String fingerprint = 'account-abc',
}) => AuthTokens(
  accessToken: SecretString(access),
  refreshToken: SecretString(refresh),
  tokenType: tokenType,
  accessTokenExpiresAtUtcMicros: expiresAt,
  accountFingerprint: AccountFingerprint(fingerprint),
  rotationGeneration: generation,
);

PendingAuthorization _pending(String id) => PendingAuthorization(
  requestId: id,
  pkce: PkcePair(
    verifier: CodeVerifier(
      'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123',
    ),
    challenge: const CodeChallenge('challenge-value', PkceChallengeMethod.s256),
  ),
  state: const OAuthState(SecretString('state-value')),
  nonce: const OAuthNonce(SecretString('nonce-value')),
  redirectUri: 'forge://callback',
  createdAtUtcMicros: 1700000000000000,
);

void _sharedContractTests(SecureTokenStore Function() open) {
  test('readTokens is null before any write', () async {
    expect(await open().readTokens(), isNull);
  });

  test(
    'a first write compare-and-swaps against the no-tokens generation',
    () async {
      final SecureTokenStore store = open();
      final bool swapped = await store.compareAndSwapTokens(
        expectedGeneration: kNoStoredTokensGeneration,
        next: _tokens(generation: 0),
      );
      expect(swapped, isTrue);

      final AuthTokens? read = await store.readTokens();
      expect(read, isNotNull);
      expect(read!.rotationGeneration, 0);
      expect(read.accessToken.reveal(), 'access-token');
      expect(read.refreshToken.reveal(), 'refresh-token');
      expect(read.accountFingerprint.value, 'account-abc');
    },
  );

  test('a stale expected generation is rejected without mutating', () async {
    final SecureTokenStore store = open();
    await store.compareAndSwapTokens(
      expectedGeneration: kNoStoredTokensGeneration,
      next: _tokens(generation: 0),
    );

    // A concurrent rotation expecting the wrong generation loses.
    final bool swapped = await store.compareAndSwapTokens(
      expectedGeneration: 5,
      next: _tokens(generation: 6, access: 'other'),
    );
    expect(swapped, isFalse);
    expect((await store.readTokens())!.accessToken.reveal(), 'access-token');
  });

  test('a matching generation rotates to the successor', () async {
    final SecureTokenStore store = open();
    await store.compareAndSwapTokens(
      expectedGeneration: kNoStoredTokensGeneration,
      next: _tokens(generation: 0),
    );
    final bool swapped = await store.compareAndSwapTokens(
      expectedGeneration: 0,
      next: _tokens(generation: 1, access: 'rotated', refresh: 'rotated-r'),
    );
    expect(swapped, isTrue);
    final AuthTokens read = (await store.readTokens())!;
    expect(read.rotationGeneration, 1);
    expect(read.accessToken.reveal(), 'rotated');
  });

  test('passing next: null clears the stored tokens', () async {
    final SecureTokenStore store = open();
    await store.compareAndSwapTokens(
      expectedGeneration: kNoStoredTokensGeneration,
      next: _tokens(generation: 0),
    );
    final bool cleared = await store.compareAndSwapTokens(
      expectedGeneration: 0,
      next: null,
    );
    expect(cleared, isTrue);
    expect(await store.readTokens(), isNull);
  });

  test('clearing when empty succeeds and stays empty', () async {
    final SecureTokenStore store = open();
    final bool cleared = await store.compareAndSwapTokens(
      expectedGeneration: kNoStoredTokensGeneration,
      next: null,
    );
    expect(cleared, isTrue);
    expect(await store.readTokens(), isNull);
  });

  test('pending authorization round-trips and can be cleared', () async {
    final SecureTokenStore store = open();
    expect(await store.readPendingAuthorization(), isNull);

    await store.writePendingAuthorization(_pending('req-1'));
    final PendingAuthorization? read = await store.readPendingAuthorization();
    expect(read, isNotNull);
    expect(read!.requestId, 'req-1');

    await store.writePendingAuthorization(null);
    expect(await store.readPendingAuthorization(), isNull);
  });

  test('consumed receipts accumulate and read back as a copy', () async {
    final SecureTokenStore store = open();
    expect(await store.readConsumedReceipts(), isEmpty);

    await store.recordConsumedReceipt('receipt-1');
    await store.recordConsumedReceipt('receipt-2');
    await store.recordConsumedReceipt('receipt-1');

    final Set<String> receipts = await store.readConsumedReceipts();
    expect(receipts, <String>{'receipt-1', 'receipt-2'});

    // Mutating the returned set must not affect the store.
    receipts.add('receipt-3');
    expect(await store.readConsumedReceipts(), <String>{
      'receipt-1',
      'receipt-2',
    });
  });
}

void main() {
  group('AuthTokensCodec', () {
    test('encode/decode round-trips every field', () {
      final AuthTokens tokens = _tokens(
        generation: 4,
        tokenType: 'Bearer',
        expiresAt: 1699999999000000,
        fingerprint: 'fp-xyz',
      );
      final Map<String, Object?> encoded = AuthTokensCodec.encode(tokens);
      final AuthTokens decoded = AuthTokensCodec.decode(encoded);

      expect(decoded.accessToken.reveal(), tokens.accessToken.reveal());
      expect(decoded.refreshToken.reveal(), tokens.refreshToken.reveal());
      expect(decoded.tokenType, 'Bearer');
      expect(decoded.accessTokenExpiresAtUtcMicros, 1699999999000000);
      expect(decoded.accountFingerprint.value, 'fp-xyz');
      expect(decoded.rotationGeneration, 4);
    });

    test('decode defaults token_type and rotation_generation when absent', () {
      final AuthTokens decoded = AuthTokensCodec.decode(<String, Object?>{
        'access_token': 'a',
        'refresh_token': 'r',
        'access_token_expires_at_utc_micros': 1700000000000000,
        'account_fingerprint': 'fp',
      });
      expect(decoded.tokenType, 'bearer');
      expect(decoded.rotationGeneration, 0);
    });

    test('survives a JSON string round-trip', () {
      final AuthTokens tokens = _tokens(generation: 2);
      final String json = jsonEncode(AuthTokensCodec.encode(tokens));
      final AuthTokens decoded = AuthTokensCodec.decode(
        (jsonDecode(json) as Map<String, Object?>),
      );
      expect(decoded.rotationGeneration, 2);
      expect(decoded.accessToken.reveal(), tokens.accessToken.reveal());
    });
  });

  group('InMemorySecureTokenStore', () {
    _sharedContractTests(InMemorySecureTokenStore.new);
  });

  group('FlutterSecureTokenStore', () {
    setUp(() {
      FlutterSecureStorage.setMockInitialValues(<String, String>{});
    });

    FlutterSecureTokenStore open() => FlutterSecureTokenStore();

    _sharedContractTests(open);

    test(
      'pending authorization and receipts survive a reopened store',
      () async {
        final FlutterSecureTokenStore writer = open();
        await writer.writePendingAuthorization(_pending('restart-request'));
        await writer.recordConsumedReceipt('used-request');

        final FlutterSecureTokenStore reopened = open();
        expect(
          (await reopened.readPendingAuthorization())?.requestId,
          'restart-request',
        );
        expect(await reopened.readConsumedReceipts(), <String>{'used-request'});
      },
    );
  });

  group('FileBackedSecureTokenStore', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('forge_token_store_');
    });

    tearDown(() async {
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    FileBackedSecureTokenStore open() =>
        FileBackedSecureTokenStore(File('${tempDir.path}/nested/tokens.json'));

    _sharedContractTests(open);

    test('readTokens returns null when the file is missing', () async {
      expect(await open().readTokens(), isNull);
    });

    test('readTokens returns null for an empty/whitespace file', () async {
      final File file = File('${tempDir.path}/tokens.json');
      await file.writeAsString('   \n');
      final FileBackedSecureTokenStore store = FileBackedSecureTokenStore(file);
      expect(await store.readTokens(), isNull);
    });

    test('readTokens returns null when JSON is not a map', () async {
      final File file = File('${tempDir.path}/tokens.json');
      await file.writeAsString('[1,2,3]');
      final FileBackedSecureTokenStore store = FileBackedSecureTokenStore(file);
      expect(await store.readTokens(), isNull);
    });

    test(
      'persists tokens as JSON on disk and survives a new store instance',
      () async {
        final File file = File('${tempDir.path}/persist/tokens.json');
        final FileBackedSecureTokenStore writer = FileBackedSecureTokenStore(
          file,
        );
        await writer.compareAndSwapTokens(
          expectedGeneration: kNoStoredTokensGeneration,
          next: _tokens(generation: 3, access: 'disk-access'),
        );
        expect(file.existsSync(), isTrue);

        // A brand-new store over the same file reads the persisted session.
        final FileBackedSecureTokenStore reader = FileBackedSecureTokenStore(
          file,
        );
        final AuthTokens read = (await reader.readTokens())!;
        expect(read.rotationGeneration, 3);
        expect(read.accessToken.reveal(), 'disk-access');
      },
    );

    test('clearing removes the backing file', () async {
      final File file = File('${tempDir.path}/tokens.json');
      final FileBackedSecureTokenStore store = FileBackedSecureTokenStore(file);
      await store.compareAndSwapTokens(
        expectedGeneration: kNoStoredTokensGeneration,
        next: _tokens(generation: 0),
      );
      expect(file.existsSync(), isTrue);

      await store.compareAndSwapTokens(expectedGeneration: 0, next: null);
      expect(file.existsSync(), isFalse);
    });
  });
}
