/// Hermetic tests for the hosted-backend gate's selector, protected
/// configuration, sanctioned cleanup requirement, and **Blocked** evidence
/// result (task 3.18; bugfix clauses 1.10, 1.15, 1.16, 2.10, 2.15, 2.16, 3.8,
/// 3.10).
///
/// These resolve over an injected environment map and write their artifact to a
/// temporary directory, so the rules that decide "Blocked because unselected"
/// versus "fail because selected and unusable" are covered by the ordinary
/// hermetic suite with no hosted project, no credentials, and no network.
///
/// The rules under test are the ones that would otherwise be discovered the
/// expensive way: a hosted run that creates synthetic accounts it cannot delete,
/// a gate pointed at a loopback backend recording a hosted result, plaintext
/// HTTP carrying account tokens, a process holding service-role authority, or a
/// missing environment quietly reading as "nothing was wrong".
///
/// **Validates: Requirements 1.10, 1.15, 1.16, 2.10, 2.15, 2.16, 3.8, 3.10**
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../helpers/evidence.dart';
import 'hosted_supabase_gate.dart';
import 'supabase_gate_shared.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-HOSTEDGATE-RULES-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('3.18'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-007'),
    RequirementId('R-SEC-004'),
    RequirementId('NFR-SEC-001'),
    RequirementId('NFR-SEC-002'),
  ],
);

/// A complete, entirely synthetic protected configuration. No value here is a
/// credential: the project does not exist and the domain cannot resolve.
const Map<String, String> _complete = <String, String>{
  kHostedGateSelectorVariable: '1',
  kHostedGateUrlVariable: 'https://synthetic-project-ref.example.invalid',
  kHostedGateAnonKeyVariable: 'sb_publishable_synthetic_probe_key',
  kHostedGateIsolatedVariable: '1',
  kHostedGateAdminEndpointVariable:
      'https://synthetic-project-ref.example.invalid/functions/v1/gate-admin',
  kHostedGateAdminTokenVariable: 'synthetic-endpoint-scoped-bearer',
};

/// A complete, entirely synthetic configuration for the explicitly-selected
/// direct Postgres cleanup path. The host cannot resolve and the credential is
/// not one: it authenticates nothing that exists.
const Map<String, String> _direct = <String, String>{
  kHostedGateSelectorVariable: '1',
  kHostedGateUrlVariable: 'https://synthetic-project-ref.example.invalid',
  kHostedGateAnonKeyVariable: 'sb_publishable_synthetic_probe_key',
  kHostedGateIsolatedVariable: '1',
  kHostedGateCleanupModeVariable: 'direct_postgres',
  kHostedGateDatabaseUrlVariable:
      'postgresql://postgres.synthetic:synthetic%40value@'
      'synthetic-pooler.example.invalid:5432/postgres?sslmode=require',
  kHostedGatePsqlContainerVariable: 'synthetic_psql_client',
};

Map<String, String> _without(String key) => _withoutFrom(_complete, key);

Map<String, String> _withoutFrom(Map<String, String> source, String key) =>
    <String, String>{
      for (final MapEntry<String, String> entry in source.entries)
        if (entry.key != key) entry.key: entry.value,
    };

Matcher _blocks(HostedGateBlocker blocker) => throwsA(
  isA<HostedSupabaseGateFailure>().having(
    (HostedSupabaseGateFailure failure) => failure.blocker,
    'blocker',
    blocker,
  ),
);

void main() {
  group('the protected hosted selector', () {
    testWithEvidence(
      _evidence('SELECTOR'),
      'is off unless it is explicitly chosen, so the default suite never '
      'reaches a hosted project',
      () {
        expect(hostedGateSelected(const <String, String>{}), isFalse);
        for (final String value in const <String>['', '0', 'no', 'maybe']) {
          expect(
            hostedGateSelected(<String, String>{
              kHostedGateSelectorVariable: value,
            }),
            isFalse,
            reason: '"$value" must not select the hosted gate',
          );
        }
        for (final String value in const <String>[
          '1',
          'true',
          'YES',
          ' yes ',
        ]) {
          expect(
            hostedGateSelected(<String, String>{
              kHostedGateSelectorVariable: value,
            }),
            isTrue,
            reason: '"$value" must select the hosted gate',
          );
        }
      },
    );
  });

  group('protected configuration resolution', () {
    testWithEvidence(
      _evidence('COMPLETE'),
      'accepts a complete protected configuration and defaults nothing',
      () {
        final HostedSupabaseGateConfig config = resolveHostedGateConfig(
          _complete,
        );
        expect(config.host, 'synthetic-project-ref.example.invalid');
        expect(config.port, 443);
        expect(config.adminEndpoint?.scheme, 'https');
        // The only backend description that may be emitted names no origin.
        expect(config.redactedBackendLabel, isNot(contains(config.host)));
        for (final String variable in kHostedGateRequiredVariables) {
          expect(
            () => resolveHostedGateConfig(_without(variable)),
            throwsA(isA<HostedSupabaseGateFailure>()),
            reason:
                '$variable must be required rather than defaulted, so nothing '
                'is ever baked into the repository',
          );
        }
      },
    );

    testWithEvidence(
      _evidence('MISSING'),
      'names the exact blocker for every missing or malformed value',
      () {
        expect(
          () => resolveHostedGateConfig(_without(kHostedGateUrlVariable)),
          _blocks(HostedGateBlocker.missingUrl),
        );
        expect(
          () => resolveHostedGateConfig(_without(kHostedGateAnonKeyVariable)),
          _blocks(HostedGateBlocker.missingAnonKey),
        );
        expect(
          () => resolveHostedGateConfig(_without(kHostedGateIsolatedVariable)),
          _blocks(HostedGateBlocker.missingIsolationAttestation),
        );
        expect(
          () => resolveHostedGateConfig(
            _without(kHostedGateAdminEndpointVariable),
          ),
          _blocks(HostedGateBlocker.missingAdminEndpoint),
        );
        expect(
          () =>
              resolveHostedGateConfig(_without(kHostedGateAdminTokenVariable)),
          _blocks(HostedGateBlocker.missingAdminToken),
        );
        expect(
          () => resolveHostedGateConfig(<String, String>{
            ..._complete,
            kHostedGateUrlVariable: 'not a url',
          }),
          _blocks(HostedGateBlocker.malformedUrl),
        );
        expect(
          () => resolveHostedGateConfig(<String, String>{
            ..._complete,
            kHostedGateAdminEndpointVariable: 'not a url',
          }),
          _blocks(HostedGateBlocker.malformedAdminEndpoint),
        );
      },
    );

    testWithEvidence(
      _evidence('TRANSPORT-SAFETY'),
      'refuses plaintext HTTP and refuses to record a loopback backend as a '
      'hosted result',
      () {
        expect(
          () => resolveHostedGateConfig(<String, String>{
            ..._complete,
            kHostedGateUrlVariable:
                'http://synthetic-project-ref.example.invalid',
          }),
          _blocks(HostedGateBlocker.insecureUrl),
        );
        expect(
          () => resolveHostedGateConfig(<String, String>{
            ..._complete,
            kHostedGateAdminEndpointVariable:
                'http://synthetic-project-ref.example.invalid/gate-admin',
          }),
          _blocks(HostedGateBlocker.insecureAdminEndpoint),
        );
        for (final String origin in const <String>[
          'https://127.0.0.1:54321',
          'https://localhost:54321',
        ]) {
          expect(
            () => resolveHostedGateConfig(<String, String>{
              ..._complete,
              kHostedGateUrlVariable: origin,
            }),
            _blocks(HostedGateBlocker.loopbackUrl),
            reason: '$origin is the local gate, not hosted evidence',
          );
        }
      },
    );

    testWithEvidence(
      _evidence('SERVICE-ROLE'),
      'refuses service-role authority in the client key and in the admin '
      'bearer, so privileged material stays behind the endpoint',
      () {
        // A synthetic legacy-format key whose middle segment names the
        // service_role. Not a credential: the signature is absent entirely.
        const String syntheticServiceRoleJwt =
            'eyJhbGciOiJIUzI1NiJ9.'
            'eyJyb2xlIjoic2VydmljZV9yb2xlIn0.'
            'synthetic-unsigned';
        expect(
          () => resolveHostedGateConfig(<String, String>{
            ..._complete,
            kHostedGateAnonKeyVariable: syntheticServiceRoleJwt,
          }),
          _blocks(HostedGateBlocker.serviceRoleAnonKey),
        );
        expect(
          () => resolveHostedGateConfig(<String, String>{
            ..._complete,
            kHostedGateAdminTokenVariable: 'sb_secret_synthetic_probe_value',
          }),
          _blocks(HostedGateBlocker.serviceRoleAdminToken),
        );
      },
    );

    testWithEvidence(
      _evidence('SYNTHETIC-IDENTITY'),
      'only ever mints hosted addresses in the reserved cleanup domain',
      () {
        final String first = syntheticHostedEmail('owner');
        expect(first, endsWith('@$kHostedSyntheticEmailDomain'));
        expect(kHostedSyntheticEmailDomain, endsWith('.invalid'));
        expect(syntheticHostedEmail('owner'), isNot(first));
      },
    );
  });

  group('the explicitly-selected direct Postgres cleanup path', () {
    testWithEvidence(
      _evidence('DIRECT-COMPLETE'),
      'resolves only when it is explicitly chosen, and then requires its own '
      'variable set instead of the admin endpoint',
      () {
        // The default is the endpoint path: the weaker-privilege path can never
        // be reached by omitting something.
        expect(
          resolveHostedGateConfig(_complete).cleanupMode,
          HostedCleanupMode.adminEndpoint,
        );
        expect(
          resolveHostedGateConfig(<String, String>{
            ..._complete,
            kHostedGateCleanupModeVariable: '',
          }).cleanupMode,
          HostedCleanupMode.adminEndpoint,
        );
        final HostedSupabaseGateConfig config = resolveHostedGateConfig(
          _direct,
        );
        expect(config.cleanupMode, HostedCleanupMode.directPostgres);
        expect(config.adminEndpoint, isNull);
        expect(config.adminToken, isNull);
        expect(config.databaseHost, 'synthetic-pooler.example.invalid');
        expect(config.psqlContainer, 'synthetic_psql_client');
        expect(config.redactedBackendLabel, isNot(contains(config.host)));
        for (final String variable
            in kHostedGateDirectPostgresRequiredVariables) {
          expect(
            () => resolveHostedGateConfig(_withoutFrom(_direct, variable)),
            throwsA(isA<HostedSupabaseGateFailure>()),
            reason:
                '$variable must be required rather than defaulted on the '
                'direct path',
          );
        }
        expect(
          hostedGateRequiredVariablesFor(HostedCleanupMode.directPostgres),
          kHostedGateDirectPostgresRequiredVariables,
        );
        expect(
          hostedGateRequiredVariablesFor(HostedCleanupMode.adminEndpoint),
          kHostedGateRequiredVariables,
        );
      },
    );

    testWithEvidence(
      _evidence('DIRECT-BLOCKERS'),
      'names the exact blocker for an unknown mode, a missing or unparseable '
      'connection string, plaintext, loopback, and a missing client container',
      () {
        expect(
          () => resolveHostedGateConfig(<String, String>{
            ..._complete,
            kHostedGateCleanupModeVariable: 'direct',
          }),
          _blocks(HostedGateBlocker.unknownCleanupMode),
        );
        expect(
          () => resolveHostedGateConfig(
            _withoutFrom(_direct, kHostedGateDatabaseUrlVariable),
          ),
          _blocks(HostedGateBlocker.missingDatabaseUrl),
        );
        expect(
          () => resolveHostedGateConfig(
            _withoutFrom(_direct, kHostedGatePsqlContainerVariable),
          ),
          _blocks(HostedGateBlocker.missingPsqlContainer),
        );
        // A password holding a literal '@' is the mistake this message exists
        // for: it makes the URI unparseable rather than merely wrong.
        expect(
          () => resolveHostedGateConfig(<String, String>{
            ..._direct,
            kHostedGateDatabaseUrlVariable:
                'postgresql://postgres:synthetic@value@'
                'synthetic-pooler.example.invalid:5432/postgres'
                '?sslmode=require',
          }),
          _blocks(HostedGateBlocker.malformedDatabaseUrl),
        );
        expect(
          () => resolveHostedGateConfig(<String, String>{
            ..._direct,
            kHostedGateDatabaseUrlVariable:
                'https://synthetic-pooler.example.invalid:5432/postgres'
                '?sslmode=require',
          }),
          _blocks(HostedGateBlocker.malformedDatabaseUrl),
        );
        expect(
          () => resolveHostedGateConfig(<String, String>{
            ..._direct,
            kHostedGateDatabaseUrlVariable:
                'postgresql://postgres:synthetic%40value@'
                'synthetic-pooler.example.invalid:5432/postgres',
          }),
          _blocks(HostedGateBlocker.insecureDatabaseUrl),
        );
        for (final String host in const <String>['127.0.0.1', 'localhost']) {
          expect(
            () => resolveHostedGateConfig(<String, String>{
              ..._direct,
              kHostedGateDatabaseUrlVariable:
                  'postgresql://postgres:synthetic%40value@$host:54322/postgres'
                  '?sslmode=require',
            }),
            _blocks(HostedGateBlocker.loopbackDatabaseUrl),
            reason: '$host is the local stack, not hosted evidence',
          );
        }
        // The disposable-project attestation is not relaxed by choosing this
        // path: it is the only thing standing between the gate and a project
        // that serves somebody.
        expect(
          () => resolveHostedGateConfig(
            _withoutFrom(_direct, kHostedGateIsolatedVariable),
          ),
          _blocks(HostedGateBlocker.missingIsolationAttestation),
        );
      },
    );

    testWithEvidence(
      _evidence('DIRECT-PRIVILEGE'),
      'records the held database credential explicitly and reports the '
      'NFR-SEC-002 process-privilege leg as NOT satisfied, rather than passing '
      'it because a connection string is an unrecognised key format',
      () {
        final String connection =
            _direct[kHostedGateDatabaseUrlVariable] as String;
        // This is the false pass the record exists to avoid: the shared
        // service-role rule does not recognise a connection string, so reading
        // its `false` as "unprivileged" would be wrong.
        expect(isServiceRoleKey(connection), isFalse);

        final HostedProcessPrivilege direct = describeHostedProcessPrivilege(
          resolveHostedGateConfig(_direct),
        );
        expect(direct.cleanupMode, HostedCleanupMode.directPostgres);
        expect(direct.heldDatabaseCredential, isTrue);
        expect(direct.heldServiceRoleAdminToken, isFalse);
        expect(direct.nfrSec002ProcessPrivilegeSatisfied, isFalse);
        expect(direct.notSatisfiedReason, kHostedDatabaseCredentialCaveat);
        expect(direct.notSatisfiedReason, contains('NOT satisfied'));
        final Map<String, Object?> emitted = direct.toJson();
        expect(emitted['processHeldDatabaseCredential'], isTrue);
        expect(emitted['nfrSec002ProcessPrivilegeSatisfied'], isFalse);
        expect(
          emitted['nfrSec002ProcessPrivilegeNotSatisfiedReason'],
          contains('NOT satisfied'),
        );
        // Nothing configured reaches the record: it is emitted output too.
        final String encoded = jsonEncode(emitted);
        for (final String value in _direct.values) {
          if (value == '1' || value == HostedCleanupMode.directPostgres.wire) {
            continue;
          }
          expect(encoded, isNot(contains(value)));
        }

        // The endpoint path keeps the leg satisfied, so the caveat is scoped to
        // the run that earned it.
        final HostedProcessPrivilege endpoint = describeHostedProcessPrivilege(
          resolveHostedGateConfig(_complete),
        );
        expect(endpoint.heldDatabaseCredential, isFalse);
        expect(endpoint.nfrSec002ProcessPrivilegeSatisfied, isTrue);
        expect(endpoint.notSatisfiedReason, isNull);
      },
    );

    testWithEvidence(
      _evidence('DIRECT-MESSAGES'),
      'every direct-path failure message stays publishable: variable names and '
      'actions, never the connection string',
      () {
        final List<String> messages = <String>[];
        for (final String variable
            in kHostedGateDirectPostgresRequiredVariables) {
          try {
            resolveHostedGateConfig(_withoutFrom(_direct, variable));
          } on HostedSupabaseGateFailure catch (failure) {
            messages.add(failure.message);
          }
        }
        expect(
          messages,
          hasLength(kHostedGateDirectPostgresRequiredVariables.length),
        );
        for (final String message in messages) {
          for (final MapEntry<String, String> entry in _direct.entries) {
            if (entry.value == '1' ||
                entry.value == HostedCleanupMode.directPostgres.wire) {
              continue;
            }
            expect(
              message,
              isNot(contains(entry.value)),
              reason: '${entry.key} value leaked into an operator message',
            );
          }
        }
      },
    );
  });

  group('the Blocked hosted evidence result', () {
    testWithEvidence(
      _evidence('BLOCKED-SHAPE'),
      'records Blocked, not executed, and forbids a production-ready claim',
      () {
        for (final HostedGateBlockedReason reason
            in HostedGateBlockedReason.values) {
          final Map<String, Object?> evidence = hostedGateBlockedEvidence(
            reason: reason,
          );
          expect(evidence['evidenceStatus'], 'Blocked');
          expect(evidence['executed'], isFalse);
          expect(evidence['reason'], reason.wire);
          expect(evidence['detail'], isNotEmpty);
          expect(evidence['ownerSpecTask'], '3.18');
          expect(evidence['executionSpecTask'], '5.1');
          expect(evidence['matrixDimension'], 'evidence_hosted_backend');
          expect(evidence['hostedBackendEntitiesObserved'], 0);
          expect(evidence['productionReadyClaimPermitted'], isFalse);
          expect(
            evidence['requiredConfiguration'],
            kHostedGateRequiredVariables,
          );
        }
      },
    );

    testWithEvidence(
      _evidence('BLOCKED-REDACTION'),
      'carries variable names and reason codes only, never a configured value',
      () async {
        final Directory root = await Directory.systemTemp.createTemp(
          'forge-hosted-gate-rules-',
        );
        addTearDown(() async {
          if (root.existsSync()) {
            await root.delete(recursive: true);
          }
        });
        final File artifact = await writeHostedGateBlockedEvidence(
          reason: HostedGateBlockedReason.configurationRefused,
          detail: const HostedSupabaseGateFailure(
            HostedGateBlocker.missingAdminEndpoint,
            'synthetic resolution message',
          ).message,
          path: '${root.path}${Platform.pathSeparator}hosted-blocked.json',
        );
        final String written = await artifact.readAsString();
        expect(written, endsWith('\n'));
        final Object? decoded = jsonDecode(written);
        expect(decoded, isA<Map<String, Object?>>());
        expect(
          (decoded! as Map<String, Object?>)['reason'],
          'configuration_refused',
        );
        // Every configured value of a real run, and every structural secret
        // shape, must be absent from the artifact — on either cleanup path.
        for (final String value in <String>[
          ..._complete.values,
          ..._direct.values,
        ]) {
          if (value == '1' || value == HostedCleanupMode.directPostgres.wire) {
            continue;
          }
          expect(
            written,
            isNot(contains(value)),
            reason: 'a configured value reached the Blocked artifact',
          );
        }
        expect(written, isNot(contains('eyJ')));
        expect(written, isNot(contains('/home/')));
        expect(written, isNot(contains('Bearer')));
      },
    );

    testWithEvidence(
      _evidence('BLOCKED-MESSAGES'),
      'every resolution failure message stays publishable: variable names and '
      'actions, never values',
      () {
        final List<String> messages = <String>[];
        for (final String variable in kHostedGateRequiredVariables) {
          try {
            resolveHostedGateConfig(_without(variable));
          } on HostedSupabaseGateFailure catch (failure) {
            messages.add(failure.message);
          }
        }
        expect(messages, hasLength(kHostedGateRequiredVariables.length));
        for (final String message in messages) {
          for (final MapEntry<String, String> entry in _complete.entries) {
            if (entry.value == '1') {
              continue;
            }
            expect(
              message,
              isNot(contains(entry.value)),
              reason: '${entry.key} value leaked into an operator message',
            );
          }
        }
      },
    );
  });
}
