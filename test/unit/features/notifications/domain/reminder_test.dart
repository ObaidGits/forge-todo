import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/core/domain/local_date_time.dart';
import 'package:forge/features/notifications/domain/reminder.dart';

/// Reminder domain-model tests (R-NOTIFY-001, R-NOTIFY-003).
///
/// **Validates: Requirements R-NOTIFY-001, R-NOTIFY-003, R-NOTIFY-005**
void main() {
  group('ReminderCategory', () {
    test('decodes every known wire value', () {
      for (final ReminderCategory c in ReminderCategory.values) {
        expect(ReminderCategory.fromWire(c.wire), c);
      }
    });

    test('throws on an unknown wire value', () {
      expect(() => ReminderCategory.fromWire('nope'), throwsFormatException);
    });

    test('maps each owner type to its aligned category', () {
      expect(
        ReminderCategory.forOwner(ReminderOwnerType.task),
        ReminderCategory.task,
      );
      expect(
        ReminderCategory.forOwner(ReminderOwnerType.habit),
        ReminderCategory.habit,
      );
      expect(
        ReminderCategory.forOwner(ReminderOwnerType.study),
        ReminderCategory.study,
      );
      expect(
        ReminderCategory.forOwner(ReminderOwnerType.deadline),
        ReminderCategory.deadline,
      );
      expect(
        ReminderCategory.forOwner(ReminderOwnerType.workout),
        ReminderCategory.workout,
      );
    });
  });

  group('ReminderDeliveryStatus', () {
    test('decodes every known wire value', () {
      for (final ReminderDeliveryStatus s in ReminderDeliveryStatus.values) {
        expect(ReminderDeliveryStatus.fromWire(s.wire), s);
      }
    });

    test('throws on an unknown wire value', () {
      expect(
        () => ReminderDeliveryStatus.fromWire('nope'),
        throwsFormatException,
      );
    });
  });

  group('triggers', () {
    test('an absolute trigger reports the absolute kind', () {
      final AbsoluteLocalTrigger trigger = AbsoluteLocalTrigger(
        local: LocalDateTime(LocalDate(2024, 6, 1), LocalTime(9, 0)),
      );
      expect(trigger.kind, ReminderTriggerKind.absolute);
    });

    test('an offset trigger reports the offset kind', () {
      const OffsetTrigger trigger = OffsetTrigger(offsetMinutes: 15);
      expect(trigger.kind, ReminderTriggerKind.offset);
      expect(trigger.offsetMinutes, 15);
    });
  });

  group('Reminder', () {
    Reminder build({
      int? nextFireAtUtc,
      int? snoozedUntilUtc,
      String? token,
      String? lastDiagnosticCode,
      int? deletedAtUtc,
    }) => Reminder(
      id: ReminderId('r1'),
      profileId: ProfileId('p1'),
      ownerType: ReminderOwnerType.task,
      ownerId: 'task-1',
      category: ReminderCategory.task,
      trigger: const OffsetTrigger(offsetMinutes: 10),
      timezoneId: 'Etc/UTC',
      enabled: true,
      deliveryStatus: ReminderDeliveryStatus.pending,
      createdAtUtc: 10,
      updatedAtUtc: 20,
      nextFireAtUtc: nextFireAtUtc,
      snoozedUntilUtc: snoozedUntilUtc,
      token: token,
      lastDiagnosticCode: lastDiagnosticCode,
      deletedAtUtc: deletedAtUtc,
    );

    test('isDeleted reflects the deleted_at instant', () {
      expect(build().isDeleted, isFalse);
      expect(build(deletedAtUtc: 5).isDeleted, isTrue);
    });

    test('copyWith with no arguments preserves every field', () {
      final Reminder original = build(
        nextFireAtUtc: 100,
        snoozedUntilUtc: 200,
        token: 'os-token',
        lastDiagnosticCode: 'permissionDenied',
        deletedAtUtc: 300,
      );
      final Reminder copy = original.copyWith();
      expect(copy.nextFireAtUtc, 100);
      expect(copy.snoozedUntilUtc, 200);
      expect(copy.token, 'os-token');
      expect(copy.lastDiagnosticCode, 'permissionDenied');
      expect(copy.deletedAtUtc, 300);
      expect(copy.createdAtUtc, 10);
      expect(copy.revision, 1);
    });

    test('copyWith replaces non-sentinel and scalar fields', () {
      final Reminder copy = build().copyWith(
        enabled: false,
        deliveryStatus: ReminderDeliveryStatus.scheduled,
        nextFireAtUtc: 111,
        snoozedUntilUtc: 222,
        token: 'tok',
        lastDiagnosticCode: 'osQuotaExceeded',
        revision: 9,
        updatedAtUtc: 999,
        deletedAtUtc: 333,
      );
      expect(copy.enabled, isFalse);
      expect(copy.deliveryStatus, ReminderDeliveryStatus.scheduled);
      expect(copy.nextFireAtUtc, 111);
      expect(copy.snoozedUntilUtc, 222);
      expect(copy.token, 'tok');
      expect(copy.lastDiagnosticCode, 'osQuotaExceeded');
      expect(copy.revision, 9);
      expect(copy.updatedAtUtc, 999);
      expect(copy.deletedAtUtc, 333);
    });

    test('copyWith clears the nullable fields when passed null', () {
      final Reminder original = build(
        nextFireAtUtc: 100,
        snoozedUntilUtc: 200,
        token: 'os-token',
        lastDiagnosticCode: 'permissionDenied',
        deletedAtUtc: 300,
      );
      final Reminder cleared = original.copyWith(
        nextFireAtUtc: null,
        snoozedUntilUtc: null,
        token: null,
        lastDiagnosticCode: null,
        deletedAtUtc: null,
      );
      expect(cleared.nextFireAtUtc, isNull);
      expect(cleared.snoozedUntilUtc, isNull);
      expect(cleared.token, isNull);
      expect(cleared.lastDiagnosticCode, isNull);
      expect(cleared.deletedAtUtc, isNull);
    });
  });
}
