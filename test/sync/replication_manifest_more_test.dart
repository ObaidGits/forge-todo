/// Additional replication-manifest coverage: the ReplicationClass wire
/// round-trip and unknown rejection, ManifestEntry field guards, the manifest
/// exception rendering, and the entries getter (R-SYNC-002, data-model.md §3).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/replication_manifest.dart';

import '../helpers/evidence.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-MANIFEST-MORE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.1'),
  requirements: <RequirementId>[RequirementId('R-SYNC-002')],
);

ManifestEntry _entry({
  String entityType = 'task',
  String field = kManifestFieldWildcard,
  ReplicationClass replicationClass = ReplicationClass.replicated,
}) => ManifestEntry(
  entityType: entityType,
  field: field,
  replicationClass: replicationClass,
  introducedVersion: 2,
);

void main() {
  group('ReplicationClass wire', () {
    testWithEvidence(
      _evidence('WIRE-ROUNDTRIP'),
      'every replication class round-trips through wire and fromWire',
      () {
        for (final ReplicationClass value in ReplicationClass.values) {
          expect(ReplicationClass.fromWire(value.wire), value);
        }
        expect(ReplicationClass.replicated.wire, 'replicated');
        expect(ReplicationClass.localOnly.wire, 'local_only');
        expect(ReplicationClass.serverOnly.wire, 'server_only');
      },
    );

    testWithEvidence(
      _evidence('FROMWIRE-REJECTS-UNKNOWN'),
      'an unknown replication-class wire value is rejected',
      () {
        expect(
          () => ReplicationClass.fromWire('mirrored'),
          throwsA(isA<ArgumentError>()),
        );
      },
    );
  });

  group('ManifestEntry guards', () {
    testWithEvidence(
      _evidence('REJECTS-EMPTY-ENTITY-TYPE'),
      'an empty entity type is rejected',
      () {
        expect(() => _entry(entityType: ''), throwsA(isA<ArgumentError>()));
      },
    );

    testWithEvidence(
      _evidence('REJECTS-EMPTY-FIELD'),
      'an empty field is rejected',
      () {
        expect(() => _entry(field: ''), throwsA(isA<ArgumentError>()));
      },
    );
  });

  group('ReplicationManifestException', () {
    testWithEvidence(
      _evidence('TOSTRING-CARRIES-REASON'),
      'the exception renders its reason',
      () {
        const ReplicationManifestException exception =
            ReplicationManifestException('bad manifest');
        expect(exception.reason, 'bad manifest');
        expect(
          exception.toString(),
          'ReplicationManifestException: bad manifest',
        );
      },
    );
  });

  group('ReplicationManifest.entries', () {
    testWithEvidence(
      _evidence('ENTRIES-EXPOSES-ROWS'),
      'the entries getter exposes the constructed manifest rows',
      () {
        final ManifestEntry wildcard = _entry();
        final ReplicationManifest manifest = ReplicationManifest(
          <ManifestEntry>[wildcard],
        );
        expect(manifest.entries, contains(wildcard));
        expect(manifest.entries.length, 1);
      },
    );
  });
}
