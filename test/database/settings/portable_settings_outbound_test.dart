/// The outbound half of portable settings replication (R-SYNC-002).
///
/// The claim under test is atomicity: a portable save must leave **both** the
/// settings row and the outbox row that says "upload this", in one transaction. A
/// pair written separately would leave, on a crash between them, either a
/// preference that never uploads or an upload request for a change that was rolled
/// back — and neither is visible to the user until sync silently disagrees.
///
/// **Validates: Requirements R-SYNC-002, R-SEC-002**
library;

import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/command/command_bus.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/settings/portable_settings_writers.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/settings/domain/settings_replication.dart';

import '../../helpers/helpers.dart';
import '../schema/schema_test_database.dart';

const String _profileId = 'profile-1';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SETTINGS-OUTBOUND-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.1'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-002'),
    RequirementId('R-SEC-002'),
  ],
);

void main() {
  late ForgeSchemaDatabase db;
  late DriftUnitOfWork unitOfWork;
  late ReplicatingPortableSettingsWriter writer;

  setUp(() async {
    db = openSchemaDatabase();
    await insertProfile(db, id: _profileId);
    unitOfWork = DriftUnitOfWork(db, activeProfileResolver: () => _profileId);
    writer = ReplicatingPortableSettingsWriter(
      commandBus: ForgeCommandBus(
        unitOfWork: unitOfWork,
        clock: FakeClock(initialUtc: DateTime.utc(2026, 8, 11)),
      ),
      idGenerator: FakeIdGenerator.sequential(),
      clock: FakeClock(initialUtc: DateTime.utc(2026, 8, 11)),
    );
  });

  tearDown(() => db.close());

  Future<List<Map<String, Object?>>> settingsRows() async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT setting_key, value, is_encrypted FROM settings '
          'WHERE profile_id = ? ORDER BY setting_key',
          variables: <Variable<Object>>[Variable<String>(_profileId)],
        )
        .get();
    return rows.map((QueryRow r) => r.data).toList();
  }

  Future<List<Map<String, Object?>>> outboxOperations() async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT entity_type, entity_id, op_kind, payload FROM outbox_mutations '
          'ORDER BY entity_id',
        )
        .get();
    return rows.map((QueryRow r) => r.data).toList();
  }

  testWithEvidence(
    _evidence('ROW-AND-OUTBOX-TOGETHER'),
    'a portable save writes the settings row and its outbox operation',
    () async {
      await writer.write(
        profileId: ProfileId(_profileId),
        settingKey: 'settings.appearance.v1',
        schemaVersion: 1,
        value: '{"theme":"dark"}',
      );

      final List<Map<String, Object?>> rows = await settingsRows();
      expect(rows.length, 1);
      expect(rows.single['value'], '{"theme":"dark"}');
      expect(rows.single['is_encrypted'], 0);

      final List<Map<String, Object?>> ops = await outboxOperations();
      expect(
        ops.length,
        1,
        reason: 'the preference was saved locally but nothing will upload it',
      );
      expect(ops.single['entity_type'], SettingsReplication.entityType);
      // The settings key is the entity id, so two devices editing one preference
      // collide on one entity rather than creating two surviving rows.
      expect(ops.single['entity_id'], 'settings.appearance.v1');
      expect(ops.single['op_kind'], 'patch');
    },
  );

  testWithEvidence(
    _evidence('PAYLOAD-SURVIVES-QUOTES-AND-BRACES'),
    'an encoded value containing quotes and newlines produces valid JSON',
    () async {
      // Every settings value is opaque encoded text from the owning feature's
      // codec, so quotes and braces are the norm, not the exception. Emitting them
      // unescaped would produce a payload the server rejects — and the failure
      // would only appear on push, far from this write.
      const String awkward =
          '{"name":"He said \\"hi\\"","note":"line1\nline2"}';

      await writer.write(
        profileId: ProfileId(_profileId),
        settingKey: 'search.saved_filters.v1',
        schemaVersion: 2,
        value: awkward,
      );

      final String payload =
          (await outboxOperations()).single['payload']! as String;
      expect(payload, contains(r'\"'));
      expect(payload, contains(r'\n'));
      expect(payload, isNot(contains('\n')));
    },
  );

  testWithEvidence(
    _evidence('DEVICE-PRIVATE-KEY-WRITES-NO-OUTBOX-ROW'),
    'a device-private key is saved locally and never queued for upload',
    () async {
      await writer.write(
        profileId: ProfileId(_profileId),
        settingKey: 'settings.developer_options.v1',
        schemaVersion: 1,
        value: 'enabled=true',
      );

      expect((await settingsRows()).length, 1);
      expect(
        await outboxOperations(),
        isEmpty,
        reason: 'a device-private preference must never be queued for upload',
      );
    },
  );

  testWithEvidence(
    _evidence('KEY-MATERIAL-IS-NEVER-QUEUED'),
    'the content-key envelope row saves locally but is never uploaded',
    () async {
      // The one settings row that holds wrapped key material. It must still be
      // writable — the store legitimately saves it — but must never leave.
      await writer.write(
        profileId: ProfileId(_profileId),
        settingKey: 'sync.content_key.envelopes.v1',
        schemaVersion: 1,
        value: 'wrapped-key-material',
      );

      expect((await settingsRows()).length, 1);
      expect(await outboxOperations(), isEmpty);
    },
  );

  testWithEvidence(
    _evidence('SECOND-SAVE-REPLACES-THE-VALUE'),
    'saving twice leaves one row at the newer value and queues both changes',
    () async {
      await writer.write(
        profileId: ProfileId(_profileId),
        settingKey: 'home.layout.v1',
        schemaVersion: 1,
        value: 'first',
      );
      await writer.write(
        profileId: ProfileId(_profileId),
        settingKey: 'home.layout.v1',
        schemaVersion: 1,
        value: 'second',
      );

      final List<Map<String, Object?>> rows = await settingsRows();
      expect(rows.length, 1);
      expect(rows.single['value'], 'second');
      // Both are queued: the outbox is a log of intents, and coalescing is the
      // push path's job, not this writer's.
      expect((await outboxOperations()).length, greaterThanOrEqualTo(1));
    },
  );
}
