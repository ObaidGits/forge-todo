import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/notes/application/note_link_read_service.dart';
import 'package:forge/features/notes/domain/note_entity_link.dart';

/// Drift-backed [NoteLinkReadService] over the polymorphic `entity_links`
/// table (R-NOTE-002, R-GEN-002).
///
/// Note→entity links are the rows whose `relation = note_reference` and
/// `from_type = note`; the forward direction filters on `from_id` (the note)
/// and the reverse (backlink) direction filters on `to_type/to_id` (the linked
/// entity). Every query is scoped to [profileId]; because a note and its
/// targets always share the same profile, a target id belonging to another
/// profile matches nothing and its backlinks are empty — cross-profile
/// references never surface (R-GEN-002). Reads run against the active local
/// generation, so results are available offline (R-GEN-001).
final class NoteLinkReadRepository implements NoteLinkReadService {
  NoteLinkReadRepository(this._db);

  final ForgeSchemaDatabase _db;

  @override
  Future<List<NoteEntityLink>> linksOf(
    ProfileId profileId,
    NoteId noteId,
  ) async {
    final List<QueryRow> rows = await _db
        .customSelect(
          'SELECT * FROM entity_links WHERE profile_id = ? AND from_type = ? '
          'AND from_id = ? AND relation = ? '
          'ORDER BY to_type ASC, rank ASC, to_id ASC',
          variables: <Variable<Object>>[
            Variable<String>(profileId.value),
            const Variable<String>(noteEntityFromType),
            Variable<String>(noteId.value),
            const Variable<String>(noteEntityRelation),
          ],
        )
        .get();
    return rows.map(_entityLinkFromData).toList(growable: false);
  }

  @override
  Future<List<NoteBacklink>> backlinks(
    ProfileId profileId,
    String targetType,
    String targetId,
  ) async {
    // Join to `notes` so the panel shows a title rather than an opaque id, and
    // exclude trashed notes: their link row is preserved for lossless restore
    // but they are not a live inbound reference (R-NOTE-002, R-GEN-003).
    final List<QueryRow> rows = await _db
        .customSelect(
          'SELECT l.to_id AS to_id, l.from_id AS from_id, '
          'l.created_at_utc AS created_at_utc, n.title AS title '
          'FROM entity_links l '
          'INNER JOIN notes n '
          'ON n.profile_id = l.profile_id AND n.id = l.from_id '
          'WHERE l.profile_id = ? AND l.relation = ? '
          'AND l.to_type = ? AND l.to_id = ? '
          'AND n.deleted_at_utc IS NULL '
          'ORDER BY n.pinned DESC, n.updated_at_utc DESC, l.from_id ASC',
          variables: <Variable<Object>>[
            Variable<String>(profileId.value),
            const Variable<String>(noteEntityRelation),
            Variable<String>(targetType),
            Variable<String>(targetId),
          ],
        )
        .get();
    return rows
        .map(
          (QueryRow r) => NoteBacklink(
            noteId: NoteId(r.data['from_id'] as String),
            title: r.data['title'] as String,
            linkedAtUtc: r.data['created_at_utc'] as int,
          ),
        )
        .toList(growable: false);
  }

  NoteEntityLink _entityLinkFromData(QueryRow r) => NoteEntityLink(
    id: r.data['id'] as String,
    profileId: ProfileId(r.data['profile_id'] as String),
    noteId: NoteId(r.data['from_id'] as String),
    targetType: r.data['to_type'] as String,
    targetId: r.data['to_id'] as String,
    rank: r.data['rank'] as String,
    createdAtUtc: r.data['created_at_utc'] as int,
  );
}
