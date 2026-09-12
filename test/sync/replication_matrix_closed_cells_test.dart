/// The matrix cells task 3.15 closed, and the classifications it made explicit
/// (bugfix clauses 1.9, 2.9, 2.12, 3.11; R-GEN-005, R-NOTE-006, R-SYNC-001,
/// R-SYNC-002, R-SYNC-003, R-SYNC-004, NFR-MAIN-004, NFR-REL-002, NFR-REL-003,
/// NFR-SEC-002).
///
/// Task 3.14 generated the matrix and reported 151 declared gaps. This test locks
/// in what 3.15 changed, in both directions:
///
///  * every ordinary replicated entity now proves the conflict cell (no
///    remote-origin implicit resurrection), and every trashable entity proves the
///    restore cell (an explicit restore operation exists and replicates);
///  * the cells that are honestly *not* an ordinary round trip are `special` and
///    each one names the generated fact behind it — an unsatisfiable foreign key,
///    or a table `lib/` never rewrites — rather than appearing on a hand-written
///    exception list; and
///  * the cells that remain gaps are exactly the ones with evidence for staying
///    open, so a later change cannot quietly widen the set.
///
/// **Validates: Requirements 1.9, 2.9, 2.12, 3.11**
/// **Validates: Requirements R-SYNC-002, R-SYNC-003, R-SYNC-004, NFR-REL-003**
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/evidence.dart';
import 'replication_matrix.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-MATRIXCLOSED-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('3.15'),
  requirements: <RequirementId>[
    RequirementId('R-NOTE-006'),
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-SYNC-004'),
    RequirementId('NFR-MAIN-004'),
    RequirementId('NFR-REL-003'),
  ],
);

void main() {
  late ReplicationMatrix matrix;

  setUpAll(() {
    matrix = generateReplicationMatrix();
  });

  List<String> entitiesWhere(MatrixDimension dimension, CellStatus status) =>
      <String>[
        for (final String entity in matrix.entityTypes)
          if (matrix.cell(entity, dimension).status == status) entity,
      ];

  group('the resurrection cell is closed for every ordinary entity', () {
    testWithEvidence(
      _evidence('CONFLICT-PROVED'),
      'no ordinary replicated entity can be revived by an ordinary patch',
      () {
        expect(
          entitiesWhere(MatrixDimension.operationConflict, CellStatus.gap),
          isEmpty,
        );
        expect(matrix.facts['serverClearsTombstoneOnPatch'], isFalse);
        expect(matrix.facts['onlyExplicitRestoreRevivesTombstone'], isTrue);
        expect(matrix.facts['serverFeedTombstoneReflectsEntity'], isTrue);
        for (final String entity in matrix.entityTypes) {
          final EntityClassification classification =
              matrix.classifications[entity]!;
          expect(
            matrix.cell(entity, MatrixDimension.operationConflict).status,
            classification == EntityClassification.ordinary
                ? CellStatus.proved
                : CellStatus.special,
            reason: '$entity/operation_conflict is not settled',
          );
        }
      },
    );
  });

  group('the restore cell is closed for every trashable entity', () {
    testWithEvidence(
      _evidence('RESTORE-PROVED'),
      'an explicit restore operation exists and replicates, marker or no marker',
      () {
        expect(
          entitiesWhere(MatrixDimension.operationRestore, CellStatus.gap),
          isEmpty,
        );
        expect(matrix.facts['clientReplicatesExplicitRestore'], isTrue);
        expect(matrix.facts['serverRecognizesExplicitRestore'], isTrue);
        expect(matrix.facts['serverRestoreFeedCarriesEntityPayload'], isTrue);
        // The four fitness entities the matrix reported: soft-deletable, with a
        // device-local `deleted_at_utc`, so only an operation-level restore can
        // replicate for them.
        for (final String entity in <String>[
          'workout_template',
          'workout_session',
          'body_measurement',
          'water_event',
        ]) {
          expect(
            matrix.cell(entity, MatrixDimension.operationRestore).status,
            CellStatus.proved,
            reason: '$entity/operation_valid_restore is not proved',
          );
        }
      },
    );

    testWithEvidence(
      _evidence('LOCAL-ONLY-MARKER-PRESERVED'),
      'and the intentional local-only classification of the marker is unchanged',
      () {
        // Preservation: closing the cell did not reclassify a field. The fitness
        // deletion marker stays device-local (R-FIT-002/R-FIT-003, task 12.1);
        // the restore is an operation instead.
        for (final String entity in matrix.entityTypes) {
          expect(
            matrix.cell(entity, MatrixDimension.serializerTransform).status,
            CellStatus.proved,
            reason: '$entity no longer projects cleanly to the wire',
          );
        }
        final String manifest = File(
          'lib/features/sync/application/forge_replication_manifest.dart',
        ).readAsStringSync();
        expect(manifest, contains("field: 'deleted_at_utc'"));
      },
    );
  });

  group('the explicit classifications are derived, not listed', () {
    testWithEvidence(
      _evidence('UNSATISFIABLE-FOREIGN-KEY'),
      'entity_tag is special because its foreign key can never be satisfied',
      () {
        // The facts: the schema declares the reference, and nothing in lib/ can
        // create the parent row, so no device can author a replicable child.
        final String schema = File(
          'lib/app/infrastructure/database/schema/forge_schema_tables.dart',
        ).readAsStringSync();
        expect(schema, contains('REFERENCES tags'));
        bool insertsTag = false;
        for (final FileSystemEntity entity in Directory(
          'lib',
        ).listSync(recursive: true)) {
          if (entity is! File || !entity.path.endsWith('.dart')) {
            continue;
          }
          if (RegExp(
            r'INTO\s+tags\b',
            caseSensitive: false,
          ).hasMatch(entity.readAsStringSync())) {
            insertsTag = true;
            break;
          }
        }
        expect(
          insertsTag,
          isFalse,
          reason:
              'lib/ now inserts a tags row, so entity_tag is authorable and its '
              'producer/applier cells are real gaps again',
        );

        for (final MatrixDimension dimension in <MatrixDimension>[
          MatrixDimension.producer,
          MatrixDimension.typedApplier,
        ]) {
          final MatrixCell cell = matrix.cell('entity_tag', dimension);
          expect(cell.status, CellStatus.special);
          expect(cell.detail, contains('tags'));
        }
        expect(
          matrix.classifications['entity_tag'],
          EntityClassification.featureAbsent,
        );
      },
    );

    testWithEvidence(
      _evidence('APPEND-ONLY-UPDATE'),
      'an append-only record is special because lib never rewrites its table',
      () {
        final List<String> appendOnly = <String>[
          for (final String entity in matrix.entityTypes)
            if (matrix
                .cell(entity, MatrixDimension.operationUpdate)
                .detail
                .startsWith('append-only record'))
              entity,
        ];
        expect(
          appendOnly,
          isNotEmpty,
          reason: 'the append-only classification disappeared entirely',
        );
        for (final String entity in appendOnly) {
          expect(
            matrix.cell(entity, MatrixDimension.operationUpdate).status,
            CellStatus.special,
          );
          // The classification is a statement about the code: the record is
          // written once and never edited in place.
          expect(
            matrix.cell(entity, MatrixDimension.operationCreate).status,
            anyOf(CellStatus.proved, CellStatus.gap),
          );
        }
        // Every entity the app does edit in place still has to prove or declare
        // its update cell; none may be silently special.
        for (final String entity in entitiesWhere(
          MatrixDimension.operationUpdate,
          CellStatus.gap,
        )) {
          expect(
            matrix
                .cell(entity, MatrixDimension.operationUpdate)
                .detail
                .startsWith('rewritten in place'),
            isTrue,
          );
          expect(
            matrix.declarationFor(
              matrix.cell(entity, MatrixDimension.operationUpdate),
            ),
            isNotNull,
          );
        }
      },
    );
  });

  group('what remains open stays bounded and named', () {
    testWithEvidence(
      _evidence('REMAINING-GAPS'),
      'only the deferred producer split and the two blocked backend gates',
      () {
        final Set<MatrixDimension> openDimensions = matrix.gaps
            .map((MatrixCell cell) => cell.dimension)
            .toSet();
        expect(openDimensions, <MatrixDimension>{
          MatrixDimension.operationUpdate,
          MatrixDimension.evidenceLocalBackend,
          MatrixDimension.evidenceHostedBackend,
        });
        // Every create cell is settled: the first replication of an occurrence
        // or a note link is no longer rejected as a patch onto a row the server
        // does not have.
        expect(
          entitiesWhere(MatrixDimension.operationCreate, CellStatus.gap),
          isEmpty,
        );
        expect(matrix.facts['serverMergesInsertOnExistingEntity'], isTrue);
        for (final String entity in <String>[
          'task_occurrence',
          'habit_occurrence',
          'note_link',
        ]) {
          expect(
            matrix.cell(entity, MatrixDimension.operationCreate).status,
            CellStatus.proved,
          );
        }
        expect(matrix.unexplainedCells, isEmpty);
        expect(matrix.staleDeclarations, isEmpty);
        // The blocked gates keep their own owners; nothing here claims a backend
        // result that was never executed on this host.
        for (final MatrixDimension dimension in <MatrixDimension>[
          MatrixDimension.evidenceLocalBackend,
          MatrixDimension.evidenceHostedBackend,
        ]) {
          final MatrixGapDeclaration declaration = matrix.declarationFor(
            matrix.cell(matrix.entityTypes.first, dimension),
          )!;
          expect(declaration.status, MatrixEvidenceStatus.blocked);
          expect(declaration.ownerTask, isNot('3.15'));
        }
      },
    );
  });
}
