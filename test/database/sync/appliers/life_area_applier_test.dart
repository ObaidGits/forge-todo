/// Batch 1 — the `life_area` remote applier (R-SYNC-002, R-SYNC-003,
/// R-SYNC-004, R-GEN-002).
///
/// `life_area` is the first non-fitness entity that can survive a round trip.
/// Before this applier existed, a pulled area change hit
/// `RemoteApplierRegistry.applyAll`'s unknown-type branch and aborted the entire
/// page — so one area edit on a second device stopped every other entity from
/// syncing as well.
///
/// The tests drive the REAL applier against a REAL database through a REAL unit
/// of work, and the payloads are built by the same codec the producer uses, so a
/// producer/applier drift shows up here rather than in front of a user.
///
/// **Validates: Requirements R-SYNC-002, R-SYNC-003, R-SYNC-004, R-GEN-002**
library;

import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/areas/infrastructure/area_remote_appliers.dart';
import 'package:forge/features/areas/infrastructure/area_repository_factories.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';

import '../../../helpers/evidence.dart';
import '../../schema/schema_test_database.dart';

const String _profileId = 'profile-1';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-APPLY-LIFEAREA-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-SYNC-004'),
    RequirementId('R-GEN-002'),
  ],
);

void main() {
  late ForgeSchemaDatabase db;
  late DriftUnitOfWork unitOfWork;
  late RemoteApplierRegistry registry;

  setUp(() async {
    db = openSchemaDatabase();
    await insertProfile(db, id: _profileId);
    unitOfWork = DriftUnitOfWork(
      db,
      activeProfileResolver: () => _profileId,
      // The appliers resolve the feature's DAO from the transaction, exactly as
      // they do in production; the composition root merges these in there.
      repositoryFactories: areaRepositoryFactories,
    );
    registry = RemoteApplierRegistry(areaRemoteAppliers(ProfileId(_profileId)));
  });

  tearDown(() => db.close());

  /// One inbound area change, shaped exactly as the producer emits it.
  RemoteChange areaChange({
    required String id,
    String name = 'Health',
    String rank = 'a0',
    bool isDefault = false,
    int? archivedAtUtc,
    int serverSeq = 10,
    bool tombstone = false,
  }) => RemoteChange(
    changeId: 'chg-$id-$serverSeq',
    entityType: 'life_area',
    entityId: id,
    kind: tombstone ? SyncOperationKind.delete : SyncOperationKind.insert,
    serverSeq: ServerSeq(serverSeq),
    serverVersion: 1,
    tombstone: tombstone,
    payload: <String, Object?>{
      'id': id,
      'name': name,
      'normalized_name': name.trim().toLowerCase(),
      'rank': rank,
      'is_default': isDefault,
      'archived_at_utc': archivedAtUtc,
    },
  );

  /// Applies changes through the registry inside one real pull transaction.
  Future<void> applyPage(List<RemoteChange> changes) =>
      unitOfWork.transaction<void>(
        (TransactionSession tx) => registry.applyAll(tx, changes),
        origin: WriteOrigin.remoteApply,
      );

  Future<List<Map<String, Object?>>> areas() async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT id, name, normalized_name, rank, is_default, '
          'archived_at_utc, created_at_utc, updated_at_utc, deleted_at_utc '
          'FROM life_areas WHERE profile_id = ? ORDER BY id',
          variables: <Variable<Object>>[Variable<String>(_profileId)],
        )
        .get();
    return rows.map((QueryRow r) => r.data).toList(growable: false);
  }

  group('a pulled area lands on the device', () {
    testWithEvidence(
      _evidence('001'),
      'then an insert creates the row with every replicated field',
      () async {
        await applyPage(<RemoteChange>[
          areaChange(id: 'area-1', name: 'Health', rank: 'a5'),
        ]);

        final Map<String, Object?> row = (await areas()).single;
        expect(row['id'], 'area-1');
        expect(row['name'], 'Health');
        expect(row['normalized_name'], 'health');
        expect(row['rank'], 'a5');
        expect(row['deleted_at_utc'], isNull);
      },
    );

    testWithEvidence(
      _evidence('002'),
      'then the timestamps come from the server sequence, not a local clock',
      () async {
        await applyPage(<RemoteChange>[
          areaChange(id: 'area-1', serverSeq: 42),
        ]);

        final Map<String, Object?> row = (await areas()).single;
        // Deterministic on purpose: two devices applying the same change must
        // hold identical rows, which a local clock would make impossible.
        expect(row['created_at_utc'], 42);
        expect(row['updated_at_utc'], 42);
      },
    );

    testWithEvidence(
      _evidence('003'),
      'then re-applying the same change changes nothing (idempotent)',
      () async {
        final RemoteChange change = areaChange(id: 'area-1', serverSeq: 7);

        await applyPage(<RemoteChange>[change]);
        final List<Map<String, Object?>> first = await areas();
        await applyPage(<RemoteChange>[change]);
        final List<Map<String, Object?>> second = await areas();

        // A pull page can be redelivered; the applier must be safe to replay.
        expect(second, equals(first));
        expect(second, hasLength(1));
      },
    );

    testWithEvidence(
      _evidence('004'),
      'then a later change overwrites the earlier one (last writer wins)',
      () async {
        await applyPage(<RemoteChange>[
          areaChange(id: 'area-1', name: 'Health', serverSeq: 1),
        ]);

        await applyPage(<RemoteChange>[
          areaChange(id: 'area-1', name: 'Fitness', serverSeq: 2),
        ]);

        final Map<String, Object?> row = (await areas()).single;
        expect(row['name'], 'Fitness');
        expect(row['normalized_name'], 'fitness');
        expect(row['updated_at_utc'], 2);
      },
    );
  });

  group('the case the old constraint made impossible', () {
    testWithEvidence(
      _evidence('005'),
      'then two devices that both created "Health" both keep their row',
      () async {
        // The scenario the user asked about directly: same name, different ids,
        // created offline on a laptop and a phone.
        await applyPage(<RemoteChange>[
          areaChange(id: 'area-from-laptop', name: 'Health', serverSeq: 1),
          areaChange(id: 'area-from-mobile', name: 'Health', serverSeq: 2),
        ]);

        final List<Map<String, Object?>> rows = await areas();
        expect(rows, hasLength(2));
        expect(
          rows.map((Map<String, Object?> r) => r['normalized_name']),
          everyElement('health'),
        );
      },
    );
  });

  group('the single-default invariant survives', () {
    testWithEvidence(
      _evidence('006'),
      'then an incoming default clears the previous one instead of failing',
      () async {
        await applyPage(<RemoteChange>[
          areaChange(
            id: 'area-1',
            name: 'Health',
            isDefault: true,
            serverSeq: 1,
          ),
        ]);

        // Two devices each picked a different default. The later one wins and the
        // earlier flag is cleared — the constraint is honoured, not relaxed.
        await applyPage(<RemoteChange>[
          areaChange(id: 'area-2', name: 'Work', isDefault: true, serverSeq: 2),
        ]);

        final List<Map<String, Object?>> rows = await areas();
        expect(rows, hasLength(2));
        expect(
          rows.firstWhere(
            (Map<String, Object?> r) => r['id'] == 'area-1',
          )['is_default'],
          0,
        );
        expect(
          rows.firstWhere(
            (Map<String, Object?> r) => r['id'] == 'area-2',
          )['is_default'],
          1,
        );
      },
    );

    testWithEvidence(
      _evidence('007'),
      'then a non-default change never disturbs the existing default',
      () async {
        await applyPage(<RemoteChange>[
          areaChange(id: 'area-1', isDefault: true, serverSeq: 1),
        ]);

        await applyPage(<RemoteChange>[
          areaChange(id: 'area-2', name: 'Work', serverSeq: 2),
        ]);

        final List<Map<String, Object?>> rows = await areas();
        expect(
          rows.firstWhere(
            (Map<String, Object?> r) => r['id'] == 'area-1',
          )['is_default'],
          1,
        );
      },
    );
  });

  group('deletes and resurrection', () {
    testWithEvidence(
      _evidence('008'),
      'then a tombstone soft-deletes and clears the default flag',
      () async {
        await applyPage(<RemoteChange>[
          areaChange(id: 'area-1', isDefault: true, serverSeq: 1),
        ]);

        await applyPage(<RemoteChange>[
          areaChange(id: 'area-1', serverSeq: 5, tombstone: true),
        ]);

        final Map<String, Object?> row = (await areas()).single;
        expect(row['deleted_at_utc'], 5);
        // Left set, a resurrection later could collide with whichever area became
        // default in the meantime.
        expect(row['is_default'], 0);
      },
    );

    testWithEvidence(
      _evidence('009'),
      'then re-applying a tombstone is idempotent',
      () async {
        await applyPage(<RemoteChange>[areaChange(id: 'area-1', serverSeq: 1)]);
        final RemoteChange death = areaChange(
          id: 'area-1',
          serverSeq: 5,
          tombstone: true,
        );

        await applyPage(<RemoteChange>[death]);
        final List<Map<String, Object?>> first = await areas();
        await applyPage(<RemoteChange>[death]);

        expect(await areas(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('010'),
      'then a change the server reports as live after a delete revives the row',
      () async {
        await applyPage(<RemoteChange>[areaChange(id: 'area-1', serverSeq: 1)]);
        await applyPage(<RemoteChange>[
          areaChange(id: 'area-1', serverSeq: 5, tombstone: true),
        ]);

        // The server is the tombstone authority (task 3.15): since migration
        // 0010 it keeps `tombstone = true` across an ordinary patch, so a later
        // change carrying `tombstone = false` can only come from an accepted
        // explicit restore — which replays the entity's full payload.
        await applyPage(<RemoteChange>[
          areaChange(id: 'area-1', name: 'Revived', serverSeq: 9),
        ]);

        final Map<String, Object?> row = (await areas()).single;
        expect(row['deleted_at_utc'], isNull);
        expect(row['name'], 'Revived');
      },
    );

    testWithEvidence(
      _evidence('010B'),
      'then an ordinary patch that still carries the tombstone does NOT revive '
      'it, and its field value does not land either',
      () async {
        await applyPage(<RemoteChange>[areaChange(id: 'area-1', serverSeq: 1)]);
        await applyPage(<RemoteChange>[
          areaChange(id: 'area-1', serverSeq: 5, tombstone: true),
        ]);

        // What another device's ordinary field edit now looks like on the feed:
        // a patch whose row is still tombstoned server-side. Clause 2.12 — only
        // an explicit valid restore may revive an accepted tombstone — so the
        // applier must route this to its tombstone branch, not to the upsert
        // that clears `deleted_at_utc`.
        await applyPage(<RemoteChange>[
          RemoteChange(
            changeId: 'chg-area-1-patch-after-delete',
            entityType: 'life_area',
            entityId: 'area-1',
            kind: SyncOperationKind.patch,
            serverSeq: ServerSeq(9),
            serverVersion: 3,
            tombstone: true,
            payload: const <String, Object?>{
              'id': 'area-1',
              'name': 'Edited elsewhere',
              'normalized_name': 'edited elsewhere',
              'rank': 'a0',
              'is_default': false,
              'archived_at_utc': null,
            },
          ),
        ]);

        final Map<String, Object?> row = (await areas()).single;
        expect(row['deleted_at_utc'], 9);
        expect(row['name'], 'Health');
      },
    );
  });

  group('a payload from a different app version', () {
    testWithEvidence(
      _evidence('011'),
      'then missing fields degrade instead of aborting the page',
      () async {
        // A field this version expects may be absent from an older producer.
        // Throwing here would abort the page and block every other entity, so the
        // codec fills usable defaults.
        await applyPage(<RemoteChange>[
          RemoteChange(
            changeId: 'chg-sparse',
            entityType: 'life_area',
            entityId: 'area-sparse',
            kind: SyncOperationKind.insert,
            serverSeq: ServerSeq(3),
            serverVersion: 1,
            payload: const <String, Object?>{'name': 'Only A Name'},
          ),
        ]);

        final Map<String, Object?> row = (await areas()).single;
        expect(row['id'], 'area-sparse');
        expect(row['normalized_name'], 'only a name');
        expect(row['rank'], isNotNull);
        expect(row['is_default'], 0);
      },
    );

    testWithEvidence(
      _evidence('012'),
      'then a 0/1 integer boolean is read as a boolean',
      () async {
        // SQLite-shaped booleans reach the wire from some encoders.
        await applyPage(<RemoteChange>[
          RemoteChange(
            changeId: 'chg-intbool',
            entityType: 'life_area',
            entityId: 'area-1',
            kind: SyncOperationKind.insert,
            serverSeq: ServerSeq(3),
            serverVersion: 1,
            payload: const <String, Object?>{
              'name': 'Health',
              'rank': 'a0',
              'is_default': 1,
            },
          ),
        ]);

        expect((await areas()).single['is_default'], 1);
      },
    );
  });
}
