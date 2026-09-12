/// Batch 3 — the `focus_event` remote applier (R-FOCUS-002, R-FOCUS-003,
/// R-FOCUS-005, R-SYNC-002, R-SYNC-003, R-SYNC-004).
///
/// `focus_events` is the immutable, append-only lifecycle log a focus session's
/// work and pause intervals are projected from. Only the event log replicates —
/// the session row itself carries anchored timer truth (a wall anchor, a
/// monotonic anchor, and a boot session id) that is meaningless on another
/// machine, so the applier writes events against an existing local session and
/// never invents one.
///
/// Two details make this worth pinning:
///
///  * The writer is `INSERT OR IGNORE`. That swallows NOT NULL and CHECK
///    violations *silently* — an unrepaired `event_kind` does not raise, the row
///    simply never arrives and the session's history has a hole in it that no log
///    explains. So every assertion that a repaired row exists is also an assertion
///    that the codec, not SQLite, chose the value.
///  * `boot_session_id` and `wall_at_utc` are NOT NULL but describe the
///    originating device's boot and clock. The applier fills them locally rather
///    than importing values that would let this device's monotonic arithmetic run
///    against another machine's boot.
///
/// **Validates: Requirements R-FOCUS-003, R-FOCUS-005, R-SYNC-002, R-SYNC-003,
/// R-SYNC-004**
library;

import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/focus/infrastructure/focus_remote_appliers.dart';
import 'package:forge/features/focus/infrastructure/focus_repository_factories.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';

import '../../../helpers/evidence.dart';
import '../../schema/schema_test_database.dart';

const String _profileId = 'profile-1';
const String _areaId = 'area-1';
const String _sessionId = 'focus-session-1';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-APPLY-FOCUS-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-FOCUS-003'),
  ],
);

void main() {
  late ForgeSchemaDatabase db;
  late DriftUnitOfWork unitOfWork;
  late RemoteApplierRegistry registry;

  setUp(() async {
    db = openSchemaDatabase();
    await insertProfile(db, id: _profileId);
    await db.customStatement(
      'INSERT INTO life_areas '
      '(id, profile_id, name, normalized_name, rank, is_default, '
      'created_at_utc, updated_at_utc) VALUES (?, ?, ?, ?, ?, 1, 0, 0)',
      <Object?>[_areaId, _profileId, 'Deep work', 'deep work', 'a0'],
    );
    // An event is an inherited-area child of a session through a composite
    // foreign key, so the session is seeded directly. It is stored `completed`
    // rather than `running`: `ux_focus_sessions_open` allows at most one open
    // session per profile, and a terminal session keeps that slot free.
    await db.customStatement(
      'INSERT INTO focus_sessions '
      '(id, profile_id, life_area_id, mode, status, wall_anchor_utc, '
      'monotonic_anchor_micros, boot_session_id, accumulated_duration_sec, '
      'started_at_utc, ended_at_utc, revision, created_at_utc, '
      "updated_at_utc) VALUES (?, ?, ?, 'count_up', 'completed', 1000, 0, "
      "'boot-local', 1500, 1000, 2500, 1, 0, 0)",
      <Object?>[_sessionId, _profileId, _areaId],
    );
    unitOfWork = DriftUnitOfWork(
      db,
      activeProfileResolver: () => _profileId,
      repositoryFactories: focusRepositoryFactories,
    );
    registry = RemoteApplierRegistry(
      focusRemoteAppliers(ProfileId(_profileId)),
    );
  });

  tearDown(() => db.close());

  Future<void> applyPage(List<RemoteChange> changes) =>
      unitOfWork.transaction<void>(
        (TransactionSession tx) => registry.applyAll(tx, changes),
        origin: WriteOrigin.remoteApply,
      );

  Map<String, Object?> payload({
    String id = 'evt-1',
    Map<String, Object?>? overrides,
  }) => <String, Object?>{
    'id': id,
    'session_id': _sessionId,
    'event_kind': 'paused',
    'payload': '{"reason":"interrupted"}',
    'payload_version': 2,
    'occurred_at_utc': 1700000300,
    'supersedes_id': null,
    ...?overrides,
  };

  RemoteChange eventChange({
    String id = 'evt-1',
    Map<String, Object?>? changePayload,
    int serverSeq = 10,
    bool delete = false,
  }) => RemoteChange(
    changeId: 'chg-$id-$serverSeq',
    entityType: 'focus_event',
    entityId: id,
    kind: delete ? SyncOperationKind.delete : SyncOperationKind.insert,
    serverSeq: ServerSeq(serverSeq),
    serverVersion: 1,
    payload: changePayload ?? payload(id: id),
  );

  Future<List<Map<String, Object?>>> events() async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT id, session_id, command_id, event_kind, wall_at_utc, '
          'monotonic_micros, boot_session_id, payload, payload_version, '
          'occurred_at_utc, supersedes_id FROM focus_events '
          'WHERE profile_id = ? ORDER BY id',
          variables: <Variable<Object>>[Variable<String>(_profileId)],
        )
        .get();
    return rows.map((QueryRow r) => r.data).toList(growable: false);
  }

  group('a pulled focus_event lands on the device', () {
    testWithEvidence(
      _evidence('001'),
      'then an insert writes every replicated field',
      () async {
        await applyPage(<RemoteChange>[eventChange()]);

        final Map<String, Object?> row = (await events()).single;
        expect(row['id'], 'evt-1');
        expect(row['session_id'], _sessionId);
        expect(row['event_kind'], 'paused');
        expect(row['payload'], '{"reason":"interrupted"}');
        expect(row['payload_version'], 2);
        expect(row['occurred_at_utc'], 1700000300);
      },
    );

    testWithEvidence(
      _evidence('002'),
      'then the local-only anchors are not imported from the other device',
      () async {
        await applyPage(<RemoteChange>[eventChange()]);

        final Map<String, Object?> row = (await events()).single;
        // `monotonic_micros` and `boot_session_id` describe the originating
        // machine's uptime and boot. Importing them would let this device compute
        // elapsed time against another machine's monotonic origin, which can only
        // produce nonsense — usually a negative or enormous duration.
        expect(row['monotonic_micros'], isNull);
        expect(row['boot_session_id'], '');
        // `wall_at_utc` is NOT NULL and mirrors the event instant, so the log is
        // still orderable without inventing a clock reading.
        expect(row['wall_at_utc'], 1700000300);
        // `command_id` keys the local durable-command receipt and is meaningless
        // here; it also carries a unique index, so importing a foreign value could
        // collide with a real local command.
        expect(row['command_id'], isNull);
      },
    );

    testWithEvidence(
      _evidence('003'),
      'then the event instant is the payload one, not a local clock',
      () async {
        await applyPage(<RemoteChange>[eventChange(serverSeq: 88)]);

        // When the user paused is a fact about the originating device. Restamping
        // it would reorder the log and change the durations the work and pause
        // intervals are projected with.
        expect((await events()).single['occurred_at_utc'], 1700000300);
      },
    );

    testWithEvidence(
      _evidence('004'),
      'then an event with no instant falls back to the server sequence',
      () async {
        await applyPage(<RemoteChange>[
          eventChange(
            serverSeq: 44,
            changePayload: payload(
              overrides: <String, Object?>{'occurred_at_utc': null},
            ),
          ),
        ]);

        final Map<String, Object?> row = (await events()).single;
        // The column is NOT NULL and OR IGNORE would drop the event silently. The
        // server sequence is the only substitute both devices agree on — a local
        // clock would give them different logs for the same feed.
        expect(row['occurred_at_utc'], 44);
        expect(row['wall_at_utc'], 44);
      },
    );

    testWithEvidence(
      _evidence('005'),
      'then re-applying the same change changes nothing',
      () async {
        final RemoteChange event = eventChange();

        await applyPage(<RemoteChange>[event]);
        final List<Map<String, Object?>> first = await events();
        await applyPage(<RemoteChange>[event]);

        // A pull page can be redelivered after a dropped acknowledgement; a replay
        // that appended a second copy would double-count a pause.
        expect(await events(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('006'),
      'then a later change with the same id does not overwrite the first',
      () async {
        await applyPage(<RemoteChange>[eventChange(serverSeq: 1)]);

        await applyPage(<RemoteChange>[
          eventChange(
            serverSeq: 70,
            changePayload: payload(
              overrides: <String, Object?>{
                'event_kind': 'ended',
                'occurred_at_utc': 1800000000,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await events()).single;
        // The log is the audit trail the intervals and the session duration are
        // rebuilt from. A correction is a NEW event that supersedes an old one;
        // rewriting the old one in place would erase that a correction happened and
        // silently change an already-reported duration.
        expect(row['event_kind'], 'paused');
        expect(row['occurred_at_utc'], 1700000300);
      },
    );

    testWithEvidence(
      _evidence('007'),
      'then a delete does not remove the immutable event',
      () async {
        await applyPage(<RemoteChange>[eventChange(serverSeq: 1)]);

        await applyPage(<RemoteChange>[
          eventChange(serverSeq: 5, delete: true),
        ]);

        // There is no `deleted_at_utc` column: undoing a focus action appends an
        // `undone` event rather than removing history.
        expect(await events(), hasLength(1));
      },
    );

    testWithEvidence(
      _evidence('008'),
      'then a correction records the event it supersedes',
      () async {
        await applyPage(<RemoteChange>[
          eventChange(id: 'evt-first', serverSeq: 1),
          eventChange(
            id: 'evt-second',
            serverSeq: 2,
            changePayload: payload(
              id: 'evt-second',
              overrides: <String, Object?>{
                'event_kind': 'corrected',
                'supersedes_id': 'evt-first',
              },
            ),
          ),
        ]);

        final List<Map<String, Object?>> written = await events();
        expect(written, hasLength(2));
        // Without the link a `corrected` event is indistinguishable from an
        // independent second pause, so the interval projection would count both.
        expect(
          written.firstWhere(
            (Map<String, Object?> r) => r['id'] == 'evt-second',
          )['supersedes_id'],
          'evt-first',
        );
      },
    );
  });

  group('the table invariants are satisfied before the write', () {
    testWithEvidence(
      _evidence('009'),
      'then every recognized event kind is preserved',
      () async {
        const List<String> kinds = <String>[
          'started',
          'paused',
          'resumed',
          'ended',
          'cancelled',
          'corrected',
          'undone',
        ];
        int seq = 1;
        await applyPage(<RemoteChange>[
          for (final String kind in kinds)
            eventChange(
              id: 'evt-$kind',
              serverSeq: seq++,
              changePayload: payload(
                id: 'evt-$kind',
                overrides: <String, Object?>{'event_kind': kind},
              ),
            ),
        ]);

        // The applier's accepted set has to match the table's CHECK exactly. A kind
        // the codec rejects is coerced to `started`, which would fabricate a second
        // session start; a kind the table rejects is dropped by OR IGNORE, which
        // loses the event. Either way the interval projection stops matching what
        // the user did.
        expect(
          (await events()).map((Map<String, Object?> r) => r['event_kind']),
          unorderedEquals(kinds),
        );
      },
    );

    testWithEvidence(
      _evidence('010'),
      'then an unknown event kind falls back to started',
      () async {
        await applyPage(<RemoteChange>[
          eventChange(
            changePayload: payload(
              overrides: <String, Object?>{'event_kind': 'snoozed'},
            ),
          ),
        ]);

        // A newer build could add a kind. Passing it through hits the CHECK and OR
        // IGNORE drops the row, leaving the session log with an unexplained gap.
        expect((await events()).single['event_kind'], 'started');
      },
    );

    testWithEvidence(
      _evidence('011'),
      'then a non-positive payload version is lifted to one',
      () async {
        await applyPage(<RemoteChange>[
          eventChange(
            changePayload: payload(
              overrides: <String, Object?>{'payload_version': 0},
            ),
          ),
        ]);

        // The column is NOT NULL and tells a future build how to read the JSON
        // blob; zero identifies no schema at all.
        expect((await events()).single['payload_version'], 1);
      },
    );

    testWithEvidence(
      _evidence('012'),
      'then an event with no payload blob still lands',
      () async {
        await applyPage(<RemoteChange>[
          eventChange(
            changePayload: payload(
              overrides: <String, Object?>{'payload': null},
            ),
          ),
        ]);

        // Most lifecycle events carry no blob at all — a pause is just a pause — so
        // a null must not be treated as a malformed change.
        final Map<String, Object?> row = (await events()).single;
        expect(row['payload'], isNull);
        expect(row['event_kind'], 'paused');
      },
    );

    testWithEvidence(
      _evidence('013'),
      'then an event with no session is skipped and the healthy change on the '
      'same page still applies',
      () async {
        await applyPage(<RemoteChange>[
          eventChange(
            id: 'orphan',
            changePayload: <String, Object?>{
              'id': 'orphan',
              'event_kind': 'started',
            },
          ),
          eventChange(id: 'healthy', serverSeq: 11),
        ]);

        // The session is what carries the Life Area and the timer truth; without it
        // the composite foreign key would raise, and a foreign-key error is NOT
        // swallowed by OR IGNORE — it would abort the whole page.
        expect(
          (await events()).map((Map<String, Object?> r) => r['id']),
          unorderedEquals(<Object?>['healthy']),
        );
      },
    );

    testWithEvidence(
      _evidence('014'),
      'then an event for a session this device has never seen is left for the '
      'page to reject rather than silently invented',
      () async {
        // A session that does not exist locally means the feed is genuinely out of
        // order. The applier does not fabricate a session row to make the write
        // succeed: a synthetic session would carry this device's boot id and a
        // fabricated anchor, and the user would see a focus session they never ran.
        await expectLater(
          applyPage(<RemoteChange>[
            eventChange(
              changePayload: payload(
                overrides: <String, Object?>{'session_id': 'no-such-session'},
              ),
            ),
          ]),
          throwsA(anything),
        );

        expect(await events(), isEmpty);
      },
    );
  });
}
