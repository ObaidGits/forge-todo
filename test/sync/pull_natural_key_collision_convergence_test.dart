/// Two devices that author the same natural key offline must still converge
/// (bugfix clauses 1.8, 2.6, 2.8, 3.3; tasks 3.8, 3.10, 3.16, 4.2).
///
/// The selected local Supabase gate reproduced this shape against a real
/// backend: two logical devices each saved the week record `2024-W23` while
/// offline, minted different entity ids for it, and the second device's pull of
/// the first device's row violated the local partial unique index
/// `ux_planning_periods_key ON planning_periods
/// (profile_id, life_area_id, kind, period_key)`. The page rolled back — which
/// is correct, clause 2.6 — but a duplicate natural key is not a transient
/// fault, so bounded retry could never clear it and the device could never
/// converge.
///
/// Two devices creating the same week's planning record before either syncs is
/// an ordinary user action, so this is reproduced here production-backed and
/// hermetically: real Drift generations, the real planner command producer, the
/// real `SupabaseSyncEngine`, the real typed appliers, and the real durable
/// convergence projection.
///
/// **Property 5: Pull Progress - No Cursor Beyond Unapplied Work**
/// **Property 6: Status Truth - Convergence Is a Durable Fact**
/// **Validates: Requirements 1.8, 2.6, 2.8, 3.3**
library;

import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/application/sync_inventory.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_engine.dart';

import 'production_multi_device_harness.dart';

/// The one week record both devices author independently.
const String _sharedPeriodKey = '2024-W23';

Future<List<String>> _periodIds(ProductionDevice device) async {
  final List<Map<String, Object?>> rows = await device.tableRows(
    'planning_periods',
  );
  return <String>[
    for (final Map<String, Object?> row in rows) row['id']! as String,
  ];
}

/// Bounded exchanges until nothing progresses, then one stable no-op round.
Future<void> _quiesce(List<ProductionDevice> devices) async {
  for (int round = 0; round < 8; round += 1) {
    bool progressed = false;
    for (final ProductionDevice device in devices) {
      final SyncRunReport report = await device.syncNow();
      if (report.acceptedGroups > 0 ||
          report.conflictGroups > 0 ||
          report.appliedChanges > 0) {
        progressed = true;
      }
    }
    if (!progressed) {
      return;
    }
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late Directory root;
  late DeterministicServer server;
  late List<ProductionDevice> devices;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('forge-natural-key-');
    server = DeterministicServer();
    devices = <ProductionDevice>[
      for (int index = 0; index < 2; index += 1)
        await ProductionDevice.open(
          index: index,
          directory: root,
          transport: server,
          // Disjoint id ranges: the two devices must mint different entity ids
          // for the same week, which is exactly what makes the natural key
          // collide.
          idSequenceStart: 1 + index * 100000,
        ),
    ];
  });

  tearDown(() async {
    for (final ProductionDevice device in devices) {
      await device.close();
    }
    if (root.existsSync()) {
      await root.delete(recursive: true);
    }
  });

  test(
    'two devices that create the same week record offline converge on one row',
    () async {
      final ProductionDevice first = devices.first;
      final ProductionDevice second = devices.last;

      // Both offline, both author the same week. Neither has seen the other.
      await first.savePlanningRecord(_sharedPeriodKey);
      await second.savePlanningRecord(_sharedPeriodKey);
      final List<String> firstIds = await _periodIds(first);
      final List<String> secondIds = await _periodIds(second);
      expect(firstIds, hasLength(1));
      expect(secondIds, hasLength(1));
      expect(
        firstIds.single,
        isNot(secondIds.single),
        reason:
            'the reproduction needs two different entity ids for one natural '
            'key',
      );
      final String expectedWinner =
          firstIds.single.compareTo(secondIds.single) <= 0
          ? firstIds.single
          : secondIds.single;

      // The first device publishes its row; the second device then pulls it and
      // must reconcile the duplicate rather than wedge on the unique index.
      await first.syncNow();
      final SyncRunReport received = await second.syncNow();
      expect(
        received.pullFailureEvidence?.errorClass,
        isNot('sync.local_store.constraint_violation'),
        reason:
            'a pulled row colliding on a natural key must be reconciled, not '
            'left permanently unappliable',
      );
      expect(received.pullStopOutcome, isNull, reason: 'pull must not stop');

      await _quiesce(devices);

      for (final ProductionDevice device in devices) {
        final List<String> ids = await _periodIds(device);
        expect(
          ids,
          <String>[expectedWinner],
          reason:
              'device ${device.index} must hold exactly the deterministic '
              'winner of the merged duplicate week record',
        );
        final SyncCursor cursor = await device.readCursor();
        expect(
          cursor.serverSeq.value,
          server.headSeq,
          reason: 'device ${device.index} never reached the server head',
        );
        final SyncConvergenceSnapshot convergence = await device
            .readConvergence();
        expect(
          convergence.facts.provesNoBlockingWork,
          isTrue,
          reason:
              'device ${device.index} still records blocking work after '
              'quiescence',
        );
      }

      final String report = describeSnapshotDivergence(
        'device0',
        await first.replicatedSnapshot(),
        'device1',
        await second.replicatedSnapshot(),
      );
      expect(report, isEmpty, reason: report);
    },
  );
}
