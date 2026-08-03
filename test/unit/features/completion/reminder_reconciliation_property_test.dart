/// Wave 13 completion property suite — reminder trigger / idempotency.
///
/// Exercises the pure rolling-horizon reconciliation policy
/// ([HorizonReconciler.plan], R-NOTIFY-004) across randomized reminder sets,
/// scheduler states, and settings. Three universal properties are proven
/// against the real domain code (no mocks):
///
/// 1. **Determinism.** The same inputs always produce the identical plan
///    (schedule list, cancel list, and diagnostic codes) — reconciliation is a
///    pure function of its inputs, so it behaves the same on every device/run.
/// 2. **Idempotence / fixpoint (NFR-REL-003).** Applying a plan and then
///    reconciling again schedules and cancels nothing: the second pass is a
///    no-op. Reconciliation is therefore convergent and a duplicated trigger
///    can never place or drop a reminder twice.
/// 3. **Trigger soundness.** Every reminder the plan places fires strictly
///    inside the rolling horizon `(now, horizonEnd]`, belongs to an enabled
///    category, is unique, and the placed count never exceeds the effective
///    quota; when the scheduler is unavailable or permission is not granted,
///    nothing is placed and every existing entry is cancelled.
///
/// **Validates: Requirements NFR-REL-003, R-GEN-005**
library;

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/notifications/domain/notification_settings.dart';
import 'package:forge/features/notifications/domain/reminder.dart';
import 'package:forge/features/notifications/domain/reminder_reconciliation.dart';
import 'package:forge/features/notifications/domain/scheduler_capability.dart';

import '../../../helpers/evidence.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-COMPLETION-REMINDER-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('14.16'),
  requirements: <RequirementId>[
    RequirementId('NFR-REL-003'),
    RequirementId('R-GEN-005'),
  ],
);

const int _microsPerDay = Duration.microsecondsPerDay;

final class _Scenario {
  _Scenario({
    required this.nowUtc,
    required this.horizonEndUtc,
    required this.resolved,
    required this.currentlyScheduled,
    required this.settings,
    required this.capability,
  });

  final int nowUtc;
  final int horizonEndUtc;
  final List<ResolvedReminder> resolved;
  final List<ScheduledEntry> currentlyScheduled;
  final NotificationSettings settings;
  final SchedulerCapability capability;
}

const List<ReminderCategory> _categories = ReminderCategory.values;

_Scenario _randomScenario(Random rng) {
  const int nowUtc = 1000 * _microsPerDay;
  final int horizonDays = 1 + rng.nextInt(30);
  final int horizonEndUtc = nowUtc + horizonDays * _microsPerDay;

  // Randomized reminders with unique ids. Fire instants are scattered around
  // and beyond the horizon (some in the past, some far future) so the horizon
  // window is meaningfully exercised.
  final int count = rng.nextInt(14);
  final List<ResolvedReminder> resolved = <ResolvedReminder>[];
  for (int i = 0; i < count; i += 1) {
    // From ~2 days before now to ~2 days past the horizon end.
    final int offsetMicros =
        (rng.nextInt(horizonDays + 4) - 2) * _microsPerDay +
        rng.nextInt(86400) * Duration.microsecondsPerSecond;
    resolved.add(
      ResolvedReminder(
        reminderId: 'r$i',
        category: _categories[rng.nextInt(_categories.length)],
        fireAtUtc: nowUtc + offsetMicros,
      ),
    );
  }

  // A random pre-existing OS-scheduler set: a mix of ids that overlap the
  // reminders (same or drifted fire time) and stale ids no longer present.
  final List<ScheduledEntry> current = <ScheduledEntry>[];
  for (final ResolvedReminder r in resolved) {
    if (rng.nextBool()) {
      final bool drifted = rng.nextBool();
      current.add(
        ScheduledEntry(
          reminderId: r.reminderId,
          fireAtUtc: drifted ? r.fireAtUtc + _microsPerDay : r.fireAtUtc,
        ),
      );
    }
  }
  final int stale = rng.nextInt(3);
  for (int i = 0; i < stale; i += 1) {
    current.add(
      ScheduledEntry(reminderId: 'stale$i', fireAtUtc: nowUtc + i * 3600),
    );
  }

  // Random settings: some categories disabled, a random horizon and budget.
  final Map<ReminderCategory, bool> categoryEnabled = <ReminderCategory, bool>{
    for (final ReminderCategory c in _categories) c: rng.nextBool(),
  };
  final NotificationSettings settings = NotificationSettings(
    quietHours: QuietHours.disabled(),
    categoryEnabled: categoryEnabled,
    horizonDays: horizonDays,
    maxScheduled: 1 + rng.nextInt(8),
  );

  // Random capability. Bias toward available+granted so the interesting
  // scheduling path is exercised most of the time.
  final bool available = rng.nextInt(5) != 0;
  final PermissionStatus permission = rng.nextInt(5) == 0
      ? PermissionStatus.denied
      : PermissionStatus.granted;
  final SchedulerCapability capability = SchedulerCapability(
    permission: permission,
    available: available,
    exactAlarms: rng.nextBool(),
    actionsSupported: rng.nextBool(),
    pendingQuota: rng.nextBool() ? null : 1 + rng.nextInt(6),
  );

  return _Scenario(
    nowUtc: nowUtc,
    horizonEndUtc: horizonEndUtc,
    resolved: resolved,
    currentlyScheduled: current,
    settings: settings,
    capability: capability,
  );
}

ReconciliationPlan _plan(_Scenario s, List<ScheduledEntry> current) =>
    HorizonReconciler.plan(
      nowUtc: s.nowUtc,
      horizonEndUtc: s.horizonEndUtc,
      resolved: s.resolved,
      currentlyScheduled: current,
      settings: s.settings,
      capability: s.capability,
    );

/// Applies a plan to a scheduler set: cancel then (re)place.
List<ScheduledEntry> _apply(
  List<ScheduledEntry> current,
  ReconciliationPlan plan,
) {
  final Map<String, int> next = <String, int>{
    for (final ScheduledEntry e in current) e.reminderId: e.fireAtUtc,
  };
  for (final String id in plan.toCancel) {
    next.remove(id);
  }
  for (final DesiredSchedule d in plan.toSchedule) {
    next[d.reminderId] = d.fireAtUtc;
  }
  return <ScheduledEntry>[
    for (final MapEntry<String, int> e in next.entries)
      ScheduledEntry(reminderId: e.key, fireAtUtc: e.value),
  ];
}

String _describe(ReconciliationPlan p) {
  final List<String> schedule =
      p.toSchedule
          .map((DesiredSchedule d) => '${d.reminderId}@${d.fireAtUtc}')
          .toList()
        ..sort();
  final List<String> cancel = List<String>.of(p.toCancel)..sort();
  final List<String> codes = p.diagnostics.map((d) => d.code.name).toList()
    ..sort();
  return 'S[${schedule.join(',')}] C[${cancel.join(',')}] D[${codes.join(',')}]';
}

void main() {
  group('HorizonReconciler completion properties', () {
    testWithEvidence(
      _evidence('DETERMINISTIC'),
      'reconciliation is a pure function: identical inputs give an identical '
      'plan across randomized scenarios',
      () {
        for (int seed = 0; seed < 500; seed += 1) {
          final Random rng = Random(seed);
          final _Scenario s = _randomScenario(rng);
          final ReconciliationPlan a = _plan(s, s.currentlyScheduled);
          final ReconciliationPlan b = _plan(s, s.currentlyScheduled);
          expect(
            _describe(b),
            _describe(a),
            reason: 'non-deterministic plan for seed=$seed',
          );
        }
      },
    );

    testWithEvidence(
      _evidence('IDEMPOTENT-FIXPOINT'),
      'applying a plan then reconciling again schedules and cancels nothing '
      '(convergent, no double placement) for seed',
      () {
        for (int seed = 0; seed < 500; seed += 1) {
          final Random rng = Random(seed);
          final _Scenario s = _randomScenario(rng);

          final ReconciliationPlan first = _plan(s, s.currentlyScheduled);
          final List<ScheduledEntry> applied = _apply(
            s.currentlyScheduled,
            first,
          );
          final ReconciliationPlan second = _plan(s, applied);

          expect(
            second.toSchedule,
            isEmpty,
            reason: 'second pass re-scheduled for seed=$seed',
          );
          expect(
            second.toCancel,
            isEmpty,
            reason: 'second pass cancelled again for seed=$seed',
          );
        }
      },
    );

    testWithEvidence(
      _evidence('TRIGGER-SOUND'),
      'every placed reminder is in-horizon, category-enabled, unique, and '
      'within quota; an unavailable/denied scheduler places nothing',
      () {
        for (int seed = 0; seed < 500; seed += 1) {
          final Random rng = Random(seed);
          final _Scenario s = _randomScenario(rng);
          final ReconciliationPlan plan = _plan(s, s.currentlyScheduled);

          if (!s.capability.available || !s.capability.permission.isGranted) {
            expect(
              plan.toSchedule,
              isEmpty,
              reason: 'placed while unavailable/denied for seed=$seed',
            );
            expect(
              plan.toCancel.toSet(),
              s.currentlyScheduled
                  .map((ScheduledEntry e) => e.reminderId)
                  .toSet(),
              reason: 'did not cancel all when blocked for seed=$seed',
            );
            continue;
          }

          final int quota = s.capability.pendingQuota == null
              ? s.settings.maxScheduled
              : (s.settings.maxScheduled < s.capability.pendingQuota!
                    ? s.settings.maxScheduled
                    : s.capability.pendingQuota!);

          // Build the full desired set the same way the reconciler must:
          // enabled category + strictly-in-horizon, then earliest `quota`.
          final List<ResolvedReminder> eligible =
              s.resolved
                  .where(
                    (ResolvedReminder r) =>
                        s.settings.isCategoryEnabled(r.category) &&
                        r.fireAtUtc > s.nowUtc &&
                        r.fireAtUtc <= s.horizonEndUtc,
                  )
                  .toList()
                ..sort((ResolvedReminder a, ResolvedReminder b) {
                  final int t = a.fireAtUtc.compareTo(b.fireAtUtc);
                  return t != 0 ? t : a.reminderId.compareTo(b.reminderId);
                });
          final int desiredCount = eligible.length < quota
              ? eligible.length
              : quota;
          final Set<String> desiredIds = <String>{
            for (int i = 0; i < desiredCount; i += 1) eligible[i].reminderId,
          };

          final Set<String> placedIds = <String>{};
          for (final DesiredSchedule d in plan.toSchedule) {
            // Unique.
            expect(
              placedIds.add(d.reminderId),
              isTrue,
              reason: 'duplicate placement for seed=$seed',
            );
            // In the desired set (in-horizon, enabled, within quota).
            expect(
              desiredIds.contains(d.reminderId),
              isTrue,
              reason: 'placed a non-desired reminder for seed=$seed',
            );
          }
          expect(
            desiredCount,
            lessThanOrEqualTo(quota),
            reason: 'desired exceeded quota for seed=$seed',
          );

          // Applying the plan yields exactly the desired scheduled set.
          final List<ScheduledEntry> applied = _apply(
            s.currentlyScheduled,
            plan,
          );
          expect(
            applied.map((ScheduledEntry e) => e.reminderId).toSet(),
            desiredIds,
            reason: 'post-apply scheduled set != desired for seed=$seed',
          );
        }
      },
    );
  });
}
