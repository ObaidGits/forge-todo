/// Recognizes the one stored intent that may revive an accepted tombstone
/// (bugfix clause 2.12, task 3.15; R-SYNC-004, R-SYNC-008, R-GEN-003).
///
/// The deletion kernel is table-driven: soft-delete, restore, and purge work
/// uniformly for every registered entity, so a restore is enqueued as the single
/// shape `op_kind = patch`, `changed_fields = deleted_at_utc`, payload
/// `{"deleted_at_utc": null}`. Two independent places have to agree on what that
/// shape means:
///
///  * the pull pipeline, which exempts a restore when a pulled tombstone
///    dominates every other unsettled intent for the entity; and
///  * the push serializer, which promotes it to the explicit
///    [SyncOperationKind.restore] wire operation so the server can distinguish
///    it from an ordinary field patch.
///
/// Keeping the predicate here means those two cannot drift apart, and makes the
/// rule testable on its own. The match is deliberately *strict*: a patch that
/// clears `deleted_at_utc` alongside other fields is an ordinary edit that
/// happens to touch the marker, not an explicit restore, and must not revive
/// anything.
library;

/// The local soft-delete marker column, mirrored as a wire field name by the
/// deletion kernel's restore intent.
const String kSyncDeletionField = 'deleted_at_utc';

/// The explicit-restore predicate shared by the pull pipeline and the push
/// serializer.
abstract final class SyncRestoreIntent {
  /// True when [opKind]/[changedFields]/[payload] describe the explicit restore:
  /// a patch that changes exactly [kSyncDeletionField] and clears it.
  ///
  /// [payload] may also carry the row's own `id`, which some producers include
  /// as an identity echo rather than as a changed value.
  static bool isExplicitRestore({
    required String opKind,
    required Iterable<String> changedFields,
    required Map<String, Object?> payload,
  }) {
    if (opKind != 'patch') {
      return false;
    }
    final Set<String> fields = changedFields.toSet();
    if (fields.length != 1 || !fields.contains(kSyncDeletionField)) {
      return false;
    }
    if (!payload.containsKey(kSyncDeletionField) ||
        payload[kSyncDeletionField] != null) {
      return false;
    }
    return payload.keys.every(
      (String key) => key == kSyncDeletionField || key == 'id',
    );
  }
}
