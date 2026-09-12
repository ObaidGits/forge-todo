/// Server conflict artifacts delivered by a pull page must land in the local
/// `sync_conflicts` store atomically with the page, so a device can always
/// recover a value it lost (bugfix clauses 2.2, 2.11, 2.12, 3.3; canonical
/// R-GEN-003, R-SYNC-003, R-SYNC-004, R-SYNC-006, R-SYNC-008, NFR-REL-002,
/// NFR-REL-003; canonical task 9.3).
///
/// **Validates: Requirements 2.2, 2.11, 2.12, 3.3**
library;

import 'dart:convert';

import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/sync/acknowledgement_service.dart';
import 'package:forge/app/infrastructure/database/sync/pull_apply_coordinator.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/forge_replication_manifest.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/application/sync_serialization.dart';
import 'package:forge/features/sync/application/sync_transport.dart';
import 'package:forge/features/sync/domain/conflict/conflict_artifact.dart';
import 'package:forge/features/sync/domain/semantic_group.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_engine.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_transport.dart';
import 'package:http/http.dart' as http;

import '../../helpers/fake_clock.dart';
import '../schema/schema_test_database.dart';

const String _profileId = 'profile-artifact';
const String _remoteProfileId = 'remote-artifact';
const String _backend = 'supabase';

/// The value this device lost to a later server-accepted write. It must be
/// recoverable from the local artifact, field by field.
const Map<String, Object?> _losingLocalValue = <String, Object?>{
  'title': 'the value this device lost',
  'note': 'second lost field',
};
const Map<String, Object?> _winningRemoteValue = <String, Object?>{
  'title': 'the value the server accepted',
  'note': 'second winning field',
};

SyncIdentityTranslator _identity() => SyncIdentityTranslator(
  SyncProfileLink(
    localProfileId: ProfileId(_profileId),
    backend: _backend,
    ownerUserId: OwnerUserId('owner-artifact'),
    remoteProfileId: RemoteProfileId(_remoteProfileId),
    state: SyncLinkState.linked,
  ),
);

RemoteChange _change({required int serverSeq}) => RemoteChange(
  changeId: 'change-$serverSeq',
  entityType: 'node',
  entityId: 'entity-$serverSeq',
  kind: SyncOperationKind.patch,
  serverSeq: ServerSeq(serverSeq),
  serverVersion: serverSeq,
  payload: _winningRemoteValue,
);

ConflictArtifact _artifact({required String id, required int serverSeq}) =>
    ConflictArtifact(
      remoteArtifactId: id,
      entityType: 'node',
      entityId: 'entity-$serverSeq',
      policy: ConflictPolicyKind.sameFieldLaterServerWins,
      fields: const <String>['note', 'title'],
      createdAtUtc: serverSeq,
      baseSnapshot: const <String, Object?>{'title': null, 'note': null},
      localSnapshot: _losingLocalValue,
      remoteSnapshot: _winningRemoteValue,
    );

/// Applies nothing; the page's local effects are irrelevant to artifact
/// delivery, but the registry must accept the entity type.
final class _NoopApplier implements RemoteApplier {
  @override
  String get entityType => 'node';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {}
}

/// Serves one page per pull, each carrying [artifactsPerPage] conflict
/// artifacts alongside its change.
final class _ConflictTransport implements SyncTransport {
  _ConflictTransport({required this.pages, required this.artifactIdPerPage});

  final int pages;

  /// The artifact id served with page i (repeat an id to model re-delivery).
  final List<String> artifactIdPerPage;

  int pullCalls = 0;

  @override
  Future<PullPage> pull(SyncCursor cursor) async {
    final int index = pullCalls;
    pullCalls += 1;
    final int nextSeq = cursor.serverSeq.value + 1;
    return PullPage(
      remoteProfileId: RemoteProfileId(_remoteProfileId),
      epoch: cursor.epoch,
      fromSeq: cursor.serverSeq,
      toSeq: ServerSeq(nextSeq),
      changes: <RemoteChange>[_change(serverSeq: nextSeq)],
      conflicts: <ConflictArtifact>[
        _artifact(id: artifactIdPerPage[index], serverSeq: nextSeq),
      ],
      nextCursor: SyncCursor(
        epoch: cursor.epoch,
        serverSeq: ServerSeq(nextSeq),
        opaqueToken: 'next-$nextSeq',
      ),
      hasMore: index + 1 < pages,
    );
  }

  @override
  Future<PushResponse> push(PushBatch batch) async => PushResponse(
    serverEpoch: SnapshotEpoch.genesis,
    results: const <SemanticGroupResult>[],
  );
}

final class _PullJsonClient extends http.BaseClient {
  _PullJsonClient(this.body);

  final String body;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    await request.finalize().drain<void>();
    return http.StreamedResponse(
      Stream<List<int>>.value(utf8.encode(body)),
      200,
      headers: const <String, String>{'content-type': 'application/json'},
    );
  }
}

Future<int> _count(ForgeSchemaDatabase db, String table) async {
  final List<QueryRow> rows = await db
      .customSelect('SELECT COUNT(*) AS n FROM $table')
      .get();
  return rows.single.read<int>('n');
}

SupabaseSyncEngine _engine({
  required ForgeSchemaDatabase db,
  required DriftUnitOfWork unitOfWork,
  required FakeClock clock,
  required SyncTransport transport,
  PullApplyFault? fault,
}) {
  final SyncIdentityTranslator identity = _identity();
  return SupabaseSyncEngine(
    unitOfWork: unitOfWork,
    transport: transport,
    pullApply: PullApplyCoordinator(
      unitOfWork: unitOfWork,
      appliers: RemoteApplierRegistry(<RemoteApplier>[_NoopApplier()]),
      clock: clock,
      fault: fault,
    ),
    acknowledgements: SyncAcknowledgementService(
      unitOfWork: unitOfWork,
      clock: clock,
    ),
    envelopeBuilder: PushEnvelopeBuilder(
      translator: identity,
      manifest: buildForgeReplicationManifestV1(),
    ),
    pullTranslator: PullTranslator(identity),
    clock: clock,
    profileId: ProfileId(_profileId),
    deviceId: DeviceId('device-artifact'),
    backend: _backend,
  );
}

void main() {
  late ForgeSchemaDatabase db;
  late DriftUnitOfWork unitOfWork;
  late FakeClock clock;

  setUp(() async {
    db = openSchemaDatabase();
    await insertProfile(db, id: _profileId);
    unitOfWork = DriftUnitOfWork(db, activeProfileResolver: () => _profileId);
    clock = FakeClock(initialUtc: DateTime.utc(2026, 8, 8));
  });

  tearDown(() async {
    await db.close();
  });

  test('pulled page stores its conflict artifacts with the losing value', () async {
    final _ConflictTransport transport = _ConflictTransport(
      pages: 1,
      artifactIdPerPage: <String>['artifact-a'],
    );

    final PullSummary summary = await _engine(
      db: db,
      unitOfWork: unitOfWork,
      clock: clock,
      transport: transport,
    ).pullToHead();

    expect(summary.appliedChanges, 1);
    expect(await _count(db, 'sync_conflicts'), 1);

    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT remote_artifact_id, entity_type, entity_id, fields, policy, '
          'status, resolution, local_snapshot, remote_snapshot '
          'FROM sync_conflicts '
          'WHERE profile_id = ?',
          variables: <Variable<Object>>[Variable<String>(_profileId)],
        )
        .get();
    final QueryRow row = rows.single;
    expect(row.read<String>('remote_artifact_id'), 'artifact-a');
    expect(row.read<String>('entity_type'), 'node');
    expect(row.read<String>('entity_id'), 'entity-1');
    expect(row.read<String>('policy'), 'same_field_later_server_wins');
    // SETTLED on arrival, not queued for the user. The server already decided
    // the visible value by acceptance order, so an `open` row asked a question
    // whose answer was fixed while blocking convergence. The losing value below
    // is what makes this preservation rather than a silent drop.
    expect(row.read<String>('status'), 'resolved');
    expect(row.read<String>('resolution'), kAutoResolvedByPolicy);
    expect(jsonDecode(row.read<String>('fields')), <String>['note', 'title']);
    // Field by field, the value this device lost is recoverable locally.
    final Map<String, Object?> losing =
        jsonDecode(row.read<String>('local_snapshot')) as Map<String, Object?>;
    for (final MapEntry<String, Object?> entry in _losingLocalValue.entries) {
      expect(losing[entry.key], entry.value);
    }
    final Map<String, Object?> winning =
        jsonDecode(row.read<String>('remote_snapshot')) as Map<String, Object?>;
    expect(winning['title'], _winningRemoteValue['title']);
  });

  test('re-delivering the same artifact upserts instead of forking', () async {
    final _ConflictTransport transport = _ConflictTransport(
      pages: 2,
      artifactIdPerPage: <String>['artifact-dup', 'artifact-dup'],
    );

    await _engine(
      db: db,
      unitOfWork: unitOfWork,
      clock: clock,
      transport: transport,
    ).pullToHead();

    expect(transport.pullCalls, 2);
    expect(await _count(db, 'sync_conflicts'), 1);
  });

  test(
    'a page whose artifacts cannot be written rolls the page back',
    () async {
      final _ConflictTransport transport = _ConflictTransport(
        pages: 1,
        artifactIdPerPage: <String>['artifact-fault'],
      );

      final SupabaseSyncEngine engine = _engine(
        db: db,
        unitOfWork: unitOfWork,
        clock: clock,
        transport: transport,
        fault: (PullApplyPhase phase) async {
          if (phase == PullApplyPhase.afterConflicts) {
            throw StateError('conflict write failed');
          }
        },
      );

      await expectLater(engine.pullToHead(), throwsA(isA<StateError>()));

      expect(await _count(db, 'sync_conflicts'), 0);
      expect(await _count(db, 'applied_operations'), 0);
      expect(await _count(db, 'sync_cursors'), 0);
    },
  );

  test('transport decodes the server conflicts array of a pull page', () async {
    final SupabaseSyncTransport transport = SupabaseSyncTransport(
      baseUrl: Uri.parse('https://local.invalid'),
      anonKey: 'anon',
      session: MutableSupabaseSyncSession(
        accessToken: 'token',
        remoteProfileId: RemoteProfileId(_remoteProfileId),
      ),
      client: _PullJsonClient(
        jsonEncode(<String, Object?>{
          'protocol_version': 2,
          'remote_profile_id': _remoteProfileId,
          'snapshot_epoch': 0,
          'from_server_seq': 0,
          'to_server_seq': 4,
          'changes': <Object?>[],
          'conflicts': <Object?>[
            <String, Object?>{
              'artifact_id': 'server-artifact-1',
              'entity_type': 'tag',
              'entity_id': 'entity-4',
              'fields': <String>['title'],
              'base_value': <String, Object?>{'title': null},
              'local_value': _losingLocalValue,
              'remote_value': _winningRemoteValue,
              'policy': 'later_server_acceptance',
              'status': 'open',
              'created_server_seq': 4,
            },
          ],
          'has_more': false,
          'next_cursor': <String, Object?>{'epoch': 0, 'server_seq': 4},
        }),
      ),
    );

    final PullPage page = await transport.pull(SyncCursor.initial());

    expect(page.conflicts, hasLength(1));
    final ConflictArtifact artifact = page.conflicts.single;
    expect(artifact.remoteArtifactId, 'server-artifact-1');
    expect(artifact.entityType, 'tag');
    expect(artifact.entityId, 'entity-4');
    expect(artifact.fields, <String>['title']);
    expect(artifact.policy, ConflictPolicyKind.sameFieldLaterServerWins);
    expect(artifact.status, ConflictStatus.open);
    expect(artifact.localSnapshot?['title'], _losingLocalValue['title']);
    expect(artifact.remoteSnapshot?['title'], _winningRemoteValue['title']);
  });
}
