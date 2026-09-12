/// Batch 3 — the notes remote appliers: `note` and `note_link` (R-NOTE-001,
/// R-NOTE-002, R-NOTE-003, R-NOTE-004, R-SYNC-002, R-SYNC-003, R-SYNC-004).
///
/// The two entities behave differently on delete and that difference is the
/// point: a note is a user document and is soft-deleted so it stays recoverable,
/// while a wiki-link is a derived artifact rebuilt from the note body and is
/// physically removed. Getting that backwards either loses a document or leaves
/// a phantom backlink pointing out of text that no longer contains it.
///
/// The invariants pinned here:
///
///  * `notes` — `revision >= 1`; `body` and `normalized_title` are NOT NULL;
///    `content_hash` is a device-local manifest cache the applier must not touch.
///  * `note_links` — `source_end >= source_start`; `resolution` admits three
///    values; and the paired CHECK `(resolution = 'resolved') = (target_note_id
///    IS NOT NULL)` means a resolution state and a target can never disagree.
///
/// Both writers are plain `INSERT ... ON CONFLICT DO UPDATE`, so an unrepaired
/// violation raises and aborts the whole pull page rather than skipping one row.
///
/// **Validates: Requirements R-NOTE-001, R-NOTE-003, R-NOTE-004, R-SYNC-002,
/// R-SYNC-003, R-SYNC-004**
library;

import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/notes/infrastructure/note_remote_appliers.dart';
import 'package:forge/features/notes/infrastructure/note_repository_factories.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';

import '../../../helpers/evidence.dart';
import '../../schema/schema_test_database.dart';

const String _profileId = 'profile-1';
const String _areaId = 'area-1';
const String _sourceNoteId = 'note-source';
const String _targetNoteId = 'note-target';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-APPLY-NOTE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-NOTE-003'),
  ],
);

void main() {
  late ForgeSchemaDatabase db;
  late DriftUnitOfWork unitOfWork;
  late RemoteApplierRegistry registry;

  Future<void> seedNote(String id, String title) => db.customStatement(
    'INSERT INTO notes '
    '(id, profile_id, life_area_id, title, normalized_title, body, '
    'content_hash, rank, created_at_utc, updated_at_utc) '
    "VALUES (?, ?, ?, ?, ?, '', 'seed-hash', 'a0', 0, 0)",
    <Object?>[id, _profileId, _areaId, title, title.toLowerCase()],
  );

  setUp(() async {
    db = openSchemaDatabase();
    await insertProfile(db, id: _profileId);
    await db.customStatement(
      'INSERT INTO life_areas '
      '(id, profile_id, name, normalized_name, rank, is_default, '
      'created_at_utc, updated_at_utc) VALUES (?, ?, ?, ?, ?, 1, 0, 0)',
      <Object?>[_areaId, _profileId, 'Health', 'health', 'a0'],
    );
    // `note_links.source_note_id` is a composite foreign key to `notes`, so a
    // link cannot be applied before the note whose body contains it. Seeded
    // directly so the link tests do not depend on the note applier running first.
    await seedNote(_sourceNoteId, 'Source');
    await seedNote(_targetNoteId, 'Target');
    unitOfWork = DriftUnitOfWork(
      db,
      activeProfileResolver: () => _profileId,
      repositoryFactories: noteRepositoryFactories,
    );
    registry = RemoteApplierRegistry(noteRemoteAppliers(ProfileId(_profileId)));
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

  Future<List<Map<String, Object?>>> notes() async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT id, life_area_id, title, normalized_title, body, '
          'content_hash, pinned, archived_at_utc, rank, revision, '
          'created_at_utc, updated_at_utc, deleted_at_utc FROM notes '
          "WHERE profile_id = ? AND id NOT IN ('$_sourceNoteId', "
          "'$_targetNoteId') ORDER BY id",
          variables: <Variable<Object>>[Variable<String>(_profileId)],
        )
        .get();
    return rows.map((QueryRow r) => r.data).toList(growable: false);
  }

  Future<List<Map<String, Object?>>> links() async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT id, source_note_id, target_note_id, target_title, '
          'normalized_target, label, source_start, source_end, resolution, '
          'created_at_utc FROM note_links WHERE profile_id = ? ORDER BY id',
          variables: <Variable<Object>>[Variable<String>(_profileId)],
        )
        .get();
    return rows.map((QueryRow r) => r.data).toList(growable: false);
  }

  // -------------------------------------------------------------------------
  // note
  // -------------------------------------------------------------------------

  Map<String, Object?> notePayload({
    String id = 'note-1',
    Map<String, Object?>? overrides,
  }) => <String, Object?>{
    'id': id,
    'life_area_id': _areaId,
    'title': '  Deep Work  ',
    'body': '# Deep Work\n\nSee [[Target]].',
    'pinned': true,
    'archived_at_utc': null,
    'rank': 'a5',
    'revision': 7,
    ...?overrides,
  };

  RemoteChange noteChange({
    String id = 'note-1',
    Map<String, Object?>? payload,
    int serverSeq = 10,
    bool delete = false,
  }) => change(
    entityType: 'note',
    id: id,
    payload: payload ?? notePayload(id: id),
    serverSeq: serverSeq,
    delete: delete,
  );

  group('a pulled note lands on the device', () {
    // The measured on-device failure. A second device signing in reported
    // `sync.bootstrap.activate.RemoteChangeApplyException.note.SqliteException`
    // and could never link: `notes` has a composite FK onto
    // `life_areas (profile_id, id)`, the applier wrote without checking it, and
    // SQLite's OR IGNORE does not cover foreign keys. The raw SqliteException
    // aborted the whole staged merge, and the same note replayed on every retry.
    //
    // Every other test in this file seeds `_areaId` in `setUp`, which is exactly
    // why the gap survived: the unguarded path was never exercised. Deferring is
    // not a silent repair — it reorders nothing and alters no data, it only lets
    // the registry retry after a sibling change installs the area, and a genuinely
    // absent area still fails the page.
    test('a note whose life area has not arrived defers instead of raising', () async {
      final RemoteChange orphan = change(
        entityType: 'note',
        id: 'note-orphan',
        payload: notePayload(
          id: 'note-orphan',
          overrides: <String, Object?>{'life_area_id': 'area-not-yet-pulled'},
        ),
      );

      // `applyAll` RETURNS the rows it could not resolve rather than throwing —
      // the caller decides a non-empty return is page-fatal. The defect was never
      // that the page failed; it was that it failed with a raw `SqliteException`
      // carrying no cause, which the staged merge reported as an unidentifiable
      // `BootstrapException`.
      final List<RemoteChange> unresolved = await unitOfWork
          .transaction<List<RemoteChange>>(
            (TransactionSession tx) =>
                registry.applyAll(tx, <RemoteChange>[orphan]),
            origin: WriteOrigin.remoteApply,
          );

      expect(
        unresolved.single.entityId,
        'note-orphan',
        reason: 'the orphan must come back as a classified deferral',
      );
      expect(await notes(), isEmpty);
    });

    // The other half of the guard: once the area is present the same change
    // applies normally, so the fix defers rather than drops.
    test('the same note applies once its life area is present', () async {
      await db.customStatement(
        'INSERT INTO life_areas '
        '(id, profile_id, name, normalized_name, rank, is_default, '
        'created_at_utc, updated_at_utc) VALUES (?, ?, ?, ?, ?, 0, 0, 0)',
        <Object?>['area-late', _profileId, 'Later', 'later', 'a1'],
      );

      await applyPage(<RemoteChange>[
        change(
          entityType: 'note',
          id: 'note-late',
          payload: notePayload(
            id: 'note-late',
            overrides: <String, Object?>{'life_area_id': 'area-late'},
          ),
        ),
      ]);

      expect((await notes()).single['life_area_id'], 'area-late');
    });

    testWithEvidence(
      _evidence('001'),
      'then an insert writes every replicated field',
      () async {
        await applyPage(<RemoteChange>[noteChange(serverSeq: 12)]);

        final Map<String, Object?> row = (await notes()).single;
        expect(row['life_area_id'], _areaId);
        expect(row['title'], '  Deep Work  ');
        expect(row['body'], '# Deep Work\n\nSee [[Target]].');
        expect(row['pinned'], 1);
        expect(row['archived_at_utc'], isNull);
        expect(row['rank'], 'a5');
        expect(row['revision'], 7);
        expect(row['deleted_at_utc'], isNull);
      },
    );

    testWithEvidence(
      _evidence('002'),
      'then both timestamps come from the server sequence, not a local clock',
      () async {
        await applyPage(<RemoteChange>[noteChange(serverSeq: 44)]);

        final Map<String, Object?> row = (await notes()).single;
        // `updated_at_utc` orders the note list and drives the pinned/recent
        // index. A local clock would give the two devices different orderings for
        // the same feed.
        expect(row['created_at_utc'], 44);
        expect(row['updated_at_utc'], 44);
      },
    );

    testWithEvidence(
      _evidence('003'),
      'then the normalized title is folded from the title',
      () async {
        await applyPage(<RemoteChange>[noteChange()]);

        // `normalized_title` is what `[[wiki-link]]` resolution matches against.
        // Leaving it unfolded would make an incoming note unlinkable by title
        // until the user next edited it locally.
        expect((await notes()).single['normalized_title'], 'deep work');
      },
    );

    testWithEvidence(
      _evidence('004'),
      'then a local content hash survives an incoming edit',
      () async {
        await applyPage(<RemoteChange>[noteChange(serverSeq: 1)]);
        // Stand in for the local manifest cache having hashed the body.
        await db.customStatement(
          "UPDATE notes SET content_hash = 'local-hash' WHERE id = 'note-1'",
        );

        await applyPage(<RemoteChange>[
          noteChange(
            serverSeq: 2,
            payload: notePayload(
              overrides: <String, Object?>{'title': 'Renamed'},
            ),
          ),
        ]);

        final Map<String, Object?> row = (await notes()).single;
        expect(row['title'], 'Renamed');
        // The payload does not carry `content_hash`. Copying `excluded` would
        // have blanked the device's own cache entry on every pull.
        expect(row['content_hash'], 'local-hash');
      },
    );

    testWithEvidence(
      _evidence('005'),
      'then re-applying the same change changes nothing',
      () async {
        final RemoteChange note = noteChange();

        await applyPage(<RemoteChange>[note]);
        final List<Map<String, Object?>> first = await notes();
        await applyPage(<RemoteChange>[note]);

        expect(await notes(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('006'),
      'then a later change wins and does not move created_at',
      () async {
        await applyPage(<RemoteChange>[noteChange(serverSeq: 2)]);

        await applyPage(<RemoteChange>[
          noteChange(
            serverSeq: 5,
            payload: notePayload(
              overrides: <String, Object?>{
                'title': 'Edited on the phone',
                'body': 'Rewritten.',
                'pinned': false,
                'archived_at_utc': 99,
                'rank': 'b0',
                'revision': 8,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await notes()).single;
        expect(row['title'], 'Edited on the phone');
        expect(row['body'], 'Rewritten.');
        expect(row['pinned'], 0);
        expect(row['archived_at_utc'], 99);
        expect(row['rank'], 'b0');
        expect(row['revision'], 8);
        expect(row['updated_at_utc'], 5);
        expect(row['created_at_utc'], 2);
      },
    );

    testWithEvidence(
      _evidence('007'),
      'then a non-positive revision is lifted to one',
      () async {
        await applyPage(<RemoteChange>[
          noteChange(
            payload: notePayload(overrides: <String, Object?>{'revision': 0}),
          ),
        ]);

        // `revision >= 1` is a CHECK and this writer raises rather than ignoring,
        // so one stale note would otherwise abort the whole page.
        expect((await notes()).single['revision'], 1);
      },
    );

    testWithEvidence(
      _evidence('008'),
      'then a note with no body is stored as empty rather than null',
      () async {
        await applyPage(<RemoteChange>[
          noteChange(
            payload: notePayload(overrides: <String, Object?>{'body': null}),
          ),
        ]);

        // `body` is NOT NULL — the Markdown body is the canonical source of truth
        // and a title-only note is legitimate, so it stores an empty document.
        expect((await notes()).single['body'], '');
      },
    );

    testWithEvidence(
      _evidence('009'),
      'then a note with no area is skipped and the healthy change on the same '
      'page still applies',
      () async {
        await applyPage(<RemoteChange>[
          noteChange(
            id: 'broken',
            payload: <String, Object?>{'id': 'broken', 'title': 'No area'},
          ),
          noteChange(id: 'healthy', serverSeq: 11),
        ]);

        // `life_area_id` is NOT NULL and foreign-keyed, so there is no valid row
        // to write. Skipping keeps the rest of the page applying.
        expect(
          (await notes()).map((Map<String, Object?> r) => r['id']),
          unorderedEquals(<Object?>['healthy']),
        );
      },
    );
  });

  group('note deletes and resurrection', () {
    testWithEvidence(
      _evidence('010'),
      'then a tombstone soft-deletes and is idempotent',
      () async {
        await applyPage(<RemoteChange>[noteChange(serverSeq: 1)]);
        final RemoteChange death = noteChange(serverSeq: 7, delete: true);

        await applyPage(<RemoteChange>[death]);
        final List<Map<String, Object?>> first = await notes();
        await applyPage(<RemoteChange>[death]);

        // A deleted note must stay recoverable from trash; a physical delete here
        // would make the requirement unmeetable.
        expect(first.single['deleted_at_utc'], 7);
        expect(first.single['body'], '# Deep Work\n\nSee [[Target]].');
        expect(await notes(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('011'),
      'then an edit after a delete resurrects the note',
      () async {
        await applyPage(<RemoteChange>[noteChange(serverSeq: 1)]);
        await applyPage(<RemoteChange>[noteChange(serverSeq: 7, delete: true)]);

        await applyPage(<RemoteChange>[noteChange(serverSeq: 12)]);

        // A restore on another device arrives as an ordinary upsert. Without
        // clearing the marker the restored note would stay in the trash forever.
        expect((await notes()).single['deleted_at_utc'], isNull);
      },
    );

    testWithEvidence(
      _evidence('012'),
      'then a tombstone for a note this device never saw is a no-op',
      () async {
        await applyPage(<RemoteChange>[
          noteChange(id: 'never-seen', serverSeq: 4, delete: true),
        ]);

        // Conjuring a tombstone shell would inflate every note count and show up
        // as divergence in the local record comparison.
        expect(await notes(), isEmpty);
      },
    );
  });

  // -------------------------------------------------------------------------
  // note_link
  // -------------------------------------------------------------------------

  Map<String, Object?> linkPayload({
    String id = 'link-1',
    Map<String, Object?>? overrides,
  }) => <String, Object?>{
    'id': id,
    'source_note_id': _sourceNoteId,
    'target_note_id': _targetNoteId,
    'target_title': 'Target',
    'normalized_target': 'target',
    'label': 'the target note',
    'source_start': 20,
    'source_end': 30,
    'resolution': 'resolved',
    ...?overrides,
  };

  RemoteChange linkChange({
    String id = 'link-1',
    Map<String, Object?>? payload,
    int serverSeq = 10,
    bool delete = false,
  }) => change(
    entityType: 'note_link',
    id: id,
    payload: payload ?? linkPayload(id: id),
    serverSeq: serverSeq,
    delete: delete,
  );

  group('a pulled note_link lands on the device', () {
    testWithEvidence(
      _evidence('013'),
      'then an insert writes every replicated field',
      () async {
        await applyPage(<RemoteChange>[linkChange(serverSeq: 6)]);

        final Map<String, Object?> row = (await links()).single;
        expect(row['source_note_id'], _sourceNoteId);
        expect(row['target_note_id'], _targetNoteId);
        expect(row['target_title'], 'Target');
        expect(row['normalized_target'], 'target');
        expect(row['label'], 'the target note');
        expect(row['source_start'], 20);
        expect(row['source_end'], 30);
        expect(row['resolution'], 'resolved');
        // The link's creation instant is the server sequence so a backlink list
        // ordered by it reads the same on both devices.
        expect(row['created_at_utc'], 6);
      },
    );

    testWithEvidence(
      _evidence('014'),
      'then re-applying the same change changes nothing',
      () async {
        final RemoteChange link = linkChange();

        await applyPage(<RemoteChange>[link]);
        final List<Map<String, Object?>> first = await links();
        await applyPage(<RemoteChange>[link]);

        expect(await links(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('015'),
      'then a later change wins and does not move created_at',
      () async {
        await applyPage(<RemoteChange>[linkChange(serverSeq: 2)]);

        await applyPage(<RemoteChange>[
          linkChange(
            serverSeq: 4,
            payload: linkPayload(
              overrides: <String, Object?>{
                'source_start': 40,
                'source_end': 52,
                'label': 'moved down the body',
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await links()).single;
        // Editing the body shifts a link's offsets. If the newer offsets did not
        // win, clicking the link would highlight the wrong span of text.
        expect(row['source_start'], 40);
        expect(row['source_end'], 52);
        expect(row['label'], 'moved down the body');
        expect(row['created_at_utc'], 2);
      },
    );

    testWithEvidence(
      _evidence('016'),
      'then a tombstone hard-deletes the link and is idempotent',
      () async {
        await applyPage(<RemoteChange>[linkChange(serverSeq: 1)]);
        final RemoteChange death = linkChange(serverSeq: 5, delete: true);

        await applyPage(<RemoteChange>[death]);
        final List<Map<String, Object?>> first = await links();
        await applyPage(<RemoteChange>[death]);

        // A link is derived from the note body, not authored. Soft-deleting it
        // would leave a backlink pointing at text that no longer contains the
        // link, and the row has no `deleted_at_utc` for a reader to filter on.
        expect(first, isEmpty);
        expect(await links(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('017'),
      'then a hard delete for a link this device never saw is a no-op',
      () async {
        await applyPage(<RemoteChange>[
          linkChange(id: 'never-seen', serverSeq: 3, delete: true),
        ]);

        expect(await links(), isEmpty);
      },
    );
  });

  group('note_link table invariants are satisfied before the write', () {
    testWithEvidence(
      _evidence('018'),
      'then a resolved link with no target is demoted to unresolved',
      () async {
        await applyPage(<RemoteChange>[
          linkChange(
            payload: linkPayload(
              overrides: <String, Object?>{'target_note_id': null},
            ),
          ),
        ]);

        final Map<String, Object?> row = (await links()).single;
        // The paired CHECK makes resolution and target a single fact. Claiming
        // resolved with nothing to open would render a dead link the user cannot
        // fix, and the raw payload would abort the page.
        expect(row['resolution'], 'unresolved');
        expect(row['target_note_id'], isNull);
      },
    );

    testWithEvidence(
      _evidence('019'),
      'then an unresolved link that carries a target is promoted to resolved',
      () async {
        await applyPage(<RemoteChange>[
          linkChange(
            payload: linkPayload(
              overrides: <String, Object?>{'resolution': 'unresolved'},
            ),
          ),
        ]);

        final Map<String, Object?> row = (await links()).single;
        // The presence of a target is the stronger signal: the originating device
        // already bound this link to a specific note.
        expect(row['resolution'], 'resolved');
        expect(row['target_note_id'], _targetNoteId);
      },
    );

    testWithEvidence(
      _evidence('020'),
      'then an ambiguous link keeps no target',
      () async {
        await applyPage(<RemoteChange>[
          linkChange(
            payload: linkPayload(
              overrides: <String, Object?>{
                'resolution': 'ambiguous',
                'target_note_id': null,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await links()).single;
        // Ambiguous means two notes share the title and the user must choose.
        // Silently binding one would pick for them.
        expect(row['resolution'], 'ambiguous');
        expect(row['target_note_id'], isNull);
      },
    );

    testWithEvidence(
      _evidence('021'),
      'then an unknown resolution falls back to unresolved',
      () async {
        await applyPage(<RemoteChange>[
          linkChange(
            payload: linkPayload(
              overrides: <String, Object?>{
                'resolution': 'pending_review',
                'target_note_id': null,
              },
            ),
          ),
        ]);

        // Unresolved is the only state that claims nothing about a target.
        expect((await links()).single['resolution'], 'unresolved');
      },
    );

    testWithEvidence(
      _evidence('022'),
      'then an inverted span is collapsed instead of aborting the page',
      () async {
        await applyPage(<RemoteChange>[
          linkChange(
            payload: linkPayload(
              overrides: <String, Object?>{
                'source_start': 30,
                'source_end': 12,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await links()).single;
        // `source_end >= source_start` is a CHECK. Collapsing to an empty span at
        // the start keeps the link addressable; the next local note write
        // re-derives the real offsets.
        expect(row['source_start'], 30);
        expect(row['source_end'], 30);
      },
    );

    testWithEvidence(
      _evidence('023'),
      'then a missing span defaults to a zero-width span at the start',
      () async {
        await applyPage(<RemoteChange>[
          linkChange(
            payload: linkPayload(
              overrides: <String, Object?>{
                'source_start': null,
                'source_end': null,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await links()).single;
        // Both columns are NOT NULL, so a payload from an older producer that
        // omits them still has to produce a writable row.
        expect(row['source_start'], 0);
        expect(row['source_end'], 0);
      },
    );

    testWithEvidence(
      _evidence('024'),
      'then a link with no source note is skipped and the healthy change on '
      'the same page still applies',
      () async {
        await applyPage(<RemoteChange>[
          linkChange(
            id: 'orphan',
            payload: <String, Object?>{
              'id': 'orphan',
              'target_title': 'Target',
            },
          ),
          linkChange(id: 'healthy', serverSeq: 9),
        ]);

        // Without the source note there is no body the link belongs to, and the
        // composite foreign key would raise — which aborts the page rather than
        // skipping the row.
        expect(
          (await links()).map((Map<String, Object?> r) => r['id']),
          unorderedEquals(<Object?>['healthy']),
        );
      },
    );
  });
}
