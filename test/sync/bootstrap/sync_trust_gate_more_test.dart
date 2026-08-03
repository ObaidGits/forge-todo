/// Additional coverage for the trust gate: the exposed disclosure/backend
/// accessors and the exception's diagnostic string (R-SYNC-007, NFR-SEC-002).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/application/bootstrap/sync_trust_gate.dart';
import 'package:forge/features/sync/domain/sync_backend_config.dart';
import 'package:forge/features/sync/domain/sync_trust_disclosure.dart';

import '../../helpers/evidence.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-TRUST-GATE-MORE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-007'),
    RequirementId('NFR-SEC-002'),
  ],
);

final class _FakeAckStore implements TrustDisclosureAcknowledgementStore {
  @override
  Future<SyncTrustDisclosureAcknowledgement?> read() async => null;
}

SyncBackendConfig _hosted() => SyncBackendConfig.hosted(
  url: 'https://forge-abcdefgh.supabase.co',
  anonKey: 'anon-public-key',
);

void main() {
  group('SyncTrustGate accessors', () {
    testWithEvidence(
      _evidence('EXPOSES-DISCLOSURE-AND-BACKEND'),
      'the gate exposes the disclosure it presents and the backend it '
      'authorises',
      () {
        final SyncBackendConfig backend = _hosted();
        final SyncTrustGate gate = SyncTrustGate(
          backendConfig: backend,
          acknowledgementStore: _FakeAckStore(),
        );
        expect(gate.disclosure, SyncTrustDisclosure.current);
        expect(gate.backendConfig, same(backend));
      },
    );
  });

  group('SyncTrustGateException', () {
    testWithEvidence(
      _evidence('TO-STRING-CARRIES-REASON'),
      'the exception string carries its reason for diagnostics',
      () {
        const SyncTrustGateException error = SyncTrustGateException(
          'disclosure not acknowledged',
        );
        expect(error.reason, 'disclosure not acknowledged');
        expect(
          error.toString(),
          'SyncTrustGateException: disclosure not acknowledged',
        );
      },
    );
  });
}
