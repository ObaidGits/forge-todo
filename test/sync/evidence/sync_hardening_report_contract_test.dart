/// Property 10 gate: the sync-hardening evidence report is honest by
/// construction (task 3.20; R-SYNC-007, NFR-MAIN-004, NFR-REL-003, NFR-REL-004,
/// NFR-SEC-001).
///
/// **Property 10: Evidence Honesty - Readiness Follows Executed Gates**
/// **Validates: Requirements 1.16, 2.16**
///
/// This runs the report contract against the committed report, and then proves
/// every rule by failing it once against a deliberate violation of the same
/// report. A guardrail that has never rejected anything is assumed broken, and
/// `/tool/` is gitignored, so this tracked suite is where the rule lives.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../helpers/evidence.dart';
import '../replication_matrix.dart';
import 'sync_hardening_report_contract.dart';

/// The report clause `2.16` requires.
///
/// It lives under `docs/support/` rather than `docs/evidence/` because
/// `.gitignore` ignores `/docs/evidence/` (like `/tool/`), and a report this
/// tracked test asserts on must exist for everyone who clones the repository.
const String kReportPath = 'docs/support/sync-hardening-evidence-report.md';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-EVIDENCEREPORT-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.9'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-007'),
    RequirementId('NFR-MAIN-004'),
    RequirementId('NFR-REL-003'),
    RequirementId('NFR-REL-004'),
    RequirementId('NFR-SEC-001'),
  ],
);

MatrixCoverageFacts _facts(ReplicationMatrix matrix) => MatrixCoverageFacts(
  entityCount: matrix.entityTypes.length,
  cellCount: matrix.cells.length,
  provedCells: matrix.proved.length,
  specialCells: matrix.special.length,
  gapCells: matrix.gaps.length,
  unexplainedCellKeys: <String>[
    for (final MatrixCell cell in matrix.unexplainedCells) cell.key,
  ],
  staleDeclarationKeys: <String>[
    for (final MatrixGapDeclaration declaration in matrix.staleDeclarations)
      declaration.key,
  ],
  declaredGapDimensions: <String>{
    for (final MatrixCell cell in matrix.gaps) cell.dimension.wire,
  },
);

/// Replaces the first line containing [needle] with [replacement] applied to
/// that line. Used to plant one deliberate violation at a time.
String _mutateLine(
  String markdown,
  String needle,
  String Function(String line) replacement,
) {
  final List<String> lines = markdown.split('\n');
  for (int index = 0; index < lines.length; index += 1) {
    if (lines[index].contains(needle)) {
      lines[index] = replacement(lines[index]);
      return lines.join('\n');
    }
  }
  fail('The report no longer contains a line with "$needle".');
}

String _stripBackticks(String value) => value.replaceAll('`', '');

Set<ReportRule> _rules(List<ReportViolation> violations) => <ReportRule>{
  for (final ReportViolation violation in violations) violation.rule,
};

void main() {
  late String report;
  late MatrixCoverageFacts facts;

  setUpAll(() {
    report = File(kReportPath).readAsStringSync();
    facts = _facts(generateReplicationMatrix());
  });

  group('the committed report satisfies clause 2.16', () {
    testWithEvidence(
      _evidence('CONTRACT-HOLDS'),
      'the report has every required heading, status, artifact, traceability, '
      'matrix link, gate class, and no unsupported readiness claim',
      () {
        final List<ReportViolation> violations = validateSyncHardeningReport(
          markdown: report,
          matrix: facts,
        );
        expect(
          violations.map((ReportViolation item) => item.toString()).toList(),
          isEmpty,
        );
      },
    );

    testWithEvidence(
      _evidence('ARTIFACTS-EXIST'),
      'every cited in-repo artifact exists, so a citation cannot rot into a '
      'path that proves nothing',
      () {
        final RegExp backticked = RegExp('`([^`]+)`');
        final Set<String> missing = <String>{};
        for (final RegExpMatch match in backticked.allMatches(report)) {
          final String value = match.group(1)!;
          final bool looksLikePath =
              value.startsWith('test/') ||
              value.startsWith('lib/') ||
              value.startsWith('docs/') ||
              value.startsWith('supabase/') ||
              value.startsWith('integration_test/');
          if (!looksLikePath) {
            continue;
          }
          // A citation may pin a line (`path.dart:493`); the file is the fact.
          final String path = value.split(':').first;
          if (!File(path).existsSync() && !Directory(path).existsSync()) {
            missing.add(value);
          }
        }
        expect(missing.toList()..sort(), isEmpty);
      },
    );

    testWithEvidence(
      _evidence('GATE-CLASSES-SEPARATED'),
      'the report separates hermetic, local, hosted, and physical gate classes, '
      'records the executed hosted gate as executed, and keeps the unexecuted '
      'physical gate Blocked',
      () {
        for (final String gateClass in kRequiredGateClasses) {
          expect(report, contains('`$gateClass`'));
        }
        // Whitespace-tolerant: the table is space-padded for alignment.
        // The hosted gate executed on this host under task 5.1, so its row must
        // say so; the physical gate has not, so its row must stay Blocked. A
        // row may only claim what its artifact carries, which is why each
        // readiness gate is asserted against its own recorded state rather than
        // against one shared expectation.
        expect(
          report,
          matches(
            RegExp(
              '\\|\\s*`hosted-supabase`\\s*\\|\\s*yes\\s*\\|\\s*'
              '\\*\\*Confirmed\\*\\*\\s*\\|',
            ),
          ),
        );
        expect(
          report,
          matches(
            RegExp(
              '\\|\\s*`physical-android-linux`\\s*\\|\\s*no\\s*\\|\\s*'
              '\\*\\*Blocked\\*\\*\\s*\\|',
            ),
          ),
        );
        // Readiness still needs both, so the readiness verdict must remain
        // unsupported while one of the two has not executed and passed.
        expect(
          _rules(
            validateSyncHardeningReport(
              markdown: '$report\nSync is production-ready.\n',
              matrix: facts,
            ),
          ),
          contains(ReportRule.unsupportedReadinessClaim),
        );
      },
    );
  });

  group('each rule rejects its deliberate violation', () {
    testWithEvidence(
      _evidence('REJECTS-MISSING-HEADING'),
      'a removed '
      'required heading is rejected',
      () {
        final String violated = _mutateLine(
          report,
          '## Confirmed Defects',
          (String line) => '## Defects We Found',
        );
        final List<ReportViolation> violations = validateSyncHardeningReport(
          markdown: violated,
          matrix: facts,
        );
        expect(_rules(violations), contains(ReportRule.missingHeading));
      },
    );

    testWithEvidence(
      _evidence('REJECTS-BAD-STATUS'),
      'a finding whose evidence status is outside the allowed four is rejected',
      () {
        final String violated = _mutateLine(
          report,
          'both resolved through the same activation path',
          (String line) =>
              line.replaceFirst('**Confirmed**', '**Mostly fine**'),
        );
        final List<ReportViolation> violations = validateSyncHardeningReport(
          markdown: violated,
          matrix: facts,
        );
        expect(_rules(violations), contains(ReportRule.findingEvidenceStatus));
      },
    );

    testWithEvidence(
      _evidence('REJECTS-MISSING-ARTIFACT'),
      'a finding with no artifact is rejected',
      () {
        final String violated = _mutateLine(
          report,
          'both resolved through the same activation path',
          (String line) => line.replaceFirst(
            '`test/sync/automatic_same_account_adoption_test.dart`',
            'covered by the adoption tests',
          ),
        );
        final List<ReportViolation> violations = validateSyncHardeningReport(
          markdown: violated,
          matrix: facts,
        );
        expect(_rules(violations), contains(ReportRule.findingArtifact));
      },
    );

    testWithEvidence(
      _evidence('REJECTS-MISSING-LOCAL-CLAUSE'),
      'a change without exact local bugfix clauses is rejected',
      () {
        final String violated = _mutateLine(
          report,
          '| C-01',
          (String line) => line.replaceFirst(
            '`1.1`, `1.2`, `2.1`, `2.2`',
            'the provisioning clauses',
          ),
        );
        final List<ReportViolation> violations = validateSyncHardeningReport(
          markdown: violated,
          matrix: facts,
        );
        expect(_rules(violations), contains(ReportRule.changeLocalClause));
      },
    );

    testWithEvidence(
      _evidence('REJECTS-MISSING-CANONICAL-REQUIREMENT'),
      'a change without exact canonical requirement IDs is rejected',
      () {
        final String violated = _mutateLine(
          report,
          '| C-01',
          (String line) => line.replaceFirst(
            '`R-SYNC-001`, `R-SYNC-003`, `R-SYNC-004`, `R-SYNC-006`, '
                '`NFR-SEC-002`',
            'the sync requirements',
          ),
        );
        final List<ReportViolation> violations = validateSyncHardeningReport(
          markdown: violated,
          matrix: facts,
        );
        expect(
          _rules(violations),
          contains(ReportRule.changeCanonicalRequirement),
        );
      },
    );

    testWithEvidence(
      _evidence('REJECTS-MISSING-CANONICAL-TASK'),
      'a change without exact canonical task IDs is rejected',
      () {
        final String violated = _mutateLine(
          report,
          '| C-01',
          (String line) => line.replaceFirst(
            '`9.1`, `9.3`, `9.5`, `9.7`',
            'the Wave 9 sync tasks',
          ),
        );
        final List<ReportViolation> violations = validateSyncHardeningReport(
          markdown: violated,
          matrix: facts,
        );
        expect(_rules(violations), contains(ReportRule.changeCanonicalTask));
      },
    );

    testWithEvidence(
      _evidence('REJECTS-MATRIX-ROW-WITHOUT-EVIDENCE'),
      'a generated matrix row that links no evidence is rejected',
      () {
        final String violated = _mutateLine(report, '| `operation_update`', (
          String line,
        ) {
          final List<String> cells = line.split('|');
          cells[cells.length - 2] =
              ' ${_stripBackticks(cells[cells.length - 2]).trim()} ';
          return cells.join('|');
        });
        final List<ReportViolation> violations = validateSyncHardeningReport(
          markdown: violated,
          matrix: facts,
        );
        expect(_rules(violations), contains(ReportRule.matrixRowEvidence));
      },
    );

    testWithEvidence(
      _evidence('REJECTS-UNEXPLAINED-MATRIX-CELL'),
      'an unexplained generated matrix cell is rejected even when the report '
      'text is unchanged',
      () {
        final MatrixCoverageFacts withUnexplained = MatrixCoverageFacts(
          entityCount: facts.entityCount,
          cellCount: facts.cellCount,
          provedCells: facts.provedCells,
          specialCells: facts.specialCells,
          gapCells: facts.gapCells + 1,
          unexplainedCellKeys: const <String>['task/typed_applier'],
          staleDeclarationKeys: facts.staleDeclarationKeys,
          declaredGapDimensions: facts.declaredGapDimensions,
        );
        final List<ReportViolation> violations = validateSyncHardeningReport(
          markdown: report,
          matrix: withUnexplained,
        );
        expect(_rules(violations), contains(ReportRule.matrixUnexplainedCell));
      },
    );

    testWithEvidence(
      _evidence('REJECTS-READINESS-CLAIM'),
      'readiness wording is rejected while the hosted or physical gate has not '
      'executed and passed',
      () {
        final String violated =
            '$report\nSame-account sync is production-ready.\n';
        final List<ReportViolation> violations = validateSyncHardeningReport(
          markdown: violated,
          matrix: facts,
        );
        expect(
          _rules(violations),
          contains(ReportRule.unsupportedReadinessClaim),
        );
      },
    );

    testWithEvidence(
      _evidence('REJECTS-UNEXECUTED-GATE-PASS'),
      'an unexecuted gate that claims anything other than Blocked is rejected',
      () {
        // Planted on the physical row, which is the gate class that has not
        // executed. The hosted row now legitimately reads Confirmed, so
        // mutating it would prove nothing.
        final String violated = _mutateLine(
          report,
          '`physical-android-linux`',
          (String line) => line.replaceFirst('**Blocked**', '**Confirmed**'),
        );
        final List<ReportViolation> violations = validateSyncHardeningReport(
          markdown: violated,
          matrix: facts,
        );
        expect(_rules(violations), contains(ReportRule.gateResultMismatch));
      },
    );
  });
}
