/// Batch 3 — the roadmap remote appliers: `roadmap`, `roadmap_section`,
/// `roadmap_topic`, and `checklist_item` (R-GOAL-001, R-GOAL-003, R-GOAL-004,
/// R-GOAL-005, R-SYNC-002, R-SYNC-003, R-SYNC-004).
///
/// The roadmap tree is four levels deep and every level is an inherited-area
/// child of the one above it through a composite foreign key, so causality — not
/// any reordering here — is what makes a page appliable: a section cannot have
/// been created before its roadmap on the originating device.
///
/// The constraints that matter:
///
///  * all four tables — `revision >= 1`, and every writer is a plain
///    `INSERT ... ON CONFLICT DO UPDATE`, so an unrepaired violation raises and
///    aborts the whole pull page rather than skipping one row.
///  * `roadmaps` — `status` admits `active`, `completed`, `archived`, and a
///    unique index enforces at most one roadmap per goal.
///  * `roadmap_topics` — `status` admits five values (`archived`/`cancelled` mean
///    ineligible for derived progress, which is a different thing from `open`),
///    `weight >= 0`, and `estimate_sec >= 0`. Topics are the only weighted
///    progress leaves, so a bad weight distorts the goal's whole progress ratio.
///  * `checklist_items` — never contribute to progress; the column is named
///    `text` in SQL.
///
/// **Validates: Requirements R-GOAL-003, R-GOAL-004, R-GOAL-005, R-SYNC-002,
/// R-SYNC-003, R-SYNC-004**
library;

import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/goals/infrastructure/goal_remote_appliers.dart';
import 'package:forge/features/goals/infrastructure/goal_repository_factories.dart';
import 'package:forge/features/goals/infrastructure/roadmap_repository_factories.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';

import '../../../helpers/evidence.dart';
import '../../schema/schema_test_database.dart';

const String _profileId = 'profile-1';
const String _areaId = 'area-1';
const String _goalId = 'goal-1';
const String _seedRoadmapId = 'roadmap-seed';
const String _seedSectionId = 'section-seed';
const String _seedTopicId = 'topic-seed';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-APPLY-ROADMAP-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-003'),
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
    await db.customStatement(
      'INSERT INTO life_areas '
      '(id, profile_id, name, normalized_name, rank, is_default, '
      'created_at_utc, updated_at_utc) VALUES (?, ?, ?, ?, ?, 1, 0, 0)',
      <Object?>[_areaId, _profileId, 'Career', 'career', 'a0'],
    );
    await db.customStatement(
      'INSERT INTO goals '
      '(id, profile_id, life_area_id, title, status, progress_mode, rank, '
      'created_at_utc, updated_at_utc) '
      "VALUES (?, ?, ?, 'Learn Rust', 'active', 'derived', 'a0', 0, 0)",
      <Object?>[_goalId, _profileId, _areaId],
    );
    // The whole chain is seeded so each level's tests can run alone: a section
    // needs a roadmap, a topic needs a section, a checklist item needs a topic,
    // and every link is a composite foreign key that raises rather than ignores.
    // The seeded roadmap also occupies the unique (profile, goal) slot, so the
    // roadmap tests use a second goal.
    await db.customStatement(
      'INSERT INTO roadmaps '
      '(id, profile_id, goal_id, title, status, revision, created_at_utc, '
      "updated_at_utc) VALUES (?, ?, ?, 'Seed', 'active', 1, 0, 0)",
      <Object?>[_seedRoadmapId, _profileId, _goalId],
    );
    await db.customStatement(
      'INSERT INTO roadmap_sections '
      '(id, profile_id, roadmap_id, title, rank, revision, created_at_utc, '
      "updated_at_utc) VALUES (?, ?, ?, 'Seed', 'a0', 1, 0, 0)",
      <Object?>[_seedSectionId, _profileId, _seedRoadmapId],
    );
    await db.customStatement(
      'INSERT INTO roadmap_topics '
      '(id, profile_id, section_id, title, status, rank, revision, '
      "created_at_utc, updated_at_utc) VALUES (?, ?, ?, 'Seed', 'open', "
      "'a0', 1, 0, 0)",
      <Object?>[_seedTopicId, _profileId, _seedSectionId],
    );
    unitOfWork = DriftUnitOfWork(
      db,
      activeProfileResolver: () => _profileId,
      repositoryFactories: <Type, RepositoryFactory>{
        ...goalRepositoryFactories,
        ...roadmapRepositoryFactories,
      },
    );
    registry = RemoteApplierRegistry(goalRemoteAppliers(ProfileId(_profileId)));
  });

  tearDown(() => db.close());

  Future<void> applyPage(List<RemoteChange> changes) =>
      unitOfWork.transaction<void>(
        (TransactionSession tx) => registry.applyAll(tx, changes),
        origin: WriteOrigin.remoteApply,
      );

  RemoteChange change({
    required String entityType,
    required String id,
    required Map<String, Object?> payload,
    int serverSeq = 10,
    bool delete = false,
  }) => RemoteChange(
    changeId: 'chg-$entityType-$id-$serverSeq',
    entityType: entityType,
    entityId: id,
    kind: delete ? SyncOperationKind.delete : SyncOperationKind.insert,
    serverSeq: ServerSeq(serverSeq),
    serverVersion: 1,
    payload: payload,
  );

  Future<List<Map<String, Object?>>> query(String sql) async {
    final List<QueryRow> rows = await db
        .customSelect(
          sql,
          variables: <Variable<Object>>[Variable<String>(_profileId)],
        )
        .get();
    return rows.map((QueryRow r) => r.data).toList(growable: false);
  }

  Future<List<Map<String, Object?>>> roadmaps() => query(
    'SELECT id, goal_id, title, status, target_date, revision, '
    'created_at_utc, updated_at_utc, deleted_at_utc FROM roadmaps '
    "WHERE profile_id = ? AND id <> '$_seedRoadmapId' ORDER BY id",
  );

  Future<List<Map<String, Object?>>> sections() => query(
    'SELECT id, roadmap_id, title, rank, revision, created_at_utc, '
    'updated_at_utc, deleted_at_utc FROM roadmap_sections '
    "WHERE profile_id = ? AND id <> '$_seedSectionId' ORDER BY id",
  );

  Future<List<Map<String, Object?>>> topics() => query(
    'SELECT id, section_id, title, status, weight, estimate_sec, note_id, '
    'completed_at_utc, rank, revision, created_at_utc, updated_at_utc, '
    'deleted_at_utc FROM roadmap_topics '
    "WHERE profile_id = ? AND id <> '$_seedTopicId' ORDER BY id",
  );

  Future<List<Map<String, Object?>>> checklistItems() => query(
    'SELECT id, roadmap_topic_id, text, checked_at_utc, rank, revision, '
    'created_at_utc, updated_at_utc, deleted_at_utc FROM checklist_items '
    'WHERE profile_id = ? ORDER BY id',
  );

  // -------------------------------------------------------------------------
  // roadmap
  // -------------------------------------------------------------------------

  /// A second goal, because `ux_roadmaps_goal` allows at most one roadmap per
  /// goal and the seeded roadmap already occupies the first goal's slot.
  Future<void> seedSecondGoal() => db.customStatement(
    'INSERT INTO goals '
    '(id, profile_id, life_area_id, title, status, progress_mode, rank, '
    "created_at_utc, updated_at_utc) VALUES ('goal-2', ?, ?, 'Learn Go', "
    "'active', 'derived', 'a1', 0, 0)",
    <Object?>[_profileId, _areaId],
  );

  Map<String, Object?> roadmapPayload({Map<String, Object?>? overrides}) =>
      <String, Object?>{
        'goal_id': 'goal-2',
        'title': 'Rust in six months',
        'status': 'completed',
        'target_date': '2027-01-31',
        'revision': 5,
        ...?overrides,
      };

  RemoteChange roadmapChange({
    String id = 'roadmap-1',
    Map<String, Object?>? payload,
    int serverSeq = 10,
    bool delete = false,
  }) => change(
    entityType: 'roadmap',
    id: id,
    payload: payload ?? roadmapPayload(),
    serverSeq: serverSeq,
    delete: delete,
  );

  group('a pulled roadmap lands on the device', () {
    testWithEvidence(
      _evidence('001'),
      'then an insert writes every replicated field',
      () async {
        await seedSecondGoal();

        await applyPage(<RemoteChange>[roadmapChange(serverSeq: 14)]);

        final Map<String, Object?> row = (await roadmaps()).single;
        expect(row['goal_id'], 'goal-2');
        expect(row['title'], 'Rust in six months');
        expect(row['status'], 'completed');
        expect(row['target_date'], '2027-01-31');
        expect(row['revision'], 5);
        expect(row['deleted_at_utc'], isNull);
      },
    );

    testWithEvidence(
      _evidence('002'),
      'then both timestamps come from the server sequence, not a local clock',
      () async {
        await seedSecondGoal();

        await applyPage(<RemoteChange>[roadmapChange(serverSeq: 33)]);

        final Map<String, Object?> row = (await roadmaps()).single;
        expect(row['created_at_utc'], 33);
        expect(row['updated_at_utc'], 33);
      },
    );

    testWithEvidence(
      _evidence('003'),
      'then re-applying the same change changes nothing',
      () async {
        await seedSecondGoal();
        final RemoteChange roadmap = roadmapChange();

        await applyPage(<RemoteChange>[roadmap]);
        final List<Map<String, Object?>> first = await roadmaps();
        await applyPage(<RemoteChange>[roadmap]);

        expect(await roadmaps(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('004'),
      'then a later change wins and does not move created_at',
      () async {
        await seedSecondGoal();
        await applyPage(<RemoteChange>[roadmapChange(serverSeq: 2)]);

        await applyPage(<RemoteChange>[
          roadmapChange(
            serverSeq: 7,
            payload: roadmapPayload(
              overrides: <String, Object?>{
                'title': 'Rust in a year',
                'status': 'archived',
                'target_date': null,
                'revision': 6,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await roadmaps()).single;
        expect(row['title'], 'Rust in a year');
        expect(row['status'], 'archived');
        // Clearing a target date on one device must clear it here; keeping the old
        // value would leave a deadline the user deliberately removed.
        expect(row['target_date'], isNull);
        expect(row['updated_at_utc'], 7);
        expect(row['created_at_utc'], 2);
      },
    );

    testWithEvidence(
      _evidence('005'),
      'then an unknown status falls back to active',
      () async {
        await seedSecondGoal();

        await applyPage(<RemoteChange>[
          roadmapChange(
            payload: roadmapPayload(
              overrides: <String, Object?>{'status': 'on_hold'},
            ),
          ),
        ]);

        // The CHECK admits three values. An unrepaired fourth raises and takes the
        // whole page with it.
        expect((await roadmaps()).single['status'], 'active');
      },
    );

    testWithEvidence(
      _evidence('006'),
      'then a non-positive revision is lifted to one',
      () async {
        await seedSecondGoal();

        await applyPage(<RemoteChange>[
          roadmapChange(
            payload: roadmapPayload(
              overrides: <String, Object?>{'revision': 0},
            ),
          ),
        ]);

        expect((await roadmaps()).single['revision'], 1);
      },
    );

    testWithEvidence(
      _evidence('007'),
      'then a roadmap with no goal is skipped and the healthy change on the '
      'same page still applies',
      () async {
        await seedSecondGoal();

        await applyPage(<RemoteChange>[
          roadmapChange(
            id: 'orphan',
            payload: <String, Object?>{'title': 'No goal'},
          ),
          roadmapChange(id: 'healthy', serverSeq: 11),
        ]);

        // A roadmap details exactly one goal and inherits its area from it;
        // without a goal the composite FK would raise and abort the page.
        expect(
          (await roadmaps()).map((Map<String, Object?> r) => r['id']),
          unorderedEquals(<Object?>['healthy']),
        );
      },
    );

    testWithEvidence(
      _evidence('008'),
      'then a tombstone soft-deletes, is idempotent, and an edit resurrects it',
      () async {
        await seedSecondGoal();
        await applyPage(<RemoteChange>[roadmapChange(serverSeq: 1)]);
        final RemoteChange death = roadmapChange(serverSeq: 6, delete: true);

        await applyPage(<RemoteChange>[death]);
        final List<Map<String, Object?>> buried = await roadmaps();
        await applyPage(<RemoteChange>[death]);
        expect(await roadmaps(), equals(buried));

        await applyPage(<RemoteChange>[roadmapChange(serverSeq: 12)]);

        expect(buried.single['deleted_at_utc'], 6);
        // Sections and topics keep pointing at the roadmap row, so a soft delete
        // is what makes restoring the whole tree possible.
        expect((await roadmaps()).single['deleted_at_utc'], isNull);
      },
    );
  });

  // -------------------------------------------------------------------------
  // roadmap_section
  // -------------------------------------------------------------------------

  Map<String, Object?> sectionPayload({Map<String, Object?>? overrides}) =>
      <String, Object?>{
        'roadmap_id': _seedRoadmapId,
        'title': 'Ownership and borrowing',
        'rank': 'a2',
        'revision': 4,
        ...?overrides,
      };

  RemoteChange sectionChange({
    String id = 'section-1',
    Map<String, Object?>? payload,
    int serverSeq = 10,
    bool delete = false,
  }) => change(
    entityType: 'roadmap_section',
    id: id,
    payload: payload ?? sectionPayload(),
    serverSeq: serverSeq,
    delete: delete,
  );

  group('a pulled roadmap_section lands on the device', () {
    testWithEvidence(
      _evidence('009'),
      'then an insert writes every replicated field',
      () async {
        await applyPage(<RemoteChange>[sectionChange(serverSeq: 16)]);

        final Map<String, Object?> row = (await sections()).single;
        expect(row['roadmap_id'], _seedRoadmapId);
        expect(row['title'], 'Ownership and borrowing');
        expect(row['rank'], 'a2');
        expect(row['revision'], 4);
        expect(row['created_at_utc'], 16);
        expect(row['updated_at_utc'], 16);
        expect(row['deleted_at_utc'], isNull);
      },
    );

    testWithEvidence(
      _evidence('010'),
      'then re-applying the same change changes nothing',
      () async {
        final RemoteChange section = sectionChange();

        await applyPage(<RemoteChange>[section]);
        final List<Map<String, Object?>> first = await sections();
        await applyPage(<RemoteChange>[section]);

        expect(await sections(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('011'),
      'then a later change wins on the rank that orders the section',
      () async {
        await applyPage(<RemoteChange>[sectionChange(serverSeq: 2)]);

        await applyPage(<RemoteChange>[
          sectionChange(
            serverSeq: 5,
            payload: sectionPayload(
              overrides: <String, Object?>{
                'title': 'Borrow checker',
                'rank': 'a9',
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await sections()).single;
        expect(row['title'], 'Borrow checker');
        // Reordering on one device is expressed purely as a new fractional rank;
        // if it did not replicate, the two devices would show different outlines.
        expect(row['rank'], 'a9');
        expect(row['created_at_utc'], 2);
      },
    );

    testWithEvidence(
      _evidence('012'),
      'then a non-positive revision is lifted to one',
      () async {
        await applyPage(<RemoteChange>[
          sectionChange(
            payload: sectionPayload(
              overrides: <String, Object?>{'revision': -3},
            ),
          ),
        ]);

        expect((await sections()).single['revision'], 1);
      },
    );

    testWithEvidence(
      _evidence('013'),
      'then a section with no roadmap is skipped and the healthy change on the '
      'same page still applies',
      () async {
        await applyPage(<RemoteChange>[
          sectionChange(
            id: 'orphan',
            payload: <String, Object?>{'title': 'No roadmap'},
          ),
          sectionChange(id: 'healthy', serverSeq: 11),
        ]);

        expect(
          (await sections()).map((Map<String, Object?> r) => r['id']),
          unorderedEquals(<Object?>['healthy']),
        );
      },
    );

    testWithEvidence(
      _evidence('014'),
      'then a tombstone soft-deletes, is idempotent, and an edit resurrects it',
      () async {
        await applyPage(<RemoteChange>[sectionChange(serverSeq: 1)]);
        final RemoteChange death = sectionChange(serverSeq: 4, delete: true);

        await applyPage(<RemoteChange>[death]);
        final List<Map<String, Object?>> buried = await sections();
        await applyPage(<RemoteChange>[death]);
        expect(await sections(), equals(buried));

        await applyPage(<RemoteChange>[sectionChange(serverSeq: 10)]);

        expect(buried.single['deleted_at_utc'], 4);
        expect((await sections()).single['deleted_at_utc'], isNull);
      },
    );
  });

  // -------------------------------------------------------------------------
  // roadmap_topic
  // -------------------------------------------------------------------------

  Map<String, Object?> topicPayload({Map<String, Object?>? overrides}) =>
      <String, Object?>{
        'section_id': _seedSectionId,
        'title': 'Lifetimes',
        'status': 'in_progress',
        'weight': 2.5,
        'estimate_sec': 5400,
        'note_id': null,
        'completed_at_utc': null,
        'rank': 'a4',
        'revision': 3,
        ...?overrides,
      };

  RemoteChange topicChange({
    String id = 'topic-1',
    Map<String, Object?>? payload,
    int serverSeq = 10,
    bool delete = false,
  }) => change(
    entityType: 'roadmap_topic',
    id: id,
    payload: payload ?? topicPayload(),
    serverSeq: serverSeq,
    delete: delete,
  );

  group('a pulled roadmap_topic lands on the device', () {
    testWithEvidence(
      _evidence('015'),
      'then an insert writes every replicated field',
      () async {
        await applyPage(<RemoteChange>[topicChange(serverSeq: 18)]);

        final Map<String, Object?> row = (await topics()).single;
        expect(row['section_id'], _seedSectionId);
        expect(row['title'], 'Lifetimes');
        expect(row['status'], 'in_progress');
        expect(row['weight'], 2.5);
        expect(row['estimate_sec'], 5400);
        expect(row['completed_at_utc'], isNull);
        expect(row['rank'], 'a4');
        expect(row['revision'], 3);
        expect(row['created_at_utc'], 18);
        expect(row['updated_at_utc'], 18);
      },
    );

    testWithEvidence(
      _evidence('016'),
      'then re-applying the same change changes nothing',
      () async {
        final RemoteChange topic = topicChange();

        await applyPage(<RemoteChange>[topic]);
        final List<Map<String, Object?>> first = await topics();
        await applyPage(<RemoteChange>[topic]);

        expect(await topics(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('017'),
      'then a later change wins on the fields derived progress reads',
      () async {
        await applyPage(<RemoteChange>[topicChange(serverSeq: 2)]);

        await applyPage(<RemoteChange>[
          topicChange(
            serverSeq: 9,
            payload: topicPayload(
              overrides: <String, Object?>{
                'status': 'completed',
                'weight': 4.0,
                'completed_at_utc': 1700000000,
                'revision': 4,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await topics()).single;
        // Status and weight are the numerator and denominator of the goal's
        // derived progress. A stale copy here shows a different percentage on each
        // device for the same roadmap.
        expect(row['status'], 'completed');
        expect(row['weight'], 4.0);
        expect(row['completed_at_utc'], 1700000000);
        expect(row['created_at_utc'], 2);
      },
    );

    testWithEvidence(
      _evidence('018'),
      'then an archived or cancelled topic keeps that status',
      () async {
        await applyPage(<RemoteChange>[
          topicChange(
            id: 'topic-archived',
            payload: topicPayload(
              overrides: <String, Object?>{'status': 'archived'},
            ),
          ),
          topicChange(
            id: 'topic-cancelled',
            serverSeq: 11,
            payload: topicPayload(
              overrides: <String, Object?>{'status': 'cancelled'},
            ),
          ),
        ]);

        final List<Map<String, Object?>> written = await topics();
        // Both statuses mean "ineligible for derived progress" — excluded from the
        // denominator entirely. Coercing either to `open` would silently put an
        // abandoned topic back into the goal's progress and deflate it.
        expect(
          written.map((Map<String, Object?> r) => r['status']),
          unorderedEquals(<Object?>['archived', 'cancelled']),
        );
      },
    );

    testWithEvidence(
      _evidence('019'),
      'then an unknown status falls back to open',
      () async {
        await applyPage(<RemoteChange>[
          topicChange(
            payload: topicPayload(
              overrides: <String, Object?>{'status': 'blocked'},
            ),
          ),
        ]);

        // The CHECK admits five values. `open` is the only fallback that claims
        // nothing about what the user did.
        expect((await topics()).single['status'], 'open');
      },
    );

    testWithEvidence(
      _evidence('020'),
      'then a missing weight normalizes to one',
      () async {
        await applyPage(<RemoteChange>[
          topicChange(
            payload: topicPayload(overrides: <String, Object?>{'weight': null}),
          ),
        ]);

        // One is the neutral weight the progress policy assigns to an unweighted
        // topic, so an older producer that omits the field cannot change a goal's
        // percentage just by syncing.
        expect((await topics()).single['weight'], 1.0);
      },
    );

    testWithEvidence(
      _evidence('021'),
      'then a negative weight is floored at zero',
      () async {
        await applyPage(<RemoteChange>[
          topicChange(
            payload: topicPayload(overrides: <String, Object?>{'weight': -3.0}),
          ),
        ]);

        // `weight >= 0` is a CHECK, so a negative value raises and aborts the
        // page. There is also no meaning to a negative contribution to a ratio.
        expect((await topics()).single['weight'], 0.0);
      },
    );

    testWithEvidence(
      _evidence('022'),
      'then a negative estimate is dropped',
      () async {
        await applyPage(<RemoteChange>[
          topicChange(
            payload: topicPayload(
              overrides: <String, Object?>{'estimate_sec': -60},
            ),
          ),
        ]);

        // `estimate_sec >= 0` is a CHECK; null honestly means "no estimate".
        expect((await topics()).single['estimate_sec'], isNull);
      },
    );

    testWithEvidence(
      _evidence('023'),
      'then a non-positive revision is lifted to one',
      () async {
        await applyPage(<RemoteChange>[
          topicChange(
            payload: topicPayload(overrides: <String, Object?>{'revision': 0}),
          ),
        ]);

        expect((await topics()).single['revision'], 1);
      },
    );

    testWithEvidence(
      _evidence('024'),
      'then a topic with no section is skipped and the healthy change on the '
      'same page still applies',
      () async {
        await applyPage(<RemoteChange>[
          topicChange(
            id: 'orphan',
            payload: <String, Object?>{'title': 'No section'},
          ),
          topicChange(id: 'healthy', serverSeq: 11),
        ]);

        expect(
          (await topics()).map((Map<String, Object?> r) => r['id']),
          unorderedEquals(<Object?>['healthy']),
        );
      },
    );

    testWithEvidence(
      _evidence('025'),
      'then a tombstone soft-deletes, is idempotent, and an edit resurrects it',
      () async {
        await applyPage(<RemoteChange>[topicChange(serverSeq: 1)]);
        final RemoteChange death = topicChange(serverSeq: 5, delete: true);

        await applyPage(<RemoteChange>[death]);
        final List<Map<String, Object?>> buried = await topics();
        await applyPage(<RemoteChange>[death]);
        expect(await topics(), equals(buried));

        await applyPage(<RemoteChange>[topicChange(serverSeq: 13)]);

        expect(buried.single['deleted_at_utc'], 5);
        expect((await topics()).single['deleted_at_utc'], isNull);
      },
    );
  });

  // -------------------------------------------------------------------------
  // checklist_item
  // -------------------------------------------------------------------------

  Map<String, Object?> itemPayload({Map<String, Object?>? overrides}) =>
      <String, Object?>{
        'roadmap_topic_id': _seedTopicId,
        'text': 'Read the nomicon chapter',
        'checked_at_utc': null,
        'rank': 'a6',
        'revision': 2,
        ...?overrides,
      };

  RemoteChange itemChange({
    String id = 'item-1',
    Map<String, Object?>? payload,
    int serverSeq = 10,
    bool delete = false,
  }) => change(
    entityType: 'checklist_item',
    id: id,
    payload: payload ?? itemPayload(),
    serverSeq: serverSeq,
    delete: delete,
  );

  group('a pulled checklist_item lands on the device', () {
    testWithEvidence(
      _evidence('026'),
      'then an insert writes every replicated field',
      () async {
        await applyPage(<RemoteChange>[itemChange(serverSeq: 20)]);

        final Map<String, Object?> row = (await checklistItems()).single;
        expect(row['roadmap_topic_id'], _seedTopicId);
        expect(row['text'], 'Read the nomicon chapter');
        expect(row['checked_at_utc'], isNull);
        expect(row['rank'], 'a6');
        expect(row['revision'], 2);
        expect(row['created_at_utc'], 20);
        expect(row['updated_at_utc'], 20);
      },
    );

    testWithEvidence(
      _evidence('027'),
      'then re-applying the same change changes nothing',
      () async {
        final RemoteChange item = itemChange();

        await applyPage(<RemoteChange>[item]);
        final List<Map<String, Object?>> first = await checklistItems();
        await applyPage(<RemoteChange>[item]);

        expect(await checklistItems(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('028'),
      'then a later change wins on the checked instant',
      () async {
        await applyPage(<RemoteChange>[itemChange(serverSeq: 2)]);

        await applyPage(<RemoteChange>[
          itemChange(
            serverSeq: 6,
            payload: itemPayload(
              overrides: <String, Object?>{
                'text': 'Read the nomicon',
                'checked_at_utc': 1700000500,
                'revision': 3,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await checklistItems()).single;
        expect(row['text'], 'Read the nomicon');
        // Ticking the box on one device has to show on the other; the instant is
        // the only record that it happened.
        expect(row['checked_at_utc'], 1700000500);
        expect(row['created_at_utc'], 2);
      },
    );

    testWithEvidence(
      _evidence('029'),
      'then unticking clears the checked instant',
      () async {
        await applyPage(<RemoteChange>[
          itemChange(
            serverSeq: 2,
            payload: itemPayload(
              overrides: <String, Object?>{'checked_at_utc': 1700000500},
            ),
          ),
        ]);

        await applyPage(<RemoteChange>[itemChange(serverSeq: 7)]);

        // Unticking is a real edit, not an absence of data. Keeping the old
        // instant would make the box impossible to untick from another device.
        expect((await checklistItems()).single['checked_at_utc'], isNull);
      },
    );

    testWithEvidence(
      _evidence('030'),
      'then a non-positive revision is lifted to one',
      () async {
        await applyPage(<RemoteChange>[
          itemChange(
            payload: itemPayload(overrides: <String, Object?>{'revision': 0}),
          ),
        ]);

        expect((await checklistItems()).single['revision'], 1);
      },
    );

    testWithEvidence(
      _evidence('031'),
      'then an item with no topic is skipped and the healthy change on the '
      'same page still applies',
      () async {
        await applyPage(<RemoteChange>[
          itemChange(
            id: 'orphan',
            payload: <String, Object?>{'text': 'No topic'},
          ),
          itemChange(id: 'healthy', serverSeq: 11),
        ]);

        expect(
          (await checklistItems()).map((Map<String, Object?> r) => r['id']),
          unorderedEquals(<Object?>['healthy']),
        );
      },
    );

    testWithEvidence(
      _evidence('032'),
      'then a tombstone soft-deletes, is idempotent, and an edit resurrects it',
      () async {
        await applyPage(<RemoteChange>[itemChange(serverSeq: 1)]);
        final RemoteChange death = itemChange(serverSeq: 3, delete: true);

        await applyPage(<RemoteChange>[death]);
        final List<Map<String, Object?>> buried = await checklistItems();
        await applyPage(<RemoteChange>[death]);
        expect(await checklistItems(), equals(buried));

        await applyPage(<RemoteChange>[itemChange(serverSeq: 8)]);

        expect(buried.single['deleted_at_utc'], 3);
        expect((await checklistItems()).single['deleted_at_utc'], isNull);
      },
    );
  });
}
