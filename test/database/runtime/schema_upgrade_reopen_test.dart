import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/active_generation_pointer.dart';
import 'package:forge/app/infrastructure/database/database_runtime.dart';
import 'package:forge/app/infrastructure/database/encrypted/sqlite3mc_encrypted_store.dart';
import 'package:forge/app/infrastructure/database/encrypted_store.dart';
import 'package:forge/app/infrastructure/database/recovery_mode.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/database/runtime.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/security/key_vault.dart';

import '../../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-DB-SCHEMA-REOPEN-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('12.6'),
  requirements: <RequirementId>[
    RequirementId('NFR-MAIN-004'),
    RequirementId('NFR-REL-002'),
    RequirementId('R-SEC-001'),
  ],
);

/// A fixed-bytes key lease.
final class _RawKeyLease implements KeyLease {
  _RawKeyLease(this._bytes);

  final Uint8List _bytes;
  bool _disposed = false;

  @override
  bool get isDisposed => _disposed;

  @override
  Uint8List copyBytes() => Uint8List.fromList(_bytes);

  @override
  Future<void> dispose() async => _disposed = true;
}

/// Closes the gap that let a permanent startup lockout ship (`R-SEC-001`,
/// `NFR-MAIN-004`).
///
/// `public_upgrade_matrix_test.dart` proves the additive migration itself works,
/// but it opens `ForgeSchemaDatabase` directly — bypassing the active-generation
/// pointer and the startup verification that wrap it in production. That gap hid a
/// real defect:
///
///   * the pointer records the schema version the generation was **created** at,
///     and is written only for a fresh store;
///   * an additive upgrade advances the store's `user_version` but not the pointer;
///   * the verification compared `user_version` against the **pointer's** version.
///
/// So the first launch after a schema bump upgraded the store and the second
/// launch refused it as a downgrade — Recovery Mode with detail `schema`, on every
/// launch after that, with no way out. These tests run the real runtime, the real
/// pointer, and the real encrypted store across a version bump.
void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('forge-schema-reopen-');
  });

  tearDown(() {
    if (dir.existsSync()) {
      dir.deleteSync(recursive: true);
    }
  });

  DatabaseRuntimePaths paths() => DatabaseRuntimePaths(baseDirectory: dir.path);

  /// The opener from the most recent [buildFor], so a test can reach the drift
  /// handle and force the lazy migration.
  late Sqlite3mcEncryptedStoreOpener lastOpener;

  /// A runtime factory standing in for a build that supports [schemaVersion].
  ForgeDatabaseRuntimeFactory buildFor(int schemaVersion) {
    lastOpener = Sqlite3mcEncryptedStoreOpener(
      repositoryFactories: <Type, RepositoryFactory>{},
    );
    return ForgeDatabaseRuntimeFactory(
      paths: paths(),
      keyVault: FakeKeyVault.available(
        List<int>.generate(32, (int i) => (i * 7 + 1) & 0xff),
        encryptedStoreExists: File(
          '${dir.path}/generation-0001/forge.sqlite',
        ).existsSync(),
      ),
      opener: lastOpener,
      clock: FakeClock(initialUtc: DateTime.utc(2026, 8, 4, 12)),
      monotonicClock: FakeMonotonicClock(bootId: 'boot-1'),
      idGenerator: FakeIdGenerator.sequential(start: 1),
      initialGeneration: DatabaseGeneration(
        id: GenerationId('generation-0001'),
        schemaVersion: schemaVersion,
      ),
      schemaVersionCeiling: schemaVersion,
      processId: 4242,
    );
  }

  Future<int?> pointerSchemaVersion() async {
    final ActiveGenerationRecord? record = await ActiveGenerationPointer(
      pointerFile: paths().pointerFile,
    ).read();
    return record?.generation.schemaVersion;
  }

  Future<int> storeUserVersion() async {
    // Read through the real opener so the value comes from the encrypted store.
    final EncryptedStore store =
        await Sqlite3mcEncryptedStoreOpener(
          repositoryFactories: <Type, RepositoryFactory>{},
        ).open(
          EncryptedStoreRequest(
            generationDirectory: '${dir.path}/generation-0001',
            schemaVersion: 1 << 20,
            keyLease: _RawKeyLease(
              Uint8List.fromList(
                List<int>.generate(32, (int i) => (i * 7 + 1) & 0xff),
              ),
            ),
            expectFreshStore: false,
          ),
        );
    final int version =
        (await (store as Sqlite3mcEncryptedStore).database
                    .customSelect('PRAGMA user_version')
                    .getSingle())
                .data
                .values
                .first
            as int;
    await store.dispose();
    return version;
  }

  /// Opens and forces drift to run its migration.
  ///
  /// Drift migrates lazily on the first query, exactly as production does on the
  /// first read after launch. A plain select is used rather than a unit-of-work
  /// transaction because the latter needs an active profile bound, which is a
  /// bootstrap concern this test is not exercising.
  Future<ForgeDatabaseRuntime> openAndSettle(int schemaVersion) async {
    final ForgeDatabaseRuntime runtime = await buildFor(schemaVersion).open();
    if (runtime.state == DatabaseRuntimeState.ready) {
      await lastOpener.lastOpened!.database.customSelect('SELECT 1').get();
    }
    return runtime;
  }

  testWithEvidence(
    _evidence('001'),
    'a store created before a schema bump reopens on the SECOND launch too',
    () async {
      // Launch 1 on the old build: creates the store and pointer at v15.
      final ForgeDatabaseRuntime first = await openAndSettle(15);
      expect(first.state, DatabaseRuntimeState.ready);
      await first.dispose();
      expect(await pointerSchemaVersion(), 15);

      // Launch 2 on the new build: opens and migrates the store to v19.
      final ForgeDatabaseRuntime second = await openAndSettle(19);
      expect(
        second.state,
        DatabaseRuntimeState.ready,
        reason: 'the first launch after a schema bump must open',
      );
      await second.dispose();
      expect(await storeUserVersion(), 19);

      // Launch 3 used to fail when the pointer retained the creation version
      // after the store itself had advanced.
      final ForgeDatabaseRuntime third = await openAndSettle(19);
      expect(
        third.state,
        DatabaseRuntimeState.ready,
        reason:
            'the SECOND launch after a schema bump must open; a failure here is '
            'the permanent Recovery-Mode lockout',
      );
      expect(third.recovery, isNull);
      await third.dispose();
    },
  );

  testWithEvidence(
    _evidence('002'),
    'the pointer is advanced to the version the build migrated the store to',
    () async {
      final ForgeDatabaseRuntime first = await openAndSettle(15);
      await first.dispose();
      expect(await pointerSchemaVersion(), 15);

      final ForgeDatabaseRuntime second = await openAndSettle(19);
      expect(second.activeGeneration.schemaVersion, 19);
      await second.dispose();

      // Otherwise every later reader of activeGeneration.schemaVersion —
      // diagnostics, backup metadata, the migration journal — is told a version
      // the store has left behind.
      expect(await pointerSchemaVersion(), 19);
    },
  );

  testWithEvidence(
    _evidence('003'),
    'the generation id survives the pointer advance',
    () async {
      final ForgeDatabaseRuntime first = await openAndSettle(15);
      final String id = first.activeGeneration.id.value;
      await first.dispose();

      final ForgeDatabaseRuntime second = await openAndSettle(19);
      // Advancing the recorded schema version must not mint a new generation:
      // the store, its directory, and its identity are unchanged.
      expect(second.activeGeneration.id.value, id);
      await second.dispose();

      final ActiveGenerationRecord? record = await ActiveGenerationPointer(
        pointerFile: paths().pointerFile,
      ).read();
      expect(record!.generation.id.value, id);
      expect(record.directoryName, 'generation-0001');
    },
  );

  testWithEvidence(
    _evidence('004'),
    'a store from a NEWER build is still refused as a downgrade',
    () async {
      // Opening a v19 store with a build that only knows v15 is genuinely
      // unsafe: that build's code does not know the newer shape.
      final ForgeDatabaseRuntime newer = await openAndSettle(19);
      expect(newer.state, DatabaseRuntimeState.ready);
      await newer.dispose();

      final ForgeDatabaseRuntime older = await buildFor(15).open();
      expect(
        older.state,
        DatabaseRuntimeState.recoveryRequired,
        reason: 'a newer store must not be opened by an older build',
      );
      expect(older.recovery!.reason, RecoveryReason.verificationFailed);
      expect(older.recovery!.detail, 'schema');
      await older.dispose();
    },
  );

  testWithEvidence(
    _evidence('005'),
    'reopening at the same version leaves the pointer untouched',
    () async {
      final ForgeDatabaseRuntime first = await openAndSettle(19);
      await first.dispose();
      expect(await pointerSchemaVersion(), 19);

      final ForgeDatabaseRuntime second = await openAndSettle(19);
      expect(second.state, DatabaseRuntimeState.ready);
      await second.dispose();
      // No write when there is nothing to advance.
      expect(await pointerSchemaVersion(), 19);
    },
  );
}
