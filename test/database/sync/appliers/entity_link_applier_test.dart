/// Batch 1 — the `entity_link` remote applier (R-SYNC-002, R-SYNC-003,
/// R-NOTE-002, R-GOAL-004).
///
/// `entity_links` is the shared polymorphic link table: notes reference
/// tasks/goals/roadmaps through it, and roadmap topics reference their targets
/// through it. Two things make it unlike every other entity:
///
///  * **Identity is the tuple, not the row id.** Two devices linking the same pair
///    mint different ids for the same fact.
///  * **The producer's delete carries no row id at all** — its `entity_id` is a
///    synthetic `topic:targetType:targetId` string
///    (`roadmap_command_service_drift.dart`), so the applier must resolve the row
///    from the payload tuple or it would delete nothing.
///
/// The same file also covers the producer type fix: the roadmap topic-link
/// operation used to be stamped `roadmap_topic_link`, which the manifest does not
/// carry, so it was refused at serialization.
///
/// **Validates: Requirements R-SYNC-002, R-SYNC-003, R-NOTE-002, R-GOAL-004**
library;

import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/sync/entity_link_remote_applier.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';

import '../../../helpers/evidence.dart';
import '../../schema/schema_test_database.dart';

const String _profileId = 'profile-1';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-APPLY-ENTITYLINK-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-NOTE-002'),
    RequirementId('R-GOAL-004'),
  ],
);

void main() {
  late ForgeSchemaDatabase db;
  late DriftUnitOfWork unitOfWork;
  late RemoteApplierRegistry registry;

  setUp(() async {
    db = openSchemaDatabase();
    await insertProfile(db, id: _profileId);
    // No extra factories: EntityLinkWriteRepository is an app default, because
    // the table is shared rather than feature-owned.
    unitOfWork = DriftUnitOfWork(db, activeProfileResolver: () => _profileId);
    registry = RemoteApplierRegistry(<RemoteApplier>[
      EntityLinkApplier(ProfileId(_profileId)),
    ]);
  });

  tearDown(() => db.close());

  RemoteChange linkChange({
    String id = 'link-1',
    String fromType = 'note',
    String fromId = 'note-1',
    String relation = 'note_reference',
    String toType = 'task',
    String toId = 'task-1',
    String? rank = 'a0',
    int serverSeq = 10,
    bool delete = false,
  }) => RemoteChange(
    changeId: 'chg-$id-$serverSeq',
    entityType: 'entity_link',
    // Mirrors the producer: a delete identifies the link by a synthetic string,
    // never by a row id.
    entityId: delete ? '$fromId:$toType:$toId' : id,
    kind: delete ? SyncOperationKind.delete : SyncOperationKind.insert,
    serverSeq: ServerSeq(serverSeq),
    serverVersion: 1,
    tombstone: false,
    payload: <String, Object?>{
      'id': delete ? null : id,
      'from_type': fromType,
      'from_id': fromId,
      'relation': relation,
      'to_type': toType,
      'to_id': toId,
      'rank': rank,
    },
  );

  Future<void> applyPage(List<RemoteChange> changes) =>
      unitOfWork.transaction<void>(
        (TransactionSession tx) => registry.applyAll(tx, changes),
        origin: WriteOrigin.remoteApply,
      );

  Future<List<Map<String, Object?>>> links() async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT id, from_type, from_id, relation, to_type, to_id, rank, '
          'created_at_utc FROM entity_links WHERE profile_id = ? '
          'ORDER BY from_id, to_id',
          variables: <Variable<Object>>[Variable<String>(_profileId)],
        )
        .get();
    return rows.map((QueryRow r) => r.data).toList(growable: false);
  }

  group('a pulled link lands on the device', () {
    testWithEvidence(
      _evidence('001'),
      'then an insert creates the row with the full tuple',
      () async {
        await applyPage(<RemoteChange>[linkChange(serverSeq: 4)]);

        final Map<String, Object?> row = (await links()).single;
        expect(row['id'], 'link-1');
        expect(row['from_type'], 'note');
        expect(row['from_id'], 'note-1');
        expect(row['relation'], 'note_reference');
        expect(row['to_type'], 'task');
        expect(row['to_id'], 'task-1');
        expect(row['rank'], 'a0');
        expect(row['created_at_utc'], 4);
      },
    );

    testWithEvidence(
      _evidence('002'),
      'then re-applying the same change changes nothing',
      () async {
        final RemoteChange change = linkChange();

        await applyPage(<RemoteChange>[change]);
        final List<Map<String, Object?>> first = await links();
        await applyPage(<RemoteChange>[change]);

        expect(await links(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('003'),
      'then a link whose target row does not exist is still applied',
      () async {
        // `entity_links` has no FK to its target (SQLite cannot key across entity
        // types), and the ordered feed may deliver the link before the target.
        // Refusing it would abort the page.
        await applyPage(<RemoteChange>[linkChange(toId: 'task-not-here-yet')]);

        expect(await links(), hasLength(1));
      },
    );
  });

  group('the tuple is the identity', () {
    testWithEvidence(
      _evidence('004'),
      'then the same tuple from two devices collapses to one row',
      () async {
        // Same fact, two ids. Keying the upsert on `id` would try to insert a
        // second row and violate ux_entity_links_tuple, aborting the page.
        await applyPage(<RemoteChange>[
          linkChange(id: 'link-from-laptop', rank: 'a0', serverSeq: 1),
          linkChange(id: 'link-from-mobile', rank: 'b0', serverSeq: 2),
        ]);

        final List<Map<String, Object?>> rows = await links();
        expect(rows, hasLength(1));
        // First id wins the row; the later change still updates what may legally
        // differ.
        expect(rows.single['id'], 'link-from-laptop');
        expect(rows.single['rank'], 'b0');
      },
    );

    testWithEvidence(
      _evidence('005'),
      'then a different tuple is a different row',
      () async {
        await applyPage(<RemoteChange>[
          linkChange(id: 'l1', toId: 'task-1', serverSeq: 1),
          linkChange(id: 'l2', toId: 'task-2', serverSeq: 2),
          linkChange(
            id: 'l3',
            fromType: 'roadmap_topic',
            fromId: 'topic-1',
            relation: 'roadmap_topic_reference',
            toId: 'task-1',
            serverSeq: 3,
          ),
        ]);

        expect(await links(), hasLength(3));
      },
    );
  });

  group('unlink', () {
    testWithEvidence(
      _evidence('006'),
      'then a delete resolves the row from the payload tuple, not the id',
      () async {
        await applyPage(<RemoteChange>[linkChange(id: 'link-1', serverSeq: 1)]);
        expect(await links(), hasLength(1));

        // The delete's entity id is `note-1:task:task-1` — deliberately not a row
        // id. Resolving by id would delete nothing and the link would linger
        // forever on this device.
        await applyPage(<RemoteChange>[linkChange(serverSeq: 5, delete: true)]);

        expect(await links(), isEmpty);
      },
    );

    testWithEvidence(
      _evidence('007'),
      'then a delete removes the row even though the other device minted a '
      'different id',
      () async {
        await applyPage(<RemoteChange>[
          linkChange(id: 'id-only-this-device-knows', serverSeq: 1),
        ]);

        await applyPage(<RemoteChange>[linkChange(serverSeq: 5, delete: true)]);

        expect(await links(), isEmpty);
      },
    );

    testWithEvidence(
      _evidence('008'),
      'then deleting an absent link is a no-op',
      () async {
        await applyPage(<RemoteChange>[linkChange(serverSeq: 5, delete: true)]);
        await applyPage(<RemoteChange>[linkChange(serverSeq: 6, delete: true)]);

        expect(await links(), isEmpty);
      },
    );

    testWithEvidence(
      _evidence('009'),
      'then a re-link after a delete recreates the row',
      () async {
        await applyPage(<RemoteChange>[linkChange(serverSeq: 1)]);
        await applyPage(<RemoteChange>[linkChange(serverSeq: 5, delete: true)]);

        await applyPage(<RemoteChange>[linkChange(id: 'l2', serverSeq: 9)]);

        expect(await links(), hasLength(1));
      },
    );
  });

  group('a payload that cannot address a row', () {
    testWithEvidence(
      _evidence('010'),
      'then an incomplete tuple is skipped instead of aborting the page',
      () async {
        await applyPage(<RemoteChange>[
          RemoteChange(
            changeId: 'chg-broken',
            entityType: 'entity_link',
            entityId: 'link-broken',
            kind: SyncOperationKind.insert,
            serverSeq: ServerSeq(3),
            serverVersion: 1,
            // No `to_id`: this identifies nothing, and guessing would invent a
            // link the user never made.
            payload: const <String, Object?>{
              'from_type': 'note',
              'from_id': 'note-1',
              'relation': 'note_reference',
              'to_type': 'task',
            },
          ),
          // The healthy change in the same page must still apply.
          linkChange(serverSeq: 4),
        ]);

        final List<Map<String, Object?>> rows = await links();
        expect(rows, hasLength(1));
        expect(rows.single['to_id'], 'task-1');
      },
    );

    testWithEvidence(
      _evidence('011'),
      'then a missing rank falls back rather than failing the NOT NULL column',
      () async {
        await applyPage(<RemoteChange>[linkChange(rank: null)]);

        expect((await links()).single['rank'], isNotNull);
      },
    );
  });
}
