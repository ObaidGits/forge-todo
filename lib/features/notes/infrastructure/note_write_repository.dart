import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/transaction_scope.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/notes/domain/note.dart';
import 'package:forge/features/notes/domain/note_link.dart';
import 'package:forge/features/notes/domain/note_rank.dart';
import 'package:forge/features/notes/infrastructure/note_mapper.dart';

/// Transaction-scoped write access to `notes`, `note_links`, and the note's
/// `entity_tags`.
///
/// Created per transaction by the unit of work and resolved from the session
/// repository set inside a command body (design.md §5). The shared [scope]
/// rejects any use after the owning transaction completes.
final class NoteWriteRepository {
  NoteWriteRepository(this.db, this.scope);

  final ForgeSchemaDatabase db;
  final TransactionScope scope;

  Future<Note?> find(String profileId, String noteId) async {
    scope.ensureActive();
    final NoteRow? row =
        await (db.select(db.notes)..where(
              (Notes t) => t.profileId.equals(profileId) & t.id.equals(noteId),
            ))
            .getSingleOrNull();
    return row == null ? null : NoteMapper.fromRow(row);
  }

  Future<void> insert(Note note, {required String normalizedTitle}) async {
    scope.ensureActive();
    await db
        .into(db.notes)
        .insert(NoteMapper.toInsert(note, normalizedTitle: normalizedTitle));
  }

  Future<void> update(Note note, {required String normalizedTitle}) async {
    scope.ensureActive();
    await (db.update(db.notes)..where(
          (Notes t) =>
              t.profileId.equals(note.profileId.value) &
              t.id.equals(note.id.value),
        ))
        .write(NoteMapper.toUpdate(note, normalizedTitle: normalizedTitle));
  }

  /// The highest existing note rank for [profileId] among live notes.
  Future<NoteRank?> lastRank(String profileId) async {
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT rank FROM notes WHERE profile_id = ? '
          'AND deleted_at_utc IS NULL ORDER BY rank DESC, id DESC LIMIT 1',
          variables: <Variable<Object>>[Variable<String>(profileId)],
        )
        .get();
    if (rows.isEmpty) {
      return null;
    }
    return NoteRank(rows.single.data['rank'] as String);
  }

  Future<void> attachTag({
    required String profileId,
    required String noteId,
    required String tagId,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    await db.customStatement(
      'INSERT OR IGNORE INTO entity_tags '
      '(profile_id, entity_type, entity_id, tag_id, created_at_utc) '
      'VALUES (?, ?, ?, ?, ?)',
      <Object?>[profileId, 'note', noteId, tagId, nowUtc],
    );
  }

  /// Replaces the outgoing wiki-link set for [sourceNoteId] with [links],
  /// maintaining the link rows transactionally with the note write
  /// (R-NOTE-003, R-NOTE-004).
  ///
  /// Returns the ids of link rows that were removed and are not among [links],
  /// so the caller can enqueue the matching replication deletes. Every rewrite
  /// mints fresh ids, so without those deletes the other device both keeps a
  /// phantom link out of text that no longer contains it AND hits
  /// `ux_note_links_position` when the replacement arrives for the same
  /// `(source_note_id, source_start)` position.
  Future<List<String>> replaceLinks({
    required String profileId,
    required String sourceNoteId,
    required List<NoteLink> links,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    final List<QueryRow> before = await db
        .customSelect(
          'SELECT id FROM note_links WHERE profile_id = ? '
          'AND source_note_id = ?',
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            Variable<String>(sourceNoteId),
          ],
        )
        .get();
    final Set<String> kept = links.map((NoteLink link) => link.id).toSet();
    await db.customStatement(
      'DELETE FROM note_links WHERE profile_id = ? AND source_note_id = ?',
      <Object?>[profileId, sourceNoteId],
    );
    for (final NoteLink link in links) {
      await db.customStatement(
        'INSERT INTO note_links '
        '(id, profile_id, source_note_id, target_note_id, target_title, '
        'normalized_target, label, source_start, source_end, resolution, '
        'created_at_utc) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
        <Object?>[
          link.id,
          profileId,
          sourceNoteId,
          link.targetNoteId?.value,
          link.targetTitle,
          link.normalizedTarget,
          link.label,
          link.sourceStart,
          link.sourceEnd,
          link.resolution.wire,
          nowUtc,
        ],
      );
    }
    return before
        .map((QueryRow r) => r.data['id'] as String)
        .where((String id) => !kept.contains(id))
        .toList(growable: false);
  }

  /// The normalized title of note [noteId] regardless of trash state, or null
  /// when no such row exists. Used by inbound link re-resolution to recompute
  /// every link that referenced this note's title.
  Future<String?> normalizedTitleOf(String profileId, String noteId) async {
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT normalized_title FROM notes '
          'WHERE profile_id = ? AND id = ?',
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            Variable<String>(noteId),
          ],
        )
        .get();
    if (rows.isEmpty) {
      return null;
    }
    return rows.single.data['normalized_title'] as String?;
  }

  /// Re-resolves every outgoing link whose `normalized_target` equals
  /// [normalizedTarget], recomputing each against the current set of live notes
  /// (R-NOTE-003). Deterministic single-match binds, zero matches become
  /// `unresolved`, multiple matches become `ambiguous`. A link never resolves
  /// to its own source note.
  ///
  /// This is the shared maintenance step invoked in the same commit as the
  /// triggering write when a note is created, renamed, trashed, or restored.
  ///
  /// Returns the repaired link rows in their new state — not just a count — so
  /// the caller can enqueue the matching replication ops. The other device
  /// applies a note upsert without re-resolving anything, so a repair that is
  /// not replicated leaves its links stuck in the pre-repair state there: a
  /// backlink that appeared on this device stays missing on the other one.
  Future<List<NoteLink>> reResolveByNormalizedTarget(
    String profileId,
    String normalizedTarget,
  ) async {
    scope.ensureActive();
    final List<String> candidates = await idsByNormalizedTitle(
      profileId,
      normalizedTarget,
    );
    final List<QueryRow> linkRows = await db
        .customSelect(
          'SELECT * FROM note_links WHERE profile_id = ? '
          'AND normalized_target = ?',
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            Variable<String>(normalizedTarget),
          ],
        )
        .get();

    final List<NoteLink> changed = <NoteLink>[];
    for (final QueryRow row in linkRows) {
      final Map<String, Object?> d = row.data;
      final String linkId = d['id'] as String;
      final String sourceNoteId = d['source_note_id'] as String;
      final List<String> visible = candidates
          .where((String id) => id != sourceNoteId)
          .toList(growable: false);
      final WikiLinkResolution resolution = WikiLinkResolution.classify(
        visible,
      );
      final String? target = resolution == WikiLinkResolution.resolved
          ? visible.single
          : null;
      final String? currentTarget = d['target_note_id'] as String?;
      final String currentResolution = d['resolution'] as String;
      if (currentResolution == resolution.wire && currentTarget == target) {
        continue; // Already correct — leave untouched.
      }
      await db.customUpdate(
        'UPDATE note_links SET target_note_id = ?, resolution = ? '
        'WHERE id = ?',
        variables: <Variable<Object>>[
          if (target == null)
            const Variable<String>(null)
          else
            Variable<String>(target),
          Variable<String>(resolution.wire),
          Variable<String>(linkId),
        ],
        updateKind: UpdateKind.update,
      );
      changed.add(
        NoteLink(
          id: linkId,
          profileId: ProfileId(d['profile_id'] as String),
          sourceNoteId: NoteId(sourceNoteId),
          targetTitle: d['target_title'] as String,
          normalizedTarget: d['normalized_target'] as String,
          label: d['label'] as String,
          sourceStart: d['source_start'] as int,
          sourceEnd: d['source_end'] as int,
          targetNoteId: target == null ? null : NoteId(target),
          resolution: resolution,
        ),
      );
    }
    return changed;
  }

  /// Re-resolves inbound links after note [targetNoteId] is hard-purged: every
  /// link that still pointed at the now-gone note is recomputed by its own
  /// stored `normalized_target` so it deterministically drops to `unresolved`
  /// (or rebinds if another note shares the title). Returns the repaired rows.
  Future<List<NoteLink>> reResolveDanglingTarget(
    String profileId,
    String targetNoteId,
  ) async {
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT DISTINCT normalized_target FROM note_links '
          'WHERE profile_id = ? AND target_note_id = ?',
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            Variable<String>(targetNoteId),
          ],
        )
        .get();
    final List<NoteLink> changed = <NoteLink>[];
    for (final QueryRow row in rows) {
      changed.addAll(
        await reResolveByNormalizedTarget(
          profileId,
          row.data['normalized_target'] as String,
        ),
      );
    }
    return changed;
  }

  /// A single link row by id for the explicit ambiguity-resolution command, or
  /// null when it does not belong to [profileId].
  Future<NoteLink?> findLink(String profileId, String linkId) async {
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT * FROM note_links WHERE profile_id = ? AND id = ?',
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            Variable<String>(linkId),
          ],
        )
        .get();
    if (rows.isEmpty) {
      return null;
    }
    final Map<String, Object?> d = rows.single.data;
    return NoteLink(
      id: d['id'] as String,
      profileId: ProfileId(d['profile_id'] as String),
      sourceNoteId: NoteId(d['source_note_id'] as String),
      targetTitle: d['target_title'] as String,
      normalizedTarget: d['normalized_target'] as String,
      label: d['label'] as String,
      sourceStart: d['source_start'] as int,
      sourceEnd: d['source_end'] as int,
      targetNoteId: d['target_note_id'] == null
          ? null
          : NoteId(d['target_note_id'] as String),
      resolution: WikiLinkResolution.fromWire(d['resolution'] as String?),
    );
  }

  /// Binds link [linkId] to the explicitly chosen [chosenNoteId] (R-NOTE-003
  /// ambiguity resolution). Returns the number of rows changed (0 when the link
  /// was already bound to that target).
  Future<int> bindLinkTarget(
    String profileId,
    String linkId,
    String chosenNoteId,
  ) async {
    scope.ensureActive();
    return db.customUpdate(
      "UPDATE note_links SET target_note_id = ?, resolution = 'resolved' "
      'WHERE profile_id = ? AND id = ?',
      variables: <Variable<Object>>[
        Variable<String>(chosenNoteId),
        Variable<String>(profileId),
        Variable<String>(linkId),
      ],
      updateKind: UpdateKind.update,
    );
  }

  /// True when a `notes` row exists for [noteId], trashed or not.
  ///
  /// This is the foreign-key probe for a replicated `note_link`, whose
  /// composite FK onto `notes (profile_id, id)` a soft-deleted note satisfies
  /// perfectly well — so unlike [liveNoteExists] it must NOT filter on
  /// `deleted_at_utc`. Filtering would defer every link whose source note is
  /// merely in the trash, and those links would then be reported unresolvable
  /// and dropped from the page.
  Future<bool> noteExists(String profileId, String noteId) async {
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT 1 FROM notes WHERE profile_id = ? AND id = ? LIMIT 1',
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            Variable<String>(noteId),
          ],
        )
        .get();
    return rows.isNotEmpty;
  }

  /// True when the note's owning life area exists locally.
  ///
  /// `notes` has a composite foreign key onto `(profile_id, life_area_id)`, and
  /// SQLite's `OR IGNORE` conflict algorithm does not cover foreign keys — so a
  /// note that outran its area raises a bare `SqliteException` and rolls back the
  /// whole page rather than skipping one row. During a first-device staged merge
  /// that rollback aborts the entire bootstrap, permanently: the same note is
  /// replayed on every retry, so the device can never link.
  ///
  /// [NoteLinkApplier] already guarded its `notes` parent this way and said why in
  /// a comment; the note's own `life_areas` parent was left unguarded, which is
  /// the defect this closes.
  Future<bool> lifeAreaExists(String profileId, String lifeAreaId) async {
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT 1 FROM life_areas WHERE profile_id = ? AND id = ? LIMIT 1',
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            Variable<String>(lifeAreaId),
          ],
        )
        .get();
    return rows.isNotEmpty;
  }

  /// True when a live (non-deleted) note [noteId] exists under [profileId].
  Future<bool> liveNoteExists(String profileId, String noteId) async {
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT 1 FROM notes WHERE profile_id = ? AND id = ? '
          'AND deleted_at_utc IS NULL',
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            Variable<String>(noteId),
          ],
        )
        .get();
    return rows.isNotEmpty;
  }

  /// The ids of live notes whose normalized title equals [normalizedTitle],
  /// used for single-match `[[wiki-link]]` resolution. Zero or multiple matches
  /// leave a link unresolved (ambiguity handling is task 5.2).
  Future<List<String>> idsByNormalizedTitle(
    String profileId,
    String normalizedTitle,
  ) async {
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT id FROM notes WHERE profile_id = ? '
          'AND normalized_title = ? AND deleted_at_utc IS NULL ORDER BY id ASC',
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            Variable<String>(normalizedTitle),
          ],
        )
        .get();
    return rows
        .map((QueryRow r) => r.data['id'] as String)
        .toList(growable: false);
  }

  /// The ids of every non-deleted note for [profileId], for the search rebuild
  /// path.
  Future<List<String>> activeIds(String profileId) async {
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT id FROM notes WHERE profile_id = ? '
          'AND deleted_at_utc IS NULL ORDER BY id ASC',
          variables: <Variable<Object>>[Variable<String>(profileId)],
        )
        .get();
    return rows
        .map((QueryRow r) => r.data['id'] as String)
        .toList(growable: false);
  }

  Future<int> currentEpoch(String profileId) async {
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT COALESCE(MAX(epoch), 0) AS e FROM sync_cursors '
          'WHERE profile_id = ?',
          variables: <Variable<Object>>[Variable<String>(profileId)],
        )
        .get();
    return rows.single.data['e'] as int;
  }

  // ---- replication writers -----------------------------------------------

  /// Upserts a replicated note row (last-writer-wins).
  ///
  /// `content_hash` is device-local (manifest override cache) and is never
  /// written here; an incoming change leaves it unchanged.
  /// `normalized_title` mirrors `title` with whitespace/case folding; the
  /// applier computes a simple lower-case fold which is sufficient for
  /// idempotent delivery — the local command service re-resolves links on its
  /// own writes.
  Future<void> upsertReplicated({
    required String profileId,
    required String id,
    required String lifeAreaId,
    required String title,
    required String? body,
    required bool pinned,
    required int? archivedAtUtc,
    required String rank,
    required int revision,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    final String normalizedTitle = title.toLowerCase().trim();
    await db.customStatement(
      'INSERT INTO notes '
      '(id, profile_id, life_area_id, title, normalized_title, body, '
      'content_hash, pinned, archived_at_utc, rank, revision, '
      'created_at_utc, updated_at_utc) '
      "VALUES (?, ?, ?, ?, ?, ?, '', ?, ?, ?, ?, ?, ?) "
      'ON CONFLICT(id) DO UPDATE SET '
      'life_area_id = excluded.life_area_id, '
      'title = excluded.title, '
      'normalized_title = excluded.normalized_title, '
      'body = excluded.body, '
      'pinned = excluded.pinned, '
      'archived_at_utc = excluded.archived_at_utc, '
      'rank = excluded.rank, '
      'revision = excluded.revision, '
      'updated_at_utc = excluded.updated_at_utc, '
      'deleted_at_utc = NULL',
      <Object?>[
        id,
        profileId,
        lifeAreaId,
        title,
        normalizedTitle,
        body ?? '',
        pinned ? 1 : 0,
        archivedAtUtc,
        rank,
        revision,
        nowUtc,
        nowUtc,
      ],
    );
  }

  /// Soft-deletes a replicated note. Idempotent.
  Future<void> tombstoneReplicated({
    required String profileId,
    required String id,
    required int deletedAtUtc,
  }) async {
    scope.ensureActive();
    await db.customStatement(
      'UPDATE notes SET deleted_at_utc = ?, updated_at_utc = ? '
      'WHERE profile_id = ? AND id = ?',
      <Object?>[deletedAtUtc, deletedAtUtc, profileId, id],
    );
  }

  /// Upserts a replicated note_link row, converging on the link's NATURAL
  /// position key `(profile_id, source_note_id, source_start)`.
  ///
  /// A note_link is a real upsert rather than `INSERT OR IGNORE` because the row
  /// IS rewritten in place: [bindLinkTarget] and
  /// [reResolveByNormalizedTarget] both overwrite `target_note_id`/`resolution`
  /// without minting a new id, so ignoring a row this device already has would
  /// leave its resolution state permanently divergent.
  ///
  /// `note_links` also carries `ux_note_links_position` on the natural key
  /// besides `id`, so an id-keyed upsert alone is not enough: two devices that
  /// each rewrite the same note body offline mint different ids for the link at
  /// the same source offset, and the incoming insert then violates that index —
  /// which aborts the whole pull page.
  ///
  /// Resolution mirrors `upsertReplicatedOccurrence`: the surviving id is
  /// `min(localId, remoteId)`. Comparing lexicographically is what converges —
  /// every device applies the same rule to the same pair whatever order the two
  /// ids reach it in, so no device settles on an id another device discarded.
  /// No cascade is needed because nothing references `note_links.id`.
  Future<void> upsertReplicatedNoteLink({
    required String profileId,
    required String id,
    required String sourceNoteId,
    required String? targetNoteId,
    required String targetTitle,
    required String normalizedTarget,
    required String label,
    required int sourceStart,
    required int sourceEnd,
    required String resolution,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    final String? existingId = await _noteLinkIdAtPosition(
      profileId,
      sourceNoteId,
      sourceStart,
    );
    if (existingId != null && existingId != id) {
      final String winner = existingId.compareTo(id) <= 0 ? existingId : id;
      if (winner != existingId) {
        await db.customStatement(
          'UPDATE note_links SET id = ? WHERE profile_id = ? AND id = ?',
          <Object?>[winner, profileId, existingId],
        );
      }
      await db.customStatement(
        'UPDATE note_links SET target_note_id = ?, target_title = ?, '
        'normalized_target = ?, label = ?, source_end = ?, resolution = ? '
        'WHERE profile_id = ? AND id = ?',
        <Object?>[
          targetNoteId,
          targetTitle,
          normalizedTarget,
          label,
          sourceEnd,
          resolution,
          profileId,
          winner,
        ],
      );
      return;
    }
    await db.customStatement(
      'INSERT INTO note_links '
      '(id, profile_id, source_note_id, target_note_id, target_title, '
      'normalized_target, label, source_start, source_end, resolution, '
      'created_at_utc) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) '
      'ON CONFLICT(id) DO UPDATE SET '
      'source_note_id = excluded.source_note_id, '
      'target_note_id = excluded.target_note_id, '
      'target_title = excluded.target_title, '
      'normalized_target = excluded.normalized_target, '
      'label = excluded.label, '
      'source_start = excluded.source_start, '
      'source_end = excluded.source_end, '
      'resolution = excluded.resolution',
      <Object?>[
        id,
        profileId,
        sourceNoteId,
        targetNoteId,
        targetTitle,
        normalizedTarget,
        label,
        sourceStart,
        sourceEnd,
        resolution,
        nowUtc,
      ],
    );
  }

  Future<String?> _noteLinkIdAtPosition(
    String profileId,
    String sourceNoteId,
    int sourceStart,
  ) async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT id FROM note_links WHERE profile_id = ? '
          'AND source_note_id = ? AND source_start = ?',
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            Variable<String>(sourceNoteId),
            Variable<int>(sourceStart),
          ],
        )
        .get();
    return rows.isEmpty ? null : rows.single.data['id'] as String;
  }

  /// Hard-deletes a replicated note_link by id. Idempotent.
  Future<void> deleteReplicatedNoteLink({
    required String profileId,
    required String id,
  }) async {
    scope.ensureActive();
    await db.customStatement(
      'DELETE FROM note_links WHERE profile_id = ? AND id = ?',
      <Object?>[profileId, id],
    );
  }
}
