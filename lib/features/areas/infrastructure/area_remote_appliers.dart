/// Typed remote appliers for the areas feature (R-SYNC-002, R-SYNC-003,
/// R-SYNC-004, R-GEN-002).
///
/// `life_area` is the taxonomy every top-level record hangs off, so it is applied
/// before anything that references it — which is why the areas appliers are
/// registered first in the composition root.
///
/// ## Convergence rules
///
/// Last writer wins, per the replication policy: the change feed is ordered, so
/// applying in order leaves every device on the newest state without asking the
/// user anything.
///
///  * **Duplicate names converge by coexisting.** Two offline devices can each
///    create "Health"; both are real rows with different ids. Schema v16 relaxed
///    `ux_life_areas_name` precisely so the second one is storable — a rejected
///    row would abort the entire pull page, stopping unrelated entities from
///    syncing too. The user merges the two when they notice.
///  * **The single-default invariant is preserved, not relaxed.**
///    `ux_life_areas_default` is still a database constraint, so an incoming
///    default area clears the flag from every other area first. That is the
///    last-writer-wins reading of two devices each choosing a different default.
///  * **Only the server may revive a tombstone.** Every applier routes on the
///    change's `tombstone` flag before writing. Since migration 0010 the server
///    preserves an accepted tombstone across an ordinary patch and reports the
///    resulting state on the feed, so a change that arrives marked live after a
///    delete is an accepted explicit restore replaying the full payload — never
///    an ordinary field edit reviving the row (bugfix clause 2.12).
library;

import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/areas/infrastructure/area_replication_payload.dart';
import 'package:forge/features/areas/infrastructure/life_area_write_repository.dart';
import 'package:forge/features/sync/application/remote_applier.dart';

/// The deterministic timestamp an applier stamps on replicated rows.
///
/// The server sequence, never a local clock: it is assigned once by the server,
/// is identical on every device, and is identical on every replay — so two
/// devices that apply the same change hold byte-identical rows, and re-applying
/// changes nothing. A local clock would make convergence untestable.
int _stamp(RemoteChange change) => change.serverSeq.value;

bool _isDelete(RemoteChange change) =>
    change.tombstone || change.kind == SyncOperationKind.delete;

/// Applies replicated `life_area` changes.
final class LifeAreaApplier implements RemoteApplier {
  const LifeAreaApplier(this.profileId);

  final ProfileId profileId;

  @override
  String get entityType => 'life_area';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    final LifeAreaWriteRepository repo = tx.repositories
        .resolve<LifeAreaWriteRepository>();
    if (_isDelete(change)) {
      await repo.tombstoneReplicated(
        profileId: profileId.value,
        id: change.entityId,
        deletedAtUtc: _stamp(change),
      );
      return;
    }

    final LifeAreaReplicationRow row = AreaReplicationPayload.lifeAreaFrom(
      change.payload,
      fallbackId: change.entityId,
    );
    final int stamp = _stamp(change);

    // Clear the other defaults BEFORE the upsert, not after.
    //
    // `ux_life_areas_default` is a partial unique index over
    // `is_default = 1 AND deleted_at_utc IS NULL`, so inserting a second default
    // and tidying up afterwards would fail on the insert itself. Clearing first
    // is what makes "the later default wins" expressible without relaxing the
    // invariant.
    if (row.isDefault) {
      await repo.clearDefaultExcept(
        profileId: profileId.value,
        keepId: change.entityId,
        nowUtc: stamp,
      );
    }

    await repo.upsertReplicated(
      profileId: profileId.value,
      // The envelope's entity id is authoritative; the payload's copy is only a
      // fallback for a producer that omitted it.
      id: change.entityId,
      name: row.name,
      normalizedName: row.normalizedName,
      rank: row.rank,
      isDefault: row.isDefault,
      archivedAtUtc: row.archivedAtUtc,
      nowUtc: stamp,
    );
  }
}

/// The areas feature's typed remote appliers.
///
/// Registered ahead of every other feature at the composition root: a task, note,
/// goal, or habit row carries a `life_area_id` foreign key, so the area has to
/// exist before its dependents are applied.
List<RemoteApplier> areaRemoteAppliers(ProfileId profileId) => <RemoteApplier>[
  LifeAreaApplier(profileId),
];
