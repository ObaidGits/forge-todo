/// The `settings_portable` remote applier (R-SYNC-002, R-SYNC-003, R-SEC-002).
///
/// The important cases are refusals. `settings` is not a table of preferences
/// alone — `sync.content_key.envelopes.v1` keeps **wrapped key material** in it —
/// so "the server accepted this change" must not be sufficient authority to write
/// a settings row. The classification is the boundary, and this exercises it
/// against a real database rather than trusting the map in isolation.
///
/// **Validates: Requirements R-SYNC-002, R-SYNC-003, R-SEC-002**
library;

import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/sync/settings_portable_remote_applier.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';

import '../../../helpers/evidence.dart';
import '../../schema/schema_test_database.dart';

const String _profileId = 'profile-1';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-APPLY-SETTINGSPORTABLE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.1'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-SEC-002'),
  ],
);

void main() {
  late ForgeSchemaDatabase db;
  late DriftUnitOfWork unitOfWork;
  late RemoteApplierRegistry registry;

  setUp(() async {
    db = openSchemaDatabase();
    await insertProfile(db, id: _profileId);
    unitOfWork = DriftUnitOfWork(db, activeProfileResolver: () => _profileId);
    registry = RemoteApplierRegistry(<RemoteApplier>[
      SettingsPortableApplier(ProfileId(_profileId)),
    ]);
  });

  tearDown(() => db.close());

  RemoteChange settingChange({
    String key = 'settings.appearance.v1',
    String value = '{"theme":"dark"}',
    int schemaVersion = 1,
    int serverSeq = 10,
    bool delete = false,
    bool omitKeyFromPayload = false,
  }) => RemoteChange(
    changeId: 'chg-$key-$serverSeq',
    entityType: 'settings_portable',
    // The settings key IS the entity id: a settings row has no surrogate id, so
    // two devices editing one preference collide on one entity.
    entityId: key,
    kind: delete ? SyncOperationKind.delete : SyncOperationKind.insert,
    serverSeq: ServerSeq(serverSeq),
    serverVersion: 1,
    tombstone: delete,
    payload: <String, Object?>{
      if (!omitKeyFromPayload) 'setting_key': key,
      'schema_version': schemaVersion,
      'value': value,
    },
  );

  Future<void> applyPage(List<RemoteChange> changes) =>
      unitOfWork.transaction<void>(
        (TransactionSession tx) => registry.applyAll(tx, changes),
        origin: WriteOrigin.remoteApply,
      );

  Future<List<Map<String, Object?>>> settingsRows() async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT setting_key, schema_version, is_encrypted, value, '
          'updated_at_utc FROM settings WHERE profile_id = ? '
          'ORDER BY setting_key',
          variables: <Variable<Object>>[Variable<String>(_profileId)],
        )
        .get();
    return rows.map((QueryRow r) => r.data).toList();
  }

  testWithEvidence(
    _evidence('APPLIES-A-PORTABLE-SETTING'),
    'a portable settings change lands as a plain, unencrypted row',
    () async {
      await applyPage(<RemoteChange>[settingChange()]);

      final List<Map<String, Object?>> rows = await settingsRows();
      expect(rows.length, 1);
      expect(rows.single['setting_key'], 'settings.appearance.v1');
      expect(rows.single['value'], '{"theme":"dark"}');
      // Server order, not a local clock, so two devices compute identical rows.
      expect(rows.single['updated_at_utc'], 10);
      expect(rows.single['is_encrypted'], 0);
    },
  );

  testWithEvidence(
    _evidence('REFUSES-KEY-MATERIAL'),
    'a change naming the content-key envelope row writes nothing',
    () async {
      // The attack this closes: the server is not the authority on what this
      // device considers private, so an accepted change naming a secret row must
      // still not be written.
      await applyPage(<RemoteChange>[
        settingChange(key: 'sync.content_key.envelopes.v1', value: 'attacker'),
      ]);

      expect(await settingsRows(), isEmpty);
    },
  );

  testWithEvidence(
    _evidence('REFUSES-DEVICE-PRIVATE-AND-UNKNOWN'),
    'device-private and unrecognised keys are skipped, not applied',
    () async {
      await applyPage(<RemoteChange>[
        settingChange(key: 'settings.developer_options.v1', value: 'on'),
        settingChange(key: 'redesign.pane_widths.v1', value: '[100,200]'),
        settingChange(key: 'brand.new.unknown.v1', value: 'x'),
      ]);

      expect(await settingsRows(), isEmpty);
    },
  );

  testWithEvidence(
    _evidence('ONE-REFUSAL-DOES-NOT-ABORT-THE-PAGE'),
    'a refused change does not stop the portable changes beside it',
    () async {
      // A page carries unrelated entities. Throwing on one bad change would roll
      // back everything else that arrived with it.
      await applyPage(<RemoteChange>[
        settingChange(key: 'sync.content_key.envelopes.v1', value: 'nope'),
        settingChange(
          key: 'home.layout.v1',
          value: '{"cards":[]}',
          serverSeq: 11,
        ),
      ]);

      final List<Map<String, Object?>> rows = await settingsRows();
      expect(rows.length, 1);
      expect(rows.single['setting_key'], 'home.layout.v1');
    },
  );

  testWithEvidence(
    _evidence('REPLAY-IS-IDEMPOTENT'),
    'applying the same change twice leaves one identical row',
    () async {
      await applyPage(<RemoteChange>[settingChange()]);
      await applyPage(<RemoteChange>[settingChange()]);

      final List<Map<String, Object?>> rows = await settingsRows();
      expect(rows.length, 1);
      expect(rows.single['updated_at_utc'], 10);
    },
  );

  testWithEvidence(
    _evidence('LATER-CHANGE-WINS'),
    'a later server sequence overwrites an earlier value',
    () async {
      await applyPage(<RemoteChange>[settingChange(value: 'first')]);
      await applyPage(<RemoteChange>[
        settingChange(value: 'second', serverSeq: 20),
      ]);

      final List<Map<String, Object?>> rows = await settingsRows();
      expect(rows.single['value'], 'second');
      expect(rows.single['updated_at_utc'], 20);
    },
  );

  testWithEvidence(
    _evidence('ENTITY-ID-ALONE-IS-ENOUGH'),
    'a payload omitting the key still applies, using the entity id',
    () async {
      await applyPage(<RemoteChange>[settingChange(omitKeyFromPayload: true)]);

      expect(
        (await settingsRows()).single['setting_key'],
        'settings.appearance.v1',
      );
    },
  );

  testWithEvidence(
    _evidence('A-DELETE-IS-IGNORED'),
    'a tombstone does not remove a preference row',
    () async {
      await applyPage(<RemoteChange>[settingChange(value: 'kept')]);

      await applyPage(<RemoteChange>[
        settingChange(delete: true, serverSeq: 30),
      ]);

      // There is no "deleted preference" — absence means "use the default". Acting
      // on a delete would make the local default win and be re-replicated by the
      // other device, ping-ponging forever.
      final List<Map<String, Object?>> rows = await settingsRows();
      expect(rows.length, 1);
      expect(rows.single['value'], 'kept');
    },
  );

  testWithEvidence(
    _evidence('MALFORMED-PAYLOAD-IS-SKIPPED'),
    'a change with no usable value writes nothing and does not throw',
    () async {
      await applyPage(<RemoteChange>[
        RemoteChange(
          changeId: 'chg-bad',
          entityType: 'settings_portable',
          entityId: 'settings.appearance.v1',
          kind: SyncOperationKind.insert,
          serverSeq: ServerSeq(40),
          serverVersion: 1,
          tombstone: false,
          payload: <String, Object?>{'schema_version': 1},
        ),
      ]);

      expect(await settingsRows(), isEmpty);
    },
  );
}
