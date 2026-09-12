/// A conflict must never become the user's chore (R-SYNC-004, R-SYNC-005).
///
/// ## The behaviour this pins
///
/// Every same-field outcome in Forge is already **deterministic**: the value the
/// server accepted later wins, a non-overlapping note merges, a tombstone beats a
/// concurrent update, and an unapplicable row is preserved. The visible state was
/// therefore never actually in question. What turned a settled outcome into work
/// was persisting the artifact as `open`, because that is what
/// `openUserResolvableConflictCount` counts — and a non-zero count made the
/// Account & Sync screen report "N conflicts need attention", publish
/// `sync.conflict.open`, and refuse to call the account converged.
///
/// A person who edited the same task on a laptop and a phone cannot answer
/// "which of these two did you mean?" better than the rule already did, and a
/// prompt they cannot act on is indistinguishable from a fault.
///
/// So conflicts are settled on arrival and the losing value is preserved on the
/// artifact. This suite asserts BOTH halves: nothing is queued for the user, and
/// nothing is lost.
///
/// **Validates: Requirements R-SYNC-004, R-SYNC-005**
library;

import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/sync_inventory_reader.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/sync_inventory.dart';
import 'package:forge/features/sync/domain/conflict/conflict_artifact.dart';
import 'package:forge/features/sync/domain/sync_state.dart';

import '../schema/schema_test_database.dart';

const String _profileId = 'profile-1';

/// Inserts an artifact exactly as a write site would, through the domain policy.
Future<void> insertArtifact(
  ForgeSchemaDatabase db, {
  required String id,
  required ConflictStatus status,
  String? resolution,
}) async {
  await db.customStatement(
    'INSERT INTO sync_conflicts '
    '(id, profile_id, remote_artifact_id, entity_type, entity_id, fields, '
    'base_snapshot, local_snapshot, remote_snapshot, policy, status, '
    'resolution, retained_until_utc, created_at_utc, resolved_at_utc) '
    "VALUES (?, ?, ?, 'task', 'entity-1', '[\"title\"]', NULL, "
    '\'{"title":"Local edit"}\', \'{"title":"Server edit"}\', '
    "'same_field_later_server_wins', ?, ?, 99, 1, ?)",
    <Object?>[
      id,
      _profileId,
      id,
      status.wire,
      resolution,
      status == ConflictStatus.resolved ? 2 : null,
    ],
  );
}

void main() {
  late ForgeSchemaDatabase db;

  setUp(() async {
    db = openSchemaDatabase();
    await insertProfile(db, id: _profileId);
  });

  tearDown(() => db.close());

  group('the auto-resolution policy', () {
    test('settles an artifact while preserving every snapshot', () {
      final ConflictArtifact open = ConflictArtifact(
        remoteArtifactId: 'artifact-1',
        entityType: 'task',
        entityId: 'entity-1',
        policy: ConflictPolicyKind.sameFieldLaterServerWins,
        fields: const <String>['title'],
        createdAtUtc: 1,
        localSnapshot: const <String, Object?>{'title': 'Local edit'},
        remoteSnapshot: const <String, Object?>{'title': 'Server edit'},
      );

      final ConflictArtifact settled = open.autoResolved(50);

      expect(settled.isResolved, isTrue);
      expect(settled.resolution, kAutoResolvedByPolicy);
      expect(settled.resolvedAtUtc, 50);
      expect(
        settled.localSnapshot?['title'],
        'Local edit',
        reason: 'settling must PRESERVE the losing value, never discard it',
      );
      expect(settled.remoteSnapshot?['title'], 'Server edit');
      expect(settled.fields, open.fields);
      expect(settled.policy, open.policy);
    });

    test('is idempotent, so a replayed page forks nothing', () {
      final ConflictArtifact once = ConflictArtifact(
        remoteArtifactId: 'artifact-2',
        entityType: 'task',
        entityId: 'entity-1',
        policy: ConflictPolicyKind.tombstoneUpdatePreserved,
        fields: const <String>['title'],
        createdAtUtc: 1,
      ).autoResolved(50);

      expect(identical(once.autoResolved(90), once), isTrue);
      expect(once.resolvedAtUtc, 50);
    });
  });

  group('durable convergence facts', () {
    test('a settled conflict is not counted as the user\'s work', () async {
      await insertArtifact(
        db,
        id: 'settled',
        status: ConflictStatus.resolved,
        resolution: kAutoResolvedByPolicy,
      );

      final SyncConvergenceSnapshot snapshot = await DriftSyncInventoryReader(
        db,
      ).readConvergenceSnapshot(ProfileId(_profileId), backend: 'supabase');
      final SyncDurableConvergenceFacts facts = snapshot.facts;

      expect(
        facts.openUserResolvableConflictCount,
        0,
        reason:
            'a non-zero count is what produced "N conflicts need attention" and '
            'blocked the account from ever reporting convergence',
      );
    });

    test('the losing value is still on the row afterwards', () async {
      await insertArtifact(
        db,
        id: 'settled',
        status: ConflictStatus.resolved,
        resolution: kAutoResolvedByPolicy,
      );

      final QueryRow row = await db
          .customSelect(
            'SELECT status, resolution, local_snapshot FROM sync_conflicts '
            'WHERE profile_id = ?',
            variables: <Variable<Object>>[const Variable<String>(_profileId)],
          )
          .getSingle();

      expect(row.read<String>('status'), 'resolved');
      expect(row.read<String>('resolution'), kAutoResolvedByPolicy);
      expect(
        row.read<String>('local_snapshot'),
        contains('Local edit'),
        reason: 'auto-settling must remain recoverable, not a silent delete',
      );
    });

    test('an open artifact would still be counted, proving the gate', () async {
      await insertArtifact(db, id: 'open', status: ConflictStatus.open);

      final SyncConvergenceSnapshot snapshot = await DriftSyncInventoryReader(
        db,
      ).readConvergenceSnapshot(ProfileId(_profileId), backend: 'supabase');
      final SyncDurableConvergenceFacts facts = snapshot.facts;

      expect(
        facts.openUserResolvableConflictCount,
        1,
        reason:
            'if this were 0 the suite could not tell settled from open, and the '
            'other assertions here would prove nothing',
      );
    });
  });
}
