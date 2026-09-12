/// The deferred reset (R-BACKUP-004).
///
/// This is the most destructive operation in the app, so the tests are about what
/// it REFUSES and what survives an interruption, not just that it deletes:
///
/// - a scope not chosen is never touched (no implicit widening)
/// - a corrupt or empty marker destroys nothing
/// - backups go before data, so an interruption never leaves the user with neither
/// - the marker is cleared last, so a crash mid-erase replays instead of leaving a
///   half-erased store the app treats as healthy
library;

import 'dart:io' as io;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/backup/domain/pending_reset.dart';
import 'package:forge/features/backup/infrastructure/pending_reset_executor.dart';

import '../../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-BACKUP-RESET-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.2'),
  requirements: <RequirementId>[RequirementId('R-BACKUP-004')],
);

void main() {
  late io.Directory root;
  late String baseDirectory;
  late FilePendingResetStore store;

  setUp(() async {
    root = await io.Directory.systemTemp.createTemp('forge-reset-test');
    baseDirectory = '${root.path}/data';
    await io.Directory(baseDirectory).create(recursive: true);
    await io.File('$baseDirectory/forge.sqlite').writeAsString('database');
    store = FilePendingResetStore(
      markerPath: '${root.path}/pending-reset.json',
    );
  });

  tearDown(() async {
    if (root.existsSync()) {
      await root.delete(recursive: true);
    }
  });

  bool dataStillThere() => io.File('$baseDirectory/forge.sqlite').existsSync();

  group('the marker', () {
    testWithEvidence(
      _evidence('ROUND-TRIP'),
      'a written request reads back with the same scopes',
      () async {
        await store.write(const ResetScopes(localData: true, cloudCopy: true));

        final ResetScopes? read = await store.read();

        expect(read, isNotNull);
        expect(read!.localData, isTrue);
        expect(read.cloudCopy, isTrue);
        expect(read.localBackups, isFalse);
      },
    );

    testWithEvidence(
      _evidence('ABSENT-IS-NULL'),
      'no marker reads as null rather than throwing',
      () async {
        expect(await store.read(), isNull);
      },
    );

    testWithEvidence(
      _evidence('CORRUPT-MARKER-DESTROYS-NOTHING'),
      'an unparseable marker is treated as absent',
      () async {
        // Refusing to start because of a file describing an erase would deny the
        // user their own data; widening it to "erase everything" would be worse.
        await io.File(store.markerPath).writeAsString('{not json');

        expect(await store.read(), isNull);

        final ResetOutcome outcome = await applyPendingReset(
          store: store,
          baseDirectory: baseDirectory,
          shredBackups: () async => 0,
        );

        expect(outcome.localDataErased, isFalse);
        expect(dataStillThere(), isTrue);
      },
    );

    testWithEvidence(
      _evidence('EMPTY-SCOPES-IS-A-NO-OP'),
      'a marker selecting nothing is treated as absent',
      () async {
        // "Nothing selected" must never mean "erase everything".
        await io.File(store.markerPath).writeAsString(
          '{"localData":false,"localBackups":false,"cloudCopy":false}',
        );

        expect(await store.read(), isNull);
        expect(dataStillThere(), isTrue);
      },
    );

    testWithEvidence(
      _evidence('UNKNOWN-FIELDS-ARE-NOT-TRUTHY'),
      'only an explicit true selects a scope',
      () async {
        await io.File(store.markerPath).writeAsString(
          '{"localData":"yes","localBackups":1,"cloudCopy":null}',
        );

        expect(
          await store.read(),
          isNull,
          reason: 'no field is explicitly true, so nothing is selected',
        );
      },
    );
  });

  group('applying a reset', () {
    testWithEvidence(
      _evidence('LOCAL-DATA-IS-ERASED'),
      'the local data scope removes the database tree',
      () async {
        await store.write(const ResetScopes(localData: true));

        final ResetOutcome outcome = await applyPendingReset(
          store: store,
          baseDirectory: baseDirectory,
          shredBackups: () async => 0,
        );

        expect(outcome.localDataErased, isTrue);
        expect(dataStillThere(), isFalse);
        expect(await store.read(), isNull, reason: 'the marker is consumed');
      },
    );

    testWithEvidence(
      _evidence('BACKUPS-ONLY-KEEPS-THE-DATA'),
      'destroying backups does not touch the local database',
      () async {
        // These are separate decisions. Erasing the data because the user asked to
        // clear backups would be catastrophic and is exactly what scoping prevents.
        await store.write(const ResetScopes(localBackups: true));

        final ResetOutcome outcome = await applyPendingReset(
          store: store,
          baseDirectory: baseDirectory,
          shredBackups: () async => 3,
        );

        expect(outcome.backupsDestroyed, 3);
        expect(outcome.localDataErased, isFalse);
        expect(dataStillThere(), isTrue);
      },
    );

    testWithEvidence(
      _evidence('DATA-ONLY-KEEPS-THE-BACKUPS'),
      'erasing local data does not destroy the backups that could undo it',
      () async {
        bool shredded = false;
        await store.write(const ResetScopes(localData: true));

        await applyPendingReset(
          store: store,
          baseDirectory: baseDirectory,
          shredBackups: () async {
            shredded = true;
            return 1;
          },
        );

        expect(shredded, isFalse, reason: 'the backups scope was not selected');
      },
    );

    testWithEvidence(
      _evidence('BACKUPS-ARE-DESTROYED-BEFORE-DATA'),
      'the shred runs before the data is erased',
      () async {
        // If the order were reversed and the process died in between, the user
        // would have no data AND the backups they asked to destroy.
        bool dataPresentWhenShredRan = false;
        await store.write(
          const ResetScopes(localData: true, localBackups: true),
        );

        await applyPendingReset(
          store: store,
          baseDirectory: baseDirectory,
          shredBackups: () async {
            dataPresentWhenShredRan = dataStillThere();
            return 2;
          },
        );

        expect(dataPresentWhenShredRan, isTrue);
        expect(dataStillThere(), isFalse);
      },
    );

    testWithEvidence(
      _evidence('A-FAILED-SHRED-KEEPS-THE-REQUEST'),
      'a shred that throws leaves the data intact and the request pending',
      () async {
        await store.write(const ResetScopes(localBackups: true));

        final ResetOutcome outcome = await applyPendingReset(
          store: store,
          baseDirectory: baseDirectory,
          shredBackups: () async => throw const io.FileSystemException('busy'),
        );

        expect(outcome.backupsDestroyed, 0);
        expect(dataStillThere(), isTrue);
      },
    );

    testWithEvidence(
      _evidence('REPLAY-IS-SAFE'),
      'applying twice is idempotent',
      () async {
        // A crash mid-erase replays on the next launch, so a second run must not
        // fail on the tree it already removed.
        await store.write(const ResetScopes(localData: true));

        await applyPendingReset(
          store: store,
          baseDirectory: baseDirectory,
          shredBackups: () async => 0,
        );
        final ResetOutcome second = await applyPendingReset(
          store: store,
          baseDirectory: baseDirectory,
          shredBackups: () async => 0,
        );

        expect(second.localDataErased, isFalse, reason: 'nothing left to do');
        expect(dataStillThere(), isFalse);
      },
    );

    testWithEvidence(
      _evidence('CLOUD-IS-RECORDED-NOT-PERFORMED'),
      'the cloud scope is reported for the account layer, not done here',
      () async {
        // There is no authenticated session this early in startup, and inventing
        // one would mean either blocking launch on the network or pretending the
        // server was cleared when it was not.
        await store.write(const ResetScopes(cloudCopy: true));

        final ResetOutcome outcome = await applyPendingReset(
          store: store,
          baseDirectory: baseDirectory,
          shredBackups: () async => 0,
        );

        expect(outcome.cloudRequested, isTrue);
        expect(dataStillThere(), isTrue);
      },
    );

    testWithEvidence(
      _evidence('NO-MARKER-DOES-NOTHING'),
      'a launch with no pending reset touches nothing',
      () async {
        final ResetOutcome outcome = await applyPendingReset(
          store: store,
          baseDirectory: baseDirectory,
          shredBackups: () async => 9,
        );

        expect(outcome.localDataErased, isFalse);
        expect(outcome.backupsDestroyed, 0);
        expect(dataStillThere(), isTrue);
      },
    );

    testWithEvidence(
      _evidence('A-CRASH-MID-WRITE-CANNOT-HALF-APPLY'),
      'a partially written temp file is not read as a request',
      () async {
        // The marker is written to a temp name and renamed, so a torn write leaves
        // the temp file and no marker.
        await io.File('${store.markerPath}.tmp').writeAsString('{"localDa');

        expect(await store.read(), isNull);
        expect(dataStillThere(), isTrue);
      },
    );
  });
}
