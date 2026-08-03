/// Wave 13 completion property suite — per-platform capability honesty.
///
/// Exercises [SchedulingCapabilityMatrix] (R-NOTIFY-002/003) against the real
/// domain code (no mocks). The reminder scheduler derives what it will attempt
/// and the diagnostics it surfaces from the Wave 0 matrix, so it must report
/// the platform's true capability and never over-claim:
///
/// * A `blocked` scheduling dimension yields an *unavailable* scheduler; any
///   other state (or a missing dimension) is available.
/// * `actionsSupported`/`exactAlarms` are true only when the backing
///   observation is `supported` — the derived capability never claims more than
///   the evidence.
/// * A diagnostic is surfaced exactly when its dimension is present and not
///   `supported`; an unknown platform is reported unavailable with a scheduler
///   diagnostic rather than silently assumed capable.
/// * The live permission state is passed through untouched.
///
/// **Validates: Requirements NFR-REL-003, R-GEN-005**
library;

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/notifications/domain/reminder_diagnostics.dart';
import 'package:forge/features/notifications/domain/scheduler_capability.dart';
import 'package:forge/features/notifications/infrastructure/capability_matrix.dart';

import '../../../helpers/evidence.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-COMPLETION-CAPABILITY-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('14.16'),
  requirements: <RequirementId>[
    RequirementId('NFR-REL-003'),
    RequirementId('R-GEN-005'),
  ],
);

const List<String> _states = <String>[
  'supported',
  'degraded',
  'blocked',
  'unverified',
];

const List<String> _dimensions = <String>[
  'notificationScheduling',
  'notificationActions',
  'androidExactAlarm',
];

/// Builds a random matrix JSON for a single platform, omitting some dimensions
/// at random so the "missing dimension" branches are exercised.
Map<String, Object?> _randomMatrixJson(Random rng, String platform) {
  final List<Object?> caps = <Object?>[];
  for (final String dim in _dimensions) {
    if (rng.nextBool()) {
      caps.add(<String, Object?>{
        'id': dim,
        'state': _states[rng.nextInt(_states.length)],
        'evidenceId': 'EV-${dim.toUpperCase()}',
        'detail': 'detail for $dim',
      });
    }
  }
  return <String, Object?>{
    'targets': <Object?>[
      <String, Object?>{
        'target': <String, Object?>{'platform': platform},
        'capabilities': caps,
      },
    ],
  };
}

String? _stateOf(Map<String, Object?> json, String dim) {
  final List<Object?> targets = json['targets']! as List<Object?>;
  final Map<String, Object?> target = targets.first! as Map<String, Object?>;
  final List<Object?> caps = target['capabilities']! as List<Object?>;
  for (final Object? c in caps) {
    final Map<String, Object?> cap = c! as Map<String, Object?>;
    if (cap['id'] == dim) {
      return cap['state'] as String?;
    }
  }
  return null;
}

void main() {
  group('SchedulingCapabilityMatrix honesty properties', () {
    testWithEvidence(
      _evidence('DERIVED-NEVER-OVERCLAIMS'),
      'derived capability reflects the matrix exactly and never claims more '
      'than the evidence across random matrices',
      () {
        const List<PermissionStatus> permissions = PermissionStatus.values;
        for (int seed = 0; seed < 600; seed += 1) {
          final Random rng = Random(seed);
          const String platform = 'android';
          final Map<String, Object?> json = _randomMatrixJson(rng, platform);
          final SchedulingCapabilityMatrix matrix =
              SchedulingCapabilityMatrix.fromJson(json);
          final PermissionStatus permission =
              permissions[rng.nextInt(permissions.length)];

          final SchedulerCapability cap = matrix.capabilityFor(
            platform,
            permission: permission,
          );

          final String? scheduling = _stateOf(json, 'notificationScheduling');
          final String? actions = _stateOf(json, 'notificationActions');
          final String? exact = _stateOf(json, 'androidExactAlarm');

          // Availability: blocked ⇒ unavailable; otherwise available.
          expect(
            cap.available,
            scheduling != 'blocked',
            reason: 'seed=$seed availability misreports scheduling state',
          );

          // Actions supported only when the observation is `supported`.
          expect(
            cap.actionsSupported,
            actions == 'supported',
            reason: 'seed=$seed over/under-claimed actions',
          );

          // Exact alarms: absent dimension is treated as available, else only
          // when `supported`.
          expect(
            cap.exactAlarms,
            exact == null ? true : exact == 'supported',
            reason: 'seed=$seed over/under-claimed exact alarms',
          );

          // Permission passes through untouched.
          expect(cap.permission, permission, reason: 'seed=$seed permission');
        }
      },
    );

    testWithEvidence(
      _evidence('DIAGNOSTICS-MATCH-EVIDENCE'),
      'a degradation diagnostic is surfaced exactly when its dimension is '
      'present and not supported',
      () {
        for (int seed = 0; seed < 600; seed += 1) {
          final Random rng = Random(seed);
          const String platform = 'linux';
          final Map<String, Object?> json = _randomMatrixJson(rng, platform);
          final SchedulingCapabilityMatrix matrix =
              SchedulingCapabilityMatrix.fromJson(json);

          final List<ReminderDiagnostic> diags = matrix.platformDiagnostics(
            platform,
          );
          final Set<ReminderDiagnosticCode> codes = diags
              .map((ReminderDiagnostic d) => d.code)
              .toSet();

          final String? actions = _stateOf(json, 'notificationActions');
          final String? exact = _stateOf(json, 'androidExactAlarm');

          expect(
            codes.contains(ReminderDiagnosticCode.unsupportedActions),
            actions != null && actions != 'supported',
            reason: 'seed=$seed actions diagnostic mismatched evidence',
          );
          expect(
            codes.contains(ReminderDiagnosticCode.exactAlarmUnavailable),
            exact != null && exact != 'supported',
            reason: 'seed=$seed exact-alarm diagnostic mismatched evidence',
          );
        }
      },
    );

    testWithEvidence(
      _evidence('UNKNOWN-PLATFORM-FAILS-CLOSED'),
      'an unknown platform is reported unavailable with a scheduler diagnostic '
      'rather than assumed capable',
      () {
        for (int seed = 0; seed < 200; seed += 1) {
          final Random rng = Random(seed);
          final Map<String, Object?> json = _randomMatrixJson(rng, 'android');
          final SchedulingCapabilityMatrix matrix =
              SchedulingCapabilityMatrix.fromJson(json);

          final SchedulerCapability cap = matrix.capabilityFor(
            'someUnknownOs',
            permission: PermissionStatus.granted,
          );
          expect(cap.available, isFalse, reason: 'seed=$seed');
          expect(cap.actionsSupported, isFalse, reason: 'seed=$seed');
          expect(cap.canSchedule, isFalse, reason: 'seed=$seed');

          final List<ReminderDiagnostic> diags = matrix.platformDiagnostics(
            'someUnknownOs',
          );
          expect(
            diags.any(
              (ReminderDiagnostic d) =>
                  d.code == ReminderDiagnosticCode.schedulerUnavailable,
            ),
            isTrue,
            reason: 'seed=$seed unknown platform lacked scheduler diagnostic',
          );
        }
      },
    );
  });
}
