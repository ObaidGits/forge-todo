/// Additional backend-config coverage: the compatible-future factory, the
/// malformed-URL rejection, the exception rendering, and the config toString
/// (R-SYNC-007, NFR-SEC-002).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/sync_backend_config.dart';

import '../helpers/evidence.dart';

EvidenceMetadata _evidence(
  String suffix, {
  List<String> requirements = const <String>['R-SYNC-007', 'NFR-SEC-002'],
}) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-BACKEND-CONFIG-MORE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: requirements
      .map((String id) => RequirementId(id))
      .toList(growable: false),
);

const String _anonKey = 'anon-public-key-abc123';

void main() {
  group('compatible-future configuration', () {
    testWithEvidence(
      _evidence('COMPATIBLE-REQUIRES-EXPLICIT-URL'),
      'a compatible backend requires an explicitly configured URL',
      () {
        expect(
          () => SyncBackendConfig.compatible(
            backendId: 'future-service',
            url: '   ',
            anonKey: _anonKey,
          ),
          throwsA(isA<SyncBackendConfigException>()),
        );
      },
    );

    testWithEvidence(
      _evidence('COMPATIBLE-ACCEPTS-HTTPS'),
      'a compatible backend accepts an https endpoint on any host',
      () {
        final SyncBackendConfig config = SyncBackendConfig.compatible(
          backendId: 'future-service',
          url: 'https://sync.future.example',
          anonKey: _anonKey,
        );
        expect(config.kind, SyncBackendKind.compatibleFuture);
        expect(config.backendId, 'future-service');
        expect(config.requiresExplicitEndpoint, isTrue);
        expect(config.isHosted, isFalse);
      },
    );
  });

  group('URL validation', () {
    testWithEvidence(
      _evidence('REJECTS-MALFORMED-URL'),
      'a malformed (schemeless/hostless) URL is rejected',
      () {
        expect(
          () => SyncBackendConfig.compatible(
            backendId: 'future-service',
            url: 'not a url',
            anonKey: _anonKey,
          ),
          throwsA(isA<SyncBackendConfigException>()),
        );
      },
    );
  });

  group('SyncBackendConfigException', () {
    testWithEvidence(
      _evidence('TOSTRING-CARRIES-REASON'),
      'the exception renders its reason',
      () {
        const SyncBackendConfigException exception = SyncBackendConfigException(
          'bad backend',
        );
        expect(exception.reason, 'bad backend');
        expect(exception.toString(), 'SyncBackendConfigException: bad backend');
      },
    );
  });

  group('SyncBackendConfig.toString', () {
    testWithEvidence(
      _evidence('TOSTRING-RENDERS-KEY-FACTS'),
      'the config renders its backend id, kind, url and protocol version',
      () {
        final SyncBackendConfig config = SyncBackendConfig.hosted(
          url: 'https://forge-abcdefgh.supabase.co',
          anonKey: _anonKey,
        );
        final String rendered = config.toString();
        expect(rendered, contains(ForgeHostedBackend.backendId));
        expect(rendered, contains('hosted-supabase'));
        expect(rendered, contains('supabase.co'));
        expect(rendered, contains('v2'));
      },
    );
  });
}
