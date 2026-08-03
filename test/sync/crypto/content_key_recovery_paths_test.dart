/// Multi-device recovery and key caching tests (R-SYNC-007, R-SEC-004).
///
/// These cover the two things that turn sealing from technically-complete into
/// actually-usable, and both have a failure mode that is silent:
///
///  * **Publishing the wrapped set.** Without it the recovery code only works on
///    the device that enabled sealing, so the "two independent recovery paths"
///    promise quietly holds on one machine.
///  * **Caching the unwrapped key.** Without it the passphrase is required every
///    launch, which pushes users toward short passphrases — the one property an
///    offline attack actually benefits from.
///
/// The caching tests also pin the stale-key guard: a cached key from a *previous*
/// enable would authenticate nothing and decrypt everything to garbage, so it must
/// be rejected on key id rather than returned.
///
/// **Validates: Requirements R-SYNC-007, R-SEC-004**
library;

import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/sync/application/sync_content_key_service.dart';
import 'package:forge/features/sync/domain/crypto/content_key_ports.dart';
import 'package:forge/features/sync/domain/crypto/content_key_wrap.dart';
import 'package:forge/features/sync/domain/crypto/sync_content_cipher.dart';
import 'package:forge/features/sync/domain/crypto/sync_key_recovery.dart';
import 'package:forge/features/sync/infrastructure/pointycastle_content_key_wrapper.dart';
import 'package:forge/features/sync/infrastructure/pointycastle_sync_content_cipher.dart';

import '../../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix, List<String> requirements) =>
    EvidenceMetadata(
      evidenceId: EvidenceId('TEST-SYNC-CEKRECOVER-$suffix'),
      releaseTag: ReleaseTag.v1,
      taskId: SpecTaskId('9.10'),
      requirements: <RequirementId>[
        for (final String requirement in requirements)
          RequirementId(requirement),
      ],
    );

const String _passphrase = 'a-sufficiently-long-passphrase';

final class _FastWrapper implements ContentKeyWrapper {
  _FastWrapper([int seed = 3])
    : _inner = PointyCastleContentKeyWrapper(random: Random(seed)),
      _random = Random(seed + 1);

  final PointyCastleContentKeyWrapper _inner;
  final Random _random;

  @override
  WrappedContentKey wrap({
    required SyncContentKey key,
    required List<int> secret,
    required ContentKeyUnwrapPath path,
    ContentKeyKdfParameters? kdf,
  }) => _inner.wrap(
    key: key,
    secret: secret,
    path: path,
    kdf:
        kdf ??
        ContentKeyKdfParameters(
          salt: randomBytes(16),
          memoryKiB: 64,
          iterations: 1,
        ),
  );

  @override
  SyncContentKey unwrap({
    required WrappedContentKey wrapped,
    required List<int> secret,
    required String keyId,
  }) => _inner.unwrap(wrapped: wrapped, secret: secret, keyId: keyId);

  @override
  List<int> randomBytes(int length) =>
      List<int>.generate(length, (_) => _random.nextInt(256));
}

final class _MemoryStore implements SyncContentKeyStore {
  String? raw;

  @override
  Future<ContentKeyEnvelopeSet?> load() async =>
      raw == null ? null : ContentKeyEnvelopeSet.decode(raw!);

  @override
  Future<void> save(ContentKeyEnvelopeSet envelopes) async {
    raw = envelopes.encode();
  }

  @override
  Future<void> clear() async {
    raw = null;
  }
}

/// Records what the backend was handed, so publication can be asserted on the
/// bytes rather than on a call count.
final class _MemoryGateway implements ContentKeyEnvelopeGateway {
  String? published;
  int publishCount = 0;
  int deleteCount = 0;
  bool throwOnPublish = false;

  @override
  Future<void> publish(ContentKeyEnvelopeSet envelopes) async {
    if (throwOnPublish) {
      throw const ContentKeyGatewayException('offline');
    }
    publishCount += 1;
    published = envelopes.encode();
  }

  @override
  Future<ContentKeyEnvelopeSet?> fetch() async =>
      published == null ? null : ContentKeyEnvelopeSet.decode(published!);

  @override
  Future<void> delete() async {
    deleteCount += 1;
    published = null;
  }
}

final class _MemoryCache implements SecureContentKeyCache {
  SyncContentKey? _key;
  bool unavailable = false;
  int clearCount = 0;

  @override
  Future<SyncContentKey?> read(String keyId) async {
    if (unavailable) {
      throw StateError('secret store unavailable');
    }
    final SyncContentKey? cached = _key;
    // The real adapter rejects a mismatch; the fake must too, or the stale-key
    // test would pass against a cache that never checks.
    return cached != null && cached.keyId == keyId ? cached : null;
  }

  @override
  Future<void> write(SyncContentKey key) async {
    if (unavailable) {
      throw StateError('secret store unavailable');
    }
    _key = key;
  }

  @override
  Future<void> clear() async {
    clearCount += 1;
    _key = null;
  }

  void forcePut(SyncContentKey key) => _key = key;
}

final class _Harness {
  _Harness({int seed = 3})
    : store = _MemoryStore(),
      gateway = _MemoryGateway(),
      cache = _MemoryCache() {
    service = SyncContentKeyService(
      wrapper: _FastWrapper(seed),
      cipher: PointyCastleSyncContentCipher(),
      store: store,
      keyCache: cache,
      gateway: gateway,
    );
  }

  final _MemoryStore store;
  final _MemoryGateway gateway;
  final _MemoryCache cache;
  late final SyncContentKeyService service;
}

T _ok<T>(Result<T> result) => switch (result) {
  Success<T>(value: final T value) => value,
  Failed<T>(:final Failure failure) => throw StateError(
    'expected success, got ${failure.code}',
  ),
};

void main() {
  group('publishing the wrapped set enables a second device', () {
    testWithEvidence(
      _evidence('ENABLE-PUBLISHES', <String>['R-SYNC-007']),
      'enabling publishes the envelope set to the backend',
      () async {
        final _Harness harness = _Harness();
        await harness.service.enable(
          passphrase: _passphrase,
          accountHasSyncedBefore: false,
        );

        expect(harness.gateway.publishCount, 1);
        expect(harness.gateway.published, isNotNull);
      },
    );

    testWithEvidence(
      _evidence('PUBLISHED-SET-CARRIES-NO-SECRET', <String>['R-SEC-004']),
      'the published document contains neither the passphrase nor the recovery '
      'code',
      () async {
        final _Harness harness = _Harness();
        final ContentSealingEnabled enabled = _ok(
          await harness.service.enable(
            passphrase: _passphrase,
            accountHasSyncedBefore: false,
          ),
        );

        final String published = harness.gateway.published!;
        expect(published, isNot(contains(_passphrase)));
        expect(published, isNot(contains(enabled.recoveryCode.normalized)));
      },
    );

    testWithEvidence(
      _evidence('SECOND-DEVICE-ADOPTS-AND-UNLOCKS', <String>['R-SYNC-007']),
      'a second device adopts the published set and unlocks the SAME key with '
      'the recovery code',
      () async {
        final _Harness first = _Harness();
        final ContentSealingEnabled enabled = _ok(
          await first.service.enable(
            passphrase: _passphrase,
            accountHasSyncedBefore: false,
          ),
        );

        // A fresh device: its own empty local store and cache, but the same
        // backend document.
        final _MemoryStore secondStore = _MemoryStore();
        final _MemoryCache secondCache = _MemoryCache();
        final SyncContentKeyService second = SyncContentKeyService(
          wrapper: _FastWrapper(99),
          cipher: PointyCastleSyncContentCipher(),
          store: secondStore,
          keyCache: secondCache,
          gateway: first.gateway,
        );

        expect(await second.isEnabled, isFalse);
        expect(await second.adoptPublishedEnvelopes(), isTrue);
        expect(await second.isEnabled, isTrue);

        final SyncContentKey recovered = _ok(
          await second.unlockWithRecoveryCode(enabled.recoveryCode.formatted),
        );
        expect(
          recovered.copyBytes(),
          enabled.key.copyBytes(),
          reason:
              'Without this the recovery code only works on the device that '
              'enabled sealing, and the two-paths promise holds on one machine.',
        );
      },
    );

    testWithEvidence(
      _evidence('SECOND-DEVICE-PASSPHRASE', <String>['R-SYNC-007']),
      'a second device also unlocks with the passphrase after adopting',
      () async {
        final _Harness first = _Harness();
        final ContentSealingEnabled enabled = _ok(
          await first.service.enable(
            passphrase: _passphrase,
            accountHasSyncedBefore: false,
          ),
        );
        final SyncContentKeyService second = SyncContentKeyService(
          wrapper: _FastWrapper(77),
          cipher: PointyCastleSyncContentCipher(),
          store: _MemoryStore(),
          gateway: first.gateway,
        );
        await second.adoptPublishedEnvelopes();

        expect(
          _ok(await second.unlockWithPassphrase(_passphrase)).copyBytes(),
          enabled.key.copyBytes(),
        );
      },
    );

    testWithEvidence(
      _evidence('ADOPT-DOES-NOT-OVERWRITE-LOCAL', <String>['R-SYNC-007']),
      'adopting never replaces a local set, which may already be unlocked and '
      'in use',
      () async {
        final _Harness harness = _Harness();
        await harness.service.enable(
          passphrase: _passphrase,
          accountHasSyncedBefore: false,
        );
        final String localBefore = harness.store.raw!;
        // Someone else's set appears on the backend.
        harness.gateway.published = ContentKeyEnvelopeSet(
          keyId: 'kid-OTHER',
          wraps: <WrappedContentKey>[
            _FastWrapper(5).wrap(
              key: SyncContentKey(
                keyId: 'kid-OTHER',
                material: Uint8List(SyncContentKey.requiredLength),
              ),
              secret: <int>[1, 2, 3],
              path: ContentKeyUnwrapPath.passphrase,
            ),
          ],
        ).encode();

        expect(await harness.service.adoptPublishedEnvelopes(), isFalse);
        expect(
          harness.store.raw,
          localBefore,
          reason:
              'Swapping the key mid-session would orphan rows sealed moments '
              'earlier under the local key.',
        );
      },
    );

    testWithEvidence(
      _evidence('PUBLISH-FAILURE-DOES-NOT-FAIL-ENABLE', <String>['R-SYNC-007']),
      'a backend outage still leaves sealing usable on this device',
      () async {
        final _Harness harness = _Harness();
        harness.gateway.throwOnPublish = true;

        final ContentSealingEnabled enabled = _ok(
          await harness.service.enable(
            passphrase: _passphrase,
            accountHasSyncedBefore: false,
          ),
        );

        expect(await harness.service.isEnabled, isTrue);
        expect(
          _ok(
            await harness.service.unlockWithPassphrase(_passphrase),
          ).copyBytes(),
          enabled.key.copyBytes(),
          reason:
              'Enabling while offline must not mint a key the device cannot use.',
        );
      },
    );

    testWithEvidence(
      _evidence('ROTATE-AND-REISSUE-REPUBLISH', <String>['R-SYNC-007']),
      'rotating the passphrase and reissuing the code both republish, so another '
      'device is not left with a stale set',
      () async {
        final _Harness harness = _Harness();
        await harness.service.enable(
          passphrase: _passphrase,
          accountHasSyncedBefore: false,
        );
        final int afterEnable = harness.gateway.publishCount;

        await harness.service.rotatePassphrase(
          currentPassphrase: _passphrase,
          newPassphrase: 'an-entirely-different-passphrase',
        );
        expect(harness.gateway.publishCount, afterEnable + 1);

        await harness.service.reissueRecoveryCode(
          passphrase: 'an-entirely-different-passphrase',
        );
        expect(harness.gateway.publishCount, afterEnable + 2);
      },
    );

    testWithEvidence(
      _evidence('DISABLE-KEEPS-REMOTE-BY-DEFAULT', <String>['R-SYNC-007']),
      'disabling keeps the published set unless deletion is asked for explicitly',
      () async {
        final _Harness harness = _Harness();
        await harness.service.enable(
          passphrase: _passphrase,
          accountHasSyncedBefore: false,
        );

        await harness.service.disable();
        expect(
          harness.gateway.deleteCount,
          0,
          reason:
              'Deleting the set is irreversible: with it gone, nothing can ever '
              'open the rows the server still holds sealed.',
        );

        await harness.service.disable(forgetRemotely: true);
        expect(harness.gateway.deleteCount, 1);
      },
    );
  });

  group('the cached key survives a relaunch', () {
    testWithEvidence(
      _evidence('ENABLE-CACHES-KEY', <String>['R-SEC-004']),
      'enabling caches the key so the next launch does not prompt',
      () async {
        final _Harness harness = _Harness();
        final ContentSealingEnabled enabled = _ok(
          await harness.service.enable(
            passphrase: _passphrase,
            accountHasSyncedBefore: false,
          ),
        );

        final SyncContentKey? restored = await harness.service
            .restoreCachedKey();
        expect(restored, isNotNull);
        expect(restored!.copyBytes(), enabled.key.copyBytes());
      },
    );

    testWithEvidence(
      _evidence('UNLOCK-CACHES-KEY', <String>['R-SEC-004']),
      'a successful unlock warms the cache',
      () async {
        final _Harness harness = _Harness();
        await harness.service.enable(
          passphrase: _passphrase,
          accountHasSyncedBefore: false,
        );
        await harness.cache.clear();
        expect(await harness.service.restoreCachedKey(), isNull);

        await harness.service.unlockWithPassphrase(_passphrase);

        expect(await harness.service.restoreCachedKey(), isNotNull);
      },
    );

    testWithEvidence(
      _evidence('STALE-KEY-REJECTED', <String>['R-SEC-004']),
      'a cached key from a previous enable is rejected rather than returned',
      () async {
        final _Harness harness = _Harness();
        await harness.service.enable(
          passphrase: _passphrase,
          accountHasSyncedBefore: false,
        );
        // A leftover key from an earlier content key.
        harness.cache.forcePut(
          SyncContentKey(
            keyId: 'kid-FROM-A-PREVIOUS-ENABLE',
            material: Uint8List(SyncContentKey.requiredLength),
          ),
        );

        expect(
          await harness.service.restoreCachedKey(),
          isNull,
          reason:
              'Returning it would decrypt everything to garbage while '
              'authenticating nothing.',
        );
      },
    );

    testWithEvidence(
      _evidence('CACHE-OUTAGE-IS-NOT-UNSEALED', <String>['R-SEC-004']),
      'an unreachable secret store reads as "no cached key", never as "not '
      'sealed"',
      () async {
        final _Harness harness = _Harness();
        await harness.service.enable(
          passphrase: _passphrase,
          accountHasSyncedBefore: false,
        );
        harness.cache.unavailable = true;

        expect(await harness.service.restoreCachedKey(), isNull);
        expect(
          await harness.service.isEnabled,
          isTrue,
          reason:
              'A keyring outage must not look like an unsealed account, or the '
              'push path would downgrade to cleartext.',
        );
      },
    );

    testWithEvidence(
      _evidence('CACHE-OUTAGE-DOES-NOT-FAIL-ENABLE', <String>['R-SEC-004']),
      'enabling still succeeds when the secret store cannot be written',
      () async {
        final _Harness harness = _Harness();
        harness.cache.unavailable = true;

        final ContentSealingEnabled enabled = _ok(
          await harness.service.enable(
            passphrase: _passphrase,
            accountHasSyncedBefore: false,
          ),
        );
        expect(enabled.envelopes.hasEveryPath, isTrue);
      },
    );

    testWithEvidence(
      _evidence('FORGET-CACHED-KEY', <String>['R-SEC-004']),
      'forgetting the cached key sticks, so "Lock key" is not undone next launch',
      () async {
        final _Harness harness = _Harness();
        await harness.service.enable(
          passphrase: _passphrase,
          accountHasSyncedBefore: false,
        );

        await harness.service.forgetCachedKey();

        expect(await harness.service.restoreCachedKey(), isNull);
        expect(harness.cache.clearCount, greaterThan(0));
      },
    );

    testWithEvidence(
      _evidence('DISABLE-CLEARS-CACHE', <String>['R-SEC-004']),
      'disabling clears the cached key',
      () async {
        final _Harness harness = _Harness();
        await harness.service.enable(
          passphrase: _passphrase,
          accountHasSyncedBefore: false,
        );

        await harness.service.disable();

        expect(harness.cache.clearCount, greaterThan(0));
      },
    );
  });

  group('the prior-sync fact is recorded, not inferred', () {
    testWithEvidence(
      _evidence('RECORDS-SEALED-OVER-EXISTING', <String>['R-SYNC-007']),
      'enabling over an account that had synced records that fact durably',
      () async {
        final _Harness harness = _Harness();
        await harness.service.enable(
          passphrase: _passphrase,
          accountHasSyncedBefore: true,
        );

        expect(await harness.service.sealedOverExistingSync, isTrue);
        // And it survives the codec, so a relaunch still warns.
        expect(
          ContentKeyEnvelopeSet.decode(
            harness.store.raw!,
          ).sealedOverExistingSync,
          isTrue,
        );
      },
    );

    testWithEvidence(
      _evidence('FRESH-ACCOUNT-NO-WARNING', <String>['R-SYNC-007']),
      'an account sealed from its first push records no cleartext history',
      () async {
        final _Harness harness = _Harness();
        await harness.service.enable(
          passphrase: _passphrase,
          accountHasSyncedBefore: false,
        );

        expect(
          await harness.service.sealedOverExistingSync,
          isFalse,
          reason:
              'Warning an account with nothing to warn about trains the user to '
              'ignore the warning.',
        );
      },
    );

    testWithEvidence(
      _evidence('FACT-SURVIVES-ROTATION', <String>['R-SYNC-007']),
      'rotating the passphrase does not lose the recorded fact',
      () async {
        final _Harness harness = _Harness();
        await harness.service.enable(
          passphrase: _passphrase,
          accountHasSyncedBefore: true,
        );

        await harness.service.rotatePassphrase(
          currentPassphrase: _passphrase,
          newPassphrase: 'an-entirely-different-passphrase',
        );

        expect(await harness.service.sealedOverExistingSync, isTrue);
      },
    );

    testWithEvidence(
      _evidence('LEGACY-SET-ASSUMED-UNSEALED-HISTORY', <String>['R-SYNC-007']),
      'a set written before this field existed reads as having cleartext history',
      () {
        // Hand-built legacy document with no `sealed_over_existing_sync`.
        const String legacy =
            '{"version":1,"kid":"kid-1","wraps":[{"path":"passphrase",'
            '"alg":"A256GCM","kdf":{"salt":"AAAAAAAAAAAAAAAAAAAAAA","m":64,'
            '"t":1,"p":1},"iv":"AAAAAAAAAAAAAAAA","ct":"AAAAAAAA"}]}';

        expect(
          ContentKeyEnvelopeSet.decode(legacy).sealedOverExistingSync,
          isTrue,
          reason:
              'It cannot know, so it must take the direction that warns rather '
              'than the one that reassures.',
        );
      },
    );

    testWithEvidence(
      _evidence('MARK-RESEALED-CLEARS-FACT', <String>['R-SYNC-006']),
      'recording a completed re-seal clears the warning and republishes',
      () async {
        final _Harness harness = _Harness();
        await harness.service.enable(
          passphrase: _passphrase,
          accountHasSyncedBefore: true,
        );
        final int before = harness.gateway.publishCount;

        await harness.service.markReSealed();

        expect(await harness.service.sealedOverExistingSync, isFalse);
        expect(harness.gateway.publishCount, before + 1);
      },
    );

    testWithEvidence(
      _evidence('MARK-RESEALED-IDEMPOTENT', <String>['R-SYNC-006']),
      'marking an already-clean account re-seals nothing and republishes nothing',
      () async {
        final _Harness harness = _Harness();
        await harness.service.enable(
          passphrase: _passphrase,
          accountHasSyncedBefore: false,
        );
        final int before = harness.gateway.publishCount;

        await harness.service.markReSealed();

        expect(harness.gateway.publishCount, before);
      },
    );
  });
}
