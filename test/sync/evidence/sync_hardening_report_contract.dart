/// The machine-checked contract for the sync-hardening evidence report
/// (task 3.20; R-SYNC-007, NFR-MAIN-004, NFR-REL-003, NFR-REL-004,
/// NFR-SEC-001).
///
/// **Property 10: Evidence Honesty - Readiness Follows Executed Gates**
/// **Validates: Requirements 1.16, 2.16**
///
/// ## Why this lives under `test/`
///
/// `.gitignore` ignores `/tool/` entirely, so a validator written only as a
/// Python script does not run for anyone else. The repository's governance
/// validators (`tool/trace_contract.py`, `tool/release/evidence_registry.py`)
/// therefore keep their permanent counterparts under `test/`, which is
/// tracked. This library is that counterpart for
/// `docs/evidence/SYNC-LIVE-CONVERGENCE-HARDENING.md`: it is pure Dart, takes
/// the report text plus generated matrix facts, and returns violations. The
/// report itself cannot vouch for its own honesty, so the rules are executed
/// against it by `sync_hardening_report_contract_test.dart`, which also proves
/// every rule by failing it once against a deliberate violation.
///
/// ## What it enforces (clause `2.16`, design Property 10)
///
///  * every required heading exists exactly once, in the required order;
///  * every finding carries one allowed evidence status and an artifact;
///  * every change carries exact local clauses, canonical requirement IDs, and
///    canonical task IDs;
///  * every generated matrix row links its evidence, and the generated matrix
///    has no unexplained cell and no stale declaration;
///  * the four gate classes are separated, and an unexecuted gate stays
///    **Blocked**; and
///  * readiness wording ("100%", "production-ready", "fully verified", ...) is
///    refused while the hosted or physical gate has not executed and passed.
library;

/// The exact headings clause `2.16` requires, in order.
const List<String> kRequiredReportHeadings = <String>[
  'Executive Result',
  'Confirmed Defects',
  'Profile Provisioning and Account Linking',
  'Auth Restore and Automatic Triggers',
  'Push, Pull, Offline, Retry, and Live Convergence',
  'Conflicts, Deletes, Restores, and Multi-Device Races',
  'Cursors, Epochs, Bootstrap, Ordering, and Deferred Rows',
  'Replication Manifest Coverage',
  'Failures, Observability, Security, and Performance',
  'Changes and Exact Traceability',
  'Automated Verification',
  'Hosted Backend Verification',
  'Physical Android and Linux Verification',
  'Residual Risks and Release Gates',
];

/// The only evidence statuses this bugfix allows a finding to carry.
const List<String> kAllowedEvidenceStatuses = <String>[
  'Confirmed',
  'Not reproduced',
  'Hypothesis rejected',
  'Blocked',
];

/// The four gate classes that must stay separated in the report.
const List<String> kRequiredGateClasses = <String>[
  'hermetic-automation',
  'local-supabase',
  'hosted-supabase',
  'physical-android-linux',
];

/// The gate classes whose execution is required before any readiness claim.
const List<String> kReadinessGateClasses = <String>[
  'hosted-supabase',
  'physical-android-linux',
];

/// Wording that overstates readiness. Matched case-insensitively.
const List<String> kUnsupportedReadinessPhrases = <String>[
  '100%',
  'production-ready',
  'production ready',
  'fully verified',
  'fully convergent',
  'fully proven',
  'release-ready',
  'ready for release',
  'ready for production',
  'completely verified',
];

/// One rule this contract can reject a report with.
enum ReportRule {
  missingHeading('missing-heading'),
  duplicateHeading('duplicate-heading'),
  headingOutOfOrder('heading-out-of-order'),
  findingEvidenceStatus('finding-evidence-status'),
  findingArtifact('finding-artifact'),
  changeLocalClause('change-local-clause'),
  changeCanonicalRequirement('change-canonical-requirement'),
  changeCanonicalTask('change-canonical-task'),
  matrixRowEvidence('matrix-row-evidence'),
  matrixUnexplainedCell('matrix-unexplained-cell'),
  matrixStaleDeclaration('matrix-stale-declaration'),
  gateClassMissing('gate-class-missing'),
  gateResultMismatch('gate-result-mismatch'),
  unsupportedReadinessClaim('unsupported-readiness-claim'),
  noFindings('no-findings'),
  noChanges('no-changes');

  const ReportRule(this.code);

  final String code;
}

/// One rejected fact about the report.
final class ReportViolation {
  const ReportViolation({
    required this.rule,
    required this.locator,
    required this.detail,
  });

  final ReportRule rule;

  /// Where the violation is: a heading, a row id, or a gate class. Never
  /// user content.
  final String locator;
  final String detail;

  @override
  String toString() => '${rule.code} [$locator] $detail';
}

/// The generated matrix facts the report is checked against.
///
/// The report may not assert coverage the generator did not produce, so the
/// numbers come from `generateReplicationMatrix()` at validation time rather
/// than from the report's own prose.
final class MatrixCoverageFacts {
  const MatrixCoverageFacts({
    required this.entityCount,
    required this.cellCount,
    required this.provedCells,
    required this.specialCells,
    required this.gapCells,
    required this.unexplainedCellKeys,
    required this.staleDeclarationKeys,
    required this.declaredGapDimensions,
  });

  final int entityCount;
  final int cellCount;
  final int provedCells;
  final int specialCells;
  final int gapCells;

  /// Gap cells with no declaration: the report cannot explain them either.
  final List<String> unexplainedCellKeys;

  /// Declarations whose cell is no longer a gap.
  final List<String> staleDeclarationKeys;

  /// Every matrix dimension that still carries a declared gap.
  final Set<String> declaredGapDimensions;
}

final RegExp _headingPattern = RegExp(r'^## (.+)$');
final RegExp _backtickedValue = RegExp('`([^`]+)`');
final RegExp _canonicalRequirementId = RegExp(
  r'^(?:R|NFR)-[A-Z][A-Z0-9]*-[0-9]{3}$',
);
final RegExp _exactClauseOrTaskId = RegExp(r'^[1-9][0-9]*\.[1-9][0-9]*$');
final RegExp _findingId = RegExp(r'^F-[0-9]{2}$');
final RegExp _sentenceSplit = RegExp(r'(?<=[.;:!?])\s+');
final RegExp _denialMarker = RegExp(
  r'\b(?:no|not|never|none|without|cannot|forbid\w*|forbidden|prohibit\w*|'
  r'withheld|withhold\w*|unsupported|refus\w*|reject\w*|until|unless|'
  r'absent|blocked|neither|nor)\b',
  caseSensitive: false,
);

/// One parsed markdown table.
final class _Table {
  _Table({required this.header, required this.rows, required this.line});

  final List<String> header;
  final List<List<String>> rows;
  final int line;

  String get kind => header.isEmpty ? '' : header.first;

  int columnIndex(String name) => header.indexOf(name);

  String cell(List<String> row, String column) {
    final int index = columnIndex(column);
    if (index < 0 || index >= row.length) {
      return '';
    }
    return row[index].trim();
  }
}

List<String> _cells(String line) => line
    .trim()
    .replaceAll(RegExp(r'^\|'), '')
    .replaceAll(RegExp(r'\|$'), '')
    .split('|')
    .map((String cell) => cell.trim())
    .toList(growable: false);

bool _isSeparatorRow(String line) =>
    RegExp(r'^\|[\s:|-]+\|$').hasMatch(line.trim());

List<_Table> _parseTables(List<String> lines) {
  final List<_Table> tables = <_Table>[];
  int index = 0;
  while (index < lines.length) {
    final String line = lines[index].trim();
    final bool isRow = line.startsWith('|') && line.endsWith('|');
    if (!isRow || _isSeparatorRow(line)) {
      index += 1;
      continue;
    }
    if (index + 1 >= lines.length || !_isSeparatorRow(lines[index + 1])) {
      index += 1;
      continue;
    }
    final List<String> header = _cells(line);
    final List<List<String>> rows = <List<String>>[];
    int cursor = index + 2;
    while (cursor < lines.length) {
      final String candidate = lines[cursor].trim();
      if (!candidate.startsWith('|') || !candidate.endsWith('|')) {
        break;
      }
      if (!_isSeparatorRow(candidate)) {
        rows.add(_cells(candidate));
      }
      cursor += 1;
    }
    tables.add(_Table(header: header, rows: rows, line: index + 1));
    index = cursor;
  }
  return tables;
}

List<String> _backticked(String cell) => _backtickedValue
    .allMatches(cell)
    .map((RegExpMatch match) => match.group(1)!)
    .toList(growable: false);

void _checkHeadings(List<String> lines, List<ReportViolation> violations) {
  final List<String> found = <String>[];
  for (final String line in lines) {
    final RegExpMatch? match = _headingPattern.firstMatch(line);
    if (match != null) {
      found.add(match.group(1)!.trim());
    }
  }
  for (final String required in kRequiredReportHeadings) {
    final int count = found.where((String item) => item == required).length;
    if (count == 0) {
      violations.add(
        ReportViolation(
          rule: ReportRule.missingHeading,
          locator: required,
          detail: 'clause 2.16 requires this exact heading',
        ),
      );
    } else if (count > 1) {
      violations.add(
        ReportViolation(
          rule: ReportRule.duplicateHeading,
          locator: required,
          detail: 'the heading appears $count times',
        ),
      );
    }
  }
  final List<String> ordered = found
      .where(kRequiredReportHeadings.contains)
      .toList(growable: false);
  final List<String> expected = kRequiredReportHeadings
      .where(ordered.contains)
      .toList(growable: false);
  for (int index = 0; index < expected.length; index += 1) {
    if (index >= ordered.length || ordered[index] != expected[index]) {
      violations.add(
        ReportViolation(
          rule: ReportRule.headingOutOfOrder,
          locator: expected[index],
          detail: 'required headings must keep clause 2.16 order',
        ),
      );
      break;
    }
  }
}

void _checkFindings(List<_Table> tables, List<ReportViolation> violations) {
  final List<_Table> findingTables = tables
      .where((_Table table) => table.kind == 'Finding')
      .toList(growable: false);
  int rowCount = 0;
  for (final _Table table in findingTables) {
    for (final List<String> row in table.rows) {
      rowCount += 1;
      final String id = table.cell(row, 'Finding');
      final String locator = _findingId.hasMatch(id)
          ? id
          : 'line ${table.line} row "$id"';
      final String status = table.cell(row, 'Evidence status');
      final String plainStatus = status.replaceAll('*', '').trim();
      if (!kAllowedEvidenceStatuses.contains(plainStatus)) {
        violations.add(
          ReportViolation(
            rule: ReportRule.findingEvidenceStatus,
            locator: locator,
            detail:
                'evidence status must be one of '
                '${kAllowedEvidenceStatuses.join(", ")}; found "$plainStatus"',
          ),
        );
      }
      if (_backticked(table.cell(row, 'Artifact')).isEmpty) {
        violations.add(
          ReportViolation(
            rule: ReportRule.findingArtifact,
            locator: locator,
            detail: 'every finding must cite a reproducer or gate artifact',
          ),
        );
      }
    }
  }
  if (rowCount == 0) {
    violations.add(
      const ReportViolation(
        rule: ReportRule.noFindings,
        locator: 'Finding',
        detail: 'the report records no finding rows',
      ),
    );
  }
}

void _checkChanges(List<_Table> tables, List<ReportViolation> violations) {
  final List<_Table> changeTables = tables
      .where((_Table table) => table.kind == 'Change')
      .toList(growable: false);
  int rowCount = 0;
  for (final _Table table in changeTables) {
    for (final List<String> row in table.rows) {
      rowCount += 1;
      final String locator = table.cell(row, 'Change');
      final List<String> clauses = _backticked(
        table.cell(row, 'Local clauses'),
      );
      final List<String> requirements = _backticked(
        table.cell(row, 'Canonical requirements'),
      );
      final List<String> tasks = _backticked(
        table.cell(row, 'Canonical tasks'),
      );
      if (clauses.isEmpty ||
          clauses.any(
            (String clause) => !_exactClauseOrTaskId.hasMatch(clause),
          )) {
        violations.add(
          ReportViolation(
            rule: ReportRule.changeLocalClause,
            locator: locator,
            detail:
                'every change must cite exact local bugfix clauses; '
                'found ${clauses.isEmpty ? "none" : clauses}',
          ),
        );
      }
      if (requirements.isEmpty ||
          requirements.any(
            (String id) => !_canonicalRequirementId.hasMatch(id),
          )) {
        violations.add(
          ReportViolation(
            rule: ReportRule.changeCanonicalRequirement,
            locator: locator,
            detail:
                'every change must cite exact canonical requirement IDs; '
                'found ${requirements.isEmpty ? "none" : requirements}',
          ),
        );
      }
      if (tasks.isEmpty ||
          tasks.any((String task) => !_exactClauseOrTaskId.hasMatch(task))) {
        violations.add(
          ReportViolation(
            rule: ReportRule.changeCanonicalTask,
            locator: locator,
            detail:
                'every change must cite exact canonical task IDs; '
                'found ${tasks.isEmpty ? "none" : tasks}',
          ),
        );
      }
    }
  }
  if (rowCount == 0) {
    violations.add(
      const ReportViolation(
        rule: ReportRule.noChanges,
        locator: 'Change',
        detail: 'the report records no change rows',
      ),
    );
  }
}

void _checkMatrix(
  List<_Table> tables,
  MatrixCoverageFacts matrix,
  List<ReportViolation> violations,
) {
  for (final String key in matrix.unexplainedCellKeys) {
    violations.add(
      ReportViolation(
        rule: ReportRule.matrixUnexplainedCell,
        locator: key,
        detail:
            'the generated matrix has a gap with no declaration, so the '
            'report cannot claim coverage for it',
      ),
    );
  }
  for (final String key in matrix.staleDeclarationKeys) {
    violations.add(
      ReportViolation(
        rule: ReportRule.matrixStaleDeclaration,
        locator: key,
        detail: 'the declaration no longer describes a generated gap',
      ),
    );
  }
  final List<_Table> matrixTables = tables
      .where((_Table table) => table.kind == 'Matrix row')
      .toList(growable: false);
  final Set<String> reportedDimensions = <String>{};
  for (final _Table table in matrixTables) {
    for (final List<String> row in table.rows) {
      final String locator = table.cell(row, 'Matrix row');
      reportedDimensions.addAll(_backticked(table.cell(row, 'Dimension')));
      if (_backticked(table.cell(row, 'Evidence')).isEmpty) {
        violations.add(
          ReportViolation(
            rule: ReportRule.matrixRowEvidence,
            locator: locator,
            detail: 'every generated matrix row must link its evidence',
          ),
        );
      }
    }
  }
  final List<String> undeclared =
      matrix.declaredGapDimensions
          .where((String dimension) => !reportedDimensions.contains(dimension))
          .toList(growable: false)
        ..sort();
  for (final String dimension in undeclared) {
    violations.add(
      ReportViolation(
        rule: ReportRule.matrixRowEvidence,
        locator: dimension,
        detail:
            'the generated matrix still declares a gap on this dimension, so '
            'the report must carry its row and evidence',
      ),
    );
  }
}

/// Whether both readiness gates executed and passed, read from the gate table.
bool _readinessGatesPassed(List<_Table> tables) {
  final Map<String, ({_Table table, List<String> row})> rows =
      <String, ({_Table table, List<String> row})>{};
  for (final _Table table in tables.where(
    (_Table candidate) => candidate.kind == 'Gate class',
  )) {
    for (final List<String> row in table.rows) {
      for (final String gateClass in _backticked(
        table.cell(row, 'Gate class'),
      )) {
        rows[gateClass] = (table: table, row: row);
      }
    }
  }
  for (final String gateClass in kReadinessGateClasses) {
    final ({_Table table, List<String> row})? entry = rows[gateClass];
    if (entry == null) {
      return false;
    }
    final String executed = entry.table
        .cell(entry.row, 'Executed')
        .toLowerCase();
    final String result = entry.table
        .cell(entry.row, 'Result')
        .replaceAll('*', '')
        .trim();
    if (executed != 'yes' || result != 'Confirmed') {
      return false;
    }
  }
  return true;
}

void _checkGates(List<_Table> tables, List<ReportViolation> violations) {
  final List<_Table> gateTables = tables
      .where((_Table table) => table.kind == 'Gate class')
      .toList(growable: false);
  final Set<String> seen = <String>{};
  for (final _Table table in gateTables) {
    for (final List<String> row in table.rows) {
      final List<String> classes = _backticked(table.cell(row, 'Gate class'));
      seen.addAll(classes);
      final String executed = table.cell(row, 'Executed').toLowerCase();
      final String result = table
          .cell(row, 'Result')
          .replaceAll('*', '')
          .trim();
      final String locator = classes.isEmpty
          ? 'line ${table.line}'
          : classes.first;
      if (!kAllowedEvidenceStatuses.contains(result)) {
        violations.add(
          ReportViolation(
            rule: ReportRule.findingEvidenceStatus,
            locator: locator,
            detail: 'gate result must be an allowed evidence status',
          ),
        );
      }
      if (executed != 'yes' && result != 'Blocked') {
        violations.add(
          ReportViolation(
            rule: ReportRule.gateResultMismatch,
            locator: locator,
            detail: 'an unexecuted gate must stay Blocked; found "$result"',
          ),
        );
      }
      if (_backticked(table.cell(row, 'Artifact')).isEmpty) {
        violations.add(
          ReportViolation(
            rule: ReportRule.findingArtifact,
            locator: locator,
            detail: 'every gate class must cite its artifact or selector',
          ),
        );
      }
    }
  }
  for (final String gateClass in kRequiredGateClasses) {
    if (!seen.contains(gateClass)) {
      violations.add(
        ReportViolation(
          rule: ReportRule.gateClassMissing,
          locator: gateClass,
          detail: 'clause 2.16 requires each gate class to stay separated',
        ),
      );
    }
  }
}

void _checkReadinessWording(
  List<String> lines,
  bool gatesPassed,
  List<ReportViolation> violations,
) {
  if (gatesPassed) {
    return;
  }
  for (int index = 0; index < lines.length; index += 1) {
    final String line = lines[index];
    for (final String sentence in line.split(_sentenceSplit)) {
      final String lower = sentence.toLowerCase();
      final List<String> matched = kUnsupportedReadinessPhrases
          .where(lower.contains)
          .toList(growable: false);
      if (matched.isEmpty) {
        continue;
      }
      final String phrase = matched.first;
      if (_denialMarker.hasMatch(sentence)) {
        continue;
      }
      violations.add(
        ReportViolation(
          rule: ReportRule.unsupportedReadinessClaim,
          locator: 'line ${index + 1}',
          detail:
              '"$phrase" may not be claimed while the hosted or physical gate '
              'has not executed and passed',
        ),
      );
    }
  }
}

/// Validates [markdown] against clause `2.16` and design Property 10.
///
/// Returns every violation, so one run reports the whole truth instead of the
/// first problem.
List<ReportViolation> validateSyncHardeningReport({
  required String markdown,
  required MatrixCoverageFacts matrix,
}) {
  final List<String> lines = markdown.split('\n');
  final List<_Table> tables = _parseTables(lines);
  final List<ReportViolation> violations = <ReportViolation>[];
  _checkHeadings(lines, violations);
  _checkFindings(tables, violations);
  _checkChanges(tables, violations);
  _checkMatrix(tables, matrix, violations);
  _checkGates(tables, violations);
  _checkReadinessWording(lines, _readinessGatesPassed(tables), violations);
  return violations;
}
