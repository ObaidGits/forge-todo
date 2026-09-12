/// Typed remote appliers for the notes feature (R-NOTE-001, R-NOTE-002,
/// R-SYNC-002, R-SYNC-003, R-SYNC-004).
///
/// `note` rows are mutable and soft-deleted. `note_link` rows are hard-deleted.
/// Both appliers are idempotent: note upserts key on `(profile_id, id)`, and
/// note_link converges on the natural position key
/// `(profile_id, source_note_id, source_start)` because that pair carries its
/// own UNIQUE index besides `id`.
///
/// content_hash is device-local (manifest override cache) and is never written
/// by the applier; a pull from another device does not clear a local hash.
library;

import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/notes/domain/note_link.dart';
import 'package:forge/features/notes/infrastructure/note_write_repository.dart';
import 'package:forge/features/sync/application/remote_applier.dart';

// ---------------------------------------------------------------------------
// note codec
// ---------------------------------------------------------------------------

/// Decoded `note` wire fields.
final class NoteReplicationRow {
  const NoteReplicationRow({
    required this.id,
    required this.lifeAreaId,
    required this.title,
    required this.body,
    required this.pinned,
    required this.archivedAtUtc,
    required this.rank,
    required this.revision,
  });

  final String id;
  final String lifeAreaId;
  final String title;
  final String? body;
  final bool pinned;
  final int? archivedAtUtc;
  final String rank;
  final int revision;
}

/// Reads replicated `note` payloads.
abstract final class NoteReplicationPayload {
  static NoteReplicationRow? from(
    Map<String, Object?> payload,
    String fallbackId,
  ) {
    final String id = _str(payload['id']) ?? fallbackId;
    final String? lifeAreaId = _str(payload['life_area_id']);
    if (lifeAreaId == null) {
      return null;
    }
    return NoteReplicationRow(
      id: id,
      lifeAreaId: lifeAreaId,
      title: _str(payload['title']) ?? '',
      body: _str(payload['body']),
      pinned: _bool(payload['pinned']) ?? false,
      archivedAtUtc: _int(payload['archived_at_utc']),
      rank: _str(payload['rank']) ?? 'zz',
      revision: _max1(_int(payload['revision']) ?? 1),
    );
  }

  static String? _str(Object? value) =>
      value is String && value.isNotEmpty ? value : null;

  static int? _int(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  static bool? _bool(Object? value) {
    if (value is bool) return value;
    if (value is int) return value != 0;
    if (value is String) return value == '1' || value == 'true';
    return null;
  }

  static int _max1(int v) => v < 1 ? 1 : v;
}

// ---------------------------------------------------------------------------
// note_link codec
// ---------------------------------------------------------------------------

/// Decoded `note_link` wire fields.
final class NoteLinkReplicationRow {
  const NoteLinkReplicationRow({
    required this.id,
    required this.sourceNoteId,
    required this.targetNoteId,
    required this.targetTitle,
    required this.normalizedTarget,
    required this.label,
    required this.sourceStart,
    required this.sourceEnd,
    required this.resolution,
  });

  final String id;
  final String sourceNoteId;
  final String? targetNoteId;
  final String targetTitle;
  final String normalizedTarget;
  final String label;
  final int sourceStart;
  final int sourceEnd;
  final String resolution;
}

/// Reads and repairs replicated `note_link` payloads.
abstract final class NoteLinkReplicationPayload {
  static const Set<String> _resolutions = <String>{
    'resolved',
    'ambiguous',
    'unresolved',
  };

  static NoteLinkReplicationRow? from(
    Map<String, Object?> payload,
    String fallbackId,
  ) {
    final String id = _str(payload['id']) ?? fallbackId;
    final String? sourceNoteId = _str(payload['source_note_id']);
    if (sourceNoteId == null) {
      return null;
    }
    final String? targetNoteId = _str(payload['target_note_id']);
    String resolution = _enumOr(
      payload['resolution'],
      _resolutions,
      'unresolved',
    );
    // resolution='resolved' ↔ target_note_id IS NOT NULL
    if (resolution == 'resolved' && targetNoteId == null) {
      resolution = 'unresolved';
    } else if (resolution != 'resolved' && targetNoteId != null) {
      resolution = 'resolved';
    }
    final int sourceStart = _int(payload['source_start']) ?? 0;
    int sourceEnd = _int(payload['source_end']) ?? sourceStart;
    if (sourceEnd < sourceStart) {
      sourceEnd = sourceStart;
    }
    return NoteLinkReplicationRow(
      id: id,
      sourceNoteId: sourceNoteId,
      targetNoteId: targetNoteId,
      targetTitle: _str(payload['target_title']) ?? '',
      normalizedTarget: _str(payload['normalized_target']) ?? '',
      label: _str(payload['label']) ?? '',
      sourceStart: sourceStart,
      sourceEnd: sourceEnd,
      resolution: resolution,
    );
  }

  /// The replication payload for a `note_link` row.
  ///
  /// Kept next to [from] so producer and applier cannot drift: every key here
  /// is one [from] reads. Emitting the domain field names instead (`target`,
  /// `start`, `end`) would raise nothing at all — [from] would fall back to its
  /// defaults and the receiving device would show a zero-width link with an
  /// empty title pointing nowhere.
  static Map<String, Object?> encode(NoteLink link) => <String, Object?>{
    'id': link.id,
    'source_note_id': link.sourceNoteId.value,
    'target_note_id': link.targetNoteId?.value,
    'target_title': link.targetTitle,
    'normalized_target': link.normalizedTarget,
    'label': link.label,
    'source_start': link.sourceStart,
    'source_end': link.sourceEnd,
    'resolution': link.resolution.wire,
  };

  static String _enumOr(Object? value, Set<String> allowed, String fallback) {
    final String? c = _str(value);
    return c != null && allowed.contains(c) ? c : fallback;
  }

  static String? _str(Object? value) =>
      value is String && value.isNotEmpty ? value : null;

  static int? _int(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }
}

// ---------------------------------------------------------------------------
// Appliers
// ---------------------------------------------------------------------------

/// Applies replicated `note` changes.
final class NoteApplier implements RemoteApplier {
  const NoteApplier(this.profileId);

  final ProfileId profileId;

  @override
  String get entityType => 'note';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    final NoteWriteRepository repo = tx.repositories
        .resolve<NoteWriteRepository>();

    if (change.tombstone || change.kind == SyncOperationKind.delete) {
      await repo.tombstoneReplicated(
        profileId: profileId.value,
        id: change.entityId,
        deletedAtUtc: change.serverSeq.value,
      );
      return;
    }

    final NoteReplicationRow? row = NoteReplicationPayload.from(
      change.payload,
      change.entityId,
    );
    if (row == null) {
      return;
    }
    // `notes` carries a composite FK onto `life_areas (profile_id, id)`, and
    // SQLite's OR IGNORE conflict algorithm does not cover foreign keys, so a
    // note that outran its life area raised a bare SqliteException and rolled the
    // whole page back instead of deferring one row. This is the measured
    // on-device failure `sync.bootstrap.activate.RemoteChangeApplyException.note.
    // SqliteException`: during a first-device staged merge that rollback aborts
    // the entire bootstrap, and because the same note is replayed on every retry
    // the device could never link at all.
    //
    // Deferring instead lets the registry re-run this change after a later row in
    // the same set has installed the area — the identical guard [NoteLinkApplier]
    // below already applies to its own parent.
    if (!await repo.lifeAreaExists(profileId.value, row.lifeAreaId)) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: row.id,
        parentDescription: 'life_area',
      );
    }
    final int stamp = change.serverSeq.value;
    await repo.upsertReplicated(
      profileId: profileId.value,
      id: row.id,
      lifeAreaId: row.lifeAreaId,
      title: row.title,
      body: row.body,
      pinned: row.pinned,
      archivedAtUtc: row.archivedAtUtc,
      rank: row.rank,
      revision: row.revision,
      nowUtc: stamp,
    );
  }
}

/// Applies replicated `note_link` changes (upsert, hard-delete on tombstone).
final class NoteLinkApplier implements RemoteApplier {
  const NoteLinkApplier(this.profileId);

  final ProfileId profileId;

  @override
  String get entityType => 'note_link';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    final NoteWriteRepository repo = tx.repositories
        .resolve<NoteWriteRepository>();

    if (change.tombstone || change.kind == SyncOperationKind.delete) {
      await repo.deleteReplicatedNoteLink(
        profileId: profileId.value,
        id: change.entityId,
      );
      return;
    }

    final NoteLinkReplicationRow? row = NoteLinkReplicationPayload.from(
      change.payload,
      change.entityId,
    );
    if (row == null) {
      return;
    }
    // `note_links` carries a composite FK onto `notes (profile_id, id)`, and
    // SQLite's OR IGNORE conflict algorithm does not cover foreign keys, so a
    // link that outran its source note would raise and roll the whole pull page
    // back instead of skipping one row.
    if (!await repo.noteExists(profileId.value, row.sourceNoteId)) {
      throw DeferredParentException(
        entityType: entityType,
        entityId: row.id,
        parentDescription: 'note',
      );
    }
    await repo.upsertReplicatedNoteLink(
      profileId: profileId.value,
      id: row.id,
      sourceNoteId: row.sourceNoteId,
      targetNoteId: row.targetNoteId,
      targetTitle: row.targetTitle,
      normalizedTarget: row.normalizedTarget,
      label: row.label,
      sourceStart: row.sourceStart,
      sourceEnd: row.sourceEnd,
      resolution: row.resolution,
      nowUtc: change.serverSeq.value,
    );
  }
}

/// The notes feature's typed remote appliers.
List<RemoteApplier> noteRemoteAppliers(ProfileId profileId) => <RemoteApplier>[
  NoteApplier(profileId),
  NoteLinkApplier(profileId),
];
