/// Hermetic tests for the local-backend gate's selector, configuration, and
/// leak-scanning rules (task 3.17; bugfix clauses 1.9, 2.9, 2.10, 3.12).
///
/// These resolve over an injected environment map, so the rules that decide
/// "skip because unselected" versus "fail because selected and unusable" are
/// covered by the ordinary hermetic suite. The gate itself needs a backend;
/// these rules do not, and they are the part that must never regress into a
/// silent skip.
///
/// **Validates: Requirements 1.9, 2.9, 2.10, 3.12**
library;

import 'package:flutter_test/flutter_test.dart';

import '../../helpers/evidence.dart';
import 'local_supabase_gate.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-LOCALGATE-RULES-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('3.17'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-007'),
    RequirementId('NFR-SEC-002'),
  ],
);

const Map<String, String> _complete = <String, String>{
  kGateSelectorVariable: '1',
  kGateUrlVariable: 'http://127.0.0.1:54321',
  kGateAnonKeyVariable: 'sb_publishable_synthetic_probe_key',
};

void main() {
  group('the gate selector', () {
    testWithEvidence(
      _evidence('SELECTOR'),
      'is off unless it is explicitly chosen, so the default suite stays '
      'hermetic',
      () {
        expect(localGateSelected(const <String, String>{}), isFalse);
        expect(
          localGateSelected(const <String, String>{kGateSelectorVariable: ''}),
          isFalse,
        );
        expect(
          localGateSelected(const <String, String>{kGateSelectorVariable: '0'}),
          isFalse,
        );
        for (final String value in const <String>[
          '1',
          'true',
          'YES',
          ' yes ',
        ]) {
          expect(
            localGateSelected(<String, String>{kGateSelectorVariable: value}),
            isTrue,
            reason: '$value must select the gate',
          );
        }
      },
    );
  });

  group('configuration resolution', () {
    testWithEvidence(
      _evidence('COMPLETE'),
      'accepts a complete configuration and defaults only the operator '
      'container',
      () {
        final LocalSupabaseGateConfig config = resolveLocalGateConfig(
          _complete,
        );
        expect(config.baseUrl.toString(), 'http://127.0.0.1:54321');
        expect(config.host, '127.0.0.1');
        expect(config.port, 54321);
        expect(config.dbContainer, kDefaultDbContainer);
        final LocalSupabaseGateConfig overridden = resolveLocalGateConfig(
          <String, String>{
            ..._complete,
            kGateDbContainerVariable: 'supabase_db_other',
          },
        );
        expect(overridden.dbContainer, 'supabase_db_other');
      },
    );

    testWithEvidence(
      _evidence('MISSING'),
      'fails with an actionable blocker for every missing or malformed value '
      'instead of falling back to a baked-in default',
      () {
        Map<String, String> without(String key) => <String, String>{
          for (final MapEntry<String, String> entry in _complete.entries)
            if (entry.key != key) entry.key: entry.value,
        };
        expect(
          () => resolveLocalGateConfig(without(kGateUrlVariable)),
          throwsA(
            isA<LocalSupabaseGateFailure>().having(
              (LocalSupabaseGateFailure failure) => failure.blocker,
              'blocker',
              LocalGateBlocker.missingUrl,
            ),
          ),
        );
        expect(
          () => resolveLocalGateConfig(without(kGateAnonKeyVariable)),
          throwsA(
            isA<LocalSupabaseGateFailure>().having(
              (LocalSupabaseGateFailure failure) => failure.blocker,
              'blocker',
              LocalGateBlocker.missingAnonKey,
            ),
          ),
        );
        expect(
          () => resolveLocalGateConfig(<String, String>{
            ..._complete,
            kGateUrlVariable: 'not a url',
          }),
          throwsA(
            isA<LocalSupabaseGateFailure>().having(
              (LocalSupabaseGateFailure failure) => failure.blocker,
              'blocker',
              LocalGateBlocker.malformedUrl,
            ),
          ),
        );
      },
    );

    testWithEvidence(
      _evidence('SERVICE-ROLE'),
      'refuses a key that carries service-role authority in either key format',
      () {
        // A synthetic legacy-format key whose middle segment names the
        // service_role. Not a credential: the signature is absent entirely.
        const String syntheticServiceRoleJwt =
            'eyJhbGciOiJIUzI1NiJ9.'
            'eyJyb2xlIjoic2VydmljZV9yb2xlIn0.'
            'synthetic-unsigned';
        expect(isServiceRoleKey(syntheticServiceRoleJwt), isTrue);
        expect(isServiceRoleKey('sb_secret_synthetic_probe_value'), isTrue);
        expect(isServiceRoleKey('sb_publishable_synthetic_probe_key'), isFalse);
        // A legacy-format anon key must still be accepted.
        expect(
          isServiceRoleKey(
            'eyJhbGciOiJIUzI1NiJ9.eyJyb2xlIjoiYW5vbiJ9.synthetic-unsigned',
          ),
          isFalse,
        );
        expect(
          () => resolveLocalGateConfig(<String, String>{
            ..._complete,
            kGateAnonKeyVariable: syntheticServiceRoleJwt,
          }),
          throwsA(
            isA<LocalSupabaseGateFailure>().having(
              (LocalSupabaseGateFailure failure) => failure.blocker,
              'blocker',
              LocalGateBlocker.serviceRoleKey,
            ),
          ),
        );
      },
    );
  });

  group('the redaction scanner', () {
    testWithEvidence(
      _evidence('SCANNER'),
      'finds a registered secret, a JWT-shaped value, and an external path, '
      'and passes clean redacted output',
      () {
        final SensitiveValueScanner clean = SensitiveValueScanner()
          ..forbid('a token', 'synthetic-access-token-value')
          ..observe('run pushed=1 accepted=1 applied=3 deferred=0');
        expect(clean.findLeaks(), isEmpty);
        expect(clean.observedCount, 1);
        expect(clean.forbiddenLabels, <String>['a token']);

        final SensitiveValueScanner leaking = SensitiveValueScanner()
          ..forbid('a token', 'synthetic-access-token-value')
          ..observe('failed with Bearer synthetic-access-token-value');
        expect(leaking.findLeaks(), hasLength(1));

        final SensitiveValueScanner structural = SensitiveValueScanner()
          ..observe('captured eyJhbGciOiJIUzI1NiJ9.payload')
          ..observe('opened /home/someone/forge/device-0.sqlite');
        expect(structural.findLeaks(), hasLength(2));

        // Too short to be a meaningful needle: registering it must not create a
        // scanner that matches by coincidence.
        final SensitiveValueScanner ignored = SensitiveValueScanner()
          ..forbid('a short value', 'abc')
          ..observe('abc appears here');
        expect(ignored.findLeaks(), isEmpty);
        expect(ignored.forbiddenLabels, isEmpty);
      },
    );
  });

  group('synthetic identity', () {
    testWithEvidence(
      _evidence('SYNTHETIC'),
      'only ever mints addresses in the reserved cleanup domain',
      () {
        final String first = syntheticEmail('owner');
        expect(first, endsWith('@$kSyntheticEmailDomain'));
        expect(kSyntheticEmailDomain, endsWith('.invalid'));
        expect(syntheticEmail('owner'), isNot(first));
      },
    );
  });
}
