/// The push and pull halves of sync must agree on which entities exist
/// (R-SYNC-002, R-SYNC-003).
///
/// ## Why this test exists
///
/// Three independent lists decide whether a change can make the round trip:
///
///  * `kReplicatedV1Entities` — what a device is allowed to **push**;
///  * the `RemoteApplierRegistry` — what a device is able to **apply** on pull;
///  * the entity-type strings the command services stamp on outbox rows — what
///    a device actually **sends**.
///
/// `RemoteApplierRegistry` aborts the whole page for an unregistered type
/// (`remote_applier.dart:76-81`), so a change of a pushable-but-unappliable
/// entity is uploaded successfully and then breaks every pull on the receiving
/// device. A producer stamping a type the manifest does not carry is worse
/// still: `PushEnvelopeBuilder` throws `ReplicationManifestException` on every
/// attempt and the group stays pending for good.
///
/// ## What changed in task 3.14
///
/// These directional invariants used to be argued against hand-written
/// exception sets (`kReplicatedWithoutApplier`, `kReplicatedWithoutProducer`,
/// `kReplicatedWithoutLocalWriter`). A set of names is not proof of anything:
/// it says nothing about the cell it stands for and rots as the code moves. The
/// expectations here are now derived from the generated coverage matrix
/// (`replication_matrix.dart`), which classifies each entity from the manifest,
/// the SQL server contract, the applier registries, and the real producers, and
/// which fails on any unexplained cell. This file keeps the two cheap
/// directional invariants that must hold exactly, expressed against the
/// generated classification.
///
/// **Validates: Requirements R-SYNC-002, R-SYNC-003**
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/application/forge_replication_manifest.dart';

import '../helpers/evidence.dart';
import 'replication_matrix.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-REPLCOVERAGE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-003'),
  ],
);

void main() {
  final Set<String> replicated = kReplicatedV1Entities.toSet();
  late ReplicationMatrix matrix;

  setUpAll(() {
    matrix = generateReplicationMatrix();
  });

  group('push and apply coverage', () {
    testWithEvidence(
      _evidence('001'),
      'every appliable entity type is also replicated',
      () async {
        // This direction must be exactly true: an applier for something the
        // manifest will not push is dead code, and worse, suggests the manifest
        // is missing an entry.
        expect(matrix.appliableEntityTypes.difference(replicated), isEmpty);
      },
    );

    testWithEvidence(
      _evidence('002'),
      'every replicated-but-unappliable type is one the matrix classifies as '
      'non-ordinary',
      () async {
        final Set<String> unappliable = replicated.difference(
          matrix.appliableEntityTypes,
        );
        for (final String entity in unappliable) {
          expect(
            matrix.classifications[entity],
            isNot(EntityClassification.ordinary),
            reason:
                '$entity is classified as an ordinary replicated round trip '
                'but has no typed applier, so every pull carrying it aborts.',
          );
        }
        // And the matrix must have said something about each one: the applier
        // cell is either an explicit special classification or a declared gap.
        for (final String entity in unappliable) {
          final MatrixCell cell = matrix.cell(
            entity,
            MatrixDimension.typedApplier,
          );
          expect(cell.status, isNot(CellStatus.proved));
          if (cell.status == CellStatus.gap) {
            expect(matrix.declarationFor(cell), isNotNull);
          }
        }
      },
    );

    testWithEvidence(
      _evidence('003'),
      'the working end-to-end surface is exactly the ordinary replicated '
      'entities',
      () async {
        // Stated as a positive fact so the honest size of working sync is
        // written down somewhere a reader will find it, and derived rather than
        // transcribed so it cannot drift from the code.
        final Set<String> ordinary = <String>{
          for (final String entity in matrix.entityTypes)
            if (matrix.classifications[entity] == EntityClassification.ordinary)
              entity,
        };
        expect(
          ordinary,
          replicated
              .intersection(matrix.appliableEntityTypes)
              .intersection(matrix.producedEntityTypes),
        );
        expect(ordinary.length, replicated.length - 4);
      },
    );
  });

  group('outbox entity types against the manifest', () {
    testWithEvidence(
      _evidence('009'),
      'every produced entity type is one the manifest replicates',
      () async {
        // A producer that stamps a type the manifest does not carry cannot fail
        // quietly: the outbox row is written, `PushEnvelopeBuilder` throws
        // `ReplicationManifestException` on every attempt, the group stays
        // `pending` for good, and the account screen sits on
        // "Linked · needs attention" forever. Nothing drains it, because a
        // producer fix that stops NEW bad rows cannot repair queued ones.
        //
        // Two shipped this way — `focus_session` and `learning_resource` — and
        // both were "fixed" by renaming the type string to one the manifest
        // accepts. For learning that was right: only the name was wrong. For
        // focus it was not. It sends a focus SESSION row, and the `focus_event`
        // applier it was renamed to requires `session_id`, so the receiving
        // device discarded every one of them. A loud push error became silent
        // data loss. This test exists so that a rename can never again be
        // mistaken for a fix.
        expect(
          matrix.producedEntityTypes.difference(replicated),
          isEmpty,
          reason:
              'These types are enqueued but not replicated, so every push of '
              'them fails permanently. Add the type to the manifest AND to '
              'supabase forge.replicated_entity_types, or correct the producer '
              'to stamp the type whose payload it actually sends.',
        );
      },
    );

    testWithEvidence(
      _evidence('007'),
      'every producer-less replicated type is explicitly classified, never '
      'counted as working replication',
      () async {
        // An applier without a producer is a RECEIVE-ONLY entity: the device
        // can be told about one, but can never tell anyone about its own. That
        // reads as working sync in every single-sided test and in every applier
        // test, because both feed the applier by hand. It shows up only as data
        // that silently never leaves the laptop.
        final Set<String> producerLess = replicated.difference(
          matrix.producedEntityTypes,
        );
        for (final String entity in producerLess) {
          final MatrixCell cell = matrix.cell(entity, MatrixDimension.producer);
          expect(
            cell.status,
            isNot(CellStatus.proved),
            reason: '$entity has no producer but the matrix claims one',
          );
          if (cell.status == CellStatus.gap) {
            expect(
              matrix.declarationFor(cell),
              isNotNull,
              reason:
                  '$entity is receive-only with no explanation. Add a '
                  'producer, or declare the cell in kMatrixGapDeclarations '
                  'with an evidence status and an owner task.',
            );
          }
        }
      },
    );
  });
}
