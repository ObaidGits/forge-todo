/// Production [SecureContentKeyCache] over the OS secret store (R-SYNC-007,
/// R-SEC-004).
///
/// `flutter_secure_storage` is the same mechanism the auth token store already uses
/// (`FlutterSecureTokenStore`), so this adds no new native dependency: Keychain on
/// Apple platforms, Keystore/EncryptedSharedPreferences on Android, libsecret on
/// Linux, DPAPI on Windows.
///
/// ## The key id is stored alongside the key, and checked
///
/// A cached key from a **previous** content key would authenticate nothing and
/// decrypt everything to garbage, so the entry records which key id it holds and
/// [read] returns null on a mismatch rather than handing back a stale key. That
/// case arises for real: rotating the passphrase keeps the key id, but a disable
/// followed by a fresh enable mints a new one.
///
/// ## Availability versus absence
///
/// The port requires these to stay distinct. A missing entry means "ask for the
/// passphrase"; an unreachable keyring means the same thing *to the caller*, but
/// must never be reported as "sealing was never enabled" — that would let a keyring
/// outage look like an unsealed account and downgrade the push path. This adapter
/// therefore throws [SecureKeyStoreUnavailable] on a store failure and lets the
/// service decide, rather than silently returning null itself.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:forge/core/security/secure_key_store.dart';
import 'package:forge/features/sync/domain/crypto/content_key_ports.dart';
import 'package:forge/features/sync/domain/crypto/sync_content_cipher.dart';

final class SecureStorageContentKeyCache implements SecureContentKeyCache {
  SecureStorageContentKeyCache({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  /// One entry per profile is not needed: the sealing feature is per remote
  /// account and the local database is already profile-scoped, so a single slot
  /// keyed by this name is unambiguous.
  static const String storageKey = 'forge.sync.content_key.v1';

  @override
  Future<SyncContentKey?> read(String keyId) async {
    final String? raw = await _guard(() => _storage.read(key: storageKey));
    if (raw == null) {
      return null;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      // A corrupt entry is treated as absent, then removed so it cannot keep
      // failing on every launch.
      await clear();
      return null;
    }
    if (decoded is! Map<String, Object?>) {
      await clear();
      return null;
    }
    final Object? cachedId = decoded['kid'];
    final Object? material = decoded['key'];
    if (cachedId is! String || material is! String) {
      await clear();
      return null;
    }
    if (cachedId != keyId) {
      // A key from a previous enable. Returning it would decrypt everything to
      // garbage while authenticating nothing, so it is discarded outright.
      await clear();
      return null;
    }
    try {
      return SyncContentKey(
        keyId: cachedId,
        material: Uint8List.fromList(base64Url.decode(material)),
      );
    } on Object {
      await clear();
      return null;
    }
  }

  @override
  Future<void> write(SyncContentKey key) async {
    final Uint8List material = key.copyBytes();
    try {
      await _guard(
        () => _storage.write(
          key: storageKey,
          value: jsonEncode(<String, Object?>{
            'kid': key.keyId,
            'key': base64Url.encode(material),
          }),
        ),
      );
    } finally {
      for (int i = 0; i < material.length; i += 1) {
        material[i] = 0;
      }
    }
  }

  @override
  Future<void> clear() async {
    await _guard(() => _storage.delete(key: storageKey));
  }

  /// Maps any plugin/platform failure onto the port's availability contract.
  Future<T> _guard<T>(Future<T> Function() body) async {
    try {
      return await body();
    } on Object catch (error) {
      // Deliberately broad: the plugin surfaces platform failures as several
      // unrelated types (and as PlatformException on every OS), and every one of
      // them means the same thing here — the store could not be operated.
      throw SecureKeyStoreUnavailable(
        'The OS secret store could not be reached for the sync content key.',
        error,
      );
    }
  }
}
