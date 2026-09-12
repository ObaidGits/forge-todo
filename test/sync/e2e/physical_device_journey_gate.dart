/// The selector, declared configuration, leg vocabulary, and evidence result of
/// the physical Android-plus-Linux same-account journey (task 3.19; bugfix
/// clauses 1.10, 1.14, 1.16, 2.4, 2.7, 2.10, 2.14, 2.16, 3.7, 3.9).
///
/// ## Why the rules live here and not in the journey
///
/// The journey itself (`integration_test/journeys/`
/// `sync_physical_same_account_journey_test.dart`) can only run on a device with
/// a real backend, which means every rule written inside it would be unverified
/// on this host. Everything that can be decided without a device — is the gate
/// selected, is the declared configuration usable, is the synthetic account
/// domain reserved, is an unexecuted run recorded as **Blocked** rather than as
/// silence, does the emitted evidence carry a secret — lives here and is covered
/// by `physical_device_journey_gate_test.dart` in the ordinary hermetic suite.
///
/// ## How it differs from the hosted gate
///
/// `hosted_supabase_gate.dart` reads protected *process* environment, because it
/// runs in the host test process. This gate runs **inside the application on a
/// device**, where `Platform.environment` is the device's, not the operator's, so
/// its configuration arrives as `--dart-define` values the journey reads with
/// `String.fromEnvironment` and passes in as a map. That is the only structural
/// difference; the redaction policy, the reserved `.invalid` synthetic domain,
/// the service-role refusal, and the machine-readable **Blocked** artifact are
/// the same rules, deliberately shaped so task 3.20's report consumes hosted and
/// physical results the same way.
///
/// Executing the journey is task **5.2**. This module, the journey, and the
/// hermetic rule tests are mandatory in-repo and do not block task 4.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'supabase_gate_shared.dart';

/// Set to `1`/`true` to select the physical same-account journey.
const String kPhysicalJourneySelectorVariable = 'FORGE_PHYSICAL_SYNC_JOURNEY';

/// Which side of the two-device pair this invocation plays.
const String kPhysicalJourneyRoleVariable = 'FORGE_PHYSICAL_JOURNEY_ROLE';

/// The shared run id. Both invocations MUST carry the same value: it is what
/// makes the two devices agree on one synthetic account and one set of
/// synthetic titles without either device knowing the other's address.
const String kPhysicalJourneyRunVariable = 'FORGE_PHYSICAL_JOURNEY_RUN';

/// The operator's attestation that the backend is a disposable test project.
const String kPhysicalJourneyIsolatedVariable =
    'FORGE_PHYSICAL_JOURNEY_ISOLATED';

/// The app's own backend origin define. A secret URL: never emitted.
const String kPhysicalJourneyBackendUrlVariable = 'FORGE_SUPABASE_URL';

/// The app's own publishable (anon) key define. Never a service-role secret.
const String kPhysicalJourneyBackendKeyVariable = 'FORGE_SUPABASE_ANON_KEY';

/// Optional. `1` attests that the invoking runner will drop and restore
/// connectivity while the journey holds its offline window open.
const String kPhysicalJourneyOfflineWindowVariable =
    'FORGE_PHYSICAL_JOURNEY_OFFLINE_WINDOW';

/// Every define a selected physical run requires.
const List<String> kPhysicalJourneyRequiredVariables = <String>[
  kPhysicalJourneyRoleVariable,
  kPhysicalJourneyRunVariable,
  kPhysicalJourneyIsolatedVariable,
  kPhysicalJourneyBackendUrlVariable,
  kPhysicalJourneyBackendKeyVariable,
];

/// The reserved synthetic e-mail domain every journey account uses.
const String kPhysicalSyntheticEmailDomain = 'forge-physical-gate.invalid';

/// Where the physical evidence result is written when the filesystem is the
/// operator's. `build/` is gitignored, so an unexecuted run can never leave
/// something that reads as a physical pass.
const String kPhysicalJourneyEvidencePath =
    'build/sync-evidence/physical-android-linux-same-account.v1.json';

/// The log marker the emitted evidence block is wrapped in.
///
/// Shaped to match the `FORGE .*PROBE` extraction both existing journey runners
/// already perform, so the evidence survives an ordinary batch run on a device
/// whose filesystem the operator cannot read.
const String kPhysicalJourneyEvidenceMarker =
    'FORGE PHYSICAL SYNC JOURNEY PROBE';

/// The line the journey prints when it wants connectivity dropped, and the line
/// it prints when it no longer does. A cooperating runner tails for these.
const String kPhysicalJourneyOfflineOpenMarker =
    'FORGE PHYSICAL SYNC JOURNEY: offline-window-open';
const String kPhysicalJourneyOfflineCloseMarker =
    'FORGE PHYSICAL SYNC JOURNEY: offline-window-close';

/// Which side of the pair an invocation plays.
///
/// The roles are asymmetric only in who moves first at each rendezvous; both
/// run every leg, so each platform produces complete evidence for itself.
enum PhysicalJourneyRole {
  primary('primary'),
  peer('peer');

  const PhysicalJourneyRole(this.wire);

  final String wire;

  /// The other side's role, used to address the peer's rendezvous records.
  PhysicalJourneyRole get other => this == PhysicalJourneyRole.primary
      ? PhysicalJourneyRole.peer
      : PhysicalJourneyRole.primary;
}

/// Why a selected physical journey cannot run. Each case is a failure, not a
/// skip: a selected journey that cannot run must never read as "nothing wrong".
enum PhysicalJourneyBlocker {
  missingRole,
  unknownRole,
  missingRunId,
  malformedRunId,
  missingIsolationAttestation,
  missingBackendUrl,
  malformedBackendUrl,
  insecureBackendUrl,
  loopbackBackendUrl,
  missingBackendKey,
  serviceRoleBackendKey,
  syncNotWiredInBuild,
  unsupportedPlatform,
}

/// Why a physical evidence result is **Blocked** rather than executed.
enum PhysicalJourneyBlockedReason {
  /// The selector was not chosen on this host, so no physical result exists.
  selectorAbsent('selector_absent'),

  /// The selector was chosen but the declared configuration was refused. The
  /// run also fails.
  configurationRefused('configuration_refused'),

  /// Configuration resolved, but this build has no sync wired at all, so no
  /// exchange could happen. The run also fails.
  syncNotWired('sync_not_wired'),

  /// The journey ran, but at least one leg could not be executed on this host,
  /// so the physical gate is not satisfied.
  legNotExecuted('leg_not_executed'),

  /// The journey ran and a leg failed. Not a pass, and not a silent gap.
  legFailed('leg_failed');

  const PhysicalJourneyBlockedReason(this.wire);

  final String wire;
}

/// Every leg the physical gate requires, in the order the journey runs them.
///
/// The enum is the contract: a journey that stops early still emits one result
/// per leg, so a missing leg is visible as `blocked` rather than absent.
enum PhysicalJourneyLeg {
  link('link_same_account', 'signs in to the shared synthetic account'),
  noProfileOrMergeDecision(
    'no_profile_or_merge_decision',
    'a normal same-account flow offers no remote-profile or generic merge '
        'choice',
  ),
  plainLanguageStatus(
    'plain_language_status',
    'status shows only the five plain-language linked states and no backend or '
        'profile jargon',
  ),
  create('create_converges', 'a created task converges to the other device'),
  edit('edit_converges', 'an edited field converges to the other device'),
  delete('delete_converges', 'a delete converges as a recoverable tombstone'),
  restore('valid_restore_converges', 'an explicit valid restore converges'),
  automaticForegroundConvergence(
    'automatic_foreground_convergence',
    'the peer\u2019s change becomes visible while foregrounded with no '
        '"Sync now"',
  ),
  noRoutineManualSync(
    'no_routine_manual_sync',
    'no leg above tapped the secondary manual retry',
  ),
  sameFieldRace(
    'same_field_race',
    'two devices write the same scalar field and converge on one value',
  ),
  losingValueRecovery(
    'losing_value_recovery',
    'the losing value of that race is retained in a durable conflict artifact',
  ),
  reconnect(
    'reconnect_converges',
    'work queued while offline converges automatically once connectivity '
        'returns',
  ),
  restart(
    'restart_converges',
    'local data survives a restart and convergence resumes automatically',
  ),
  differentAccountZeroMutation(
    'different_account_zero_mutation',
    'a different account performs zero push/pull mutation and keeps local data',
  ),
  unreadableGuardZeroMutation(
    'unreadable_guard_zero_mutation',
    'an unreadable account guard fails closed with zero push/pull mutation',
  ),
  accessibility(
    'accessibility',
    'semantics, keyboard reach, 200% text, high contrast, and reduced motion '
        'hold for every linked status and recovery action',
  );

  const PhysicalJourneyLeg(this.wire, this.claim);

  final String wire;

  /// What a passing leg asserts, in publishable plain language.
  final String claim;
}

/// How one leg ended.
enum PhysicalJourneyLegStatus {
  passed('passed'),
  blocked('blocked'),
  failed('failed');

  const PhysicalJourneyLegStatus(this.wire);

  final String wire;
}

/// One leg's outcome, with the timing and the redacted detail behind it.
final class PhysicalJourneyLegResult {
  const PhysicalJourneyLegResult({
    required this.leg,
    required this.status,
    required this.elapsedMillis,
    required this.detail,
    this.blockedReason,
  }) : assert(elapsedMillis >= 0);

  /// A leg that was reached and satisfied.
  factory PhysicalJourneyLegResult.passed(
    PhysicalJourneyLeg leg, {
    required int elapsedMillis,
    required String detail,
  }) => PhysicalJourneyLegResult(
    leg: leg,
    status: PhysicalJourneyLegStatus.passed,
    elapsedMillis: elapsedMillis,
    detail: detail,
  );

  /// A leg this host could not execute. Never a pass and never absent.
  factory PhysicalJourneyLegResult.blocked(
    PhysicalJourneyLeg leg, {
    required String detail,
    int elapsedMillis = 0,
  }) => PhysicalJourneyLegResult(
    leg: leg,
    status: PhysicalJourneyLegStatus.blocked,
    elapsedMillis: elapsedMillis,
    detail: detail,
    blockedReason: PhysicalJourneyBlockedReason.legNotExecuted,
  );

  /// A leg that ran and did not hold.
  factory PhysicalJourneyLegResult.failed(
    PhysicalJourneyLeg leg, {
    required int elapsedMillis,
    required String detail,
  }) => PhysicalJourneyLegResult(
    leg: leg,
    status: PhysicalJourneyLegStatus.failed,
    elapsedMillis: elapsedMillis,
    detail: detail,
    blockedReason: PhysicalJourneyBlockedReason.legFailed,
  );

  final PhysicalJourneyLeg leg;
  final PhysicalJourneyLegStatus status;
  final int elapsedMillis;

  /// Publishable detail: counts, states, and timings only.
  final String detail;

  final PhysicalJourneyBlockedReason? blockedReason;

  Map<String, Object?> toJson() => <String, Object?>{
    'leg': leg.wire,
    'claim': leg.claim,
    'status': status.wire,
    'elapsedMillis': elapsedMillis,
    'detail': detail,
    if (blockedReason != null) 'reason': blockedReason!.wire,
  };
}

/// A resolution failure with the exact operator action that fixes it.
///
/// Every message names defines, never values: a message is emitted into the
/// **Blocked** evidence artifact, so it has to be safe to publish.
final class PhysicalJourneyGateFailure implements Exception {
  const PhysicalJourneyGateFailure(this.blocker, this.message);

  final PhysicalJourneyBlocker blocker;
  final String message;

  @override
  String toString() => 'PhysicalJourneyGateFailure(${blocker.name}): $message';
}

/// The resolved journey configuration. Holds secrets; never prints them.
final class PhysicalJourneyConfig {
  const PhysicalJourneyConfig({
    required this.role,
    required this.runId,
    required this.backendOrigin,
    required this.anonKey,
    required this.offlineWindowGranted,
  });

  final PhysicalJourneyRole role;

  /// The shared, operator-supplied run id. Synthetic and safe to publish; it
  /// names nothing outside this run.
  final String runId;

  /// The backend API origin. Secret for redaction purposes.
  final Uri backendOrigin;

  final String anonKey;

  /// Whether the invoking runner promised to drop connectivity during the
  /// journey's offline window. Without it, the reconnect leg is **blocked**
  /// rather than skipped or faked.
  final bool offlineWindowGranted;

  /// This device's synthetic account address for the run.
  String get accountEmail => physicalJourneyEmail(runId: runId, role: 'owner');

  /// The second synthetic account used only by the account-safety leg.
  String get otherAccountEmail =>
      physicalJourneyEmail(runId: runId, role: 'other');

  /// The only backend description that may be emitted.
  String get redactedBackendLabel =>
      'isolated hosted Supabase project (origin redacted)';
}

/// Reads the selector out of [declared] `--dart-define` values.
bool physicalJourneySelected(Map<String, String> declared) =>
    gateSelectorEnabled(declared[kPhysicalJourneySelectorVariable]);

/// Resolves the journey configuration, or throws [PhysicalJourneyGateFailure].
///
/// Pure over [declared] so every rule is unit-testable with no device and no
/// backend.
PhysicalJourneyConfig resolvePhysicalJourneyConfig(
  Map<String, String> declared,
) {
  final String rawRole = (declared[kPhysicalJourneyRoleVariable] ?? '')
      .trim()
      .toLowerCase();
  if (rawRole.isEmpty) {
    throw const PhysicalJourneyGateFailure(
      PhysicalJourneyBlocker.missingRole,
      'The physical journey is selected ($kPhysicalJourneySelectorVariable) '
      'but $kPhysicalJourneyRoleVariable is not set. Pass '
      '"primary" on one device and "peer" on the other; both invocations run '
      'every leg and each emits its own evidence.',
    );
  }
  final Iterable<PhysicalJourneyRole> matches = PhysicalJourneyRole.values
      .where((PhysicalJourneyRole candidate) => candidate.wire == rawRole);
  if (matches.isEmpty) {
    throw PhysicalJourneyGateFailure(
      PhysicalJourneyBlocker.unknownRole,
      '$kPhysicalJourneyRoleVariable must be one of '
      '${PhysicalJourneyRole.values.map((PhysicalJourneyRole r) => r.wire).join(', ')}.',
    );
  }
  final PhysicalJourneyRole role = matches.first;
  final String runId = (declared[kPhysicalJourneyRunVariable] ?? '').trim();
  if (runId.isEmpty) {
    throw const PhysicalJourneyGateFailure(
      PhysicalJourneyBlocker.missingRunId,
      'The physical journey is selected but $kPhysicalJourneyRunVariable is '
      'not set. Both devices must be given the SAME run id: it is the only '
      'thing that makes them agree on one synthetic account and one set of '
      'synthetic titles.',
    );
  }
  if (!_isUsableRunId(runId)) {
    throw const PhysicalJourneyGateFailure(
      PhysicalJourneyBlocker.malformedRunId,
      '$kPhysicalJourneyRunVariable must be 6 to 40 characters of lowercase '
      'letters, digits, or hyphens. It becomes part of a synthetic e-mail '
      'local part, so anything else could not be reproduced on the second '
      'device.',
    );
  }
  if (!gateSelectorEnabled(declared[kPhysicalJourneyIsolatedVariable])) {
    throw const PhysicalJourneyGateFailure(
      PhysicalJourneyBlocker.missingIsolationAttestation,
      'Set $kPhysicalJourneyIsolatedVariable=1 to attest that the configured '
      'backend is a disposable test project holding no real user data. The '
      'journey creates synthetic accounts and synthetic records, so it must '
      'never run against a project that serves anybody.',
    );
  }
  final String rawUrl = (declared[kPhysicalJourneyBackendUrlVariable] ?? '')
      .trim();
  if (rawUrl.isEmpty) {
    throw const PhysicalJourneyGateFailure(
      PhysicalJourneyBlocker.missingBackendUrl,
      'The physical journey is selected but $kPhysicalJourneyBackendUrlVariable '
      'is not set, so the app under test has no backend and no exchange could '
      'occur. Pass it as a --dart-define; it is the same define the app uses '
      'in an ordinary optional-sync build.',
    );
  }
  final Uri? parsed = Uri.tryParse(rawUrl);
  if (parsed == null || !parsed.hasScheme || parsed.host.isEmpty) {
    throw const PhysicalJourneyGateFailure(
      PhysicalJourneyBlocker.malformedBackendUrl,
      '$kPhysicalJourneyBackendUrlVariable must be an absolute https URL.',
    );
  }
  if (parsed.scheme != 'https') {
    throw const PhysicalJourneyGateFailure(
      PhysicalJourneyBlocker.insecureBackendUrl,
      '$kPhysicalJourneyBackendUrlVariable must use https. A physical exchange '
      'carries account tokens and entity payloads over a real network, so TLS '
      'is not optional (R-SYNC-002, NFR-SEC-002).',
    );
  }
  if (_isLoopbackHost(parsed.host)) {
    throw const PhysicalJourneyGateFailure(
      PhysicalJourneyBlocker.loopbackBackendUrl,
      '$kPhysicalJourneyBackendUrlVariable points at a loopback host. A phone '
      'cannot reach the operator\u2019s loopback, and a loopback result on the '
      'desktop is local-backend evidence '
      '(docs/support/local-supabase-sync-gate.md), never physical two-device '
      'evidence.',
    );
  }
  final String anonKey = (declared[kPhysicalJourneyBackendKeyVariable] ?? '')
      .trim();
  if (anonKey.isEmpty) {
    throw const PhysicalJourneyGateFailure(
      PhysicalJourneyBlocker.missingBackendKey,
      'The physical journey is selected but $kPhysicalJourneyBackendKeyVariable '
      'is not set. Supply the publishable/anon key through protected runtime '
      'configuration; never commit it and never use a service_role key.',
    );
  }
  if (isServiceRoleKey(anonKey)) {
    throw const PhysicalJourneyGateFailure(
      PhysicalJourneyBlocker.serviceRoleBackendKey,
      '$kPhysicalJourneyBackendKeyVariable carries service-role authority. It '
      'would be installed on a physical device inside an APK, which is the '
      'least defensible place a privileged key can sit (NFR-SEC-002): use the '
      'publishable/anon key.',
    );
  }
  return PhysicalJourneyConfig(
    role: role,
    runId: runId,
    backendOrigin: parsed,
    anonKey: anonKey,
    offlineWindowGranted: gateSelectorEnabled(
      declared[kPhysicalJourneyOfflineWindowVariable],
    ),
  );
}

bool _isUsableRunId(String runId) =>
    RegExp(r'^[a-z0-9-]{6,40}$').hasMatch(runId);

bool _isLoopbackHost(String host) {
  final String value = host.toLowerCase();
  return value == 'localhost' ||
      value == '::1' ||
      value == '0.0.0.0' ||
      value.startsWith('127.');
}

/// The deterministic synthetic address for [role] in [runId].
///
/// Deterministic on purpose, unlike [syntheticGateEmail]: the two devices never
/// talk to each other directly, so the only way both can sign in to the *same*
/// account is to derive its address from the shared run id. The domain is
/// reserved by RFC 2606, so it can never resolve or receive mail, and cleanup
/// keys off it.
String physicalJourneyEmail({required String runId, required String role}) {
  if (!_isUsableRunId(runId)) {
    throw ArgumentError.value(
      runId,
      'runId',
      'A journey run id must be 6-40 characters of [a-z0-9-].',
    );
  }
  if (!kPhysicalSyntheticEmailDomain.endsWith('.invalid')) {
    throw StateError('The synthetic journey domain must be reserved.');
  }
  return 'journey-$role-$runId@$kPhysicalSyntheticEmailDomain';
}

/// The synthetic title for one journey record, stable across both devices.
String physicalJourneyTitle({required String runId, required String slot}) =>
    'forge journey $slot $runId';

/// The machine-readable **Blocked** physical evidence result.
///
/// Task 3.20's report consumes this instead of inferring anything from a silent
/// skip, and it names defines and reason codes only, so it is always safe to
/// publish. `executionSpecTask` is `5.2`, which is the task that may turn this
/// into an executed result.
Map<String, Object?> physicalJourneyBlockedEvidence({
  required PhysicalJourneyBlockedReason reason,
  String? platform,
  String? detail,
}) => <String, Object?>{
  'schema': 'forge.sync.physical-android-linux-same-account.v1',
  'ownerSpecTask': '3.19',
  'executionSpecTask': '5.2',
  'evidenceStatus': 'Blocked',
  'executed': false,
  'gate': 'physical Android-plus-Linux same-account journey',
  'reportSection': 'Physical Android and Linux Verification',
  'platform': platform ?? 'not executed',
  'reason': reason.wire,
  'detail': detail ?? _defaultBlockedDetail(reason),
  'selector': kPhysicalJourneySelectorVariable,
  'requiredConfiguration': kPhysicalJourneyRequiredVariables,
  'requiredLegs': <String>[
    for (final PhysicalJourneyLeg leg in PhysicalJourneyLeg.values) leg.wire,
  ],
  'legs': const <Map<String, Object?>>[],
  'legsPassed': 0,
  'productionReadyClaimPermitted': false,
  'productionReadyClaimRequires': kPhysicalReadinessPrerequisites,
};

/// What a production-ready claim needs beyond any single artifact.
///
/// Named explicitly because one platform's pass is the exact thing most likely
/// to be over-read: a phone that converges proves nothing about the desktop, and
/// neither proves the hosted gate ran.
const List<String> kPhysicalReadinessPrerequisites = <String>[
  'an executed physical journey pass on Android (task 5.2)',
  'an executed physical journey pass on Linux (task 5.2)',
  'an executed isolated hosted backend gate pass (task 5.1)',
];

String _defaultBlockedDetail(PhysicalJourneyBlockedReason reason) =>
    switch (reason) {
      PhysicalJourneyBlockedReason.selectorAbsent =>
        'the physical journey selector is absent on this host, so no physical '
            'device result exists and none may be inferred; executing the '
            'journey is task 5.2',
      PhysicalJourneyBlockedReason.configurationRefused =>
        'the journey was selected but its declared configuration was '
            'incomplete or refused, and the selected run failed',
      PhysicalJourneyBlockedReason.syncNotWired =>
        'the build under test has no sync wired, so no exchange could occur '
            'and no convergence claim is possible',
      PhysicalJourneyBlockedReason.legNotExecuted =>
        'at least one required leg could not be executed on this host, so the '
            'physical gate is not satisfied',
      PhysicalJourneyBlockedReason.legFailed =>
        'at least one required leg ran and did not hold',
    };

/// The evidence result for a journey that actually ran on a device.
///
/// `evidenceStatus` is derived, never passed in: it is `Confirmed` only when
/// every leg in [PhysicalJourneyLeg] passed, and `Blocked` otherwise, with the
/// reason taken from the worst leg. `productionReadyClaimPermitted` is always
/// false here — a single platform artifact cannot carry that claim, and
/// [kPhysicalReadinessPrerequisites] says what would.
Map<String, Object?> physicalJourneyEvidence({
  required String platform,
  required String osVersion,
  required String appBuildMode,
  required String backendLabel,
  required PhysicalJourneyRole role,
  required String runId,
  required List<PhysicalJourneyLegResult> legs,
  required int totalElapsedMillis,
}) {
  final Set<PhysicalJourneyLeg> reported = <PhysicalJourneyLeg>{
    for (final PhysicalJourneyLegResult result in legs) result.leg,
  };
  final List<PhysicalJourneyLegResult> complete = <PhysicalJourneyLegResult>[
    ...legs,
    for (final PhysicalJourneyLeg leg in PhysicalJourneyLeg.values)
      if (!reported.contains(leg))
        PhysicalJourneyLegResult.blocked(
          leg,
          detail:
              'the journey ended before this leg ran, so it has no result and '
              'none may be assumed',
        ),
  ];
  final int failed = complete
      .where(
        (PhysicalJourneyLegResult r) =>
            r.status == PhysicalJourneyLegStatus.failed,
      )
      .length;
  final int blocked = complete
      .where(
        (PhysicalJourneyLegResult r) =>
            r.status == PhysicalJourneyLegStatus.blocked,
      )
      .length;
  final int passed = complete.length - failed - blocked;
  final PhysicalJourneyBlockedReason? reason = failed > 0
      ? PhysicalJourneyBlockedReason.legFailed
      : blocked > 0
      ? PhysicalJourneyBlockedReason.legNotExecuted
      : null;
  return <String, Object?>{
    'schema': 'forge.sync.physical-android-linux-same-account.v1',
    'ownerSpecTask': '3.19',
    'executionSpecTask': '5.2',
    'evidenceStatus': reason == null ? 'Confirmed' : 'Blocked',
    'executed': true,
    'gate': 'physical Android-plus-Linux same-account journey',
    'reportSection': 'Physical Android and Linux Verification',
    'platform': platform,
    'osVersion': osVersion,
    'appBuildMode': appBuildMode,
    'backend': backendLabel,
    'role': role.wire,
    'runId': runId,
    'totalElapsedMillis': totalElapsedMillis,
    'requiredLegs': <String>[
      for (final PhysicalJourneyLeg leg in PhysicalJourneyLeg.values) leg.wire,
    ],
    'legs': <Map<String, Object?>>[
      for (final PhysicalJourneyLegResult result in complete) result.toJson(),
    ],
    'legsPassed': passed,
    'legsBlocked': blocked,
    'legsFailed': failed,
    if (reason != null) 'reason': reason.wire,
    if (reason != null) 'detail': _defaultBlockedDetail(reason),
    'productionReadyClaimPermitted': false,
    'productionReadyClaimRequires': kPhysicalReadinessPrerequisites,
  };
}

/// The canonical serialization of an evidence result.
String encodePhysicalJourneyEvidence(Map<String, Object?> evidence) =>
    '${const JsonEncoder.withIndent('  ').convert(evidence)}\n';

/// The evidence result wrapped in the log markers a runner extracts.
///
/// The log is the only channel that works on a phone, whose `build/` directory
/// the operator cannot read, so the block is the primary emission and the file
/// below is the convenience.
String renderPhysicalJourneyEvidenceBlock(Map<String, Object?> evidence) =>
    '\n===== $kPhysicalJourneyEvidenceMarker =====\n'
    '${encodePhysicalJourneyEvidence(evidence)}'
    '===== END $kPhysicalJourneyEvidenceMarker =====\n';

/// Writes [evidence] and returns the file, or null when this host has no
/// writable path for it (a sandboxed device).
///
/// Returning null rather than throwing is deliberate: on a phone the log block
/// is the real artifact, and failing the journey because a convenience copy
/// could not be written would discard a genuine device result.
Future<File?> writePhysicalJourneyEvidence(
  Map<String, Object?> evidence, {
  String path = kPhysicalJourneyEvidencePath,
}) async {
  try {
    final File artifact = File(path);
    await artifact.parent.create(recursive: true);
    await artifact.writeAsString(encodePhysicalJourneyEvidence(evidence));
    return artifact;
  } on FileSystemException {
    return null;
  }
}

/// Every leak found in [evidence] plus [alsoEmitted], given the exact secrets
/// and synthetic content this run held.
///
/// Reuses [SensitiveValueScanner] rather than a shape-matching regex, for the
/// reason documented there: a scan for "things that look like a token" passes
/// while leaking the token this run actually used.
List<String> physicalJourneyEvidenceLeaks({
  required Map<String, Object?> evidence,
  required Map<String, String> secrets,
  List<String> alsoEmitted = const <String>[],
}) {
  final SensitiveValueScanner scanner = SensitiveValueScanner();
  secrets.forEach(scanner.forbid);
  scanner.observe(encodePhysicalJourneyEvidence(evidence));
  for (final String emitted in alsoEmitted) {
    scanner.observe(emitted);
  }
  return scanner.findLeaks();
}

/// Marks the journey skipped because the selector was not chosen, naming the
/// selector so the reason is never mistaken for a physical result.
void skipUnselectedPhysicalJourney() {
  markTestSkipped(
    'the physical Android-plus-Linux same-account journey is not selected; '
    'pass --dart-define=$kPhysicalJourneySelectorVariable=1 with '
    '${kPhysicalJourneyRequiredVariables.join(', ')} to run it (see '
    'docs/support/physical-sync-journey-gate.md). The physical evidence result '
    'is recorded as Blocked.',
  );
}
