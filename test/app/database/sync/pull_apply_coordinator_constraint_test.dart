/// Tasks 3.7/3.8 regressions for contiguous pull rollback and redacted
/// evidence.
///
/// Valid pages still commit atomically. A constraint or unsupported required
/// applier never creates a committed prefix: domain effects, applied markers,
/// and page-end cursor all remain at exact pre-page state. The synthetic
/// constraint does not identify screenshot cause; that remains **Not
/// reproduced**.
///
/// **Validates: Requirements 1.6, 1.8, 2.6, 2.8, 2.12, 3.3, 3.12**
library;

import 'package:drift/drift.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/sync/pull_apply_coordinator.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/application/sync_serialization.dart';
import 'package:forge/features/sync/application/sync_transport.dart';
import 'package:forge/features/sync/domain/local_store_error_code.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';
import 'package:sqlite3/common.dart' as sqlite;

import '../../../database/schema/schema_test_database.dart';

const String _profileId = 'profile-1';
const String _backend = 'supabase';

final class _AlwaysSucceedApplier implements RemoteApplier {
  _AlwaysSucceedApplier(this._db, this._entityType);

  final ForgeSchemaDatabase _db;
  final String _entityType;

  @override
  String get entityType => _entityType;

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    await _db.customStatement(
      'INSERT INTO tags (id, profile_id, normalized_name, display_name, '
      'created_at_utc, updated_at_utc) VALUES (?, ?, ?, ?, 0, 0) '
      'ON CONFLICT(id) DO NOTHING',
      <Object?>[change.entityId, _profileId, 'n', 'D'],
    );
  }
}

final class _ConstraintViolatingApplier implements RemoteApplier {
  @override
  String get entityType => 'bad_entity';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    throw sqlite.SqliteException(
      extendedResultCode: 275,
      message: 'CHECK constraint failed: revision >= 1',
    );
  }
}

RemoteChange _change({
  required String entityType,
  required String entityId,
  required int serverSeq,
}) => RemoteChange(
  changeId: 'chg-$entityId',
  entityType: entityType,
  entityId: entityId,
  kind: SyncOperationKind.insert,
  serverSeq: ServerSeq(serverSeq),
  serverVersion: 1,
  payload: const <String, Object?>{},
);

TranslatedPullPage _page({
  required SyncCursor previousCursor,
  required List<RemoteChange> changes,
  required String nextToken,
}) {
  final int toSeq = previousCursor.serverSeq.value + changes.length;
  final PullPage pullPage = PullPage(
    remoteProfileId: RemoteProfileId(_profileId),
    epoch: previousCursor.epoch,
    fromSeq: previousCursor.serverSeq,
    toSeq: ServerSeq(toSeq),
    changes: changes,
    nextCursor: SyncCursor(
      epoch: previousCursor.epoch,
      serverSeq: ServerSeq(toSeq),
      opaqueToken: nextToken,
    ),
  );
  return TranslatedPullPage(
    localProfileId: ProfileId(_profileId),
    decision: CursorAdvanceDecision.apply,
    changes: changes,
    page: pullPage,
    previousCursor: previousCursor,
  );
}

final class _FixedClock implements Clock {
  @override
  DateTime utcNow() => DateTime.utc(2024, 6, 1, 12);

  @override
  String timezoneId() => 'UTC';
}

final class _Snapshot {
  const _Snapshot({
    required this.tags,
    required this.appliedMarkers,
    required this.cursor,
  });

  final int tags;
  final int appliedMarkers;
  final SyncCursor cursor;

  @override
  bool operator ==(Object other) =>
      other is _Snapshot &&
      other.tags == tags &&
      other.appliedMarkers == appliedMarkers &&
      other.cursor == cursor;

  @override
  int get hashCode => Object.hash(tags, appliedMarkers, cursor);
}

Future<int> _count(ForgeSchemaDatabase db, String table) async {
  final List<QueryRow> rows = await db
      .customSelect('SELECT COUNT(*) AS n FROM $table')
      .get();
  return rows.single.read<int>('n');
}

Future<SyncCursor> _readCursor(ForgeSchemaDatabase db) async {
  final List<QueryRow> rows = await db
      .customSelect(
        'SELECT epoch, server_seq, cursor FROM sync_cursors '
        'WHERE profile_id = ? AND backend = ?',
        variables: <Variable<Object>>[
          Variable<String>(_profileId),
          Variable<String>(_backend),
        ],
      )
      .get();
  if (rows.isEmpty) {
    return SyncCursor.initial();
  }
  final QueryRow row = rows.single;
  return SyncCursor(
    epoch: SnapshotEpoch(row.read<int>('epoch')),
    serverSeq: ServerSeq(row.read<int?>('server_seq') ?? 0),
    opaqueToken: row.read<String?>('cursor'),
  );
}

Future<_Snapshot> _snapshot(ForgeSchemaDatabase db) async => _Snapshot(
  tags: await _count(db, 'tags'),
  appliedMarkers: await _count(db, 'applied_operations'),
  cursor: await _readCursor(db),
);

PullApplyCoordinator _coordinator(
  DriftUnitOfWork unitOfWork,
  RemoteApplierRegistry registry,
) => PullApplyCoordinator(
  unitOfWork: unitOfWork,
  appliers: registry,
  clock: _FixedClock(),
);

Future<SyncCursor> _seedPriorPage(PullApplyCoordinator coordinator) async {
  final PullApplyResult result = await coordinator.applyPage(
    PullApplyRequest(
      page: _page(
        previousCursor: SyncCursor.initial(),
        changes: <RemoteChange>[
          _change(entityType: 'tag', entityId: 'seed', serverSeq: 1),
        ],
        nextToken: 'prior-token',
      ),
      backend: _backend,
    ),
  );
  expect(result.outcome, PullApplyOutcome.applied);
  return result.cursor;
}

void main() {
  group('valid page preservation', () {
    test('all valid rows, markers, and exact next cursor commit', () async {
      final ForgeSchemaDatabase db = openSchemaDatabase();
      try {
        await insertProfile(db);
        final DriftUnitOfWork unitOfWork = DriftUnitOfWork(
          db,
          activeProfileResolver: () => _profileId,
        );
        final PullApplyCoordinator coordinator = _coordinator(
          unitOfWork,
          RemoteApplierRegistry(<RemoteApplier>[
            _AlwaysSucceedApplier(db, 'tag'),
          ]),
        );
        final List<RemoteChange> changes = <RemoteChange>[
          _change(entityType: 'tag', entityId: 'tag-1', serverSeq: 1),
          _change(entityType: 'tag', entityId: 'tag-2', serverSeq: 2),
          _change(entityType: 'tag', entityId: 'tag-3', serverSeq: 3),
        ];

        final PullApplyResult result = await coordinator.applyPage(
          PullApplyRequest(
            page: _page(
              previousCursor: SyncCursor.initial(),
              changes: changes,
              nextToken: 'next-token',
            ),
            backend: _backend,
          ),
        );

        expect(result.outcome, PullApplyOutcome.applied);
        expect(result.appliedChangeCount, 3);
        expect(result.deferredChangeCount, 0);
        expect(result.failureEvidence, null);
        expect(result.cursor.opaqueToken, 'next-token');
        expect(await _count(db, 'tags'), 3);
        expect(await _count(db, 'applied_operations'), 3);
        expect(await _readCursor(db), result.cursor);
      } finally {
        await db.close();
      }
    });
  });

  group('constraint gaps roll back full pages', () {
    test(
      'single constraint row returns retryable gap and exact prior cursor',
      () async {
        final ForgeSchemaDatabase db = openSchemaDatabase();
        try {
          await insertProfile(db);
          final DriftUnitOfWork unitOfWork = DriftUnitOfWork(
            db,
            activeProfileResolver: () => _profileId,
          );
          final PullApplyCoordinator coordinator = _coordinator(
            unitOfWork,
            RemoteApplierRegistry(<RemoteApplier>[
              _AlwaysSucceedApplier(db, 'tag'),
              _ConstraintViolatingApplier(),
            ]),
          );
          final SyncCursor previous = await _seedPriorPage(coordinator);
          final _Snapshot before = await _snapshot(db);

          final PullApplyResult result = await coordinator.applyPage(
            PullApplyRequest(
              page: _page(
                previousCursor: previous,
                changes: <RemoteChange>[
                  _change(
                    entityType: 'bad_entity',
                    entityId: 'bad-1',
                    serverSeq: 2,
                  ),
                ],
                nextToken: 'must-not-commit',
              ),
              backend: _backend,
            ),
          );

          expect(result.outcome, PullApplyOutcome.retryableGap);
          expect(result.appliedChangeCount, 0);
          expect(result.deferredChangeCount, 1);
          expect(result.cursor, previous);
          expect(result.cursor.opaqueToken, 'prior-token');
          final PullFailureEvidence evidence = result.failureEvidence!;
          expect(evidence.backend, _backend);
          expect(evidence.epoch, 0);
          expect(evidence.firstFailedServerSequence, 2);
          expect(evidence.entityType, 'bad_entity');
          expect(
            evidence.changeIdFingerprint,
            PullFailureEvidence.fingerprintChangeId('chg-bad-1'),
          );
          expect(evidence.errorClass, LocalStoreErrorCode.constraintViolation);
          expect(evidence.attemptCount, 1);
          expect(evidence.recoveryState, PullFailureRecoveryState.retry);
          expect(evidence.toString(), isNot(contains('revision >= 1')));
          expect(await _snapshot(db), before);
        } finally {
          await db.close();
        }
      },
    );

    test('mixed page rolls valid prefix back with failing member', () async {
      final ForgeSchemaDatabase db = openSchemaDatabase();
      try {
        await insertProfile(db);
        final DriftUnitOfWork unitOfWork = DriftUnitOfWork(
          db,
          activeProfileResolver: () => _profileId,
        );
        final PullApplyCoordinator coordinator = _coordinator(
          unitOfWork,
          RemoteApplierRegistry(<RemoteApplier>[
            _AlwaysSucceedApplier(db, 'tag'),
            _ConstraintViolatingApplier(),
          ]),
        );
        final SyncCursor previous = await _seedPriorPage(coordinator);
        final _Snapshot before = await _snapshot(db);

        final PullApplyResult result = await coordinator.applyPage(
          PullApplyRequest(
            page: _page(
              previousCursor: previous,
              changes: <RemoteChange>[
                _change(entityType: 'tag', entityId: 'good', serverSeq: 2),
                _change(
                  entityType: 'bad_entity',
                  entityId: 'bad',
                  serverSeq: 3,
                ),
              ],
              nextToken: 'must-not-commit',
            ),
            backend: _backend,
          ),
        );

        expect(result.outcome, PullApplyOutcome.retryableGap);
        expect(result.appliedChangeCount, 0);
        expect(result.deferredChangeCount, 2);
        expect(result.cursor, previous);
        final PullFailureEvidence evidence = result.failureEvidence!;
        expect(evidence.firstFailedServerSequence, 3);
        expect(evidence.entityType, 'bad_entity');
        expect(
          evidence.changeIdFingerprint,
          PullFailureEvidence.fingerprintChangeId('chg-bad'),
        );
        expect(evidence.errorClass, LocalStoreErrorCode.constraintViolation);
        expect(await _snapshot(db), before);
      } finally {
        await db.close();
      }
    });
  });

  test('unknown required applier returns bootstrap without writes', () async {
    final ForgeSchemaDatabase db = openSchemaDatabase();
    try {
      await insertProfile(db);
      final DriftUnitOfWork unitOfWork = DriftUnitOfWork(
        db,
        activeProfileResolver: () => _profileId,
      );
      final PullApplyCoordinator coordinator = _coordinator(
        unitOfWork,
        RemoteApplierRegistry(const <RemoteApplier>[]),
      );
      final SyncCursor previous = SyncCursor(
        epoch: SnapshotEpoch(0),
        serverSeq: ServerSeq(0),
        opaqueToken: 'prior-token',
      );
      final _Snapshot before = await _snapshot(db);

      final PullApplyResult result = await coordinator.applyPage(
        PullApplyRequest(
          page: _page(
            previousCursor: previous,
            changes: <RemoteChange>[
              _change(entityType: 'unknown', entityId: 'u-1', serverSeq: 1),
            ],
            nextToken: 'must-not-commit',
          ),
          backend: _backend,
        ),
      );

      expect(result.outcome, PullApplyOutcome.bootstrapRequired);
      expect(result.appliedChangeCount, 0);
      expect(result.cursor, previous);
      final PullFailureEvidence evidence = result.failureEvidence!;
      expect(evidence.backend, _backend);
      expect(evidence.epoch, 0);
      expect(evidence.firstFailedServerSequence, 1);
      expect(evidence.entityType, 'unknown');
      expect(
        evidence.changeIdFingerprint,
        PullFailureEvidence.fingerprintChangeId('chg-u-1'),
      );
      expect(evidence.errorClass, 'sync.pull.unsupported_required_shape');
      expect(evidence.attemptCount, 1);
      expect(
        evidence.recoveryState,
        PullFailureRecoveryState.verifiedBootstrap,
      );
      expect(await _snapshot(db), before);
    } finally {
      await db.close();
    }
  });
}
