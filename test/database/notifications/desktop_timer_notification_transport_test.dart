/// Real desktop notifications on a host with no OS scheduler (ADR-0004).
///
/// Linux previously used the in-app-only transport, which posted nothing: the
/// reminder appeared in a list and the desktop never made a sound. These tests
/// pin the replacement — a Dart timer holds the reminder and a real `show()` fires
/// it — and, more importantly, the failure modes that would make it worse than the
/// silent fallback: a duplicate notification after an edit, a dropped overdue
/// reminder, or a dead daemon taking down the reconcile pass.
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/notifications/application/notification_transport.dart';
import 'package:forge/features/notifications/domain/reminder.dart';
import 'package:forge/features/notifications/domain/scheduler_capability.dart';
import 'package:forge/features/notifications/infrastructure/desktop_timer_notification_transport.dart';

void main() {
  late List<int> posted;
  late List<ReminderCategory> categories;
  late DateTime now;
  late bool presenterThrows;

  DesktopTimerNotificationTransport build() =>
      DesktopTimerNotificationTransport(
        present: ({required int id, required ReminderCategory category}) async {
          if (presenterThrows) {
            throw StateError('no notification daemon');
          }
          posted.add(id);
          categories.add(category);
        },
        now: () => now,
        evidenceId: DesktopTimerNotificationTransport.linuxEvidence,
      );

  ScheduledNotification at(
    DateTime fireAt, {
    String id = 'r1',
    ReminderCategory category = ReminderCategory.task,
  }) => ScheduledNotification(
    reminderId: id,
    fireAtUtc: fireAt.millisecondsSinceEpoch,
    category: category,
    wantsActions: false,
  );

  setUp(() {
    posted = <int>[];
    categories = <ReminderCategory>[];
    now = DateTime.utc(2026, 8, 12, 9);
    presenterThrows = false;
  });

  test(
    'capability reports a real notification that needs the app running',
    () async {
      // Both halves matter. `inAppOnly: false` is the improvement; and a Dart timer
      // dies with the process, so claiming parity with an OS alarm would be a lie
      // the user only discovers by missing something.
      final SchedulerCapability capability = await build().capability();

      expect(capability.inAppOnly, isFalse);
      expect(capability.requiresAppRunning, isTrue);
      expect(capability.available, isTrue);
      expect(capability.evidenceId, 'LINUX-TIMER-DESKTOP');
    },
  );

  test('a future reminder fires when its moment arrives', () {
    fakeAsync((FakeAsync async) {
      final DesktopTimerNotificationTransport transport = build();
      unawaited(transport.schedule(at(now.add(const Duration(minutes: 30)))));
      async.flushMicrotasks();

      expect(posted, isEmpty, reason: 'not due yet');

      async.elapse(const Duration(minutes: 30));
      async.flushMicrotasks();

      expect(posted, hasLength(1));
      expect(categories.single, ReminderCategory.task);
      transport.dispose();
    });
  });

  test(
    'an already-due reminder fires immediately rather than being dropped',
    () async {
      // The reminder that came due while the app was closed is exactly the one the
      // user wants on reopening.
      final DesktopTimerNotificationTransport transport = build();

      await transport.schedule(at(now.subtract(const Duration(minutes: 5))));

      expect(posted, hasLength(1));
      transport.dispose();
    },
  );

  test('re-scheduling replaces, so one edit cannot post twice', () {
    fakeAsync((FakeAsync async) {
      // Without cancelling the previous timer, editing a reminder's time would
      // arm a second one and the user would be notified twice.
      final DesktopTimerNotificationTransport transport = build();
      unawaited(transport.schedule(at(now.add(const Duration(minutes: 10)))));
      unawaited(transport.schedule(at(now.add(const Duration(minutes: 20)))));
      async.flushMicrotasks();

      async.elapse(const Duration(minutes: 30));
      async.flushMicrotasks();

      expect(posted, hasLength(1), reason: 'only the latest placement fires');
      transport.dispose();
    });
  });

  test('cancelling disarms the timer', () {
    fakeAsync((FakeAsync async) {
      final DesktopTimerNotificationTransport transport = build();
      unawaited(transport.schedule(at(now.add(const Duration(minutes: 10)))));
      async.flushMicrotasks();

      unawaited(transport.cancel('r1'));
      async.elapse(const Duration(minutes: 30));
      async.flushMicrotasks();

      expect(posted, isEmpty);
      transport.dispose();
    });
  });

  test('cancelling an unknown id is a no-op, not an error', () async {
    expect(await build().cancel('never-placed'), isFalse);
  });

  test('a fired reminder stops being pending', () {
    fakeAsync((FakeAsync async) {
      // The reconciler reads `pending()` to compute its diff. Leaving a fired
      // notification there would make it believe the reminder is still armed and
      // skip re-placing the next recurrence.
      final DesktopTimerNotificationTransport transport = build();
      unawaited(transport.schedule(at(now.add(const Duration(minutes: 5)))));
      async.flushMicrotasks();

      async.elapse(const Duration(minutes: 5));
      async.flushMicrotasks();

      unawaited(
        transport.pending().then(
          (List<ScheduledNotification> p) => expect(p, isEmpty),
        ),
      );
      async.flushMicrotasks();
      transport.dispose();
    });
  });

  test('a dead daemon does not take down the pass', () async {
    // A refusing or absent notification daemon must degrade to "no toast". The
    // reminder is still recorded in the encrypted store, which is the durable
    // source of truth.
    presenterThrows = true;
    final DesktopTimerNotificationTransport transport = build();

    await expectLater(
      transport.schedule(at(now.subtract(const Duration(minutes: 1)))),
      completes,
    );
    expect(posted, isEmpty);
    transport.dispose();
  });

  test('two reminders each fire, at their own instants', () {
    fakeAsync((FakeAsync async) {
      final DesktopTimerNotificationTransport transport = build();
      unawaited(
        transport.schedule(at(now.add(const Duration(minutes: 5)), id: 'a')),
      );
      unawaited(
        transport.schedule(
          at(
            now.add(const Duration(minutes: 15)),
            id: 'b',
            category: ReminderCategory.habit,
          ),
        ),
      );
      async.flushMicrotasks();

      async.elapse(const Duration(minutes: 5));
      async.flushMicrotasks();
      expect(posted, hasLength(1));

      async.elapse(const Duration(minutes: 10));
      async.flushMicrotasks();
      expect(posted, hasLength(2));
      expect(categories.last, ReminderCategory.habit);
      transport.dispose();
    });
  });

  test('dispose cancels everything still armed', () {
    fakeAsync((FakeAsync async) {
      final DesktopTimerNotificationTransport transport = build();
      unawaited(transport.schedule(at(now.add(const Duration(minutes: 10)))));
      async.flushMicrotasks();

      transport.dispose();
      async.elapse(const Duration(hours: 1));
      async.flushMicrotasks();

      expect(posted, isEmpty, reason: 'no timer may outlive the app');
    });
  });

  test('the OS id is stable for a reminder id', () async {
    // The plugin transport derives the id the same way, so a reminder keeps one
    // identity and a replacement replaces instead of stacking a second toast.
    final DesktopTimerNotificationTransport first = build();
    await first.schedule(at(now.subtract(const Duration(seconds: 1)), id: 'x'));
    final int a = posted.single;

    posted.clear();
    final DesktopTimerNotificationTransport second = build();
    await second.schedule(
      at(now.subtract(const Duration(seconds: 1)), id: 'x'),
    );

    expect(posted.single, a);
  });
}
