/// Redacted pull-failure evidence regressions for Task 3.8.
///
/// These tests retain an independent synthetic SQLite constraint reproducer.
/// Screenshot entity, invariant, producer, and snapshot-epoch cause remain
/// **Not reproduced**; no assertion below attributes that cause.
///
/// **Validates: Requirements 1.8, 2.6, 2.8, 3.12**
library;

import 'dart:convert';

import 'package:drift/drift.dart' show QueryRow;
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

import '../schema/schema_test_database.dart';

const String _profileId = 'profile-evidence';
const String _rawBackend =
    'https://secret.example/private?token=backend-secret';
const String _rawChangeId = 'raw-change-id-keep-private';
const String _rawEntityId = 'raw-entity-id-keep-private';
const String _payloadContent = 'private payload content';
const String _payloadToken = 'payload-secret-token';
const String _payloadUrl = 'https://secret.example/content/private';
const String _payloadPath = '/external/private/user-file.txt';
const String _priorToken = 'opaque-prior-token-secret';
const String _nextToken = 'opaque-next-token-secret';

final class _FixedClock implements Clock {
  @override
  DateTime utcNow() => DateTime.utc(2026, 8, 8);

  @override
  String timezoneId() => 'UTC';
}

final class _ToggleConstraintApplier implements RemoteApplier {
  _ToggleConstraintApplier(this.db);

  final ForgeSchemaDatabase db;
  bool fail = true;
  String failureMessage =
      'CHECK constraint failed: synthetic_revision; '
      'token=error-message-secret; '
      'INSERT INTO private_table VALUES (bound-secret); '
      'path=/external/private/database.sqlite';

  @override
  String get entityType => 'synthetic_constraint';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    if (fail) {
      throw sqlite.SqliteException(
        extendedResultCode: 275,
        message: failureMessage,
      );
    }
    await db.customStatement(
      'INSERT INTO tags '
      '(id, profile_id, normalized_name, display_name, '
      'created_at_utc, updated_at_utc) '
      'VALUES (?, ?, ?, ?, 0, 0) ON CONFLICT(id) DO NOTHING',
      <Object?>[change.entityId, _profileId, 'safe-name', 'Safe display'],
    );
  }
}

RemoteChange _change({
  required String changeId,
  required String entityId,
  required int serverSeq,
  Map<String, Object?> payload = const <String, Object?>{},
}) => RemoteChange(
  changeId: changeId,
  entityType: 'synthetic_constraint',
  entityId: entityId,
  kind: SyncOperationKind.insert,
  serverSeq: ServerSeq(serverSeq),
  serverVersion: 1,
  payload: payload,
);

TranslatedPullPage _page({
  required SyncCursor previous,
  required RemoteChange change,
  required String nextToken,
}) {
  final PullPage page = PullPage(
    remoteProfileId: RemoteProfileId('remote-evidence'),
    epoch: previous.epoch,
    fromSeq: previous.serverSeq,
    toSeq: change.serverSeq,
    changes: <RemoteChange>[change],
    nextCursor: SyncCursor(
      epoch: previous.epoch,
      serverSeq: change.serverSeq,
      opaqueToken: nextToken,
    ),
  );
  return TranslatedPullPage(
    localProfileId: ProfileId(_profileId),
    decision: CursorAdvanceDecision.apply,
    changes: <RemoteChange>[change],
    page: page,
    previousCursor: previous,
  );
}

Future<int> _count(ForgeSchemaDatabase db, String table) async {
  final List<QueryRow> rows = await db
      .customSelect('SELECT COUNT(*) AS n FROM $table')
      .get();
  return rows.single.read<int>('n');
}

void main() {
  test('fingerprint is deterministic and depends on change ID only', () {
    final Set<String> distinctFingerprints = <String>{};
    for (int seed = 0; seed < 64; seed += 1) {
      final String changeId = 'synthetic-change-$seed';
      final RemoteChange left = _change(
        changeId: changeId,
        entityId: 'left-$seed',
        serverSeq: seed + 1,
        payload: <String, Object?>{'content': 'left-$seed'},
      );
      final RemoteChange right = _change(
        changeId: changeId,
        entityId: 'right-$seed',
        serverSeq: seed + 1000,
        payload: <String, Object?>{
          'content': 'right-$seed',
          'token': 'secret-$seed',
        },
      );

      final String leftFingerprint = PullFailureEvidence.fingerprintChangeId(
        left.changeId,
      );
      final String rightFingerprint = PullFailureEvidence.fingerprintChangeId(
        right.changeId,
      );
      expect(rightFingerprint, leftFingerprint);
      expect(leftFingerprint, isNot(contains(changeId)));
      distinctFingerprints.add(leftFingerprint);
    }
    expect(distinctFingerprints, hasLength(64));
  });

  test(
    'constraint evidence has exact safe shape, increments attempts, and resets '
    'after a valid commit',
    () async {
      final ForgeSchemaDatabase db = openSchemaDatabase();
      try {
        await insertProfile(db, id: _profileId);
        final DriftUnitOfWork unitOfWork = DriftUnitOfWork(
          db,
          activeProfileResolver: () => _profileId,
        );
        final _ToggleConstraintApplier applier = _ToggleConstraintApplier(db);
        final PullApplyCoordinator coordinator = PullApplyCoordinator(
          unitOfWork: unitOfWork,
          appliers: RemoteApplierRegistry(<RemoteApplier>[applier]),
          clock: _FixedClock(),
        );
        final SyncCursor previous = SyncCursor(
          epoch: SnapshotEpoch(4),
          serverSeq: ServerSeq(7),
          opaqueToken: _priorToken,
        );
        final RemoteChange failingChange = _change(
          changeId: _rawChangeId,
          entityId: _rawEntityId,
          serverSeq: 8,
          payload: const <String, Object?>{
            'content': _payloadContent,
            'token': _payloadToken,
            'url': _payloadUrl,
            'path': _payloadPath,
          },
        );
        final PullApplyRequest failingRequest = PullApplyRequest(
          page: _page(
            previous: previous,
            change: failingChange,
            nextToken: _nextToken,
          ),
          backend: _rawBackend,
        );

        final PullApplyResult first = await coordinator.applyPage(
          failingRequest,
        );
        final PullApplyResult second = await coordinator.applyPage(
          failingRequest,
        );

        expect(first.outcome, PullApplyOutcome.retryableGap);
        expect(first.cursor, previous);
        expect(second.cursor, previous);
        expect(first.appliedChangeCount, 0);
        expect(first.deferredChangeCount, 1);
        expect(await _count(db, 'tags'), 0);
        expect(await _count(db, 'applied_operations'), 0);
        expect(await _count(db, 'sync_cursors'), 0);

        final PullFailureEvidence evidence = first.failureEvidence!;
        expect(evidence.backend, 'compatible');
        expect(evidence.epoch, 4);
        expect(evidence.firstFailedServerSequence, 8);
        expect(evidence.entityType, 'synthetic_constraint');
        expect(
          evidence.changeIdFingerprint,
          PullFailureEvidence.fingerprintChangeId(_rawChangeId),
        );
        expect(evidence.errorClass, LocalStoreErrorCode.constraintViolation);
        expect(evidence.attemptCount, 1);
        expect(evidence.recoveryState, PullFailureRecoveryState.retry);
        expect(second.failureEvidence!.attemptCount, 2);
        expect(evidence.toJson().keys.toList(growable: false), <String>[
          'backend',
          'epoch',
          'firstFailedServerSequence',
          'entityType',
          'changeIdFingerprint',
          'errorClass',
          'attemptCount',
          'recoveryState',
        ]);
        expect(evidence.toString(), jsonEncode(evidence.toJson()));

        final String exported = '${evidence.toJson()} ${evidence.toString()}';
        for (final String forbidden in <String>[
          _rawBackend,
          'backend-secret',
          _rawChangeId,
          _rawEntityId,
          _payloadContent,
          _payloadToken,
          _payloadUrl,
          _payloadPath,
          _priorToken,
          _nextToken,
          'error-message-secret',
          'INSERT INTO',
          'private_table',
          'bound-secret',
          'database.sqlite',
          'synthetic_revision',
        ]) {
          expect(exported, isNot(contains(forbidden)), reason: forbidden);
        }

        applier.fail = false;
        final PullApplyResult applied = await coordinator.applyPage(
          failingRequest,
        );
        expect(applied.outcome, PullApplyOutcome.applied);
        expect(applied.failureEvidence, isNull);
        expect(await _count(db, 'tags'), 1);
        expect(await _count(db, 'applied_operations'), 1);
        expect(await _count(db, 'sync_cursors'), 1);

        applier.fail = true;
        applier.failureMessage =
            'no such column: synthetic_required_column; '
            'path=/external/private/schema.sqlite';
        final PullApplyResult afterReset = await coordinator.applyPage(
          PullApplyRequest(
            page: _page(
              previous: applied.cursor,
              change: _change(
                changeId: 'next-private-change-id',
                entityId: 'next-private-entity-id',
                serverSeq: 9,
              ),
              nextToken: 'next-private-token',
            ),
            backend: _rawBackend,
          ),
        );
        expect(afterReset.outcome, PullApplyOutcome.retryableGap);
        expect(afterReset.failureEvidence!.attemptCount, 1);
        expect(
          afterReset.failureEvidence!.errorClass,
          LocalStoreErrorCode.schemaDrift,
        );
        expect(
          afterReset.failureEvidence!.recoveryState,
          PullFailureRecoveryState.retry,
        );
        expect(
          afterReset.failureEvidence.toString(),
          isNot(contains('synthetic_required_column')),
        );
        expect(await _count(db, 'tags'), 1);
        expect(await _count(db, 'applied_operations'), 1);
      } finally {
        await db.close();
      }
    },
  );
}
