/// Two-device convergence for the focus family (R-FOCUS-001..006, R-SYNC-002,
/// R-SYNC-003).
///
/// Device A runs real commands through the real command bus. Its real
/// `outbox_mutations` rows — the exact bytes push would send — are replayed onto
/// device B through the real typed appliers. Then every replicated table is
/// compared column by column.
///
/// What this caught: the producer enqueues a focus SESSION row (`life_area_id`,
/// `mode`, `preset`, `status`, `accumulated_duration_sec`, …) but stamped it
/// `focus_event`. The `focus_event` applier requires a `session_id` field, which
/// a session payload does not have, so it returned early and wrote nothing —
/// every focus session on the second device simply did not exist.
///
/// It had previously been stamped `focus_session`, which the manifest did not
/// carry, so pushing raised `ReplicationManifestException` and the account
/// screen showed "Linked · needs attention" permanently. Renaming the type
/// string silenced that error without making the payload deliverable, trading a
/// visible failure for invisible data loss. The real fix is to replicate
/// `focus_session` as its own entity, which is what these tests pin.
///
/// **Validates: Requirements R-FOCUS-001, R-FOCUS-003, R-FOCUS-005,
/// R-SYNC-002, R-SYNC-003**
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/focus/application/focus_commands.dart';
import 'package:forge/features/focus/infrastructure/focus_remote_appliers.dart';
import 'package:forge/features/focus/infrastructure/focus_repository_factories.dart';
import 'package:forge/features/sync/application/remote_applier.dart';

import '../../helpers/evidence.dart';
import '../focus/focus_test_support.dart';
import '../schema/schema_test_database.dart';
import '../tasks/task_test_support.dart';
import 'two_device_convergence_support.dart';

/// The device-local columns excluded from a cross-device comparison.
///
/// These are manifest-local-only by design: a monotonic anchor and the boot id
/// naming it measure against a boot that exists on ONE device, and `command_id`
/// references a command receipt stored only there. Comparing them would fail on
/// every row while saying nothing about replicated content — the sentinel the
/// receiver derives instead is asserted directly in
/// TEST-SYNC-CONVERGE-FOCUS-ANCHORS-STAY-LOCAL.
const Set<String> _deviceLocalColumns = <String>{
  'created_at_utc',
  'updated_at_utc',
  'wall_anchor_utc',
  'monotonic_anchor_micros',
  'wall_at_utc',
  'monotonic_micros',
  'boot_session_id',
  'command_id',
};

const List<String> _replicatedTables = <String>[
  'focus_sessions',
  'focus_events',
];

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-CONVERGE-FOCUS-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-FOCUS-001'),
    RequirementId('R-FOCUS-003'),
    RequirementId('R-FOCUS-005'),
  ],
);

void main() {
  late FocusHarness deviceA;
  late ForgeSchemaDatabase deviceB;
  late RemoteApplierRegistry appliersB;
  late DriftUnitOfWork unitOfWorkB;
  late String profileId;

  setUp(() async {
    deviceA = await FocusHarness.open();
    profileId = deviceA.profileId.value;

    // Device B is an independent database seeded with the same profile and life
    // area only. Everything else must arrive by replication.
    deviceB = openSchemaDatabase();
    await insertProfile(deviceB, id: profileId);
    await insertLifeArea(deviceB, profileId, id: 'area-1');
    unitOfWorkB = DriftUnitOfWork(
      deviceB,
      activeProfileResolver: () => profileId,
      repositoryFactories: focusRepositoryFactories,
    );
    appliersB = RemoteApplierRegistry(
      focusRemoteAppliers(ProfileId(profileId)),
    );
  });

  tearDown(() async {
    await deviceA.close();
    await deviceB.close();
  });

  Future<List<RemoteChange>> replicateAToB() async {
    final List<RemoteChange> changes = asRemoteChanges(
      await readOutboxWire(deviceA.db, profileId),
    );
    late List<RemoteChange> deferred;
    await unitOfWorkB.transaction<void>((TransactionSession session) async {
      deferred = await appliersB.applyAll(session, changes);
    }, origin: WriteOrigin.remoteApply);
    return deferred;
  }

  Future<void> expectConverged() async {
    for (final String table in _replicatedTables) {
      final String report = describeDivergence(
        table,
        await tableSnapshot(
          deviceA.db,
          table,
          profileId: profileId,
          ignore: _deviceLocalColumns,
        ),
        await tableSnapshot(
          deviceB,
          table,
          profileId: profileId,
          ignore: _deviceLocalColumns,
        ),
      );
      expect(report, isEmpty, reason: report);
    }
  }

  Future<String> startSession() async {
    final Result<dynamic> started = await deviceA.service.start(
      commandId: deviceA.nextCommandId('start'),
      profileId: deviceA.profileId,
      input: StartFocusSessionInput.countUp(
        lifeAreaId: deviceA.lifeAreaId.value,
      ),
    );
    expect(started, isA<Success<dynamic>>(), reason: '$started');
    final Map<String, Object?>? row = await deviceA.firstRow(
      'SELECT id FROM focus_sessions WHERE profile_id = ? '
      'ORDER BY started_at_utc DESC LIMIT 1',
      <Object?>[profileId],
    );
    return row!['id']! as String;
  }

  group('a focus session replicates to a second device', () {
    testWithEvidence(
      _evidence('START'),
      'starting a session puts the session row on device B',
      () async {
        await startSession();

        expect(await replicateAToB(), isEmpty);
        // Before the fix device B had zero rows here: the payload was stamped
        // `focus_event`, and that applier drops anything without `session_id`.
        expect(
          await tableSnapshot(deviceB, 'focus_sessions', profileId: profileId),
          hasLength(1),
        );
        await expectConverged();
      },
    );

    testWithEvidence(
      _evidence('SESSION-FIELDS-SURVIVE'),
      'the replicated session keeps its mode, area and status',
      () async {
        await startSession();
        await replicateAToB();

        final Map<String, Object?> session = (await tableSnapshot(
          deviceB,
          'focus_sessions',
          profileId: profileId,
        )).single;
        // Explicit values, so a regression that dropped these on both sides
        // could not pass by agreeing on nothing.
        expect(session['life_area_id'], 'area-1');
        expect(session['mode'], 'count_up');
        expect(session['status'], 'running');
      },
    );

    testWithEvidence(
      _evidence('END-CONVERGES'),
      'ending a session converges its status and accumulated duration',
      () async {
        final String sessionId = await startSession();
        deviceA.monotonic.advance(const Duration(minutes: 25));
        deviceA.clock.advance(const Duration(minutes: 25));
        final Result<dynamic> ended = await deviceA.service.end(
          commandId: deviceA.nextCommandId('end'),
          profileId: deviceA.profileId,
          input: EndFocusSessionInput(sessionId: sessionId),
        );
        expect(ended, isA<Success<dynamic>>(), reason: '$ended');

        expect(await replicateAToB(), isEmpty);
        await expectConverged();

        final Map<String, Object?> session = (await tableSnapshot(
          deviceB,
          'focus_sessions',
          profileId: profileId,
        )).single;
        // `ended` is the EVENT kind; the session's own status is `completed`.
        expect(session['status'], 'completed');
        expect(session['ended_at_utc'], isNotNull);
      },
    );

    testWithEvidence(
      _evidence('ANCHORS-STAY-LOCAL'),
      'the timer anchors are re-derived locally, not copied from device A',
      () async {
        await startSession();
        await replicateAToB();

        final Map<String, Object?> session = (await tableSnapshot(
          deviceB,
          'focus_sessions',
          profileId: profileId,
          ignore: const <String>{},
        )).single;
        // Copying device A's boot id would make the elapsed-time policy believe
        // the monotonic anchor belongs to THIS boot and measure a segment against
        // an epoch that never existed here, silently inventing focus time. The
        // sentinel forces the wall-clock fallback instead (R-FOCUS-002).
        expect(session['boot_session_id'], 'remote');
        expect(session['monotonic_anchor_micros'], 0);
      },
    );

    testWithEvidence(
      _evidence('OPEN-SESSION-COLLISION'),
      'an incoming running session closes the local one instead of aborting',
      () async {
        // Device B already has its own running session, started while offline.
        // `ux_focus_sessions_open` permits only one running/paused session per
        // profile, so inserting device A's would violate that partial unique
        // index and roll back the whole pull page — every unrelated entity on it
        // included.
        await deviceB.customStatement(
          'INSERT INTO focus_sessions '
          '(id, profile_id, life_area_id, mode, status, wall_anchor_utc, '
          'monotonic_anchor_micros, boot_session_id, '
          'accumulated_duration_sec, started_at_utc, revision, '
          'created_at_utc, updated_at_utc) '
          "VALUES ('local-open', ?, 'area-1', 'count_up', 'running', 10, 0, "
          "'boot-b', 120, 10, 1, 10, 10)",
          <Object?>[profileId],
        );

        await startSession();
        expect(await replicateAToB(), isEmpty);

        final List<Map<String, Object?>> sessions = await tableSnapshot(
          deviceB,
          'focus_sessions',
          profileId: profileId,
          ignore: _deviceLocalColumns,
          orderBy: 'id',
        );
        expect(sessions, hasLength(2));
        final Map<String, Object?> local = sessions.firstWhere(
          (Map<String, Object?> r) => r['id'] == 'local-open',
        );
        // Closed as `completed`, not `cancelled`: the work really happened, and
        // its 120 accumulated seconds are the user's time. Discarding them to
        // satisfy an index would delete something the user did.
        expect(local['status'], 'completed');
        expect(local['accumulated_duration_sec'], 120);
        expect(local['ended_at_utc'], isNotNull);
        // The later change takes the live slot (Policy A).
        final Map<String, Object?> arrived = sessions.firstWhere(
          (Map<String, Object?> r) => r['id'] != 'local-open',
        );
        expect(arrived['status'], 'running');
      },
    );

    testWithEvidence(
      _evidence('REPLAY-IDEMPOTENT'),
      'replaying the whole outbox twice leaves device B unchanged',
      () async {
        final String sessionId = await startSession();
        deviceA.monotonic.advance(const Duration(minutes: 5));
        deviceA.clock.advance(const Duration(minutes: 5));
        await deviceA.service.end(
          commandId: deviceA.nextCommandId('end'),
          profileId: deviceA.profileId,
          input: EndFocusSessionInput(sessionId: sessionId),
        );

        await replicateAToB();
        final List<Map<String, Object?>> afterFirst = await tableSnapshot(
          deviceB,
          'focus_sessions',
          profileId: profileId,
          ignore: _deviceLocalColumns,
        );

        // A page can legitimately be re-delivered; appliers must be idempotent.
        await replicateAToB();
        final String report = describeDivergence(
          'focus_sessions',
          afterFirst,
          await tableSnapshot(
            deviceB,
            'focus_sessions',
            profileId: profileId,
            ignore: _deviceLocalColumns,
          ),
        );
        expect(report, isEmpty, reason: report);
        await expectConverged();
      },
    );
  });
}
