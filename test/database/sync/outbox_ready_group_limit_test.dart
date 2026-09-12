/// Query-level ready-group bounds for Task 3.6.
///
/// **Validates: Requirements 2.5, 2.15**
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/repositories/sync_write_repositories.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/transaction_scope.dart';

import '../../helpers/evidence.dart';
import '../schema/schema_test_database.dart';

const String _profileId = 'profile-ready-limit';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-READY-LIMIT-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.6'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-005'),
    RequirementId('NFR-PERF-001'),
    RequirementId('NFR-PERF-004'),
  ],
);

void main() {
  late ForgeSchemaDatabase db;
  late TransactionScope scope;
  late OutboxRepository repository;

  setUp(() async {
    db = openSchemaDatabase();
    await insertProfile(db, id: _profileId);
    scope = TransactionScope();
    repository = OutboxRepository(db, scope);
  });

  tearDown(() async {
    scope.close();
    await db.close();
  });

  Future<void> enqueueGroups(int count) async {
    for (int i = 0; i < count; i += 1) {
      final String suffix = i.toString().padLeft(3, '0');
      await db.customStatement(
        'INSERT INTO outbox_mutations '
        '(operation_id, profile_id, group_id, group_index, group_count, '
        'entity_type, entity_id, op_kind, changed_fields, base_row_version, '
        'base_field_versions, snapshot_epoch, payload, next_attempt_utc, state, '
        'created_at_utc, updated_at_utc) '
        "VALUES (?, ?, ?, 0, 1, 'tag', ?, 'insert', NULL, NULL, NULL, 0, "
        "'{}', ?, 'pending', ?, ?)",
        <Object?>[
          'op-$suffix',
          _profileId,
          'group-$suffix',
          'entity-$suffix',
          i,
          i,
          i,
        ],
      );
    }
  }

  testWithEvidence(
    _evidence('EXPLICIT-QUERY-LIMIT'),
    'ready-group SQL returns only configured oldest candidate window',
    () async {
      await enqueueGroups(10);

      final List<String> groups = await repository.readyGroups(
        _profileId,
        100,
        limit: 3,
      );

      expect(groups, <String>['group-000', 'group-001', 'group-002']);
    },
  );

  testWithEvidence(
    _evidence('DEFAULT-QUERY-LIMIT'),
    'default caller path also cannot materialize an unbounded queue',
    () async {
      await enqueueGroups(105);

      final List<String> groups = await repository.readyGroups(_profileId, 200);

      expect(groups, hasLength(100));
      expect(groups.first, 'group-000');
      expect(groups.last, 'group-099');
    },
  );

  testWithEvidence(
    _evidence('NON-POSITIVE-LIMIT-REJECTED'),
    'non-positive ready-group query limits are rejected before SQL',
    () async {
      await expectLater(
        repository.readyGroups(_profileId, 0, limit: 0),
        throwsA(isA<ArgumentError>()),
      );
    },
  );
}
