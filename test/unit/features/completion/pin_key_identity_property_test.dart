/// Wave 13 completion property suite — PIN key-identity (re-wrap never mints).
///
/// Exercises the production [KeyVaultMachine] (R-SEC-006, R-SEC-001) with the
/// deterministic in-memory port fakes (no plugins). Task 14.11 adds/replaces
/// PIN protection by **re-wrapping the existing profile key** — it must never
/// mint a replacement key over existing ciphertext. Properties, proven across
/// randomized sequences of PIN changes:
///
/// * **Key identity is immutable.** Across any number of PIN changes the random
///   key source is invoked exactly once (at creation) — `generateCalls` never
///   grows — and the key id, generation, vault/database id, and key fingerprint
///   the database is bound to never change.
/// * **The key bytes are preserved.** Unlocking with the new PIN releases the
///   *same* key bytes as the original key; the database is never rekeyed.
/// * **Only the envelope changes.** Each re-wrap produces a fresh wrapped-key
///   envelope, and the previous PIN no longer unlocks.
///
/// **Validates: Requirements NFR-REL-003, R-GEN-005**
library;

import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/security/key_vault_machine.dart';
import 'package:forge/core/security/key_vault_ports.dart';

import '../../../helpers/evidence.dart';
import '../../../helpers/fake_key_vault_ports.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-COMPLETION-PIN-IDENTITY-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('14.16'),
  requirements: <RequirementId>[
    RequirementId('NFR-REL-003'),
    RequirementId('R-GEN-005'),
  ],
);

final class _Vault {
  _Vault(this.machine, this.random);
  final KeyVaultMachine machine;
  final FakeRandomKeyPort random;
}

_Vault _freshPinVault(String initialPin) {
  final FakeRandomKeyPort random = FakeRandomKeyPort();
  final KeyVaultMachine machine = KeyVaultMachine(
    storage: InMemoryVaultStorage(),
    environment: const VaultEnvironment(
      secureStoreAvailable: false,
      passphraseFallbackConfigured: true,
    ),
    random: random,
    identifiers: FakeVaultIdentifierPort(),
    authenticator: FakeMetadataAuthenticator(),
    passphraseWrapping: FakePassphraseWrapping(),
    biometrics: FakeBiometricWrapping(),
    deviceSecureStore: FakeDeviceSecureStore(),
  );
  final VaultActionResult created = machine.dispatch(
    CreateVault(
      databaseId: 'db-1',
      protection: VaultProtection.pinFallback,
      passphrase: initialPin,
    ),
  );
  expect(created, isA<VaultKeyReleased>());
  return _Vault(machine, random);
}

SecureMaterial _material(VaultState state) => switch (state) {
  VaultAvailable(:final material) => material,
  VaultLocked(:final material) => material,
  _ => throw StateError('unexpected state $state'),
};

bool _bytesEqual(Uint8List a, Uint8List b) {
  if (a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i += 1) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}

String _pin(Random rng) =>
    'pin-${rng.nextInt(1 << 30)}-${rng.nextInt(1 << 30)}';

void main() {
  group('KeyVault PIN re-wrap key-identity properties', () {
    testWithEvidence(
      _evidence('REWRAP-NEVER-MINTS'),
      'across random PIN-change sequences the key is never re-minted and its '
      'identity and bytes are preserved while only the envelope changes',
      () {
        for (int seed = 0; seed < 300; seed += 1) {
          final Random rng = Random(seed);

          String currentPin = _pin(rng);
          final _Vault vault = _freshPinVault(currentPin);
          final KeyVaultMachine machine = vault.machine;

          // Exactly one mint at creation.
          expect(
            vault.random.generateCalls,
            1,
            reason: 'seed=$seed creation minted more than one key',
          );

          final VaultAvailable initial = machine.state as VaultAvailable;
          final SecureMaterial originalMaterial = initial.material;
          final Uint8List originalKeyBytes = initial.key.copyBytes();
          String previousWrapped = originalMaterial.wrappedKey;

          final int rounds = 1 + rng.nextInt(5);
          for (int round = 0; round < rounds; round += 1) {
            final String newPin = _pin(rng);

            final VaultActionResult changed = machine.dispatch(
              ChangePassphrase(newPin),
            );
            expect(
              changed,
              isA<VaultStateChanged>(),
              reason: 'seed=$seed round=$round change rejected',
            );

            // Never mints a replacement key.
            expect(
              vault.random.generateCalls,
              1,
              reason: 'seed=$seed round=$round re-minted the key',
            );

            final SecureMaterial m = _material(machine.state);

            // Bound database identity is unchanged (no rekey).
            expect(m.keyId, originalMaterial.keyId, reason: 'seed=$seed keyId');
            expect(
              m.generation,
              originalMaterial.generation,
              reason: 'seed=$seed generation',
            );
            expect(m.vaultId, originalMaterial.vaultId, reason: 'seed=$seed');
            expect(
              m.databaseId,
              originalMaterial.databaseId,
              reason: 'seed=$seed databaseId',
            );
            expect(
              m.bindings.keyFingerprint,
              originalMaterial.bindings.keyFingerprint,
              reason: 'seed=$seed fingerprint changed (key identity changed)',
            );
            expect(
              m.bindings.sentinelTag,
              originalMaterial.bindings.sentinelTag,
              reason: 'seed=$seed sentinel changed',
            );

            // Only the wrapped envelope changed.
            expect(
              m.wrappedKey,
              isNot(previousWrapped),
              reason: 'seed=$seed round=$round envelope did not change',
            );
            previousWrapped = m.wrappedKey;

            // Lock, then the OLD PIN no longer unlocks; the NEW PIN releases
            // the SAME key bytes.
            expect(
              machine.dispatch(const LockVault()),
              isA<VaultStateChanged>(),
            );

            final VaultActionResult wrong = machine.dispatch(
              UnlockWithPassphrase(currentPin),
            );
            expect(
              wrong,
              isA<VaultStateChanged>(),
              reason: 'seed=$seed old PIN still unlocked after re-wrap',
            );
            expect(
              machine.state,
              isNot(isA<VaultAvailable>()),
              reason: 'seed=$seed old PIN released the key',
            );

            final VaultActionResult released = machine.dispatch(
              UnlockWithPassphrase(newPin),
            );
            expect(
              released,
              isA<VaultKeyReleased>(),
              reason: 'seed=$seed new PIN failed to unlock',
            );
            final SecureKey unlocked = (released as VaultKeyReleased).key;
            expect(
              _bytesEqual(unlocked.copyBytes(), originalKeyBytes),
              isTrue,
              reason: 'seed=$seed round=$round unlocked a different key',
            );

            currentPin = newPin;
          }
        }
      },
    );
  });
}
