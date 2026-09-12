/// Hermetic tests for the physical journey's selector, declared configuration,
/// leg vocabulary, derived evidence status, and redaction (task 3.19; bugfix
/// clauses 1.10, 1.14, 1.16, 2.4, 2.7, 2.10, 2.14, 2.16, 3.7, 3.9).
///
/// The journey itself needs two physical devices and a real backend, which this
/// host has neither of. Everything that decides what a physical result *means* —
/// selected versus not, usable configuration versus refused, a derived
/// `Confirmed` versus a derived `Blocked`, and whether the artifact is safe to
/// publish — is decided here, without a device, so task 5.2 executes rules that
/// are already proven rather than discovering them on a phone.
///
/// **Validates: Requirements 1.10, 1.14, 1.16, 2.4, 2.7, 2.10, 2.14, 2.16, 3.7,
/// 3.9**
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../helpers/evidence.dart';
import 'physical_device_journey_gate.dart';
import 'supabase_gate_shared.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-PHYSICALJOURNEY-RULES-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('3.19'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-001'),
    RequirementId('R-SYNC-005'),
    RequirementId('R-SYNC-007'),
    RequirementId('R-SEC-004'),
    RequirementId('NFR-SEC-001'),
    RequirementId('NFR-SEC-002'),
    RequirementId('NFR-UX-001'),
  ],
);

/// A complete, entirely synthetic declared configuration. No value here is a
/// credential: the project does not exist and the domain cannot resolve.
const Map<String, String> _complete = <String, String>{
  kPhysicalJourneySelectorVariable: '1',
  kPhysicalJourneyRoleVariable: 'primary',
  kPhysicalJourneyRunVariable: 'run-000123',
  kPhysicalJourneyIsolatedVariable: '1',
  kPhysicalJourneyBackendUrlVariable:
      'https://synthetic-project-ref.example.invalid',
  kPhysicalJourneyBackendKeyVariable: 'sb_publishable_synthetic_probe_key',
};

Map<String, String> _without(String key) => <String, String>{
  for (final MapEntry<String, String> entry in _complete.entries)
    if (entry.key != key) entry.key: entry.value,
};

Map<String, String> _with(String key, String value) => <String, String>{
  ..._complete,
  key: value,
};

Matcher _blocks(PhysicalJourneyBlocker blocker) => throwsA(
  isA<PhysicalJourneyGateFailure>().having(
    (PhysicalJourneyGateFailure failure) => failure.blocker,
    'blocker',
    blocker,
  ),
);

PhysicalJourneyLegResult _pass(PhysicalJourneyLeg leg) =>
    PhysicalJourneyLegResult.passed(
      leg,
      elapsedMillis: 10,
      detail: 'synthetic pass',
    );

List<PhysicalJourneyLegResult> _allPassing() => <PhysicalJourneyLegResult>[
  for (final PhysicalJourneyLeg leg in PhysicalJourneyLeg.values) _pass(leg),
];

Map<String, Object?> _executed(List<PhysicalJourneyLegResult> legs) =>
    physicalJourneyEvidence(
      platform: 'android',
      osVersion: 'synthetic-os',
      appBuildMode: 'debug',
      backendLabel: 'isolated hosted Supabase project (origin redacted)',
      role: PhysicalJourneyRole.primary,
      runId: 'run-000123',
      legs: legs,
      totalElapsedMillis: 1234,
    );

void main() {
  group('the physical journey selector', () {
    testWithEvidence(
      _evidence('SELECTOR'),
      'is off unless it is explicitly chosen, so an ordinary device batch never '
      'reaches a backend',
      () {
        expect(physicalJourneySelected(const <String, String>{}), isFalse);
        for (final String value in const <String>['', '0', 'no', 'maybe']) {
          expect(
            physicalJourneySelected(<String, String>{
              kPhysicalJourneySelectorVariable: value,
            }),
            isFalse,
            reason: '"$value" must not select the physical journey',
          );
        }
        for (final String value in const <String>[
          '1',
          'true',
          'YES',
          ' yes ',
        ]) {
          expect(
            physicalJourneySelected(<String, String>{
              kPhysicalJourneySelectorVariable: value,
            }),
            isTrue,
            reason: '"$value" must select the physical journey',
          );
        }
      },
    );
  });

  group('declared configuration resolution', () {
    testWithEvidence(
      _evidence('COMPLETE'),
      'accepts a complete configuration and derives both synthetic accounts '
      'from the shared run id',
      () {
        final PhysicalJourneyConfig config = resolvePhysicalJourneyConfig(
          _complete,
        );
        expect(config.role, PhysicalJourneyRole.primary);
        expect(config.role.other, PhysicalJourneyRole.peer);
        expect(config.runId, 'run-000123');
        expect(config.offlineWindowGranted, isFalse);
        expect(config.redactedBackendLabel, isNot(contains('example')));
        // The whole point of a shared run id: the second device, resolving its
        // own configuration, must arrive at the same account address.
        final PhysicalJourneyConfig peer = resolvePhysicalJourneyConfig(
          _with(kPhysicalJourneyRoleVariable, 'peer'),
        );
        expect(peer.accountEmail, config.accountEmail);
        expect(peer.otherAccountEmail, config.otherAccountEmail);
        expect(config.accountEmail, isNot(config.otherAccountEmail));
        expect(
          config.accountEmail,
          endsWith('@$kPhysicalSyntheticEmailDomain'),
        );
        expect(kPhysicalSyntheticEmailDomain, endsWith('.invalid'));
      },
    );

    testWithEvidence(
      _evidence('MISSING'),
      'refuses every incomplete configuration with the exact missing define',
      () {
        expect(
          () => resolvePhysicalJourneyConfig(
            _without(kPhysicalJourneyRoleVariable),
          ),
          _blocks(PhysicalJourneyBlocker.missingRole),
        );
        expect(
          () => resolvePhysicalJourneyConfig(
            _without(kPhysicalJourneyRunVariable),
          ),
          _blocks(PhysicalJourneyBlocker.missingRunId),
        );
        expect(
          () => resolvePhysicalJourneyConfig(
            _without(kPhysicalJourneyIsolatedVariable),
          ),
          _blocks(PhysicalJourneyBlocker.missingIsolationAttestation),
        );
        expect(
          () => resolvePhysicalJourneyConfig(
            _without(kPhysicalJourneyBackendUrlVariable),
          ),
          _blocks(PhysicalJourneyBlocker.missingBackendUrl),
        );
        expect(
          () => resolvePhysicalJourneyConfig(
            _without(kPhysicalJourneyBackendKeyVariable),
          ),
          _blocks(PhysicalJourneyBlocker.missingBackendKey),
        );
      },
    );

    testWithEvidence(
      _evidence('REFUSALS'),
      'refuses an unknown role, an unusable run id, plaintext HTTP, a loopback '
      'backend, and a service-role key',
      () {
        expect(
          () => resolvePhysicalJourneyConfig(
            _with(kPhysicalJourneyRoleVariable, 'observer'),
          ),
          _blocks(PhysicalJourneyBlocker.unknownRole),
        );
        for (final String bad in const <String>[
          'x',
          'RUN-000123',
          'run 000123',
          'run_000123',
        ]) {
          expect(
            () => resolvePhysicalJourneyConfig(
              _with(kPhysicalJourneyRunVariable, bad),
            ),
            _blocks(PhysicalJourneyBlocker.malformedRunId),
            reason: '"$bad" cannot be reproduced on the second device',
          );
        }
        expect(
          () => resolvePhysicalJourneyConfig(
            _with(kPhysicalJourneyBackendUrlVariable, 'not-a-url'),
          ),
          _blocks(PhysicalJourneyBlocker.malformedBackendUrl),
        );
        expect(
          () => resolvePhysicalJourneyConfig(
            _with(
              kPhysicalJourneyBackendUrlVariable,
              'http://synthetic-project-ref.example.invalid',
            ),
          ),
          _blocks(PhysicalJourneyBlocker.insecureBackendUrl),
        );
        for (final String host in const <String>[
          'https://localhost:54321',
          'https://127.0.0.1:54321',
        ]) {
          expect(
            () => resolvePhysicalJourneyConfig(
              _with(kPhysicalJourneyBackendUrlVariable, host),
            ),
            _blocks(PhysicalJourneyBlocker.loopbackBackendUrl),
            reason: '$host is not physical two-device evidence',
          );
        }
        expect(
          () => resolvePhysicalJourneyConfig(
            _with(
              kPhysicalJourneyBackendKeyVariable,
              'sb_secret_synthetic_service_role',
            ),
          ),
          _blocks(PhysicalJourneyBlocker.serviceRoleBackendKey),
        );
      },
    );

    testWithEvidence(
      _evidence('MESSAGES'),
      'every refusal message stays publishable: define names and actions, never '
      'values',
      () {
        final List<String> messages = <String>[];
        for (final String define in kPhysicalJourneyRequiredVariables) {
          try {
            resolvePhysicalJourneyConfig(_without(define));
          } on PhysicalJourneyGateFailure catch (failure) {
            messages.add(failure.message);
          }
        }
        expect(messages, hasLength(kPhysicalJourneyRequiredVariables.length));
        for (final String message in messages) {
          for (final MapEntry<String, String> entry in _complete.entries) {
            // The role and the run id are publishable by design: they name
            // nothing outside this run, and a refusal message has to quote the
            // role values in order to say what to pass.
            if (entry.value == '1' ||
                entry.key == kPhysicalJourneyRunVariable ||
                entry.key == kPhysicalJourneyRoleVariable) {
              continue;
            }
            expect(
              message,
              isNot(contains(entry.value)),
              reason: 'a configured value reached a publishable message',
            );
          }
        }
      },
    );

    testWithEvidence(
      _evidence('OFFLINE-WINDOW'),
      'treats the offline window as granted only when a runner explicitly '
      'promises it',
      () {
        expect(
          resolvePhysicalJourneyConfig(
            _with(kPhysicalJourneyOfflineWindowVariable, '1'),
          ).offlineWindowGranted,
          isTrue,
        );
        expect(
          resolvePhysicalJourneyConfig(
            _with(kPhysicalJourneyOfflineWindowVariable, 'no'),
          ).offlineWindowGranted,
          isFalse,
        );
      },
    );
  });

  group('the Blocked physical evidence result', () {
    testWithEvidence(
      _evidence('BLOCKED-SHAPE'),
      'records Blocked, not executed, names task 5.2 as the executor, and '
      'forbids a production-ready claim',
      () {
        for (final PhysicalJourneyBlockedReason reason
            in PhysicalJourneyBlockedReason.values) {
          final Map<String, Object?> evidence = physicalJourneyBlockedEvidence(
            reason: reason,
          );
          expect(evidence['evidenceStatus'], 'Blocked');
          expect(evidence['executed'], isFalse);
          expect(evidence['reason'], reason.wire);
          expect(evidence['detail'], isNotEmpty);
          expect(evidence['ownerSpecTask'], '3.19');
          expect(evidence['executionSpecTask'], '5.2');
          expect(
            evidence['reportSection'],
            'Physical Android and Linux Verification',
          );
          expect(evidence['legsPassed'], 0);
          expect(evidence['productionReadyClaimPermitted'], isFalse);
          expect(
            evidence['productionReadyClaimRequires'],
            kPhysicalReadinessPrerequisites,
          );
          expect(
            evidence['requiredConfiguration'],
            kPhysicalJourneyRequiredVariables,
          );
          expect(evidence['requiredLegs'], <String>[
            for (final PhysicalJourneyLeg leg in PhysicalJourneyLeg.values)
              leg.wire,
          ]);
        }
      },
    );

    testWithEvidence(
      _evidence('BLOCKED-ARTIFACT'),
      'is written to the shared artifact path by the hermetic suite, so the '
      'report has a physical result to consume with no device attached',
      () async {
        final Map<String, Object?> evidence = physicalJourneyBlockedEvidence(
          reason: PhysicalJourneyBlockedReason.selectorAbsent,
        );
        final File? artifact = await writePhysicalJourneyEvidence(evidence);
        expect(artifact, isNotNull);
        final Object? decoded = jsonDecode(await artifact!.readAsString());
        expect(decoded, isA<Map<String, Object?>>());
        final Map<String, Object?> written = decoded! as Map<String, Object?>;
        expect(
          written['schema'],
          'forge.sync.physical-android-linux-same-account.v1',
        );
        expect(written['evidenceStatus'], 'Blocked');
        expect(written['executed'], isFalse);
        expect(written['reason'], 'selector_absent');
        expect(written['executionSpecTask'], '5.2');
        expect(written['productionReadyClaimPermitted'], isFalse);
        // Nothing in `lib/`, `test/`, or the migrations can establish a
        // physical device result, so the artifact must never claim one.
        expect(written['legsPassed'], 0);
        expect(written['legs'], isEmpty);
      },
    );

    testWithEvidence(
      _evidence('BLOCKED-REDACTION'),
      'carries define names and reason codes only, never a configured value',
      () async {
        final Directory root = await Directory.systemTemp.createTemp(
          'forge-physical-journey-rules-',
        );
        addTearDown(() async {
          if (root.existsSync()) {
            await root.delete(recursive: true);
          }
        });
        final Map<String, Object?> evidence = physicalJourneyBlockedEvidence(
          reason: PhysicalJourneyBlockedReason.configurationRefused,
          platform: 'android',
        );
        final File? artifact = await writePhysicalJourneyEvidence(
          evidence,
          path: '${root.path}${Platform.pathSeparator}physical-blocked.json',
        );
        expect(artifact, isNotNull);
        final String written = await artifact!.readAsString();
        expect(written, endsWith('\n'));
        expect(
          (jsonDecode(written)! as Map<String, Object?>)['reason'],
          'configuration_refused',
        );
        expect(
          physicalJourneyEvidenceLeaks(
            evidence: evidence,
            secrets: <String, String>{
              'the backend origin': 'synthetic-project-ref.example.invalid',
              'the publishable key':
                  _complete[kPhysicalJourneyBackendKeyVariable]!,
              'the synthetic account address': physicalJourneyEmail(
                runId: 'run-000123',
                role: 'owner',
              ),
            },
            alsoEmitted: <String>[renderPhysicalJourneyEvidenceBlock(evidence)],
          ),
          isEmpty,
        );
      },
    );
  });

  group('the executed physical evidence result', () {
    testWithEvidence(
      _evidence('EXECUTED-CONFIRMED'),
      'is Confirmed only when every required leg passed, and still refuses a '
      'production-ready claim from one platform',
      () {
        final Map<String, Object?> evidence = _executed(_allPassing());
        expect(evidence['evidenceStatus'], 'Confirmed');
        expect(evidence['executed'], isTrue);
        expect(evidence['legsPassed'], PhysicalJourneyLeg.values.length);
        expect(evidence['legsBlocked'], 0);
        expect(evidence['legsFailed'], 0);
        expect(evidence.containsKey('reason'), isFalse);
        // One platform is not the gate. This is the claim most likely to be
        // over-read from a green run, so the artifact refuses it structurally.
        expect(evidence['productionReadyClaimPermitted'], isFalse);
        expect(
          evidence['productionReadyClaimRequires'],
          kPhysicalReadinessPrerequisites,
        );
      },
    );

    testWithEvidence(
      _evidence('EXECUTED-MISSING-LEG'),
      'reports an unreported leg as blocked rather than omitting it, so a '
      'journey that stopped early cannot read as a pass',
      () {
        final List<PhysicalJourneyLegResult> partial = _allPassing()
            .where(
              (PhysicalJourneyLegResult result) =>
                  result.leg != PhysicalJourneyLeg.reconnect &&
                  result.leg != PhysicalJourneyLeg.restart,
            )
            .toList(growable: false);
        final Map<String, Object?> evidence = _executed(partial);
        expect(evidence['evidenceStatus'], 'Blocked');
        expect(evidence['reason'], 'leg_not_executed');
        expect(evidence['legsBlocked'], 2);
        final List<Object?> legs = evidence['legs']! as List<Object?>;
        expect(legs, hasLength(PhysicalJourneyLeg.values.length));
        final Map<String, String> statusByLeg = <String, String>{
          for (final Object? entry in legs)
            (entry! as Map<String, Object?>)['leg']! as String:
                (entry as Map<String, Object?>)['status']! as String,
        };
        expect(statusByLeg[PhysicalJourneyLeg.reconnect.wire], 'blocked');
        expect(statusByLeg[PhysicalJourneyLeg.restart.wire], 'blocked');
      },
    );

    testWithEvidence(
      _evidence('EXECUTED-FAILED-LEG'),
      'a failed leg outranks a blocked one, so the reason names the strongest '
      'finding',
      () {
        final List<PhysicalJourneyLegResult> mixed = <PhysicalJourneyLegResult>[
          for (final PhysicalJourneyLeg leg in PhysicalJourneyLeg.values)
            if (leg == PhysicalJourneyLeg.sameFieldRace)
              PhysicalJourneyLegResult.failed(
                leg,
                elapsedMillis: 90,
                detail: 'synthetic non-convergent outcome',
              )
            else if (leg == PhysicalJourneyLeg.reconnect)
              PhysicalJourneyLegResult.blocked(
                leg,
                detail: 'no offline window was granted by the runner',
              )
            else
              _pass(leg),
        ];
        final Map<String, Object?> evidence = _executed(mixed);
        expect(evidence['evidenceStatus'], 'Blocked');
        expect(evidence['reason'], 'leg_failed');
        expect(evidence['legsFailed'], 1);
        expect(evidence['legsBlocked'], 1);
      },
    );

    testWithEvidence(
      _evidence('EXECUTED-CLAIMS'),
      'every leg carries a publishable claim and a distinct wire name, so the '
      'report can cite legs rather than restate them',
      () {
        final Set<String> wires = <String>{
          for (final PhysicalJourneyLeg leg in PhysicalJourneyLeg.values)
            leg.wire,
        };
        expect(wires, hasLength(PhysicalJourneyLeg.values.length));
        for (final PhysicalJourneyLeg leg in PhysicalJourneyLeg.values) {
          expect(leg.claim, isNotEmpty);
          expect(leg.wire, matches(RegExp(r'^[a-z0-9_]+$')));
        }
        // The clauses this task exists for must each have a leg.
        expect(wires, contains('no_profile_or_merge_decision'));
        expect(wires, contains('no_routine_manual_sync'));
        expect(wires, contains('plain_language_status'));
        expect(wires, contains('different_account_zero_mutation'));
        expect(wires, contains('unreadable_guard_zero_mutation'));
        expect(wires, contains('losing_value_recovery'));
      },
    );

    testWithEvidence(
      _evidence('EXECUTED-REDACTION'),
      'an executed artifact emits platform, build, backend label, seeds, and '
      'timings but no address, key, origin, or external path',
      () {
        final Map<String, Object?> evidence = _executed(_allPassing());
        expect(
          physicalJourneyEvidenceLeaks(
            evidence: evidence,
            secrets: <String, String>{
              'the backend origin': 'synthetic-project-ref.example.invalid',
              'the publishable key':
                  _complete[kPhysicalJourneyBackendKeyVariable]!,
              'the synthetic account address': physicalJourneyEmail(
                runId: 'run-000123',
                role: 'owner',
              ),
              'the synthetic record title': physicalJourneyTitle(
                runId: 'run-000123',
                slot: 'create',
              ),
              'the synthetic password': kSyntheticGatePassword,
            },
            alsoEmitted: <String>[renderPhysicalJourneyEvidenceBlock(evidence)],
          ),
          isEmpty,
        );
        // What it MUST carry, so the report has platform, build and timings.
        expect(evidence['platform'], 'android');
        expect(evidence['appBuildMode'], 'debug');
        expect(evidence['backend'], contains('origin redacted'));
        expect(evidence['runId'], 'run-000123');
        expect(evidence['totalElapsedMillis'], 1234);
      },
    );
  });
}
