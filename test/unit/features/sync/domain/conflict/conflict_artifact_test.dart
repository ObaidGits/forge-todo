/// Durable conflict artifact value semantics (R-SYNC-004, data-model.md §6).
///
/// Exercises the wire/fromWire spellings for the policy and status enums
/// (including the reject-unknown paths), the constructor validation guards,
/// idempotent resolution, and structural equality/hashCode/toString over every
/// field, snapshot map, and the sorted fields list.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/conflict/conflict_artifact.dart';

import '../../../../../helpers/evidence.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-ARTIFACT-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.3'),
  requirements: <RequirementId>[RequirementId('R-SYNC-004')],
);

ConflictArtifact _artifact({
  String id = 'art-1',
  String entityType = 'task',
  String entityId = 'e1',
  ConflictPolicyKind policy = ConflictPolicyKind.sameFieldLaterServerWins,
  Iterable<String> fields = const <String>['title'],
  int createdAtUtc = 10,
  Map<String, Object?>? baseSnapshot,
  Map<String, Object?>? localSnapshot,
  Map<String, Object?>? remoteSnapshot,
  int? retainedUntilUtc,
}) => ConflictArtifact(
  remoteArtifactId: id,
  entityType: entityType,
  entityId: entityId,
  policy: policy,
  fields: fields,
  createdAtUtc: createdAtUtc,
  baseSnapshot: baseSnapshot,
  localSnapshot: localSnapshot,
  remoteSnapshot: remoteSnapshot,
  retainedUntilUtc: retainedUntilUtc,
);

void main() {
  group('ConflictPolicyKind wire', () {
    testWithEvidence(
      _evidence('POLICY-WIRE-ROUNDTRIP'),
      'every policy kind round-trips through wire and fromWire',
      () {
        for (final ConflictPolicyKind kind in ConflictPolicyKind.values) {
          expect(ConflictPolicyKind.fromWire(kind.wire), kind);
        }
        expect(
          ConflictPolicyKind.tombstoneUpdatePreserved.wire,
          'tombstone_update_preserved',
        );
      },
    );

    testWithEvidence(
      _evidence('POLICY-FROMWIRE-REJECTS-UNKNOWN'),
      'an unknown policy wire value is rejected',
      () {
        expect(
          () => ConflictPolicyKind.fromWire('not_a_policy'),
          throwsA(isA<ArgumentError>()),
        );
      },
    );
  });

  group('ConflictStatus wire', () {
    testWithEvidence(
      _evidence('STATUS-WIRE-ROUNDTRIP'),
      'every status round-trips through wire and fromWire',
      () {
        for (final ConflictStatus status in ConflictStatus.values) {
          expect(ConflictStatus.fromWire(status.wire), status);
        }
      },
    );

    testWithEvidence(
      _evidence('STATUS-FROMWIRE-REJECTS-UNKNOWN'),
      'an unknown status wire value is rejected',
      () {
        expect(
          () => ConflictStatus.fromWire('archived'),
          throwsA(isA<ArgumentError>()),
        );
      },
    );
  });

  group('ConflictArtifact construction guards', () {
    testWithEvidence(
      _evidence('REJECTS-EMPTY-ID'),
      'an empty remote artifact id is rejected',
      () {
        expect(() => _artifact(id: ''), throwsA(isA<ArgumentError>()));
      },
    );

    testWithEvidence(
      _evidence('REJECTS-EMPTY-ENTITY-TYPE'),
      'an empty entity type is rejected',
      () {
        expect(() => _artifact(entityType: ''), throwsA(isA<ArgumentError>()));
      },
    );

    testWithEvidence(
      _evidence('RESOLVED-REQUIRES-RESOLVED-AT'),
      'a resolved artifact without a resolved timestamp is rejected',
      () {
        expect(
          () => ConflictArtifact(
            remoteArtifactId: 'art-1',
            entityType: 'task',
            entityId: 'e1',
            policy: ConflictPolicyKind.noteConflictCopy,
            fields: const <String>['body'],
            createdAtUtc: 1,
            status: ConflictStatus.resolved,
          ),
          throwsA(isA<ArgumentError>()),
        );
      },
    );

    testWithEvidence(
      _evidence('FIELDS-SORTED-AND-UNMODIFIABLE'),
      'fields are sorted and immutable',
      () {
        final ConflictArtifact artifact = _artifact(
          fields: const <String>['title', 'body', 'notes'],
        );
        expect(artifact.fields, <String>['body', 'notes', 'title']);
        expect(() => artifact.fields.add('x'), throwsUnsupportedError);
      },
    );
  });

  group('ConflictArtifact.resolve', () {
    testWithEvidence(
      _evidence('RESOLVE-SETS-STATUS'),
      'resolving an open artifact records the resolution and timestamp',
      () {
        final ConflictArtifact resolved = _artifact().resolve(
          resolution: 'keep_remote',
          resolvedAtUtc: 99,
        );
        expect(resolved.isResolved, isTrue);
        expect(resolved.isOpen, isFalse);
        expect(resolved.resolution, 'keep_remote');
        expect(resolved.resolvedAtUtc, 99);
      },
    );

    testWithEvidence(
      _evidence('RESOLVE-IDEMPOTENT-SAME-DECISION'),
      'resolving again with the same decision returns the same instance',
      () {
        final ConflictArtifact resolved = _artifact().resolve(
          resolution: 'keep_remote',
          resolvedAtUtc: 99,
        );
        final ConflictArtifact again = resolved.resolve(
          resolution: 'keep_remote',
          resolvedAtUtc: 500,
        );
        expect(identical(resolved, again), isTrue);
      },
    );

    testWithEvidence(
      _evidence('RESOLVE-CONTRADICTION-THROWS'),
      're-resolving with a different decision throws',
      () {
        final ConflictArtifact resolved = _artifact().resolve(
          resolution: 'keep_remote',
          resolvedAtUtc: 99,
        );
        expect(
          () => resolved.resolve(resolution: 'keep_local', resolvedAtUtc: 100),
          throwsStateError,
        );
      },
    );
  });

  group('ConflictArtifact equality and rendering', () {
    testWithEvidence(
      _evidence('EQUAL-AND-HASH'),
      'two artifacts with identical fields compare equal and share a hash',
      () {
        final ConflictArtifact a = _artifact(
          baseSnapshot: const <String, Object?>{'title': 'base'},
          localSnapshot: const <String, Object?>{'title': 'loser'},
          remoteSnapshot: const <String, Object?>{'title': 'winner'},
          retainedUntilUtc: 5,
        );
        final ConflictArtifact b = _artifact(
          baseSnapshot: const <String, Object?>{'title': 'base'},
          localSnapshot: const <String, Object?>{'title': 'loser'},
          remoteSnapshot: const <String, Object?>{'title': 'winner'},
          retainedUntilUtc: 5,
        );
        expect(a, b);
        expect(a.hashCode, b.hashCode);
      },
    );

    testWithEvidence(
      _evidence('UNEQUAL-BY-FIELDS-LENGTH'),
      'artifacts differing in the number of contended fields are unequal',
      () {
        final ConflictArtifact a = _artifact(fields: const <String>['title']);
        final ConflictArtifact b = _artifact(
          fields: const <String>['title', 'body'],
        );
        expect(a == b, isFalse);
      },
    );

    testWithEvidence(
      _evidence('UNEQUAL-BY-SNAPSHOT-VALUE'),
      'artifacts differing in a snapshot value are unequal',
      () {
        final ConflictArtifact a = _artifact(
          localSnapshot: const <String, Object?>{'title': 'loser'},
        );
        final ConflictArtifact b = _artifact(
          localSnapshot: const <String, Object?>{'title': 'other'},
        );
        expect(a == b, isFalse);
      },
    );

    testWithEvidence(
      _evidence('UNEQUAL-BY-SNAPSHOT-KEY'),
      'artifacts whose snapshots share size but differ by key are unequal',
      () {
        final ConflictArtifact a = _artifact(
          baseSnapshot: const <String, Object?>{'title': 'base'},
        );
        final ConflictArtifact b = _artifact(
          baseSnapshot: const <String, Object?>{'notes': 'base'},
        );
        expect(a == b, isFalse);
      },
    );

    testWithEvidence(
      _evidence('UNEQUAL-BY-SNAPSHOT-PRESENCE'),
      'a null snapshot is unequal to a present one',
      () {
        final ConflictArtifact a = _artifact();
        final ConflictArtifact b = _artifact(
          baseSnapshot: const <String, Object?>{'title': 'base'},
        );
        expect(a == b, isFalse);
      },
    );

    testWithEvidence(
      _evidence('UNEQUAL-BY-SCALAR-FIELD'),
      'artifacts differing in a scalar field are unequal',
      () {
        expect(_artifact() == _artifact(entityId: 'other'), isFalse);
        expect(_artifact() == _artifact(createdAtUtc: 999), isFalse);
        expect(
          _artifact() == _artifact(policy: ConflictPolicyKind.noteConflictCopy),
          isFalse,
        );
      },
    );

    testWithEvidence(
      _evidence('TOSTRING-CARRIES-KEY-FACTS'),
      'toString renders the id, entity path, policy, status and fields',
      () {
        final String rendered = _artifact().toString();
        expect(rendered, contains('art-1'));
        expect(rendered, contains('task/e1'));
        expect(rendered, contains('same_field_later_server_wins'));
        expect(rendered, contains('open'));
        expect(rendered, contains('[title]'));
      },
    );
  });
}
