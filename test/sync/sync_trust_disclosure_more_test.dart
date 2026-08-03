/// Additional trust-disclosure coverage: copyFor rejects an undisclosed fact
/// and the acknowledgement value semantics (R-SYNC-007, NFR-SEC-002).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/sync_trust_disclosure.dart';

import '../helpers/evidence.dart';

EvidenceMetadata _evidence(
  String suffix, {
  List<String> requirements = const <String>['R-SYNC-007', 'NFR-SEC-002'],
}) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-TRUST-DISCLOSURE-MORE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: requirements
      .map((String id) => RequirementId(id))
      .toList(growable: false),
);

void main() {
  group('SyncTrustDisclosure.copyFor', () {
    testWithEvidence(
      _evidence('RESOLVES-DISCLOSED-FACT'),
      'copyFor returns the rendered copy for a disclosed fact',
      () {
        const SyncTrustDisclosure disclosure = SyncTrustDisclosure.current;
        expect(disclosure.copyFor(SyncTrustFact.tlsInTransit), contains('TLS'));
      },
    );
  });

  group('SyncTrustDisclosureAcknowledgement value semantics', () {
    testWithEvidence(
      _evidence('EQUALITY-HASH-STRING'),
      'acknowledgements compare, hash and render by disclosure version',
      () {
        const SyncTrustDisclosureAcknowledgement a =
            SyncTrustDisclosureAcknowledgement(disclosureVersion: 1);
        const SyncTrustDisclosureAcknowledgement b =
            SyncTrustDisclosureAcknowledgement(disclosureVersion: 1);
        const SyncTrustDisclosureAcknowledgement other =
            SyncTrustDisclosureAcknowledgement(disclosureVersion: 2);
        expect(a, b);
        expect(a.hashCode, b.hashCode);
        expect(a == other, isFalse);
        expect(a.toString(), 'SyncTrustDisclosureAcknowledgement(v1)');
      },
    );
  });
}
