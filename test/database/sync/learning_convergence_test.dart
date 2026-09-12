/// Two-device convergence for the learning family (R-LEARN-001, R-LEARN-002,
/// R-SYNC-002, R-SYNC-003).
///
/// Device A runs real learning commands through the real command bus. Its real
/// `outbox_mutations` rows — the exact bytes push would send — are replayed onto
/// a fresh device B through the real typed appliers, then every replicated table
/// is compared column by column.
///
/// `study_session_event` had an applier but no producer at all, so the
/// study-session lifecycle log was receive-only: the phone held session rows with
/// no history behind them, and a correction's stated reason existed nowhere but
/// on the laptop. Two further defects this shape exposed on first run:
///
///  * `correctStudySession` flips `is_current` on the superseded version locally
///    but only the NEW version was replicated. `ux_study_sessions_current` admits
///    one current row per logical session, and `INSERT OR IGNORE` covers unique
///    indexes — so the correction was silently dropped on arrival and a duration
///    the user fixed on one device never reached the other;
///  * the event applier had no foreign-key guard for `session_id`, and OR IGNORE
///    does not cover foreign keys, so an event ahead of its session aborted the
///    whole page.
///
/// **Validates: Requirements R-LEARN-001, R-LEARN-002, R-SYNC-002, R-SYNC-003**
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/learning/application/learning_commands.dart';
import 'package:forge/features/learning/infrastructure/learning_remote_appliers.dart';
import 'package:forge/features/learning/infrastructure/learning_repository_factories.dart';
import 'package:forge/features/sync/application/remote_applier.dart';

import '../../helpers/evidence.dart';
import '../learning/learning_test_support.dart';
import '../schema/schema_test_database.dart';
import '../tasks/task_test_support.dart';
import 'two_device_convergence_support.dart';

const List<String> _replicatedTables = <String>[
  'courses',
  'learning_items',
  'study_sessions',
  'study_session_events',
];

/// `command_id` names the LOCAL command receipt that produced the event. That
/// receipt does not exist on the receiving device, so the column is deliberately
/// off the wire and the two devices legitimately disagree on it.
const Set<String> _ignoredColumns = <String>{
  'created_at_utc',
  'updated_at_utc',
  'command_id',
};

/// One second in integer UTC microseconds, the platform instant convention.
const int _second = 1000000;

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-CONVERGE-LEARN-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-LEARN-001'),
    RequirementId('R-LEARN-002'),
  ],
);

void main() {
  late LearningHarness deviceA;
  late ForgeSchemaDatabase deviceB;
  late RemoteApplierRegistry appliersB;
  late DriftUnitOfWork unitOfWorkB;
  late String profileId;

  setUp(() async {
    deviceA = await LearningHarness.open();
    profileId = deviceA.profileId.value;

    // Device B is a second, independent database seeded with the same profile
    // and life area only — everything else must arrive by replication.
    deviceB = openSchemaDatabase();
    await insertProfile(deviceB, id: profileId);
    await insertLifeArea(deviceB, profileId, id: deviceA.lifeAreaId.value);
    unitOfWorkB = DriftUnitOfWork(
      deviceB,
      activeProfileResolver: () => profileId,
      repositoryFactories: learningRepositoryFactories,
    );
    appliersB = RemoteApplierRegistry(
      learningRemoteAppliers(ProfileId(profileId)),
    );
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

  Future<List<Map<String, Object?>>> eventsOnB() => tableSnapshot(
    deviceB,
    'study_session_events',
    profileId: profileId,
    orderBy: 'occurred_at_utc, id',
  );

  Future<List<Map<String, Object?>>> sessionsOnB() => tableSnapshot(
    deviceB,
    'study_sessions',
    profileId: profileId,
    orderBy: 'version',
  );

  /// Logs one session against a fresh resource and returns its logical id.
  Future<String> logSession({
    required String seed,
    String? note,
    int minutes = 30,
  }) async {
    final String resourceId = await deviceA.createResource(seed: 'res-$seed');
    final String itemId = await deviceA.addItem(
      resourceId,
      title: 'Chapter one',
      seed: 'item-$seed',
    );
    final Result<CommittedCommandResult> logged = await deviceA.service
        .logStudySession(
          commandId: deviceA.nextCommandId('log-$seed'),
          profileId: deviceA.profileId,
          input: LogStudySessionInput(
            resourceId: resourceId,
            startedAtUtc: 1000 * _second,
            endedAtUtc: (1000 + minutes * 60) * _second,
            itemId: itemId,
            note: note,
          ),
        );
    expect(logged, isA<Success<CommittedCommandResult>>(), reason: '$logged');
    final Map<String, Object?>? row = await deviceA.firstRow(
      'SELECT logical_id FROM study_sessions WHERE profile_id = ? '
      'AND is_current = 1',
      <Object?>[profileId],
    );
    return row!['logical_id']! as String;
  }

  group('a logged study session replicates to a second device', () {
    testWithEvidence(
      _evidence('LOGGED-EVENT-ARRIVES'),
      'the session and its logged event both reach device B',
      () async {
        await logSession(seed: 'a', note: 'Read the intro');

        expect(await replicateAToB(), isEmpty);
        await expectConverged();

        // Stated as explicit values rather than only "equals device A", so a
        // regression that dropped these on BOTH sides could not pass.
        final Map<String, Object?> event = (await eventsOnB()).single;
        expect(event['event_kind'], 'logged');
        expect(event['payload_version'], 1);
        expect(event['occurred_at_utc'], isNotNull);
        expect(event['supersedes_id'], isNull);
        expect(event['session_id'], (await sessionsOnB()).single['id']);
      },
    );

    testWithEvidence(
      _evidence('CORRECTION-SUPERSEDES-ON-B'),
      'a correction lands on device B with exactly one current version',
      () async {
        final String logicalId = await logSession(seed: 'b', minutes: 30);
        final Result<CommittedCommandResult> corrected = await deviceA.service
            .correctStudySession(
              commandId: deviceA.nextCommandId('fix-b'),
              profileId: deviceA.profileId,
              input: CorrectStudySessionInput(
                logicalId: logicalId,
                endedAtUtc: (1000 + 45 * 60) * _second,
                reason: 'Stopped later than logged',
              ),
            );
        expect(
          corrected,
          isA<Success<CommittedCommandResult>>(),
          reason: '$corrected',
        );

        expect(await replicateAToB(), isEmpty);
        await expectConverged();

        // The correction is exactly the row that used to be dropped: under
        // INSERT OR IGNORE it collided with the still-current version 1 and the
        // phone kept showing the wrong duration.
        final List<Map<String, Object?>> sessions = await sessionsOnB();
        expect(sessions, hasLength(2));
        expect(sessions.first['is_current'], 0);
        expect(sessions.last['is_current'], 1);
        expect(sessions.last['duration_sec'], 45 * 60);
        expect(sessions.last['supersedes_id'], sessions.first['id']);
      },
    );

    testWithEvidence(
      _evidence('CORRECTION-REASON-SURVIVES'),
      'the corrected event carries its reason and supersession to device B',
      () async {
        final String logicalId = await logSession(seed: 'c');
        await deviceA.service.correctStudySession(
          commandId: deviceA.nextCommandId('fix-c'),
          profileId: deviceA.profileId,
          input: CorrectStudySessionInput(
            logicalId: logicalId,
            note: const FieldEdit<String>.set('Finished chapter one'),
            reason: 'Forgot the note',
          ),
        );

        expect(await replicateAToB(), isEmpty);
        await expectConverged();

        final List<Map<String, Object?>> events = await eventsOnB();
        expect(events, hasLength(2));
        expect(events.first['event_kind'], 'logged');
        expect(events.last['event_kind'], 'corrected');
        // The reason is the user's own words about why the record changed. A
        // producer emitting the domain field names would have landed this as a
        // second `logged` event with no payload at all.
        expect(events.last['payload'], '{"reason":"Forgot the note"}');
        expect(events.last['supersedes_id'], isNotNull);
        expect(events.last['logical_id'], logicalId);
      },
    );
  });

  group('replication is resilient to delivery order', () {
    testWithEvidence(
      _evidence('REPLAY-IDEMPOTENT'),
      'replaying the whole outbox twice leaves device B unchanged',
      () async {
        final String logicalId = await logSession(seed: 'd');
        await deviceA.service.correctStudySession(
          commandId: deviceA.nextCommandId('fix-d'),
          profileId: deviceA.profileId,
          input: CorrectStudySessionInput(
            logicalId: logicalId,
            endedAtUtc: (1000 + 40 * 60) * _second,
          ),
        );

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
      'an event delivered before its session is retried, not dropped',
      () async {
        final String logicalId = await logSession(seed: 'e');
        await deviceA.service.correctStudySession(
          commandId: deviceA.nextCommandId('fix-e'),
          profileId: deviceA.profileId,
          input: CorrectStudySessionInput(
            logicalId: logicalId,
            endedAtUtc: (1000 + 50 * 60) * _second,
          ),
        );

        // Entity types delivered in reverse (events, then sessions, then items,
        // then courses) while each type keeps its own internal order. Applied
        // as-is every child violates a foreign key, and since OR IGNORE does not
        // cover foreign keys that would abort the whole page.
        expect(await applyToB(_reverseTypeGroups(await outboxOfA())), isEmpty);
        await expectConverged();
      },
    );

    testWithEvidence(
      _evidence('ORPHAN-CHILD-RETURNED-NOT-THROWN'),
      'an event whose session never arrives is returned, so sync cannot wedge',
      () async {
        await logSession(seed: 'f');

        // Throwing here would leave the cursor unadvanced; the same page would be
        // refetched and split identically forever, so one orphan row would cost
        // all future replication.
        final List<RemoteChange> withoutSessions = (await outboxOfA())
            .where((RemoteChange c) => c.entityType != 'study_session')
            .toList();
        final List<RemoteChange> deferred = await applyToB(withoutSessions);

        expect(deferred.map((RemoteChange c) => c.entityType).toSet(), <String>{
          'study_session_event',
        });
        expect(await eventsOnB(), isEmpty);
        // The course itself still applied: one unresolvable child does not hold
        // back the rest of the page.
        expect(
          await tableSnapshot(deviceB, 'courses', profileId: profileId),
          hasLength(1),
        );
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
