/// Sync trigger scheduling semantics (R-SYNC-005, design.md §14).
///
/// The table-driven classification of each trigger source (user-initiated,
/// foreground reconcile, debounced, opportunistic, backoff-clearing, realtime
/// hint, data-saver deferrable) plus the work-kind merge lattice.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/sync_trigger.dart';

import '../../../../helpers/evidence.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-TRIGGER-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.7'),
  requirements: <RequirementId>[RequirementId('R-SYNC-005')],
);

void main() {
  group('SyncTriggerSemantics classification', () {
    testWithEvidence(
      _evidence('USER-INITIATED'),
      'only a manual trigger is user-initiated',
      () {
        expect(SyncTriggerSource.manual.isUserInitiated, isTrue);
        for (final SyncTriggerSource source in SyncTriggerSource.values) {
          if (source != SyncTriggerSource.manual) {
            expect(source.isUserInitiated, isFalse, reason: '$source');
          }
        }
      },
    );

    testWithEvidence(
      _evidence('FOREGROUND-RECONCILE'),
      'launch and resume are foreground reconciles; nothing else is',
      () {
        expect(SyncTriggerSource.appLaunch.isForegroundReconcile, isTrue);
        expect(SyncTriggerSource.appResume.isForegroundReconcile, isTrue);
        expect(SyncTriggerSource.manual.isForegroundReconcile, isFalse);
        expect(SyncTriggerSource.idle.isForegroundReconcile, isFalse);
      },
    );

    testWithEvidence(
      _evidence('DEBOUNCED-LOCAL-EDIT'),
      'only a local edit opens the debounce window',
      () {
        expect(SyncTriggerSource.localEdit.isDebounced, isTrue);
        expect(SyncTriggerSource.manual.isDebounced, isFalse);
      },
    );

    testWithEvidence(
      _evidence('OPPORTUNISTIC-AND-DATA-SAVER'),
      'idle, connectivity-regained and background are opportunistic and '
      'deferrable under data-saver',
      () {
        for (final SyncTriggerSource source in <SyncTriggerSource>[
          SyncTriggerSource.idle,
          SyncTriggerSource.connectivityRegained,
          SyncTriggerSource.appBackground,
        ]) {
          expect(source.isOpportunistic, isTrue, reason: '$source');
          expect(source.isDeferrableUnderDataSaver, isTrue, reason: '$source');
        }
        expect(SyncTriggerSource.manual.isOpportunistic, isFalse);
        expect(SyncTriggerSource.manual.isDeferrableUnderDataSaver, isFalse);
      },
    );

    testWithEvidence(
      _evidence('CLEARS-BACKOFF'),
      'manual retry and regained connectivity clear the backoff gate',
      () {
        expect(SyncTriggerSource.manual.clearsBackoff, isTrue);
        expect(SyncTriggerSource.connectivityRegained.clearsBackoff, isTrue);
        expect(SyncTriggerSource.localEdit.clearsBackoff, isFalse);
      },
    );

    testWithEvidence(
      _evidence('REALTIME-HINT'),
      'only a realtime hint is classified as a realtime hint',
      () {
        expect(SyncTriggerSource.realtimeHint.isRealtimeHint, isTrue);
        expect(SyncTriggerSource.appLaunch.isRealtimeHint, isFalse);
      },
    );
  });

  group('mergeWorkKind lattice', () {
    testWithEvidence(
      _evidence('PUSH-AND-PULL-SUPERSET'),
      'combining push and pull yields pushAndPull',
      () {
        expect(
          mergeWorkKind(SyncWorkKind.push, SyncWorkKind.pull),
          SyncWorkKind.pushAndPull,
        );
        expect(
          mergeWorkKind(SyncWorkKind.pushAndPull, SyncWorkKind.none),
          SyncWorkKind.pushAndPull,
        );
      },
    );

    testWithEvidence(
      _evidence('SINGLE-SIDED-MERGES'),
      'merging with none preserves the single-sided work kind',
      () {
        expect(
          mergeWorkKind(SyncWorkKind.push, SyncWorkKind.none),
          SyncWorkKind.push,
        );
        expect(
          mergeWorkKind(SyncWorkKind.none, SyncWorkKind.pull),
          SyncWorkKind.pull,
        );
        expect(
          mergeWorkKind(SyncWorkKind.none, SyncWorkKind.none),
          SyncWorkKind.none,
        );
      },
    );
  });
}
