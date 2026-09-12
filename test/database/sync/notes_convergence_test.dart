/// Two-device convergence for the notes family (R-NOTE-003, R-NOTE-004,
/// R-SYNC-002, R-SYNC-003).
///
/// Device A runs real note commands through the real command bus. Its real
/// `outbox_mutations` rows — the exact bytes push would send — are replayed onto
/// a fresh device B through the real typed appliers, then every replicated table
/// is compared column by column.
///
/// `note_link` had an applier but no producer at all, so wiki-links were
/// receive-only: a note authored on the laptop arrived on the phone with its
/// `[[...]]` spans unrecorded, no backlinks, and nothing to tap. Three further
/// defects this shape exposed on first run:
///
///  * inbound re-resolution (creating or renaming a note repairs links that
///    referenced its title) was never replicated, so a backlink that appeared on
///    one device stayed missing on the other;
///  * `note_links` carries `ux_note_links_position` on `(profile_id,
///    source_note_id, source_start)` besides `id`, and every body rewrite mints
///    fresh ids — so the replacement link collided with the row it replaced;
///  * the applier had no foreign-key guard for `source_note_id`, and OR IGNORE
///    does not cover foreign keys, so a link ahead of its note aborted the page.
///
/// **Validates: Requirements R-NOTE-003, R-NOTE-004, R-SYNC-002, R-SYNC-003**
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/notes/infrastructure/note_remote_appliers.dart';
import 'package:forge/features/notes/infrastructure/note_repository_factories.dart';
import 'package:forge/features/sync/application/remote_applier.dart';

import '../../helpers/evidence.dart';
import '../notes/note_test_support.dart';
import '../schema/schema_test_database.dart';
import '../tasks/task_test_support.dart';
import 'two_device_convergence_support.dart';

const List<String> _replicatedTables = <String>['notes', 'note_links'];

/// `content_hash` is a device-local manifest override cache the applier is
/// forbidden to write, so the two devices legitimately disagree on it.
const Set<String> _ignoredColumns = <String>{
  'created_at_utc',
  'updated_at_utc',
  'content_hash',
};

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-CONVERGE-NOTE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-NOTE-003'),
    RequirementId('R-NOTE-004'),
  ],
);

void main() {
  late NoteHarness deviceA;
  late ForgeSchemaDatabase deviceB;
  late RemoteApplierRegistry appliersB;
  late DriftUnitOfWork unitOfWorkB;
  late String profileId;

  setUp(() async {
    deviceA = await NoteHarness.open();
    profileId = deviceA.profileId.value;

    // Device B is a second, independent database seeded with the same profile
    // and life area only — everything else must arrive by replication.
    deviceB = openSchemaDatabase();
    await insertProfile(deviceB, id: profileId);
    await insertLifeArea(deviceB, profileId, id: deviceA.lifeAreaId.value);
    unitOfWorkB = DriftUnitOfWork(
      deviceB,
      activeProfileResolver: () => profileId,
      repositoryFactories: noteRepositoryFactories,
    );
    appliersB = RemoteApplierRegistry(noteRemoteAppliers(ProfileId(profileId)));
  });

  tearDown(() async {
    await deviceA.close();
    await deviceB.close();
  });

  Future<List<RemoteChange>> applyToB(List<RemoteChange> changes) async {
    late List<RemoteChange> deferred;
    await unitOfWorkB.transaction<void>((TransactionSession session) async {
      deferred = await appliersB.applyAll(session, changes);
    }, origin: WriteOrigin.remoteApply);
    return deferred;
  }

  Future<List<RemoteChange>> outboxOfA() async =>
      asRemoteChanges(await readOutboxWire(deviceA.db, profileId));

  /// Replays every operation currently in device A's outbox onto device B and
  /// returns the changes that could not be applied.
  Future<List<RemoteChange>> replicateAToB() async =>
      applyToB(await outboxOfA());

  Future<void> expectConverged() async {
    for (final String table in _replicatedTables) {
      final String report = describeDivergence(
        table,
        await tableSnapshot(
          deviceA.db,
          table,
          profileId: profileId,
          ignore: _ignoredColumns,
        ),
        await tableSnapshot(
          deviceB,
          table,
          profileId: profileId,
          ignore: _ignoredColumns,
        ),
      );
      expect(report, isEmpty, reason: report);
    }
  }

  Future<List<Map<String, Object?>>> linksOnB() =>
      tableSnapshot(deviceB, 'note_links', profileId: profileId);

  Future<String> firstLinkIdOnA() async {
    final Map<String, Object?>? row = await deviceA.firstRow(
      'SELECT id FROM note_links WHERE profile_id = ? ORDER BY id LIMIT 1',
      <Object?>[profileId],
    );
    return row!['id']! as String;
  }

  group('a wiki-link replicates to a second device', () {
    testWithEvidence(
      _evidence('RESOLVED-LINK-ARRIVES'),
      'a resolved link reaches device B with its target, span and label',
      () async {
        final String target = await deviceA.createNote(
          title: 'Target',
          seed: 'target',
        );
        await deviceA.createNote(
          title: 'Source',
          body: 'See [[Target|the target]] today.',
          seed: 'source',
        );

        expect(await replicateAToB(), isEmpty);
        await expectConverged();

        // Stated as explicit values rather than only "equals device A", so a
        // regression that dropped these on BOTH sides could not pass.
        final Map<String, Object?> link = (await linksOnB()).single;
        expect(link['target_note_id'], target);
        expect(link['resolution'], 'resolved');
        expect(link['target_title'], 'Target');
        expect(link['normalized_target'], 'target');
        expect(link['label'], 'the target');
        expect(link['source_start'], 4);
        expect(link['source_end'], 25);
      },
    );

    testWithEvidence(
      _evidence('UNRESOLVED-LINK-ARRIVES'),
      'a link with no live match arrives unresolved and keeps no target',
      () async {
        await deviceA.createNote(
          title: 'Source',
          body: 'See [[Nothing Here]].',
          seed: 'source',
        );

        expect(await replicateAToB(), isEmpty);
        await expectConverged();

        final Map<String, Object?> link = (await linksOnB()).single;
        expect(link['resolution'], 'unresolved');
        expect(link['target_note_id'], isNull);
        expect(link['normalized_target'], 'nothing here');
      },
    );

    testWithEvidence(
      _evidence('LATER-TARGET-REPAIRS-BOTH-DEVICES'),
      'creating the target afterwards binds the link on device B too',
      () async {
        await deviceA.createNote(
          title: 'Source',
          body: 'See [[Target]].',
          seed: 'source',
        );
        final String target = await deviceA.createNote(
          title: 'Target',
          seed: 'target',
        );

        expect(await replicateAToB(), isEmpty);
        await expectConverged();

        // Device B applies a note upsert without re-resolving anything of its
        // own. Before the repair ops were produced this link stayed unresolved
        // there forever: the backlink existed on the laptop and not on the phone.
        final Map<String, Object?> link = (await linksOnB()).single;
        expect(link['resolution'], 'resolved');
        expect(link['target_note_id'], target);
      },
    );

    testWithEvidence(
      _evidence('RENAME-UNBINDS-ON-BOTH-DEVICES'),
      'renaming the target drops the link to unresolved on device B too',
      () async {
        final String target = await deviceA.createNote(
          title: 'Target',
          seed: 'target',
        );
        await deviceA.createNote(
          title: 'Source',
          body: 'See [[Target]].',
          seed: 'source',
        );
        final Result<CommittedCommandResult> renamed = await deviceA.rename(
          target,
          'Renamed',
          seed: 'rename',
        );
        expect(
          renamed,
          isA<Success<CommittedCommandResult>>(),
          reason: '$renamed',
        );

        expect(await replicateAToB(), isEmpty);
        await expectConverged();

        final Map<String, Object?> link = (await linksOnB()).single;
        expect(link['resolution'], 'unresolved');
        expect(link['target_note_id'], isNull);
      },
    );

    testWithEvidence(
      _evidence('EXPLICIT-CHOICE-REPLICATES'),
      'resolving an ambiguous link replicates the user choice',
      () async {
        final String first = await deviceA.createNote(
          title: 'Target',
          seed: 'target-1',
        );
        await deviceA.createNote(title: 'Target', seed: 'target-2');
        await deviceA.createNote(
          title: 'Source',
          body: 'See [[Target]].',
          seed: 'source',
        );
        await replicateAToB();
        expect((await linksOnB()).single['resolution'], 'ambiguous');

        final Result<CommittedCommandResult> resolved = await deviceA
            .resolveLink(await firstLinkIdOnA(), first, seed: 'resolve');
        expect(
          resolved,
          isA<Success<CommittedCommandResult>>(),
          reason: '$resolved',
        );

        expect(await replicateAToB(), isEmpty);
        await expectConverged();

        // Without the resolve op the other device kept prompting for a choice
        // the user had already made here.
        final Map<String, Object?> link = (await linksOnB()).single;
        expect(link['resolution'], 'resolved');
        expect(link['target_note_id'], first);
      },
    );
  });

  group('editing a note body retires the links it removed', () {
    testWithEvidence(
      _evidence('REMOVED-LINK-DISAPPEARS'),
      'deleting the wiki-link text removes the link on device B',
      () async {
        await deviceA.createNote(title: 'Target', seed: 'target');
        final String source = await deviceA.createNote(
          title: 'Source',
          body: 'See [[Target]].',
          seed: 'source',
        );
        await replicateAToB();
        expect(await linksOnB(), hasLength(1));

        final Result<CommittedCommandResult> edited = await deviceA.editBody(
          source,
          'No links left.',
          seed: 'strip',
        );
        expect(
          edited,
          isA<Success<CommittedCommandResult>>(),
          reason: '$edited',
        );

        expect(await replicateAToB(), isEmpty);
        await expectConverged();

        // A phantom link here would render a backlink out of text that no longer
        // contains it.
        expect(await linksOnB(), isEmpty);
      },
    );

    testWithEvidence(
      _evidence('REPLACEMENT-AT-SAME-OFFSET'),
      'a different link at the same source offset replaces the old row',
      () async {
        await deviceA.createNote(title: 'Target', seed: 'target');
        await deviceA.createNote(title: 'Other', seed: 'other');
        final String source = await deviceA.createNote(
          title: 'Source',
          body: 'See [[Target]].',
          seed: 'source',
        );
        await replicateAToB();

        // The rewrite mints a fresh link id at the SAME `source_start`. Applying
        // the insert ahead of the delete violates `ux_note_links_position`, which
        // OR IGNORE would hide by dropping the remote row and DO UPDATE ON
        // CONFLICT(id) cannot see at all — either way the page aborts or the row
        // is lost.
        final Result<CommittedCommandResult> edited = await deviceA.editBody(
          source,
          'See [[Other]].',
          seed: 'swap',
        );
        expect(
          edited,
          isA<Success<CommittedCommandResult>>(),
          reason: '$edited',
        );

        expect(await replicateAToB(), isEmpty);
        await expectConverged();

        final Map<String, Object?> link = (await linksOnB()).single;
        expect(link['normalized_target'], 'other');
        expect(link['source_start'], 4);
      },
    );
  });

  group('replication is resilient to delivery order', () {
    testWithEvidence(
      _evidence('REPLAY-IDEMPOTENT'),
      'replaying the whole outbox twice leaves device B unchanged',
      () async {
        await deviceA.createNote(title: 'Target', seed: 'target');
        final String source = await deviceA.createNote(
          title: 'Source',
          body: 'See [[Target]].',
          seed: 'source',
        );
        await deviceA.editBody(source, 'Still see [[Target]].', seed: 'edit');

        await replicateAToB();
        final Map<String, List<Map<String, Object?>>> afterFirst =
            <String, List<Map<String, Object?>>>{
              for (final String t in _replicatedTables)
                t: await tableSnapshot(deviceB, t, profileId: profileId),
            };

        // A page can legitimately be re-delivered; appliers must be idempotent.
        await replicateAToB();
        for (final String t in _replicatedTables) {
          final String report = describeDivergence(
            t,
            afterFirst[t]!,
            await tableSnapshot(deviceB, t, profileId: profileId),
          );
          expect(report, isEmpty, reason: report);
        }
        await expectConverged();
      },
    );

    testWithEvidence(
      _evidence('CHILD-BEFORE-PARENT-DEFERS'),
      'a link delivered before its note is retried, not dropped or aborted',
      () async {
        await deviceA.createNote(title: 'Target', seed: 'target');
        await deviceA.createNote(
          title: 'Source',
          body: 'See [[Target]].',
          seed: 'source',
        );

        // Entity types delivered in reverse (links, then notes) while each type
        // keeps its own internal order. Applied as-is every link violates a
        // foreign key, and since OR IGNORE does not cover foreign keys that would
        // abort the whole page.
        expect(await applyToB(_reverseTypeGroups(await outboxOfA())), isEmpty);
        await expectConverged();
      },
    );

    testWithEvidence(
      _evidence('ORPHAN-CHILD-RETURNED-NOT-THROWN'),
      'a link whose note never arrives is returned, so sync cannot wedge',
      () async {
        await deviceA.createNote(title: 'Target', seed: 'target');
        await deviceA.createNote(
          title: 'Source',
          body: 'See [[Target]].',
          seed: 'source',
        );

        // Throwing here would leave the cursor unadvanced; the same page would be
        // refetched and split identically forever, so one orphan row would cost
        // all future replication.
        final List<RemoteChange> withoutNotes = (await outboxOfA())
            .where((RemoteChange c) => c.entityType != 'note')
            .toList();
        final List<RemoteChange> deferred = await applyToB(withoutNotes);

        expect(deferred.map((RemoteChange c) => c.entityType).toSet(), <String>{
          'note_link',
        });
        expect(await linksOnB(), isEmpty);
      },
    );
  });

  group('two devices that minted their own id for the same link position', () {
    /// Rewrites device B's only link row id to [id], standing in for the id
    /// device B minted itself while offline for the same `(source_note_id,
    /// source_start)` position. An id-keyed upsert cannot see that collision.
    Future<void> relabelLinkOnB(String id) => deviceB.customStatement(
      'UPDATE note_links SET id = ? WHERE profile_id = ?',
      <Object?>[id, profileId],
    );

    Future<void> seedOneLink() async {
      await deviceA.createNote(title: 'Target', seed: 'target');
      await deviceA.createNote(
        title: 'Source',
        body: 'See [[Target]].',
        seed: 'source',
      );
      await replicateAToB();
      expect(await linksOnB(), hasLength(1));
    }

    testWithEvidence(
      _evidence('LOWER-REMOTE-ID-WINS'),
      'the remote id wins when it sorts first, and both devices converge',
      () async {
        await seedOneLink();
        // Sorts after device A's generated uuid, so the remote id survives.
        await relabelLinkOnB('zzzz-minted-on-b');

        expect(await replicateAToB(), isEmpty);
        await expectConverged();
      },
    );

    testWithEvidence(
      _evidence('LOWER-LOCAL-ID-WINS'),
      'the local id wins when it sorts first, without aborting the page',
      () async {
        await seedOneLink();
        // Sorts before device A's generated uuid, so the local id survives. The
        // two devices settle on the same id only once B's own insert reaches A;
        // what matters here is that the page applies and the link content is
        // device A's, rather than the unique-index violation that aborted it.
        await relabelLinkOnB('0000-minted-on-b');

        expect(await replicateAToB(), isEmpty);

        final List<Map<String, Object?>> links = await linksOnB();
        expect(links, hasLength(1));
        expect(links.single['id'], '0000-minted-on-b');
        expect(links.single['resolution'], 'resolved');
        expect(links.single['normalized_target'], 'target');
      },
    );
  });
}

/// Re-emits [changes] with the entity-type groups in reverse order of first
/// appearance, each group keeping its internal order.
///
/// This isolates the property under test — recovery from parent/child
/// misordering — from same-row reordering, which is not recoverable by design:
/// two changes to one row are ordered by causality on the server, so reversing
/// those is a corrupted feed rather than a delivery problem.
List<RemoteChange> _reverseTypeGroups(List<RemoteChange> changes) {
  final Map<String, List<RemoteChange>> byType = <String, List<RemoteChange>>{};
  for (final RemoteChange change in changes) {
    byType.putIfAbsent(change.entityType, () => <RemoteChange>[]).add(change);
  }
  return <RemoteChange>[
    for (final String type in byType.keys.toList().reversed) ...byType[type]!,
  ];
}
