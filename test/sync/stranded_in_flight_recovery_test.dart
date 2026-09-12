/// Production-seam counterexamples for interrupted in-flight outbox rows
/// (task 3.9; bugfix clauses 1.13, 2.13, 3.3, 3.12; R-GEN-003, R-GEN-005,
/// R-SYNC-003, R-SYNC-004, R-SYNC-006, R-SYNC-008, NFR-MAIN-004, NFR-REL-002,
/// NFR-REL-003, NFR-REL-004).
///
/// `SupabaseSyncEngine.pushPending` advances a group `pending → in_flight`
/// through `SyncAcknowledgementService.beginSend` before it calls the
/// transport. Three reachable outcomes used to leave the group there forever,
/// because `OutboxRepository.readyGroups` selects `pending` only:
///
///  * the transport throws after the server already committed (a lost push
///    response);
///  * the server refuses the batch for a stale snapshot epoch; and
///  * the process is killed between `beginSend` and the response, so no Dart
///    code runs to settle the row at all.
///
/// The device's status stayed honest — `inFlightGroupCount > 0` never claims
/// "Up to date" — but the device could never converge either, and a refusal is
/// not a loss. These cases run over the real Drift generation, the real command
/// producers, the real engine, and the transcribed server contract from
/// `production_multi_device_harness.dart`, so they fail on the unfixed engine
/// and prove the repair on the fixed one.
///
/// **Validates: Requirements 1.13, 2.13, 3.3, 3.12**
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/application/sync_inventory.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_engine.dart';

import '../helpers/evidence.dart';
import 'production_multi_device_harness.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-STRANDED-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('3.9'),
  requirements: <RequirementId>[
    RequirementId('R-GEN-005'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-SYNC-006'),
    RequirementId('R-SYNC-008'),
    RequirementId('NFR-REL-002'),
    RequirementId('NFR-REL-004'),
  ],
);

/// One temporary root holding the generations of [devices] real devices.
final class _Fixture {
  _Fixture._(this.root, this.server, this.devices);

  static Future<_Fixture> open({int devices = 1}) async {
    final Directory root = await Directory.systemTemp.createTemp(
      'forge-stranded-',
    );
    final DeterministicServer server = DeterministicServer();
    final List<ProductionDevice> opened = <ProductionDevice>[];
    for (int index = 0; index < devices; index += 1) {
      opened.add(
        await ProductionDevice.open(
          index: index,
          directory: root,
          transport: server,
        ),
      );
    }
    return _Fixture._(root, server, opened);
  }

  final Directory root;
  final DeterministicServer server;
  final List<ProductionDevice> devices;

  ProductionDevice get device => devices.first;

  Future<void> close() async {
    for (final ProductionDevice opened in devices) {
      await opened.close();
    }
    await root.delete(recursive: true);
  }
}

void main() {
  group('given a push whose outcome the device never learns', () {
    testWithEvidence(
      _evidence('LOST-RESPONSE-RESENDABLE'),
      'a lost push response leaves the group re-sendable instead of stranded '
      'in_flight, and the retry converges',
      () async {
        final _Fixture fixture = await _Fixture.open();
        addTearDown(fixture.close);
        final ProductionDevice device = fixture.device;
        await device.createTask('Written before the response was lost');

        fixture.server.dropNextPushResponse = true;
        await expectLater(
          device.syncNow(),
          throwsA(isA<LostPushResponse>()),
          reason: 'the harness server must drop the response after committing',
        );

        expect(
          await device.inFlightGroupCount(),
          0,
          reason:
              'a lost push response stranded the group in in_flight, where '
              'readyGroups can never see it again',
        );
        expect(
          await device.inFlightJournalCount(),
          0,
          reason: 'the pending-command journal stayed in_flight with it',
        );
        expect(
          await device.pendingGroupCount(),
          greaterThan(0),
          reason:
              'the undelivered-as-far-as-the-device-knows group must be '
              're-sendable; an unknown outcome is not a loss',
        );

        final SyncRunReport retry = await device.syncNow();
        expect(retry.rejectedGroups, 0);
        expect(
          await device.pendingGroupCount(),
          0,
          reason: 'the retry did not settle the re-armed group',
        );
        final SyncConvergenceSnapshot converged = await device
            .readConvergence();
        expect(
          converged.facts.provesNoBlockingWork,
          isTrue,
          reason:
              'the device still reports blocking work after the retry '
              '(pending=${converged.facts.pendingGroupCount} '
              'inFlight=${converged.facts.inFlightGroupCount})',
        );
      },
    );

    testWithEvidence(
      _evidence('LOST-RESPONSE-NO-DOUBLE-APPLY'),
      're-sending after a lost response is suppressed by the server operation '
      'receipts, so no change is applied twice',
      () async {
        final _Fixture fixture = await _Fixture.open(devices: 2);
        addTearDown(fixture.close);
        final ProductionDevice author = fixture.devices.first;
        final ProductionDevice observer = fixture.devices.last;
        final String taskId = await author.createTask('Committed exactly once');

        fixture.server.dropNextPushResponse = true;
        await expectLater(author.syncNow(), throwsA(isA<LostPushResponse>()));
        final int headAfterCommit = fixture.server.headSeq;
        expect(
          headAfterCommit,
          greaterThan(0),
          reason: 'the server must have committed before the response was lost',
        );

        // The retry re-sends the same operation ids. The server has receipts for
        // them, so it allocates no new sequence and appends no new feed row.
        await author.syncNow();
        expect(
          fixture.server.headSeq,
          headAfterCommit,
          reason: 'the re-send allocated a second server sequence',
        );

        await observer.pullToHead();
        expect(
          await observer.countRows(
            'SELECT COUNT(*) FROM tasks WHERE profile_id = ? AND id = ?',
            <Object?>[kHarnessProfileId, taskId],
          ),
          1,
          reason: 'the duplicate delivery produced a second local row',
        );
      },
    );
  });

  group('given a batch the server refuses for a stale snapshot epoch', () {
    testWithEvidence(
      _evidence('STALE-EPOCH-RESENDABLE'),
      'a stale-epoch refusal leaves the group re-sendable with its queued '
      'intent intact',
      () async {
        final _Fixture fixture = await _Fixture.open();
        addTearDown(fixture.close);
        final ProductionDevice device = fixture.device;
        await device.createTask('Written against the current epoch');
        await device.syncNow();

        // A retention reset. The device now holds a stale epoch, so its next
        // push must be refused before any server mutation.
        fixture.server.bumpEpoch();
        await device.createTask('Written against a stale epoch');
        final int operationsBefore = await device.countRows(
          'SELECT COUNT(*) FROM outbox_mutations WHERE profile_id = ?',
          <Object?>[kHarnessProfileId],
        );

        final SyncRunReport refused = await device.syncNow();
        expect(
          refused.staleEpoch,
          isTrue,
          reason: 'the stale-epoch push must be refused',
        );
        expect(
          await device.inFlightGroupCount(),
          0,
          reason:
              'the refused group stayed in_flight, so a bootstrap could never '
              'rebase anything readyGroups can see',
        );
        expect(
          await device.pendingGroupCount(),
          greaterThan(0),
          reason: 'a refusal is not a loss: the intent must remain queued',
        );
        expect(
          await device.countRows(
            'SELECT COUNT(*) FROM outbox_mutations WHERE profile_id = ?',
            <Object?>[kHarnessProfileId],
          ),
          operationsBefore,
          reason: 'the refusal dropped or rewrote queued operations',
        );

        // A verified bootstrap rebases the queued intent onto the new epoch;
        // the same rows then push normally.
        await device.bootstrapOntoEpoch(fixture.server.epoch);
        final SyncRunReport rebased = await device.syncNow();
        expect(rebased.staleEpoch, isFalse);
        expect(await device.pendingGroupCount(), 0);
        expect(await device.inFlightGroupCount(), 0);
      },
    );
  });

  group('given a device killed between beginSend and the response', () {
    testWithEvidence(
      _evidence('RELAUNCH-RECOVERS'),
      'a relaunched device recovers its interrupted rows on its own, with no '
      'operator action',
      () async {
        final _Fixture fixture = await _Fixture.open();
        addTearDown(fixture.close);
        final ProductionDevice device = fixture.device;
        final String taskId = await device.createTask('Interrupted mid-send');
        await device.strandQueuedWorkAsInFlight();
        expect(await device.inFlightGroupCount(), greaterThan(0));

        await device.restart();
        expect(
          await device.inFlightGroupCount(),
          greaterThan(0),
          reason: 'relaunch alone cannot settle a durable in_flight row',
        );

        // The ordinary exchange a launch trigger performs. Nothing else runs.
        final SyncRunReport relaunched = await device.syncNow();
        expect(relaunched.rejectedGroups, 0);
        expect(
          await device.inFlightGroupCount(),
          0,
          reason:
              'the interrupted row was never re-armed, so the device can '
              'never converge without operator action',
        );
        expect(await device.pendingGroupCount(), 0);
        expect(
          fixture.server.liveEntities.containsKey('task/$taskId'),
          isTrue,
          reason: 'the recovered group never reached the server',
        );
        final SyncConvergenceSnapshot converged = await device
            .readConvergence();
        expect(converged.facts.provesNoBlockingWork, isTrue);
      },
    );

    testWithEvidence(
      _evidence('REPEATED-RESTART-IDEMPOTENT'),
      'repeated crash and restart reaches the same decision and preserves '
      'local rows, journal intent, and receipts',
      () async {
        final _Fixture fixture = await _Fixture.open();
        addTearDown(fixture.close);
        final ProductionDevice device = fixture.device;
        final String taskId = await device.createTask('Survives every restart');
        await device.strandQueuedWorkAsInFlight();

        // Three relaunches before any exchange: recovery must be a decision
        // about durable state, not about how many times the process started.
        for (int attempt = 0; attempt < 3; attempt += 1) {
          await device.restart();
        }
        expect(
          await device.countRows(
            'SELECT COUNT(*) FROM tasks WHERE profile_id = ? AND id = ?',
            <Object?>[kHarnessProfileId, taskId],
          ),
          1,
          reason: 'a restart must never drop the local row',
        );
        expect(
          await device.countRows(
            'SELECT COUNT(*) FROM outbox_mutations WHERE profile_id = ?',
            <Object?>[kHarnessProfileId],
          ),
          greaterThan(0),
          reason: 'a restart must never drop the queued outbox intent',
        );

        await device.syncNow();
        final int headAfterFirstRun = fixture.server.headSeq;
        expect(headAfterFirstRun, greaterThan(0));
        expect(await device.inFlightGroupCount(), 0);
        expect(await device.pendingGroupCount(), 0);

        // The same decision again: another restart and another exchange find
        // nothing to recover and produce no second server sequence.
        await device.restart();
        await device.syncNow();
        expect(
          fixture.server.headSeq,
          headAfterFirstRun,
          reason: 'a later restart re-sent already-accepted work',
        );
        expect(await device.inFlightGroupCount(), 0);
        expect(await device.pendingGroupCount(), 0);
        expect(
          await device.countRows(
            'SELECT COUNT(*) FROM tasks WHERE profile_id = ? AND id = ?',
            <Object?>[kHarnessProfileId, taskId],
          ),
          1,
        );
      },
    );
  });
}
