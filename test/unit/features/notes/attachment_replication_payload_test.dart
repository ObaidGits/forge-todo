/// The attachment replication payload (R-NOTE-006, R-SYNC-002).
///
/// The cases that matter are the refusals. A row missing its key or its hash must
/// not be applied — that would publish a file nobody can open, or one whose
/// integrity cannot be checked — while a *deletion* must stay applicable without
/// either, or a deleted attachment could never replicate.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/notes/application/attachment_replication_payload.dart';

import '../../../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-NOTES-ATTACHMENTREPL-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.1'),
  requirements: <RequirementId>[
    RequirementId('R-NOTE-006'),
    RequirementId('R-SYNC-002'),
  ],
);

/// A well-formed lowercase-hex SHA-256, as a literal because a default
/// parameter value must be a constant expression.
const String _hash =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

AttachmentReplicationRow _row({
  String state = 'published',
  String contentHash = _hash,
  String dataKey = 'aGVsbG8=',
  int byteSize = 1024,
  int? deletedAtUtc,
}) => AttachmentReplicationRow(
  id: 'att-1',
  noteId: 'note-1',
  displayName: 'photo.png',
  declaredMime: 'image/png',
  detectedMime: 'image/png',
  byteSize: byteSize,
  contentHash: contentHash,
  dataKey: dataKey,
  cipherVersion: 'v1',
  state: state,
  deletedAtUtc: deletedAtUtc,
);

void main() {
  testWithEvidence(
    _evidence('ROUND-TRIP'),
    'a published attachment survives encode and decode intact',
    () {
      final AttachmentReplicationRow original = _row();

      final AttachmentReplicationRow? decoded =
          AttachmentReplicationPayload.decode(
            AttachmentReplicationPayload.encode(original),
            fallbackId: 'ignored',
          );

      expect(decoded, isNotNull);
      expect(decoded!.id, 'att-1');
      expect(decoded.noteId, 'note-1');
      expect(decoded.contentHash, original.contentHash);
      expect(decoded.dataKey, original.dataKey);
      expect(decoded.byteSize, 1024);
      expect(decoded.isDeleted, isFalse);
    },
  );

  testWithEvidence(
    _evidence('IDENTITY-IS-NOT-A-CHANGED-FIELD'),
    'id is excluded from changedFields so merge cannot fuse two attachments',
    () {
      expect(
        AttachmentReplicationPayload.changedFields,
        isNot(contains(AttachmentReplicationPayload.idField)),
      );
      expect(
        AttachmentReplicationPayload.changedFields,
        containsAll(<String>[
          AttachmentReplicationPayload.contentHashField,
          AttachmentReplicationPayload.dataKeyField,
          AttachmentReplicationPayload.stateField,
        ]),
      );
    },
  );

  testWithEvidence(
    _evidence('NO-KEY-OR-HASH-IS-NOT-APPLICABLE'),
    'a published row missing its key or hash is refused',
    () {
      // Publishing either would produce a local file that cannot be opened, or
      // one whose integrity can never be checked.
      expect(_row(dataKey: '').isApplicable, isFalse);
      expect(_row(contentHash: '').isApplicable, isFalse);
      // The discriminator: the same row with both present IS applicable, so the
      // assertions above are not passing because everything is refused.
      expect(_row().isApplicable, isTrue);
    },
  );

  testWithEvidence(
    _evidence('A-DELETION-NEEDS-NEITHER'),
    'a deleted row stays applicable with no key and no hash',
    () {
      // A tombstone exists to remove a file. Demanding the material needed to
      // OPEN one would make a deletion unreplicable, leaving deleted attachments
      // alive forever on every other device.
      final AttachmentReplicationRow deleted = _row(
        state: 'deleted',
        contentHash: '',
        dataKey: '',
        deletedAtUtc: 1770000000000000,
      );

      expect(deleted.isDeleted, isTrue);
      expect(deleted.isApplicable, isTrue);
    },
  );

  testWithEvidence(
    _evidence('UNKNOWN-STATE-IS-REFUSED'),
    'a lifecycle state this build does not understand decodes to null',
    () {
      // Guessing could resurrect a purged file.
      expect(
        AttachmentReplicationPayload.decode(<String, Object?>{
          'id': 'att-1',
          'note_id': 'note-1',
          'state': 'quarantined',
          'content_hash': _hash,
          'data_key': 'aGVsbG8=',
          'byte_size': 1,
        }, fallbackId: 'att-1'),
        isNull,
      );
    },
  );

  testWithEvidence(
    _evidence('MALFORMED-YIELDS-NULL'),
    'every unusable payload decodes to null rather than throwing',
    () {
      final Map<String, Map<String, Object?>> bad =
          <String, Map<String, Object?>>{
            'empty': <String, Object?>{},
            'no note': <String, Object?>{'id': 'att-1'},
            'empty note': <String, Object?>{'id': 'att-1', 'note_id': ''},
            'published with no key': <String, Object?>{
              'id': 'att-1',
              'note_id': 'note-1',
              'content_hash': _hash,
            },
            'published with no hash': <String, Object?>{
              'id': 'att-1',
              'note_id': 'note-1',
              'data_key': 'aGVsbG8=',
            },
          };

      for (final MapEntry<String, Map<String, Object?>> e in bad.entries) {
        expect(
          AttachmentReplicationPayload.decode(e.value, fallbackId: ''),
          isNull,
          reason: '${e.key} must decode to null',
        );
      }
    },
  );

  testWithEvidence(
    _evidence('ENTITY-ID-IS-THE-FALLBACK'),
    'a payload omitting the id uses the entity id',
    () {
      final AttachmentReplicationRow? decoded =
          AttachmentReplicationPayload.decode(<String, Object?>{
            'note_id': 'note-1',
            'content_hash': _hash,
            'data_key': 'aGVsbG8=',
            'byte_size': 10,
          }, fallbackId: 'att-from-entity-id');

      expect(decoded, isNotNull);
      expect(decoded!.id, 'att-from-entity-id');
    },
  );

  testWithEvidence(
    _evidence('WIDENED-BYTE-SIZE-IS-TOLERATED'),
    'a byte size widened to a double by a JSON transport still decodes',
    () {
      final AttachmentReplicationRow? decoded =
          AttachmentReplicationPayload.decode(<String, Object?>{
            'id': 'att-1',
            'note_id': 'note-1',
            'content_hash': _hash,
            'data_key': 'aGVsbG8=',
            'byte_size': 2048.0,
          }, fallbackId: 'att-1');

      expect(decoded, isNotNull);
      expect(decoded!.byteSize, 2048);
    },
  );
}
