/// The `attachment` metadata remote applier (R-NOTE-006, R-SYNC-002, R-SEC-002).
///
/// Three properties, each of which failed somewhere else in this codebase first:
///
///  * **The note parent is guarded.** `attachments` has a composite foreign key to
///    `notes`, and SQLite's `OR IGNORE` does not cover foreign keys — the failure
///    mode that made second-device bootstrap impossible for eleven other tables
///    until each was guarded. An attachment that outruns its note must DEFER, not
///    abort the page.
///  * **A row lands before its file.** The bytes arrive over a separate resumable
///    transfer, so a published row with no local file is the normal state, not an
///    error.
///  * **A key this device already holds is never erased.** A later metadata patch
///    arriving while the keystore is locked carries no wrap, and overwriting a
///    usable key with null would make an already-fetched file unopenable.
///
/// **Validates: Requirements R-NOTE-006, R-SYNC-002, R-SEC-002**
library;

import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/notes/application/attachments/attachment_transfer_queue.dart';
import 'package:forge/features/notes/infrastructure/attachment_remote_applier.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';

import '../../../helpers/evidence.dart';
import '../../schema/schema_test_database.dart';

const String _profileId = 'profile-1';
const String _areaId = 'area-1';
const String _noteId = 'note-1';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-APPLY-ATTACHMENT-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.1'),
  requirements: <RequirementId>[
    RequirementId('R-NOTE-006'),
    RequirementId('R-SYNC-002'),
    RequirementId('R-SEC-002'),
  ],
);

/// Returns a fixed wrap, or null to simulate a locked keystore.
final class _Rewrapper implements AttachmentKeyRewrapper {
  bool available = true;

  @override
  String? wrapForThisDevice(String dataKey) =>
      available ? 'wrapped:$dataKey' : null;
}

void main() {
  late ForgeSchemaDatabase db;
  late DriftUnitOfWork unitOfWork;
  late RemoteApplierRegistry registry;
  late _Rewrapper rewrapper;

  setUp(() async {
    db = openSchemaDatabase();
    await insertProfile(db, id: _profileId);
    await db.customStatement(
      'INSERT INTO life_areas '
      '(id, profile_id, name, normalized_name, rank, is_default, '
      'created_at_utc, updated_at_utc) VALUES (?, ?, ?, ?, ?, 1, 0, 0)',
      <Object?>[_areaId, _profileId, 'Health', 'health', 'a0'],
    );
    await db.customStatement(
      'INSERT INTO notes '
      '(id, profile_id, life_area_id, title, normalized_title, body, '
      'content_hash, rank, created_at_utc, updated_at_utc) '
      "VALUES (?, ?, ?, 'Note', 'note', '', 'seed-hash', 'a0', 0, 0)",
      <Object?>[_noteId, _profileId, _areaId],
    );
    unitOfWork = DriftUnitOfWork(db, activeProfileResolver: () => _profileId);
    rewrapper = _Rewrapper();
    registry = RemoteApplierRegistry(<RemoteApplier>[
      AttachmentApplier(ProfileId(_profileId), rewrapper: rewrapper),
    ]);
  });

  tearDown(() => db.close());

  RemoteChange attachmentChange({
    String id = 'att-1',
    String noteId = _noteId,
    String dataKey = 'a2V5',
    String contentHash = 'deadbeef',
    int byteSize = 1024,
    int serverSeq = 10,
    bool delete = false,
  }) => RemoteChange(
    changeId: 'chg-$id-$serverSeq',
    entityType: 'attachment',
    entityId: id,
    kind: delete ? SyncOperationKind.delete : SyncOperationKind.insert,
    serverSeq: ServerSeq(serverSeq),
    serverVersion: 1,
    tombstone: delete,
    payload: <String, Object?>{
      'id': id,
      'note_id': noteId,
      'display_name': 'photo.png',
      'declared_mime': 'image/png',
      'detected_mime': 'image/png',
      'byte_size': byteSize,
      'content_hash': delete ? '' : contentHash,
      'data_key': delete ? '' : dataKey,
      'cipher_version': 'v1',
      'state': delete ? 'deleted' : 'published',
      if (delete) 'deleted_at_utc': 999,
    },
  );

  Future<void> applyPage(List<RemoteChange> changes) =>
      unitOfWork.transaction<void>(
        (TransactionSession tx) => registry.applyAll(tx, changes),
        origin: WriteOrigin.remoteApply,
      );

  Future<List<Map<String, Object?>>> rows() async {
    final List<QueryRow> found = await db
        .customSelect(
          'SELECT id, note_id, byte_size, content_hash, wrapped_dek, state, '
          'path_token, deleted_at_utc FROM attachments WHERE profile_id = ? '
          'ORDER BY id',
          variables: <Variable<Object>>[Variable<String>(_profileId)],
        )
        .get();
    return found.map((QueryRow r) => r.data).toList();
  }

  testWithEvidence(
    _evidence('APPLIES-METADATA-BEFORE-THE-FILE-EXISTS'),
    'a published attachment lands with its key rewrapped and no local file',
    () async {
      await applyPage(<RemoteChange>[attachmentChange()]);

      final List<Map<String, Object?>> found = await rows();
      expect(found.length, 1);
      expect(found.single['note_id'], _noteId);
      expect(found.single['content_hash'], 'deadbeef');
      // Rewrapped under THIS device's key, so the row keeps the shape it always
      // had rather than storing a raw key.
      expect(found.single['wrapped_dek'], 'wrapped:a2V5');
      expect(found.single['state'], 'published');
      // A deterministic token both devices compute identically, because
      // (profile_id, path_token) is unique.
      expect(found.single['path_token'], 'remote/att-1');
    },
  );

  testWithEvidence(
    _evidence('DEFERS-WHEN-THE-NOTE-HAS-NOT-ARRIVED'),
    'an attachment that outran its note defers instead of aborting the page',
    () async {
      // The failure this guards against is not hypothetical: SQLite's OR IGNORE
      // does not cover foreign keys, so an unguarded insert raises a bare
      // SqliteException and rolls the whole pull page back.
      // `applyAll` RETURNS the rows it could not resolve rather than throwing; the
      // caller decides whether a non-empty return is page-fatal. What matters is
      // that it is a named deferral rather than a raw SqliteException.
      final List<RemoteChange> unresolved = await unitOfWork
          .transaction<List<RemoteChange>>(
            (TransactionSession tx) => registry.applyAll(tx, <RemoteChange>[
              attachmentChange(noteId: 'note-missing'),
            ]),
            origin: WriteOrigin.remoteApply,
          );

      expect(unresolved.length, 1);
      expect(unresolved.single.entityId, 'att-1');
      expect(await rows(), isEmpty);
    },
  );

  testWithEvidence(
    _evidence('A-TOMBSTONE-APPLIES-WITHOUT-A-KEY'),
    'a deletion needs neither key nor hash and keeps the metadata row',
    () async {
      await applyPage(<RemoteChange>[attachmentChange()]);

      await applyPage(<RemoteChange>[
        attachmentChange(delete: true, serverSeq: 20),
      ]);

      final List<Map<String, Object?>> found = await rows();
      // The row is retained so the deletion journal can reconcile file cleanup
      // and a purged file can never resurrect.
      expect(found.length, 1);
      expect(found.single['state'], 'deleted');
      expect(found.single['deleted_at_utc'], 999);
    },
  );

  testWithEvidence(
    _evidence('A-LOCKED-KEYSTORE-STILL-LANDS-THE-ROW'),
    'metadata applies with no wrap when the device key is unavailable',
    () async {
      rewrapper.available = false;

      await applyPage(<RemoteChange>[attachmentChange()]);

      final List<Map<String, Object?>> found = await rows();
      // The user can see the file exists; the transfer queue supplies the wrap
      // later. Throwing here would abort a page carrying unrelated entities.
      expect(found.length, 1);
      // The empty sentinel, because the column is NOT NULL: "no key yet" has to
      // be representable or the row could not land at all.
      expect(found.single['wrapped_dek'], '');
    },
  );

  testWithEvidence(
    _evidence('A-USABLE-KEY-IS-NEVER-ERASED'),
    'a later patch with no wrap does not overwrite a key this device holds',
    () async {
      await applyPage(<RemoteChange>[attachmentChange()]);
      expect((await rows()).single['wrapped_dek'], 'wrapped:a2V5');

      // The same attachment patched again while the keystore is locked. Erasing
      // the wrap would make an already-fetched file permanently unopenable.
      rewrapper.available = false;
      await applyPage(<RemoteChange>[attachmentChange(serverSeq: 30)]);

      expect((await rows()).single['wrapped_dek'], 'wrapped:a2V5');
    },
  );

  testWithEvidence(
    _evidence('REPLAY-IS-IDEMPOTENT'),
    'applying the same change twice leaves one row',
    () async {
      await applyPage(<RemoteChange>[attachmentChange()]);
      await applyPage(<RemoteChange>[attachmentChange()]);

      expect((await rows()).length, 1);
    },
  );

  testWithEvidence(
    _evidence('MALFORMED-IS-SKIPPED'),
    'a payload with no key or hash writes nothing and does not throw',
    () async {
      await applyPage(<RemoteChange>[
        RemoteChange(
          changeId: 'chg-bad',
          entityType: 'attachment',
          entityId: 'att-bad',
          kind: SyncOperationKind.insert,
          serverSeq: ServerSeq(40),
          serverVersion: 1,
          tombstone: false,
          payload: <String, Object?>{'id': 'att-bad', 'note_id': _noteId},
        ),
      ]);

      expect(await rows(), isEmpty);
    },
  );
}
