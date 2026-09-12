import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/core/domain/local_date_time.dart';
import 'package:forge/core/domain/time_zone.dart';
import 'package:forge/features/notifications/application/notification_transport.dart';
import 'package:forge/features/notifications/application/reminder_scheduler.dart';
import 'package:forge/features/notifications/application/reminder_service.dart';
import 'package:forge/features/notifications/domain/reminder.dart';
import 'package:forge/features/notifications/domain/reminder_diagnostics.dart';
import 'package:forge/features/notifications/domain/reminder_reconciliation.dart';
import 'package:forge/features/notifications/domain/reminder_repository.dart';
import 'package:forge/features/notifications/domain/scheduler_capability.dart';

/// Unit tests for the reminder scheduling service using light port fakes
/// (R-NOTIFY-004, R-NOTIFY-005).
///
/// These exercise the pure resolution paths (snooze override, offset-trigger
/// anchoring, unresolved zones) and the value DTOs without a database harness.
///
/// **Validates: Requirements R-NOTIFY-003, R-NOTIFY-004, R-NOTIFY-005**
void main() {
  final ProfileId profile = ProfileId('p1');
  final DateTime nowUtc = DateTime.utc(2024, 6, 10, 12);
  final int nowMicros = nowUtc.microsecondsSinceEpoch;

  Reminder reminder({
    required String id,
    required ReminderTrigger trigger,
    String owner = 'owner-1',
    String timezoneId = 'Etc/UTC',
    int? snoozedUntilUtc,
  }) => Reminder(
    id: ReminderId(id),
    profileId: profile,
    ownerType: ReminderOwnerType.task,
    ownerId: owner,
    category: ReminderCategory.task,
    trigger: trigger,
    timezoneId: timezoneId,
    enabled: true,
    deliveryStatus: ReminderDeliveryStatus.pending,
    createdAtUtc: 0,
    updatedAtUtc: 0,
    snoozedUntilUtc: snoozedUntilUtc,
  );

  ReminderService buildService({
    required List<Reminder> reminders,
    Map<String, int?> anchors = const <String, int?>{},
    Set<String> supportedZones = const <String>{'Etc/UTC'},
  }) => ReminderService(
    reads: _FakeReads(reminders),
    scheduler: _FakeScheduler(),
    transport: _FakeTransport(),
    resolver: _FakeResolver(supportedZones),
    clock: _FakeClock(nowUtc),
    anchorResolver: _FakeAnchor(anchors),
  );

  group('NullAnchorResolver', () {
    test('always resolves to null', () async {
      const NullAnchorResolver resolver = NullAnchorResolver();
      final int? anchor = await resolver.anchorUtc(
        profileId: profile.value,
        ownerType: ReminderOwnerType.task,
        ownerId: 'owner-1',
      );
      expect(anchor, isNull);
    });
  });

  group('DueReminder equality', () {
    Reminder r(String id) =>
        reminder(id: id, trigger: const OffsetTrigger(offsetMinutes: 0));

    test('due reminders with the same id and instant are equal', () {
      final DueReminder a = DueReminder(reminder: r('r1'), dueAtUtc: 100);
      final DueReminder b = DueReminder(reminder: r('r1'), dueAtUtc: 100);
      expect(a, b);
      expect(a.hashCode, b.hashCode);
    });

    test('a different due instant breaks equality', () {
      expect(
        DueReminder(reminder: r('r1'), dueAtUtc: 100),
        isNot(DueReminder(reminder: r('r1'), dueAtUtc: 200)),
      );
    });

    test('a different reminder id breaks equality', () {
      expect(
        DueReminder(reminder: r('r1'), dueAtUtc: 100),
        isNot(DueReminder(reminder: r('r2'), dueAtUtc: 100)),
      );
    });

    test('is not equal to a non-DueReminder value', () {
      expect(DueReminder(reminder: r('r1'), dueAtUtc: 100), isNot(100));
    });
  });

  group('reconcile resolution paths', () {
    test('a live snooze overrides the trigger instant', () async {
      final int snoozeUntil = nowMicros + Duration.microsecondsPerDay;
      final ReminderService service = buildService(
        reminders: <Reminder>[
          reminder(
            id: 'snoozed',
            trigger: AbsoluteLocalTrigger(
              local: LocalDateTime(_farDate, _nineAm),
            ),
            snoozedUntilUtc: snoozeUntil,
          ),
        ],
      );
      final ReconciliationOutcome outcome = await service.reconcile(
        profile.value,
        ReconciliationTrigger.launch,
      );
      expect(outcome.consideredCount, 1);
      expect(outcome.resolvedCount, 1);
      expect(outcome.trigger, ReconciliationTrigger.launch);
    });

    test('an offset reminder with no anchor is not resolved', () async {
      final ReminderService service = buildService(
        reminders: <Reminder>[
          reminder(
            id: 'no-anchor',
            trigger: const OffsetTrigger(offsetMinutes: 30),
            owner: 'missing',
          ),
        ],
        anchors: <String, int?>{'missing': null},
      );
      final ReconciliationOutcome outcome = await service.reconcile(
        profile.value,
        ReconciliationTrigger.dataChange,
      );
      expect(outcome.consideredCount, 1);
      expect(outcome.resolvedCount, 0);
    });

    test('a reminder in an unsupported zone is not resolved', () async {
      final ReminderService service = buildService(
        reminders: <Reminder>[
          reminder(
            id: 'bad-zone',
            trigger: AbsoluteLocalTrigger(
              local: LocalDateTime(_farDate, _nineAm),
            ),
            timezoneId: 'Mars/Olympus',
          ),
        ],
      );
      final ReconciliationOutcome outcome = await service.reconcile(
        profile.value,
        ReconciliationTrigger.launch,
      );
      expect(outcome.resolvedCount, 0);
    });
  });

  group('dueReminders', () {
    test('lists an offset reminder anchored to a past instant', () async {
      final int anchorPast = nowMicros - Duration.microsecondsPerMinute;
      final ReminderService service = buildService(
        reminders: <Reminder>[
          reminder(
            id: 'due-1',
            trigger: const OffsetTrigger(offsetMinutes: 0),
            owner: 'owner-1',
          ),
        ],
        anchors: <String, int?>{'owner-1': anchorPast},
      );
      final List<DueReminder> due = await service.dueReminders(profile.value);
      expect(due, hasLength(1));
      expect(due.single.reminder.id.value, 'due-1');
      expect(due.single.dueAtUtc, anchorPast);
    });

    test('excludes an offset reminder anchored in the future', () async {
      final int anchorFuture = nowMicros + Duration.microsecondsPerDay;
      final ReminderService service = buildService(
        reminders: <Reminder>[
          reminder(
            id: 'later',
            trigger: const OffsetTrigger(offsetMinutes: 0),
            owner: 'owner-1',
          ),
        ],
        anchors: <String, int?>{'owner-1': anchorFuture},
      );
      final List<DueReminder> due = await service.dueReminders(profile.value);
      expect(due, isEmpty);
    });
  });
}

final LocalDate _farDate = LocalDate(2024, 12, 31);
final LocalTime _nineAm = LocalTime(9, 0);

final class _FakeClock implements Clock {
  _FakeClock(this._now);

  final DateTime _now;

  @override
  DateTime utcNow() => _now;

  @override
  String timezoneId() => 'Etc/UTC';
}

final class _FakeResolver implements TimeZoneResolver {
  const _FakeResolver(this._supported);

  final Set<String> _supported;

  @override
  bool supportsZone(String timezoneId) => _supported.contains(timezoneId);

  @override
  ZonedInstant toInstant(
    String timezoneId,
    LocalDateTime local, {
    DstPolicy policy = DstPolicy.forwardGapEarlierOverlap,
  }) {
    final DateTime dt = DateTime.utc(
      local.date.year,
      local.date.month,
      local.date.day,
      local.time.hour,
      local.time.minute,
      local.time.second,
    );
    return ZonedInstant(
      utcMicros: dt.microsecondsSinceEpoch,
      timezoneId: timezoneId,
      offsetSeconds: 0,
    );
  }

  @override
  LocalDateTime toLocal(String timezoneId, int utcMicros) {
    final DateTime dt = DateTime.fromMicrosecondsSinceEpoch(
      utcMicros,
      isUtc: true,
    );
    return LocalDateTime(
      LocalDate(dt.year, dt.month, dt.day),
      LocalTime(dt.hour, dt.minute, dt.second),
    );
  }
}

final class _FakeReads implements ReminderReadRepository {
  _FakeReads(this._reminders);

  final List<Reminder> _reminders;

  @override
  Future<List<Reminder>> enabledReminders(String profileId) async => _reminders;

  @override
  Future<Reminder?> find(String profileId, String reminderId) async => null;

  @override
  Future<List<Reminder>> forOwner(
    String profileId, {
    required String ownerType,
    required String ownerId,
  }) async => const <Reminder>[];
}

final class _FakeScheduler implements ReminderScheduler {
  @override
  Future<ScheduleReport> reconcile(ReminderHorizon horizon) async =>
      ScheduleReport(
        scheduledCount: horizon.resolved.length,
        cancelledCount: 0,
        diagnostics: const <ReminderDiagnostic>[],
        placed: <String, int>{
          for (final ResolvedReminder r in horizon.resolved)
            r.reminderId: r.fireAtUtc,
        },
      );
}

final class _FakeTransport implements NotificationTransport {
  @override
  Future<SchedulerCapability> capability() async =>
      SchedulerCapability.fullyCapable();

  /// Records whether a surface asked to open OS notification settings, so the
  /// "permanently denied" path can be asserted without a platform channel.
  int openSettingsCalls = 0;

  @override
  Future<bool> canOpenSystemNotificationSettings() async => true;

  @override
  Future<bool> openSystemNotificationSettings() async {
    openSettingsCalls += 1;
    return true;
  }

  @override
  Future<PermissionStatus> requestPermission() async =>
      PermissionStatus.granted;

  @override
  Future<List<ScheduledNotification>> pending() async =>
      const <ScheduledNotification>[];

  @override
  Future<void> schedule(ScheduledNotification notification) async {}

  @override
  Future<bool> cancel(String reminderId) async => false;
}

final class _FakeAnchor implements ReminderAnchorResolver {
  _FakeAnchor(this._anchors);

  final Map<String, int?> _anchors;

  @override
  Future<int?> anchorUtc({
    required String profileId,
    required ReminderOwnerType ownerType,
    required String ownerId,
  }) async => _anchors[ownerId];
}
