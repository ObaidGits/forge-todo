/// Content key lifecycle tests: enable, unlock, rotate, reissue, disable
/// (R-SYNC-007, R-SEC-004).
///
/// The properties under test are the ones the whole trust model rests on:
///
///  * **Both paths recover the same key.** If they did not, a user with only the
///    recovery code would decrypt to garbage — silently, since a wrong key that
///    happened to authenticate is indistinguishable from a right one.
///  * **A wrong secret is refused, not approximated.** The GCM tag is the only
///    verifier, so there is nothing cheaper for an attacker to test against
///    offline than the full Argon2id derivation.
///  * **Rotating the passphrase does not disturb the content key.** That is the
///    entire reason the key is random rather than derived: a rotation must re-wrap
///    32 bytes, not re-encrypt the account's history.
///
/// Argon2id at production cost is intentionally slow, so these tests inject cheap
/// KDF parameters where the cost is irrelevant to what is being asserted, and
/// exercise the real defaults in one dedicated case.
///
/// **Validates: Requirements R-SYNC-007, R-SEC-004**
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/sync/application/sync_content_key_service.dart';
import 'package:forge/features/sync/domain/crypto/content_key_wrap.dart';
import 'package:forge/features/sync/domain/crypto/sync_content_cipher.dart';
import 'package:forge/features/sync/domain/crypto/sync_key_recovery.dart';
import 'package:forge/features/sync/infrastructure/pointycastle_content_key_wrapper.dart';
import 'package:forge/features/sync/infrastructure/pointycastle_sync_content_cipher.dart';

import '../../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix, List<String> requirements) =>
    EvidenceMetadata(
      evidenceId: EvidenceId('TEST-SYNC-CEK-$suffix'),
      releaseTag: ReleaseTag.v1,
      taskId: SpecTaskId('9.10'),
      requirements: <RequirementId>[
        for (final String requirement in requirements)
          RequirementId(requirement),
      ],
    );

const String _passphrase = 'a-sufficiently-long-passphrase';

/// Cheap Argon2id parameters. Only the cost differs from production; the code path
/// is identical, so nothing under test is bypassed.
ContentKeyKdfParameters _cheapKdf(List<int> salt) =>
    ContentKeyKdfParameters(salt: salt, memoryKiB: 64, iterations: 1);

/// A wrapper that substitutes cheap KDF parameters unless the caller supplies its
/// own, keeping the suite fast without weakening what is asserted.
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
    kdf: kdf ?? _cheapKdf(randomBytes(16)),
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

/// In-memory [SyncContentKeyStore] that round-trips through the real codec, so a
/// serialization bug still surfaces here.
final class _MemoryStore implements SyncContentKeyStore {
  String? _raw;

  @override
  Future<ContentKeyEnvelopeSet?> load() async =>
      _raw == null ? null : ContentKeyEnvelopeSet.decode(_raw!);

  @override
  Future<void> save(ContentKeyEnvelopeSet envelopes) async {
    _raw = envelopes.encode();
  }

  @override
  Future<void> clear() async {
    _raw = null;
  }
}

SyncContentKeyService _service({SyncContentKeyStore? store}) =>
    SyncContentKeyService(
      wrapper: _FastWrapper(),
      store: store ?? _MemoryStore(),
      cipher: PointyCastleSyncContentCipher(),
    );

T _unwrapSuccess<T>(Result<T> result) => switch (result) {
  Success<T>(value: final T value) => value,
  Failed<T>(:final Failure failure) => throw StateError(
    'Expected success, got ${failure.code}',
  ),
};

Failure _unwrapFailure<T>(Result<T> result) => switch (result) {
  Failed<T>(:final Failure failure) => failure,
  Success<T>() => throw StateError('Expected failure, got success'),
};

void main() {
  group('enable', () {
    testWithEvidence(
      _evidence('ENABLE-ISSUES-BOTH-PATHS', <String>['R-SYNC-007']),
      'enabling issues both unwrap paths, so the account has no single point of '
      'failure',
      () async {
        final ContentSealingEnabled enabled = _unwrapSuccess(
          await _service().enable(
            passphrase: _passphrase,
            accountHasSyncedBefore: false,
          ),
        );

        expect(enabled.envelopes.hasEveryPath, isTrue);
        expect(
          enabled.envelopes.wrapFor(ContentKeyUnwrapPath.passphrase),
          isNotNull,
        );
        expect(
          enabled.envelopes.wrapFor(ContentKeyUnwrapPath.recoveryCode),
          isNotNull,
        );
      },
    );

    testWithEvidence(
      _evidence('ENABLE-KEY-IS-RANDOM', <String>['R-SYNC-007']),
      'two accounts get different content keys and different key ids',
      () async {
        final ContentSealingEnabled first = _unwrapSuccess(
          await SyncContentKeyService(
            wrapper: _FastWrapper(11),
            store: _MemoryStore(),
            cipher: PointyCastleSyncContentCipher(),
          ).enable(passphrase: _passphrase, accountHasSyncedBefore: false),
        );
        final ContentSealingEnabled second = _unwrapSuccess(
          await SyncContentKeyService(
            wrapper: _FastWrapper(22),
            store: _MemoryStore(),
            cipher: PointyCastleSyncContentCipher(),
          ).enable(passphrase: _passphrase, accountHasSyncedBefore: false),
        );

        expect(first.key.keyId, isNot(second.key.keyId));
        expect(first.key.copyBytes(), isNot(second.key.copyBytes()));
      },
    );

    testWithEvidence(
      _evidence('ENABLE-SEPARATE-SALTS', <String>['R-SYNC-007']),
      'the two wraps use different salts, so one Argon2id grind cannot be '
      'amortised across both',
      () async {
        final ContentSealingEnabled enabled = _unwrapSuccess(
          await _service().enable(
            passphrase: _passphrase,
            accountHasSyncedBefore: false,
          ),
        );

        final WrappedContentKey pass = enabled.envelopes.wrapFor(
          ContentKeyUnwrapPath.passphrase,
        )!;
        final WrappedContentKey recovery = enabled.envelopes.wrapFor(
          ContentKeyUnwrapPath.recoveryCode,
        )!;

        expect(pass.kdf.salt, isNot(recovery.kdf.salt));
        expect(pass.nonce, isNot(recovery.nonce));
      },
    );

    testWithEvidence(
      _evidence('ENABLE-REJECTS-SHORT-PASSPHRASE', <String>['R-SYNC-007']),
      'a passphrase below the floor is rejected',
      () async {
        final Failure failure = _unwrapFailure(
          await _service().enable(
            passphrase: 'short',
            accountHasSyncedBefore: false,
          ),
        );
        expect(failure.code, SyncContentKeyFailures.weakPassphrase);
      },
    );

    testWithEvidence(
      _evidence('ENABLE-TWICE-REFUSED', <String>['R-SYNC-007']),
      'enabling twice is refused, so an existing key cannot be silently orphaned',
      () async {
        final SyncContentKeyService service = _service();
        await service.enable(
          passphrase: _passphrase,
          accountHasSyncedBefore: false,
        );

        final Failure failure = _unwrapFailure(
          await service.enable(
            passphrase: _passphrase,
            accountHasSyncedBefore: false,
          ),
        );
        expect(failure.code, SyncContentKeyFailures.alreadyEnabled);
      },
    );

    testWithEvidence(
      _evidence('ENABLE-RECOVERY-CODE-NOT-PERSISTED', <String>['R-SEC-004']),
      'the recovery code is never stored, only returned once',
      () async {
        final _MemoryStore store = _MemoryStore();
        final ContentSealingEnabled enabled = _unwrapSuccess(
          await _service(
            store: store,
          ).enable(passphrase: _passphrase, accountHasSyncedBefore: false),
        );

        final String persisted = (await store.load())!.encode();
        expect(
          persisted,
          isNot(contains(enabled.recoveryCode.normalized)),
          reason:
              'A code stored beside the wrapped blobs is not an independent '
              'second recovery path.',
        );
        expect(persisted, isNot(contains(_passphrase)));
      },
    );
  });

  group('both paths recover the same key', () {
    testWithEvidence(
      _evidence('UNLOCK-PASSPHRASE', <String>['R-SYNC-007']),
      'the passphrase recovers the original key material',
      () async {
        final SyncContentKeyService service = _service();
        final ContentSealingEnabled enabled = _unwrapSuccess(
          await service.enable(
            passphrase: _passphrase,
            accountHasSyncedBefore: false,
          ),
        );

        final SyncContentKey recovered = _unwrapSuccess(
          await service.unlockWithPassphrase(_passphrase),
        );

        expect(recovered.keyId, enabled.key.keyId);
        expect(recovered.copyBytes(), enabled.key.copyBytes());
      },
    );

    testWithEvidence(
      _evidence('UNLOCK-RECOVERY-CODE-SAME-KEY', <String>['R-SYNC-007']),
      'the recovery code recovers the SAME key as the passphrase',
      () async {
        final SyncContentKeyService service = _service();
        final ContentSealingEnabled enabled = _unwrapSuccess(
          await service.enable(
            passphrase: _passphrase,
            accountHasSyncedBefore: false,
          ),
        );

        final SyncContentKey viaCode = _unwrapSuccess(
          await service.unlockWithRecoveryCode(enabled.recoveryCode.formatted),
        );

        expect(
          viaCode.copyBytes(),
          enabled.key.copyBytes(),
          reason:
              'If the paths yielded different keys, a user holding only the code '
              'would decrypt to garbage with no signal that anything was wrong.',
        );
      },
    );

    testWithEvidence(
      _evidence('UNLOCK-CODE-TOLERATES-TRANSCRIPTION', <String>['R-SYNC-007']),
      'a code typed with lower case and spaces still unlocks',
      () async {
        final SyncContentKeyService service = _service();
        final ContentSealingEnabled enabled = _unwrapSuccess(
          await service.enable(
            passphrase: _passphrase,
            accountHasSyncedBefore: false,
          ),
        );

        final SyncContentKey recovered = _unwrapSuccess(
          await service.unlockWithRecoveryCode(
            enabled.recoveryCode.formatted.toLowerCase().replaceAll('-', ' '),
          ),
        );
        expect(recovered.copyBytes(), enabled.key.copyBytes());
      },
    );
  });

  group('wrong secrets are refused', () {
    testWithEvidence(
      _evidence('WRONG-PASSPHRASE', <String>['R-SYNC-007']),
      'a wrong passphrase fails without revealing anything',
      () async {
        final SyncContentKeyService service = _service();
        await service.enable(
          passphrase: _passphrase,
          accountHasSyncedBefore: false,
        );

        final Failure failure = _unwrapFailure(
          await service.unlockWithPassphrase('$_passphrase-but-wrong'),
        );
        expect(failure.code, SyncContentKeyFailures.wrongSecret);
        expect(failure.retryable, isFalse);
      },
    );

    testWithEvidence(
      _evidence('MISTYPED-CODE-CHEAP-REJECT', <String>['R-SYNC-007']),
      'a mistyped code is rejected by the checksum, before the slow KDF runs',
      () async {
        final SyncContentKeyService service = _service();
        final ContentSealingEnabled enabled = _unwrapSuccess(
          await service.enable(
            passphrase: _passphrase,
            accountHasSyncedBefore: false,
          ),
        );
        final String mistyped = enabled.recoveryCode.normalized.replaceRange(
          0,
          1,
          enabled.recoveryCode.normalized.startsWith('A') ? 'B' : 'A',
        );

        final Failure failure = _unwrapFailure(
          await service.unlockWithRecoveryCode(mistyped),
        );
        expect(
          failure.code,
          SyncContentKeyFailures.malformedRecoveryCode,
          reason:
              'A checksum rejection must be distinguishable from a wrong-secret '
              'rejection, so the UI can say "check the code" without grinding '
              'Argon2id first.',
        );
      },
    );

    testWithEvidence(
      _evidence('UNLOCK-BEFORE-ENABLE', <String>['R-SYNC-007']),
      'unlocking before sealing is enabled reports not-enabled',
      () async {
        final Failure failure = _unwrapFailure(
          await _service().unlockWithPassphrase(_passphrase),
        );
        expect(failure.code, SyncContentKeyFailures.notEnabled);
      },
    );

    testWithEvidence(
      _evidence('WRAP-PATH-BOUND', <String>['R-SYNC-007']),
      'a wrap issued for one path cannot be presented as the other',
      () async {
        final SyncContentKeyService service = _service();
        final ContentSealingEnabled enabled = _unwrapSuccess(
          await service.enable(
            passphrase: _passphrase,
            accountHasSyncedBefore: false,
          ),
        );
        final WrappedContentKey recovery = enabled.envelopes.wrapFor(
          ContentKeyUnwrapPath.recoveryCode,
        )!;

        // Relabel the recovery wrap as the passphrase wrap, keeping its bytes.
        final WrappedContentKey relabelled = WrappedContentKey(
          path: ContentKeyUnwrapPath.passphrase,
          kdf: recovery.kdf,
          nonce: recovery.nonce,
          ciphertext: recovery.ciphertext,
        );

        expect(
          () => _FastWrapper().unwrap(
            wrapped: relabelled,
            secret: utf8.encode(enabled.recoveryCode.normalized),
            keyId: enabled.key.keyId,
          ),
          throwsA(isA<ContentKeyWrapException>()),
          reason:
              'The path is bound as associated data, so the two blobs are not '
              'interchangeable ciphertexts.',
        );
      },
    );
  });

  group('rotation and reissue', () {
    testWithEvidence(
      _evidence('ROTATE-KEEPS-KEY', <String>['R-SYNC-007']),
      'rotating the passphrase keeps the same content key, so nothing needs '
      're-encrypting',
      () async {
        final SyncContentKeyService service = _service();
        final ContentSealingEnabled enabled = _unwrapSuccess(
          await service.enable(
            passphrase: _passphrase,
            accountHasSyncedBefore: false,
          ),
        );

        _unwrapSuccess(
          await service.rotatePassphrase(
            currentPassphrase: _passphrase,
            newPassphrase: 'an-entirely-different-passphrase',
          ),
        );

        final SyncContentKey afterRotation = _unwrapSuccess(
          await service.unlockWithPassphrase(
            'an-entirely-different-passphrase',
          ),
        );
        expect(afterRotation.copyBytes(), enabled.key.copyBytes());
        expect(afterRotation.keyId, enabled.key.keyId);
      },
    );

    testWithEvidence(
      _evidence('ROTATE-INVALIDATES-OLD', <String>['R-SYNC-007']),
      'the old passphrase stops working after rotation',
      () async {
        final SyncContentKeyService service = _service();
        await service.enable(
          passphrase: _passphrase,
          accountHasSyncedBefore: false,
        );
        await service.rotatePassphrase(
          currentPassphrase: _passphrase,
          newPassphrase: 'an-entirely-different-passphrase',
        );

        final Failure failure = _unwrapFailure(
          await service.unlockWithPassphrase(_passphrase),
        );
        expect(failure.code, SyncContentKeyFailures.wrongSecret);
      },
    );

    testWithEvidence(
      _evidence('ROTATE-KEEPS-RECOVERY-PATH', <String>['R-SYNC-007']),
      'rotation preserves the recovery code, which still opens the same key',
      () async {
        final SyncContentKeyService service = _service();
        final ContentSealingEnabled enabled = _unwrapSuccess(
          await service.enable(
            passphrase: _passphrase,
            accountHasSyncedBefore: false,
          ),
        );
        await service.rotatePassphrase(
          currentPassphrase: _passphrase,
          newPassphrase: 'an-entirely-different-passphrase',
        );

        final SyncContentKey viaCode = _unwrapSuccess(
          await service.unlockWithRecoveryCode(enabled.recoveryCode.formatted),
        );
        expect(viaCode.copyBytes(), enabled.key.copyBytes());
      },
    );

    testWithEvidence(
      _evidence('ROTATE-WRONG-CURRENT', <String>['R-SYNC-007']),
      'rotation with the wrong current passphrase is refused',
      () async {
        final SyncContentKeyService service = _service();
        await service.enable(
          passphrase: _passphrase,
          accountHasSyncedBefore: false,
        );

        final Failure failure = _unwrapFailure(
          await service.rotatePassphrase(
            currentPassphrase: 'not-the-passphrase',
            newPassphrase: 'an-entirely-different-passphrase',
          ),
        );
        expect(failure.code, SyncContentKeyFailures.wrongSecret);
      },
    );

    testWithEvidence(
      _evidence('REISSUE-INVALIDATES-OLD-CODE', <String>['R-SYNC-007']),
      'reissuing a recovery code invalidates the previous one and keeps the key',
      () async {
        final SyncContentKeyService service = _service();
        final ContentSealingEnabled enabled = _unwrapSuccess(
          await service.enable(
            passphrase: _passphrase,
            accountHasSyncedBefore: false,
          ),
        );

        final SyncRecoveryCode reissued = _unwrapSuccess(
          await service.reissueRecoveryCode(passphrase: _passphrase),
        );

        expect(reissued, isNot(enabled.recoveryCode));
        expect(
          _unwrapSuccess(
            await service.unlockWithRecoveryCode(reissued.formatted),
          ).copyBytes(),
          enabled.key.copyBytes(),
        );
        expect(
          _unwrapFailure(
            await service.unlockWithRecoveryCode(
              enabled.recoveryCode.formatted,
            ),
          ).code,
          SyncContentKeyFailures.wrongSecret,
        );
      },
    );
  });

  group('disable', () {
    testWithEvidence(
      _evidence('DISABLE-FORGETS-KEY', <String>['R-SYNC-007']),
      'disabling forgets the key and reports not-enabled afterwards',
      () async {
        final SyncContentKeyService service = _service();
        await service.enable(
          passphrase: _passphrase,
          accountHasSyncedBefore: false,
        );
        expect(await service.isEnabled, isTrue);

        await service.disable();

        expect(await service.isEnabled, isFalse);
        expect(
          _unwrapFailure(await service.unlockWithPassphrase(_passphrase)).code,
          SyncContentKeyFailures.notEnabled,
        );
      },
    );
  });

  group('envelope set codec', () {
    testWithEvidence(
      _evidence('CODEC-ROUNDTRIP', <String>['R-SYNC-007']),
      'the envelope set survives encode/decode exactly',
      () async {
        final ContentSealingEnabled enabled = _unwrapSuccess(
          await _service().enable(
            passphrase: _passphrase,
            accountHasSyncedBefore: false,
          ),
        );

        final ContentKeyEnvelopeSet decoded = ContentKeyEnvelopeSet.decode(
          enabled.envelopes.encode(),
        );

        expect(decoded.keyId, enabled.envelopes.keyId);
        expect(decoded.wraps, hasLength(enabled.envelopes.wraps.length));
        for (final ContentKeyUnwrapPath path in ContentKeyUnwrapPath.values) {
          expect(
            decoded.wrapFor(path)!.kdf,
            enabled.envelopes.wrapFor(path)!.kdf,
          );
          expect(
            decoded.wrapFor(path)!.ciphertext,
            enabled.envelopes.wrapFor(path)!.ciphertext,
          );
        }
      },
    );

    testWithEvidence(
      _evidence('CODEC-NEWER-VERSION-REFUSED', <String>['R-SYNC-007']),
      'a newer envelope set version is refused rather than guessed at',
      () {
        expect(
          () => ContentKeyEnvelopeSet.decode(
            jsonEncode(<String, Object?>{
              'version': ContentKeyEnvelopeSet.currentVersion + 1,
              'kid': 'kid-1',
              'wraps': <Object?>[],
            }),
          ),
          throwsA(isA<ContentKeyWrapException>()),
        );
      },
    );

    testWithEvidence(
      _evidence('CODEC-DUPLICATE-PATH-REFUSED', <String>['R-SYNC-007']),
      'two wraps for the same path are refused as ambiguous',
      () async {
        final ContentSealingEnabled enabled = _unwrapSuccess(
          await _service().enable(
            passphrase: _passphrase,
            accountHasSyncedBefore: false,
          ),
        );
        final WrappedContentKey pass = enabled.envelopes.wrapFor(
          ContentKeyUnwrapPath.passphrase,
        )!;

        expect(
          () => ContentKeyEnvelopeSet(
            keyId: enabled.key.keyId,
            wraps: <WrappedContentKey>[pass, pass],
          ),
          throwsA(isA<ContentKeyWrapException>()),
        );
      },
    );

    testWithEvidence(
      _evidence('CODEC-EMPTY-REFUSED', <String>['R-SYNC-007']),
      'an envelope set with no unwrap path is refused',
      () {
        expect(
          () => ContentKeyEnvelopeSet(
            keyId: 'kid-1',
            wraps: const <WrappedContentKey>[],
          ),
          throwsA(isA<ContentKeyWrapException>()),
        );
      },
    );
  });

  group('production KDF cost', () {
    testWithEvidence(
      _evidence('PRODUCTION-DEFAULTS', <String>['R-SYNC-007']),
      'the real Argon2id defaults wrap and unwrap correctly at 64 MiB cost',
      () {
        final PointyCastleContentKeyWrapper wrapper =
            PointyCastleContentKeyWrapper(random: Random(5));
        final SyncContentKey key = SyncContentKey(
          keyId: 'kid-prod',
          material: Uint8List.fromList(
            wrapper.randomBytes(SyncContentKey.requiredLength),
          ),
        );

        // No kdf override: this exercises the shipped cost parameters.
        final WrappedContentKey wrapped = wrapper.wrap(
          key: key,
          secret: utf8.encode(_passphrase),
          path: ContentKeyUnwrapPath.passphrase,
        );

        expect(
          wrapped.kdf.memoryKiB,
          ContentKeyKdfParameters.defaultMemoryKiB,
          reason:
              'Must match the FBC1 backup cost so neither passphrase-protected '
              'artifact is the weaker one.',
        );
        expect(
          wrapper
              .unwrap(
                wrapped: wrapped,
                secret: utf8.encode(_passphrase),
                keyId: 'kid-prod',
              )
              .copyBytes(),
          key.copyBytes(),
        );
      },
    );

    testWithEvidence(
      _evidence('KDF-PARAMS-STORED', <String>['R-SYNC-007']),
      'a wrap carries its own KDF parameters, so raising the defaults later '
      'cannot orphan it',
      () async {
        final ContentSealingEnabled enabled = _unwrapSuccess(
          await _service().enable(
            passphrase: _passphrase,
            accountHasSyncedBefore: false,
          ),
        );
        final WrappedContentKey wrapped = enabled.envelopes.wrapFor(
          ContentKeyUnwrapPath.passphrase,
        )!;

        expect(wrapped.kdf.memoryKiB, 64);
        expect(wrapped.kdf.iterations, 1);
        expect(
          wrapped.kdf.salt.length,
          greaterThanOrEqualTo(ContentKeyKdfParameters.minimumSaltLength),
        );
      },
    );

    testWithEvidence(
      _evidence('KDF-REJECTS-SHORT-SALT', <String>['R-SYNC-007']),
      'a salt below the minimum is rejected',
      () {
        expect(
          () => ContentKeyKdfParameters(salt: <int>[1, 2, 3]),
          throwsA(isA<ContentKeyWrapException>()),
        );
      },
    );
  });
}
