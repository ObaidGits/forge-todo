/// Property 7 gate: every replicated manifest entity has a generated
/// producer/server/applier/operation/bootstrap matrix with no unexplained cell
/// (task 3.14; R-SYNC-001, R-SYNC-002, R-SYNC-003, R-SYNC-004, R-NOTE-006,
/// NFR-MAIN-004, NFR-REL-003, NFR-SEC-002).
///
/// **Property 7: Replication Coverage - Every Classified Entity Round-Trips**
/// **Validates: Requirements 1.9, 2.9, 3.11**
///
/// The matrix replaces coverage-by-exception-list. Every cell is derived from
/// `kReplicatedV1Entities`, the reviewed SQL server contract, the typed applier
/// registries, the outbox producers, the `TrashRegistry`, and the executed
/// hermetic tests. A cell is either proved, an explicitly classified
/// non-ordinary path, or a gap that carries a machine-readable evidence status
/// and an owner task. An unexplained gap fails, and a declaration whose gap has
/// closed fails too, so neither side can rot.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/application/forge_replication_manifest.dart';
import 'package:forge/features/sync/domain/replication_manifest.dart';

import '../helpers/evidence.dart';
import 'replication_matrix.dart';

/// Where the generated matrix is written for the final evidence report.
const String kMatrixEvidencePath =
    'build/sync-evidence/replication-matrix.v1.json';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-REPLMATRIX-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.9'),
  requirements: <RequirementId>[
    RequirementId('R-NOTE-006'),
    RequirementId('R-SYNC-001'),
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-SYNC-004'),
    RequirementId('NFR-MAIN-004'),
    RequirementId('NFR-REL-003'),
    RequirementId('NFR-SEC-002'),
  ],
);

void main() {
  late ReplicationMatrix matrix;

  setUpAll(() {
    matrix = generateReplicationMatrix();
  });

  group('generated coverage matrix', () {
    testWithEvidence(
      _evidence('SHAPE'),
      'the matrix covers every replicated manifest entity on every dimension',
      () {
        expect(matrix.entityTypes, kReplicatedV1Entities.toList()..sort());
        expect(
          matrix.cells.length,
          kReplicatedV1Entities.length * MatrixDimension.values.length,
        );
        // Exactly one cell per (entity, dimension): no dimension is silently
        // skipped and none is emitted twice.
        expect(
          matrix.cells.map((MatrixCell cell) => cell.key).toSet().length,
          matrix.cells.length,
        );
        for (final String entity in matrix.entityTypes) {
          expect(
            matrix.classifications[entity],
            isNotNull,
            reason: '$entity has no generated classification',
          );
        }
      },
    );

    testWithEvidence(
      _evidence('NO-UNEXPLAINED-CELL'),
      'no cell is an unexplained or untested gap',
      () {
        expect(
          matrix.unexplainedCells.map((MatrixCell cell) => cell.key).toList(),
          isEmpty,
          reason: _renderUnexplained(matrix),
        );
      },
    );

    testWithEvidence(
      _evidence('NO-STALE-DECLARATION'),
      'every declared gap is still a gap the generator found',
      () {
        expect(
          matrix.staleDeclarations
              .map((MatrixGapDeclaration declaration) => declaration.key)
              .toList(),
          isEmpty,
          reason:
              'These declarations no longer describe a generated gap. Remove '
              'them: coverage must be proved by the matrix, not by a list.',
        );
        for (final MatrixCell gap in matrix.gaps) {
          final MatrixGapDeclaration declaration = matrix.declarationFor(gap)!;
          expect(
            declaration.ownerTask,
            matches(RegExp(r'^[1-9][0-9]*\.[1-9]')),
          );
          expect(declaration.reason.length, greaterThan(40));
        }
      },
    );
  });

  group('client and server halves agree', () {
    testWithEvidence(
      _evidence('SERVER-ALLOWLIST'),
      'the SQL allowlist is exactly the client manifest',
      () {
        expect(matrix.facts['serverAllowlistMatchesManifest'], isTrue);
        expect(
          matrix.facts['serverAllowlistSize'],
          kReplicatedV1Entities.length,
        );
        for (final String entity in matrix.entityTypes) {
          expect(
            matrix.cell(entity, MatrixDimension.serverAllowlist).status,
            CellStatus.proved,
            reason: '$entity is not allowlisted by the server',
          );
        }
      },
    );

    testWithEvidence(
      _evidence('SERVER-CONTRACT'),
      'payload validation, owner/RLS, field versions, and the accepted feed '
      'row hold for every entity',
      () {
        for (final MatrixDimension dimension in <MatrixDimension>[
          MatrixDimension.serverPayloadValidation,
          MatrixDimension.serverOwnerRls,
          MatrixDimension.serverFieldVersions,
          MatrixDimension.serverFeedRow,
        ]) {
          for (final String entity in matrix.entityTypes) {
            expect(
              matrix.cell(entity, dimension).status,
              CellStatus.proved,
              reason: '$entity/${dimension.wire} is not established',
            );
          }
        }
      },
    );
  });

  group('special classifications stay special', () {
    testWithEvidence(
      _evidence('PROFILE-METADATA-PROJECTION'),
      'profile_metadata is the special projection, never an ordinary profiles '
      'insert or rekey',
      () {
        expect(
          matrix.classifications[ReplicationManifest.profileMetadataEntity],
          EntityClassification.profileProjection,
        );
        expect(matrix.facts['ordinaryProfilesEntityReplicated'], isFalse);
        expect(
          compositionRootAppliableEntityTypes(),
          isNot(contains(ReplicationManifest.ordinaryProfilesEntity)),
        );
        for (final MatrixDimension dimension in <MatrixDimension>[
          MatrixDimension.producer,
          MatrixDimension.typedApplier,
          MatrixDimension.operationCreate,
        ]) {
          final MatrixCell cell = matrix.cell(
            ReplicationManifest.profileMetadataEntity,
            dimension,
          );
          expect(
            cell.status,
            CellStatus.special,
            reason:
                'profile_metadata/${dimension.wire} must stay an explicit '
                'special projection, not an ordinary path',
          );
        }
      },
    );

    testWithEvidence(
      _evidence('LOCAL-ONLY-EXCLUSIONS'),
      'local-only and server-only fields never survive the manifest transform',
      () {
        for (final String entity in matrix.entityTypes) {
          expect(
            matrix.cell(entity, MatrixDimension.serializerTransform).status,
            CellStatus.proved,
            reason: '$entity does not project cleanly to the wire',
          );
        }
        final ReplicationManifest manifest = buildForgeReplicationManifestV1();
        for (final String entity in kLocalOnlyV1Entities) {
          expect(
            manifest.isEntityReplicated(entity),
            isFalse,
            reason: '$entity must stay excluded from replication',
          );
        }
        expect(
          manifest.project('note', const <String, Object?>{
            'title': 'kept',
            'content_hash': 'dropped',
          }),
          const <String, Object?>{'title': 'kept'},
        );
        expect(
          manifest.project('reminder', const <String, Object?>{
            'fire_at_utc': 1,
            'delivery_token': 'dropped',
          }),
          const <String, Object?>{'fire_at_utc': 1},
        );
      },
    );
  });

  group('machine-readable evidence', () {
    testWithEvidence(
      _evidence('EVIDENCE-ARTIFACT'),
      'the matrix is emitted as stable machine-readable evidence',
      () {
        final File artifact = File(kMatrixEvidencePath);
        artifact.parent.createSync(recursive: true);
        artifact.writeAsStringSync(matrix.toPrettyJson());

        final Map<String, Object?> decoded =
            jsonDecode(artifact.readAsStringSync()) as Map<String, Object?>;
        expect(decoded['schema'], 'forge.sync.replication-matrix.v1');
        expect(decoded['entityCount'], kReplicatedV1Entities.length);
        expect(decoded['unexplainedCells'], 0);
        expect(
          (decoded['cells']! as List<Object?>).length,
          matrix.cells.length,
        );
        // Stable: generating twice from the same tree yields the same bytes.
        expect(
          generateReplicationMatrix().toPrettyJson(),
          matrix.toPrettyJson(),
        );
      },
    );
  });
}

String _renderUnexplained(ReplicationMatrix matrix) {
  final StringBuffer report = StringBuffer()
    ..writeln('REPLICATION MATRIX HAS UNEXPLAINED CELLS')
    ..writeln('entities=${matrix.entityTypes.length}')
    ..writeln('proved=${matrix.proved.length}')
    ..writeln('special=${matrix.special.length}')
    ..writeln('gaps=${matrix.gaps.length}');
  for (final MatrixCell cell in matrix.unexplainedCells) {
    report.writeln('UNEXPLAINED ${cell.key} :: ${cell.detail}');
  }
  report.writeln(
    'Either close the cell (task 3.15) or declare it in '
    'kMatrixGapDeclarations with an evidence status, an owner task, and a '
    'reason.',
  );
  return report.toString();
}
