/// Retained exploration boundary for synthetic SQLite pull constraints.
///
/// The original counterexample established that swallowing a constraint as an
/// unapplied row let the coordinator commit a later cursor. Registry-level
/// behavior is deliberately narrower: SQLite failures escape `applyAll`, so the
/// enclosing page transaction rolls back. [PullApplyCoordinator] then converts
/// that rolled-back failure to a typed retryable gap without cursor movement.
///
/// These assertions preserve the synthetic failure evidence while forbidding
/// the obsolete partial-page claim. They do not identify the screenshot's
/// entity, producer, epoch, or exact constraint cause.
///
/// **Validates: Requirements 1.6, 1.12, 2.6, 2.12**
library;

import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';
import 'package:sqlite3/common.dart' as sqlite;

import '../../../database/schema/schema_test_database.dart';

const String _profileId = 'profile-1';

final class _ConstraintViolatingApplier implements RemoteApplier {
  @override
  String get entityType => 'fake_entity';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    throw sqlite.SqliteException(
      extendedResultCode: 275,
      message: 'CHECK constraint failed: revision >= 1',
    );
  }
}

final class _ValidApplier implements RemoteApplier {
  _ValidApplier(this.db);

  final ForgeSchemaDatabase db;

  @override
  String get entityType => 'tag';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    await db.customStatement(
      'INSERT INTO tags '
      '(id, profile_id, normalized_name, display_name, '
      'created_at_utc, updated_at_utc) '
      'VALUES (?, ?, ?, ?, 0, 0) '
      'ON CONFLICT(id) DO NOTHING',
      <Object?>[change.entityId, _profileId, 'name', 'Display'],
    );
  }
}

RemoteChange _change({required String entityType, String entityId = 'row-1'}) =>
    RemoteChange(
      changeId: 'chg-$entityId',
      entityType: entityType,
      entityId: entityId,
      kind: SyncOperationKind.insert,
      serverSeq: ServerSeq(1),
      serverVersion: 1,
      payload: const <String, Object?>{},
    );

void main() {
  group('registry propagates constraints for coordinator-level page rollback', () {
    test('single constraint failure escapes registry transaction', () async {
      final ForgeSchemaDatabase db = openSchemaDatabase();
      try {
        await insertProfile(db);
        final DriftUnitOfWork unitOfWork = DriftUnitOfWork(
          db,
          activeProfileResolver: () => _profileId,
        );
        final RemoteApplierRegistry registry = RemoteApplierRegistry(
          <RemoteApplier>[_ConstraintViolatingApplier()],
        );
        Object? caught;

        try {
          await unitOfWork.transaction<void>((TransactionSession tx) async {
            await registry.applyAll(tx, <RemoteChange>[
              _change(entityType: 'fake_entity'),
            ]);
          });
        } on Object catch (error) {
          caught = error;
        }

        expect(
          caught,
          isNotNull,
          reason:
              'constraint must escape registry so page transaction can roll '
              'back before coordinator returns retryableGap',
        );
      } finally {
        await db.close();
      }
    });

    test(
      'valid prefix rolls back when later registry member violates constraint',
      () async {
        final ForgeSchemaDatabase db = openSchemaDatabase();
        try {
          await insertProfile(db);
          final DriftUnitOfWork unitOfWork = DriftUnitOfWork(
            db,
            activeProfileResolver: () => _profileId,
          );
          final RemoteApplierRegistry registry = RemoteApplierRegistry(
            <RemoteApplier>[_ValidApplier(db), _ConstraintViolatingApplier()],
          );
          Object? caught;

          try {
            await unitOfWork.transaction<void>((TransactionSession tx) async {
              await registry.applyAll(tx, <RemoteChange>[
                _change(entityType: 'tag', entityId: 'tag-good'),
                _change(entityType: 'fake_entity', entityId: 'bad-row'),
              ]);
            });
          } on Object catch (error) {
            caught = error;
          }

          expect(caught, isNotNull);
          final List<QueryRow> tagRows = await db
              .customSelect(
                'SELECT id FROM tags WHERE profile_id = ?',
                variables: <Variable<Object>>[Variable<String>(_profileId)],
              )
              .get();
          expect(
            tagRows,
            isEmpty,
            reason:
                'valid prefix must roll back; wire has no proved semantic-group '
                'boundary for a partial commit',
          );
        } finally {
          await db.close();
        }
      },
    );
  });
}
