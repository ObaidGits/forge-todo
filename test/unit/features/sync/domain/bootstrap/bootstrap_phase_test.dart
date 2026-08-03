/// Bootstrap phases, rebase results and reporting (R-SYNC-006, data-model.md
/// §6).
///
/// A RebaseResult must carry the id its effect requires; a BootstrapReport
/// counts new-epoch groups and durable conflicts; a BootstrapException renders
/// the failing phase.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/bootstrap/bootstrap_phase.dart';

import '../../../../../helpers/evidence.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-BOOTSTRAP-PHASE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.5'),
  requirements: <RequirementId>[RequirementId('R-SYNC-006')],
);

RebaseResult _group(String commandId) => RebaseResult(
  commandId: commandId,
  effect: RebaseEffect.newEpochGroup,
  stableResultCode: 'ok',
  stablePayloadVersion: 1,
  newGroupId: 'grp-$commandId',
);

RebaseResult _conflict(String commandId) => RebaseResult(
  commandId: commandId,
  effect: RebaseEffect.durableConflict,
  stableResultCode: 'ok',
  stablePayloadVersion: 1,
  conflictArtifactId: 'art-$commandId',
);

void main() {
  group('RebaseResult construction', () {
    testWithEvidence(
      _evidence('NEW-EPOCH-GROUP-REQUIRES-GROUP-ID'),
      'a new-epoch group rebase without a group id is rejected',
      () {
        expect(
          () => RebaseResult(
            commandId: 'c1',
            effect: RebaseEffect.newEpochGroup,
            stableResultCode: 'ok',
            stablePayloadVersion: 1,
          ),
          throwsA(isA<ArgumentError>()),
        );
      },
    );

    testWithEvidence(
      _evidence('DURABLE-CONFLICT-REQUIRES-ARTIFACT-ID'),
      'a durable-conflict rebase without an artifact id is rejected',
      () {
        expect(
          () => RebaseResult(
            commandId: 'c1',
            effect: RebaseEffect.durableConflict,
            stableResultCode: 'ok',
            stablePayloadVersion: 1,
          ),
          throwsA(isA<ArgumentError>()),
        );
      },
    );

    testWithEvidence(
      _evidence('VALID-RESULTS-BUILD'),
      'valid new-epoch and durable-conflict results build with their ids',
      () {
        expect(_group('c1').newGroupId, 'grp-c1');
        expect(_conflict('c2').conflictArtifactId, 'art-c2');
      },
    );
  });

  group('BootstrapReport counts', () {
    testWithEvidence(
      _evidence('COUNTS-GROUPS-AND-CONFLICTS'),
      'the report counts new-epoch groups and durable conflicts separately',
      () {
        final BootstrapReport report = BootstrapReport(
          trigger: BootstrapTrigger.staleEpoch,
          commitSeq: 100,
          newEpoch: 7,
          rebaseResults: <RebaseResult>[
            _group('c1'),
            _group('c2'),
            _conflict('c3'),
          ],
          localOnlyItemsPreserved: 4,
          receiptsPreserved: 9,
          pulledChangeCount: 12,
        );
        expect(report.newEpochGroupCount, 2);
        expect(report.durableConflictCount, 1);
        expect(report.trigger, BootstrapTrigger.staleEpoch);
      },
    );
  });

  group('BootstrapException', () {
    testWithEvidence(
      _evidence('TOSTRING-RENDERS-PHASE'),
      'the exception renders the failing phase and reason',
      () {
        const BootstrapException exception = BootstrapException(
          BootstrapPhase.verify,
          'manifest mismatch',
        );
        expect(exception.phase, BootstrapPhase.verify);
        expect(exception.toString(), contains('verify'));
        expect(exception.toString(), contains('manifest mismatch'));
      },
    );
  });
}
