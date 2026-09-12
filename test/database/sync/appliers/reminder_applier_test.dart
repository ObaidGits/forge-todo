/// Batch 3 — the `reminder` remote applier (R-NOTIFY-001, R-SYNC-002,
/// R-SYNC-003, R-SYNC-004).
///
/// `reminders` is the one table every aggregate shares, and its owner is
/// polymorphic — there is no foreign key to lean on, so the applier is the only
/// thing standing between a wire payload and five CHECK constraints:
///
///  * `owner_type` and `category` each admit five values;
///  * `trigger_kind` is `absolute` or `offset`;
///  * the trigger form is a strict XOR — an absolute reminder carries
///    `absolute_local` and no `offset_minutes`, an offset reminder the reverse;
///  * `dst_policy` admits two values;
///  * `revision >= 1`.
///
/// The writer is a plain `INSERT ... ON CONFLICT DO UPDATE`, not `INSERT OR
/// IGNORE`, so an unrepaired violation *raises* and aborts the whole pull page —
/// one malformed reminder would stop every unrelated entity on that page from
/// applying. The device-local scheduler projection (`next_fire_at_utc`, `token`,
/// `snoozed_until_utc`, `delivery_status`, `last_diagnostic_code`) is never
/// replicated, so those columns are checked too: importing another device's
/// scheduler state would place a notification against a token this OS never
/// issued.
///
/// **Validates: Requirements R-NOTIFY-001, R-SYNC-002, R-SYNC-003, R-SYNC-004**
library;

import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/notifications/infrastructure/reminder_remote_appliers.dart';
import 'package:forge/features/notifications/infrastructure/reminder_repository_factories.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';

import '../../../helpers/evidence.dart';
import '../../schema/schema_test_database.dart';

const String _profileId = 'profile-1';
const String _areaId = 'area-1';
const String _taskId = 'task-1';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-APPLY-REMINDER-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-NOTIFY-001'),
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
      <Object?>[_areaId, _profileId, 'Health', 'health', 'a0'],
    );
    // A reminder's owner is polymorphic and validated by the owner registry in
    // the writing transaction rather than by a foreign key, but seeding a real
    // owner keeps the payloads honest.
    await db.customStatement(
      'INSERT INTO tasks '
      '(id, profile_id, life_area_id, title, status, priority, rank, '
      'created_at_utc, updated_at_utc) '
      "VALUES (?, ?, ?, 'Take the medicine', 'open', 'none', 'a0', 0, 0)",
      <Object?>[_taskId, _profileId, _areaId],
    );
    unitOfWork = DriftUnitOfWork(
      db,
      activeProfileResolver: () => _profileId,
      repositoryFactories: reminderRepositoryFactories,
    );
    registry = RemoteApplierRegistry(
      reminderRemoteAppliers(ProfileId(_profileId)),
    );
  });

  tearDown(() => db.close());

  Future<void> applyPage(List<RemoteChange> changes) =>
      unitOfWork.transaction<void>(
        (TransactionSession tx) => registry.applyAll(tx, changes),
        origin: WriteOrigin.remoteApply,
      );

  Map<String, Object?> payload({
    String id = 'rem-1',
    Map<String, Object?>? overrides,
  }) => <String, Object?>{
    'id': id,
    'owner_type': 'task',
    'owner_id': _taskId,
    'category': 'task',
    'trigger_kind': 'absolute',
    'absolute_local': '2026-08-05T07:30',
    'offset_minutes': null,
    'timezone_id': 'Asia/Kolkata',
    'dst_policy': 'backward_gap_later_overlap',
    'enabled': true,
    'revision': 4,
    ...?overrides,
  };

  RemoteChange reminderChange({
    String id = 'rem-1',
    Map<String, Object?>? changePayload,
    int serverSeq = 10,
    bool delete = false,
  }) => RemoteChange(
    changeId: 'chg-$id-$serverSeq',
    entityType: 'reminder',
    entityId: id,
    kind: delete ? SyncOperationKind.delete : SyncOperationKind.insert,
    serverSeq: ServerSeq(serverSeq),
    serverVersion: 1,
    payload: changePayload ?? payload(id: id),
  );

  Future<List<Map<String, Object?>>> reminders() async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT id, owner_type, owner_id, category, trigger_kind, '
          'absolute_local, offset_minutes, timezone_id, dst_policy, enabled, '
          'next_fire_at_utc, snoozed_until_utc, token, delivery_status, '
          'last_diagnostic_code, revision, created_at_utc, updated_at_utc, '
          'deleted_at_utc FROM reminders WHERE profile_id = ? ORDER BY id',
          variables: <Variable<Object>>[Variable<String>(_profileId)],
        )
        .get();
    return rows.map((QueryRow r) => r.data).toList(growable: false);
  }

  group('a pulled reminder lands on the device', () {
    testWithEvidence(
      _evidence('001'),
      'then an insert writes every replicated field',
      () async {
        await applyPage(<RemoteChange>[reminderChange(serverSeq: 9)]);

        final Map<String, Object?> row = (await reminders()).single;
        expect(row['owner_type'], 'task');
        expect(row['owner_id'], _taskId);
        expect(row['category'], 'task');
        expect(row['trigger_kind'], 'absolute');
        expect(row['absolute_local'], '2026-08-05T07:30');
        expect(row['offset_minutes'], isNull);
        expect(row['timezone_id'], 'Asia/Kolkata');
        expect(row['dst_policy'], 'backward_gap_later_overlap');
        expect(row['enabled'], 1);
        expect(row['revision'], 4);
        expect(row['deleted_at_utc'], isNull);
      },
    );

    testWithEvidence(
      _evidence('002'),
      'then both timestamps come from the server sequence, not a local clock',
      () async {
        await applyPage(<RemoteChange>[reminderChange(serverSeq: 31)]);

        final Map<String, Object?> row = (await reminders()).single;
        // The two devices must hold identical rows: a local clock would make the
        // same reminder look different on each one and defeat any checksum or
        // manifest comparison built on top.
        expect(row['created_at_utc'], 31);
        expect(row['updated_at_utc'], 31);
      },
    );

    testWithEvidence(
      _evidence('003'),
      'then the scheduler projection is left device-local',
      () async {
        await applyPage(<RemoteChange>[reminderChange()]);

        final Map<String, Object?> row = (await reminders()).single;
        // The OS scheduler owns these. A token or fire instant imported from
        // another device would refer to a notification this OS never placed, so
        // cancellation would silently target nothing.
        expect(row['next_fire_at_utc'], isNull);
        expect(row['token'], isNull);
        expect(row['snoozed_until_utc'], isNull);
        expect(row['last_diagnostic_code'], isNull);
        // Reset to pending so the local rolling-horizon pass re-decides whether
        // to place it.
        expect(row['delivery_status'], 'pending');
      },
    );

    testWithEvidence(
      _evidence('004'),
      'then re-applying the same change changes nothing',
      () async {
        final RemoteChange change = reminderChange();

        await applyPage(<RemoteChange>[change]);
        final List<Map<String, Object?>> first = await reminders();
        await applyPage(<RemoteChange>[change]);

        // A pull page can be redelivered after a dropped acknowledgement.
        expect(await reminders(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('005'),
      'then a later change wins and does not move created_at',
      () async {
        await applyPage(<RemoteChange>[reminderChange(serverSeq: 3)]);

        await applyPage(<RemoteChange>[
          reminderChange(
            serverSeq: 8,
            changePayload: payload(
              overrides: <String, Object?>{
                'absolute_local': '2026-08-05T21:00',
                'enabled': false,
                'revision': 5,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await reminders()).single;
        expect(row['absolute_local'], '2026-08-05T21:00');
        expect(row['enabled'], 0);
        expect(row['revision'], 5);
        expect(row['updated_at_utc'], 8);
        // Creation is a fact that does not change when the row is edited; moving
        // it would reorder any "newest first" listing built on it.
        expect(row['created_at_utc'], 3);
      },
    );

    testWithEvidence(
      _evidence('006'),
      'then a scheduled reminder is reset to pending when it changes',
      () async {
        await applyPage(<RemoteChange>[reminderChange(serverSeq: 1)]);
        // Stand in for the local scheduler having placed the notification.
        await db.customStatement(
          "UPDATE reminders SET delivery_status = 'scheduled', "
          "token = 'os-token-1', next_fire_at_utc = 42 WHERE id = 'rem-1'",
        );

        await applyPage(<RemoteChange>[
          reminderChange(
            serverSeq: 2,
            changePayload: payload(
              overrides: <String, Object?>{
                'absolute_local': '2026-08-06T06:00',
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await reminders()).single;
        // The placed notification is now for the wrong instant. Leaving the row
        // marked `scheduled` would make the reconciler skip it and the reminder
        // would fire at the old time forever.
        expect(row['delivery_status'], 'pending');
      },
    );
  });

  group('the table invariants are satisfied before the write', () {
    testWithEvidence(
      _evidence('007'),
      'then an unknown owner type and category fall back instead of aborting',
      () async {
        await applyPage(<RemoteChange>[
          reminderChange(
            changePayload: payload(
              overrides: <String, Object?>{
                'owner_type': 'meeting',
                'category': 'meeting',
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await reminders()).single;
        // A newer build could add an owner type. Passing it through raises on the
        // CHECK and takes every other entity on the page down with it.
        expect(row['owner_type'], 'task');
        expect(row['category'], 'task');
      },
    );

    testWithEvidence(
      _evidence('008'),
      'then a missing category follows the owner type',
      () async {
        await applyPage(<RemoteChange>[
          reminderChange(
            changePayload: payload(
              overrides: <String, Object?>{
                'owner_type': 'habit',
                'category': null,
              },
            ),
          ),
        ]);

        // Category drives the notification copy and grouping; defaulting it to
        // the owner type keeps a habit reminder from being announced as a task.
        expect((await reminders()).single['category'], 'habit');
      },
    );

    testWithEvidence(
      _evidence('009'),
      'then an unknown DST policy falls back to the forward-gap default',
      () async {
        await applyPage(<RemoteChange>[
          reminderChange(
            changePayload: payload(
              overrides: <String, Object?>{'dst_policy': 'shift_to_noon'},
            ),
          ),
        ]);

        expect(
          (await reminders()).single['dst_policy'],
          'forward_gap_earlier_overlap',
        );
      },
    );

    testWithEvidence(
      _evidence('010'),
      'then an absolute reminder carrying a stray offset keeps only the wall '
      'time',
      () async {
        await applyPage(<RemoteChange>[
          reminderChange(
            changePayload: payload(
              overrides: <String, Object?>{'offset_minutes': -15},
            ),
          ),
        ]);

        final Map<String, Object?> row = (await reminders()).single;
        // The XOR CHECK forbids both forms. `trigger_kind` is what the user chose,
        // so it decides which one survives.
        expect(row['trigger_kind'], 'absolute');
        expect(row['absolute_local'], '2026-08-05T07:30');
        expect(row['offset_minutes'], isNull);
      },
    );

    testWithEvidence(
      _evidence('011'),
      'then an offset reminder drops a stray wall time',
      () async {
        await applyPage(<RemoteChange>[
          reminderChange(
            changePayload: payload(
              overrides: <String, Object?>{
                'trigger_kind': 'offset',
                'offset_minutes': -30,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await reminders()).single;
        expect(row['trigger_kind'], 'offset');
        expect(row['offset_minutes'], -30);
        expect(row['absolute_local'], isNull);
      },
    );

    testWithEvidence(
      _evidence('012'),
      'then a trigger kind that disagrees with the data follows the data',
      () async {
        await applyPage(<RemoteChange>[
          reminderChange(
            changePayload: payload(
              overrides: <String, Object?>{
                'trigger_kind': 'absolute',
                'absolute_local': null,
                'offset_minutes': 20,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await reminders()).single;
        // The kind claims absolute but there is no wall time to fire at. The data
        // that exists is the only thing that can produce a working reminder, so
        // the kind is corrected to match rather than the reminder being dropped.
        expect(row['trigger_kind'], 'offset');
        expect(row['offset_minutes'], 20);
        expect(row['absolute_local'], isNull);
      },
    );

    testWithEvidence(
      _evidence('013'),
      'then an unknown trigger kind still resolves from the data present',
      () async {
        await applyPage(<RemoteChange>[
          reminderChange(
            changePayload: payload(
              overrides: <String, Object?>{'trigger_kind': 'recurring'},
            ),
          ),
        ]);

        final Map<String, Object?> row = (await reminders()).single;
        expect(row['trigger_kind'], 'absolute');
        expect(row['absolute_local'], '2026-08-05T07:30');
      },
    );

    testWithEvidence(
      _evidence('014'),
      'then a non-positive revision is lifted to one',
      () async {
        await applyPage(<RemoteChange>[
          reminderChange(
            changePayload: payload(overrides: <String, Object?>{'revision': 0}),
          ),
        ]);

        // `revision >= 1` is a CHECK and this writer raises rather than ignoring.
        // Without the repair one stale reminder would abort the whole page.
        expect((await reminders()).single['revision'], 1);
      },
    );

    testWithEvidence(
      _evidence('015'),
      'then a missing timezone gains one',
      () async {
        await applyPage(<RemoteChange>[
          reminderChange(
            changePayload: payload(
              overrides: <String, Object?>{'timezone_id': null},
            ),
          ),
        ]);

        // The column is NOT NULL and the wall time is meaningless without a zone.
        expect((await reminders()).single['timezone_id'], 'Etc/UTC');
      },
    );

    testWithEvidence(
      _evidence('016'),
      'then a reminder with no owner or no trigger is skipped and the healthy '
      'change on the same page still applies',
      () async {
        await applyPage(<RemoteChange>[
          reminderChange(
            id: 'no-owner',
            changePayload: <String, Object?>{
              'id': 'no-owner',
              'absolute_local': '2026-08-05T07:30',
            },
          ),
          reminderChange(
            id: 'no-trigger',
            changePayload: <String, Object?>{
              'id': 'no-trigger',
              'owner_id': _taskId,
            },
          ),
          reminderChange(id: 'healthy', serverSeq: 11),
        ]);

        // Proves one bad change cannot abort the page. Otherwise a single
        // malformed reminder would block sync for everything else indefinitely.
        expect(
          (await reminders()).map((Map<String, Object?> r) => r['id']),
          unorderedEquals(<Object?>['healthy']),
        );
      },
    );
  });

  group('deletes and resurrection', () {
    testWithEvidence(
      _evidence('017'),
      'then a tombstone soft-deletes and is idempotent',
      () async {
        await applyPage(<RemoteChange>[reminderChange(serverSeq: 1)]);
        final RemoteChange death = reminderChange(serverSeq: 6, delete: true);

        await applyPage(<RemoteChange>[death]);
        final List<Map<String, Object?>> first = await reminders();
        await applyPage(<RemoteChange>[death]);

        // A soft delete stays recoverable, and the marker is the server sequence
        // so both devices agree on when it died.
        expect(first.single['deleted_at_utc'], 6);
        expect(await reminders(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('018'),
      'then an edit after a delete resurrects the reminder',
      () async {
        await applyPage(<RemoteChange>[reminderChange(serverSeq: 1)]);
        await applyPage(<RemoteChange>[
          reminderChange(serverSeq: 6, delete: true),
        ]);

        await applyPage(<RemoteChange>[reminderChange(serverSeq: 9)]);

        // Tombstones can arrive out of order relative to a restore on another
        // device. If the upsert did not clear the marker, the restored reminder
        // would stay invisible and never fire again.
        expect((await reminders()).single['deleted_at_utc'], isNull);
      },
    );

    testWithEvidence(
      _evidence('019'),
      'then a tombstone for a reminder this device never saw is a no-op',
      () async {
        await applyPage(<RemoteChange>[
          reminderChange(id: 'never-seen', serverSeq: 4, delete: true),
        ]);

        // A delete must not conjure a row. Inserting a tombstone shell would show
        // up in every count and in the local record comparison used to detect
        // divergence.
        expect(await reminders(), isEmpty);
      },
    );
  });
}
