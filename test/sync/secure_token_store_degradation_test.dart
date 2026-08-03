/// Auth token store behaviour when the OS secret store is unreachable
/// (R-SYNC-001, R-SEC-004).
///
/// This is not a hypothetical failure mode. `integration_test/capability_probe_test.dart`,
/// run on a GNOME/Wayland desktop with `libsecret` present, the keyring daemon
/// running and the login collection **unlocked**, recorded:
///
/// ```json
/// "authTokenStore": { "usable": false,
///   "error": "PlatformException(KeyringLocked, KeyringLocked, null, null)" }
/// ```
///
/// while `secret-tool store`/`lookup` succeeded from a shell in the same session.
/// The Linux plugin collapses three different causes — unreachable service,
/// unresolvable `default` collection alias, genuinely locked collection — into that
/// one string, and exposes no options to tune.
///
/// Before this behaviour existed, `_readJson` let the exception escape, so
/// `restore()` threw during bootstrap and a Supabase-configured build would not
/// start at all on such a desktop.
///
/// ## Why reads may degrade here but must NOT in the KeyVault
///
/// OAuth tokens are **re-obtainable**: treating an unreachable store as "no stored
/// session" presents as signed out and prompts a fresh sign-in, losing nothing. The
/// database key is the opposite — `SecureKeyStore` must distinguish "unavailable"
/// from "absent" and fail closed, because mistaking one for the other risks minting
/// a replacement key over existing ciphertext. These tests pin the token-store half
/// of that asymmetry.
///
/// **Validates: Requirements R-SYNC-001, R-SEC-004**
library;

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/auth/auth_secret.dart';
import 'package:forge/features/sync/domain/auth/auth_tokens.dart';
import 'package:forge/features/sync/infrastructure/secure_token_store.dart';

import '../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-TOKENSTORE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-001'),
    RequirementId('R-SEC-004'),
  ],
);

/// Reproduces exactly what `flutter_secure_storage_linux` raises when
/// `warmupKeyring()` cannot reach or unlock the default collection.
final class _KeyringLockedStorage extends FlutterSecureStorage {
  const _KeyringLockedStorage();

  static PlatformException get _locked =>
      PlatformException(code: 'KeyringLocked', message: 'KeyringLocked');

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => throw _locked;

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => throw _locked;

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => throw _locked;
}

/// A store that works, so the "not unavailable" side is asserted too.
final class _WorkingStorage extends FlutterSecureStorage {
  _WorkingStorage();

  final Map<String, String> _values = <String, String>{};

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => _values[key];

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      _values.remove(key);
    } else {
      _values[key] = value;
    }
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => _values.remove(key);
}

void main() {
  group('an unreachable secret store degrades to signed out', () {
    testWithEvidence(
      _evidence('READ-TOKENS-DEGRADES'),
      'readTokens returns null instead of throwing, so bootstrap can continue',
      () async {
        final FlutterSecureTokenStore store = FlutterSecureTokenStore(
          storage: const _KeyringLockedStorage(),
        );

        expect(
          await store.readTokens(),
          isNull,
          reason:
              'Letting the PlatformException escape is what stopped a '
              'Supabase-configured build from starting on a keyring-less desktop.',
        );
      },
    );

    testWithEvidence(
      _evidence('READ-PENDING-DEGRADES'),
      'readPendingAuthorization degrades rather than throwing',
      () async {
        final FlutterSecureTokenStore store = FlutterSecureTokenStore(
          storage: const _KeyringLockedStorage(),
        );

        expect(await store.readPendingAuthorization(), isNull);
      },
    );

    testWithEvidence(
      _evidence('READ-RECEIPTS-DEGRADES'),
      'readConsumedReceipts degrades to an empty set',
      () async {
        final FlutterSecureTokenStore store = FlutterSecureTokenStore(
          storage: const _KeyringLockedStorage(),
        );

        expect(await store.readConsumedReceipts(), isEmpty);
      },
    );

    testWithEvidence(
      _evidence('UNAVAILABLE-IS-DISTINGUISHABLE'),
      'the store reports that it degraded, so the UI need not say the '
      'indistinguishable "you are signed out"',
      () async {
        final FlutterSecureTokenStore store = FlutterSecureTokenStore(
          storage: const _KeyringLockedStorage(),
        );

        expect(
          store.secretStoreUnavailable,
          isFalse,
          reason: 'before any read',
        );
        await store.readTokens();
        expect(
          store.secretStoreUnavailable,
          isTrue,
          reason:
              '"no session stored" and "this desktop has no usable keyring" need '
              'different copy; collapsing them hides a fixable environment problem.',
        );
      },
    );
  });

  group('a working store is not reported as unavailable', () {
    testWithEvidence(
      _evidence('WORKING-STORE-ROUNDTRIP'),
      'tokens round-trip and the unavailable flag stays false',
      () async {
        final FlutterSecureTokenStore store = FlutterSecureTokenStore(
          storage: _WorkingStorage(),
        );

        expect(await store.readTokens(), isNull);
        expect(store.secretStoreUnavailable, isFalse);

        final bool swapped = await store.compareAndSwapTokens(
          expectedGeneration: kNoStoredTokensGeneration,
          next: AuthTokens(
            accessToken: SecretString('access-token'),
            refreshToken: SecretString('refresh-token'),
            tokenType: 'bearer',
            accessTokenExpiresAtUtcMicros: 1730000000000000,
            accountFingerprint: AccountFingerprint('acct-1'),
            rotationGeneration: 1,
          ),
        );
        expect(swapped, isTrue);

        final AuthTokens? restored = await store.readTokens();
        expect(restored, isNotNull);
        expect(restored!.rotationGeneration, 1);
        expect(store.secretStoreUnavailable, isFalse);
      },
    );

    testWithEvidence(
      _evidence('FLAG-CLEARS-ON-RECOVERY'),
      'the unavailable flag clears once the store works again',
      () async {
        // A keyring can come back — the user unlocks it, or a daemon restarts —
        // so the flag must not latch.
        final _RecoveringStorage storage = _RecoveringStorage();
        final FlutterSecureTokenStore store = FlutterSecureTokenStore(
          storage: storage,
        );

        await store.readTokens();
        expect(store.secretStoreUnavailable, isTrue);

        storage.recovered = true;
        await store.readTokens();
        expect(store.secretStoreUnavailable, isFalse);
      },
    );
  });
}

/// Fails until [recovered] is set, then behaves normally.
final class _RecoveringStorage extends FlutterSecureStorage {
  _RecoveringStorage();

  bool recovered = false;

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (!recovered) {
      throw PlatformException(code: 'KeyringLocked', message: 'KeyringLocked');
    }
    return null;
  }
}
