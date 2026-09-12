/// The remote applier for `settings_portable` (R-SYNC-002, R-SYNC-003).
///
/// `settings_portable` is a replication **class over rows in `settings`**, not a
/// table of its own — the server has allowlisted the type since migration 0001 and
/// the client manifest has declared it just as long, but nothing ever produced a
/// row for it. This is one half of populating that contract.
///
/// ## The wire entity id is the settings key
///
/// A settings row has no surrogate id: its identity is `(profile_id,
/// setting_key)`, and the profile is implied by the account. So the key *is* the
/// entity id, which makes two devices editing the same preference a conflict on
/// one entity — exactly what the existing per-field machinery is for — rather
/// than two unrelated rows that both survive.
///
/// ## An unknown or non-portable key is skipped, never applied
///
/// The classification is a security boundary: `sync.content_key.envelopes.v1` is a
/// real settings row holding wrapped key material. A change naming it must not be
/// applied even though the server accepted it, because the server is not the
/// authority on what this device considers private. Skipping (rather than
/// throwing) keeps one bad change from aborting a page carrying unrelated
/// entities — the same rule `EntityLinkApplier` follows for a malformed link.
library;

import 'package:forge/app/infrastructure/database/repositories/portable_settings_write_repository.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/settings/application/portable_settings_payload.dart';
import 'package:forge/features/settings/domain/settings_replication.dart';
import 'package:forge/features/sync/application/remote_applier.dart';

/// Applies replicated portable settings rows.
final class SettingsPortableApplier implements RemoteApplier {
  const SettingsPortableApplier(this.profileId);

  final ProfileId profileId;

  @override
  String get entityType => SettingsReplication.entityType;

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    // The key comes from the payload when present, falling back to the entity id.
    // They are the same thing by construction; carrying it in the payload as well
    // means a change stays readable in a conflict artifact, where the entity id is
    // not necessarily to hand.
    final PortableSettingChange? decoded = PortableSettingsPayload.decode(
      change.payload,
      fallbackKey: change.entityId,
    );
    if (decoded == null) {
      return;
    }
    if (!SettingsReplication.isPortable(decoded.settingKey)) {
      // Either a key this build does not know, or one it deliberately keeps
      // device-private. Both are "not ours to write".
      return;
    }

    final PortableSettingsWriteRepository repo = tx.repositories
        .resolve<PortableSettingsWriteRepository>();

    if (change.tombstone || change.kind == SyncOperationKind.delete) {
      // A settings row is a preference, and there is no "deleted preference" —
      // absence means "use the default". Rather than delete the row (which would
      // make the local default win and then immediately be re-replicated by the
      // other device), a delete is ignored. Nothing in the app produces one.
      return;
    }

    await repo.applyReplicated(
      profileId: profileId.value,
      settingKey: decoded.settingKey,
      schemaVersion: decoded.schemaVersion,
      value: decoded.value,
      // Server order, so two devices converge on identical rows and a replay is a
      // no-op rather than a bump.
      updatedAtUtc: change.serverSeq.value,
    );
  }
}
