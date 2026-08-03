/// Tests for [CompositeReminderAnchorResolver] (R-NOTIFY-001, R-NOTIFY-004).
///
/// The composite dispatches an offset-reminder anchor lookup to the per-owner
/// resolver that owns the aggregate. A missing owner resolver yields a null
/// anchor (the reminder is simply not scheduled) rather than an error.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/notifications/application/composite_anchor_resolver.dart';
import 'package:forge/features/notifications/application/reminder_service.dart';
import 'package:forge/features/notifications/domain/reminder.dart';

/// A deterministic anchor resolver that records the last dispatch and returns a
/// fixed anchor instant.
final class _FakeAnchorResolver implements ReminderAnchorResolver {
  _FakeAnchorResolver(this._anchor);

  final int? _anchor;

  int calls = 0;
  String? lastProfileId;
  ReminderOwnerType? lastOwnerType;
  String? lastOwnerId;

  @override
  Future<int?> anchorUtc({
    required String profileId,
    required ReminderOwnerType ownerType,
    required String ownerId,
  }) async {
    calls += 1;
    lastProfileId = profileId;
    lastOwnerType = ownerType;
    lastOwnerId = ownerId;
    return _anchor;
  }
}

void main() {
  group('CompositeReminderAnchorResolver.of', () {
    test('registers only the owner types with a non-null resolver', () async {
      final _FakeAnchorResolver task = _FakeAnchorResolver(100);
      final _FakeAnchorResolver habit = _FakeAnchorResolver(200);

      final CompositeReminderAnchorResolver composite =
          CompositeReminderAnchorResolver.of(task: task, habit: habit);

      expect(
        await composite.anchorUtc(
          profileId: 'p1',
          ownerType: ReminderOwnerType.task,
          ownerId: 't1',
        ),
        100,
      );
      expect(
        await composite.anchorUtc(
          profileId: 'p1',
          ownerType: ReminderOwnerType.habit,
          ownerId: 'h1',
        ),
        200,
      );
      // Unregistered owner types resolve to null.
      expect(
        await composite.anchorUtc(
          profileId: 'p1',
          ownerType: ReminderOwnerType.study,
          ownerId: 's1',
        ),
        isNull,
      );
      expect(
        await composite.anchorUtc(
          profileId: 'p1',
          ownerType: ReminderOwnerType.deadline,
          ownerId: 'd1',
        ),
        isNull,
      );
    });

    test('wires each owner slot independently', () async {
      final _FakeAnchorResolver study = _FakeAnchorResolver(300);
      final _FakeAnchorResolver deadline = _FakeAnchorResolver(400);

      final CompositeReminderAnchorResolver composite =
          CompositeReminderAnchorResolver.of(study: study, deadline: deadline);

      expect(
        await composite.anchorUtc(
          profileId: 'p',
          ownerType: ReminderOwnerType.study,
          ownerId: 's',
        ),
        300,
      );
      expect(
        await composite.anchorUtc(
          profileId: 'p',
          ownerType: ReminderOwnerType.deadline,
          ownerId: 'd',
        ),
        400,
      );
      // No task resolver was wired.
      expect(
        await composite.anchorUtc(
          profileId: 'p',
          ownerType: ReminderOwnerType.task,
          ownerId: 't',
        ),
        isNull,
      );
    });

    test('an empty composite resolves every owner type to null', () async {
      final CompositeReminderAnchorResolver composite =
          CompositeReminderAnchorResolver.of();
      for (final ReminderOwnerType owner in ReminderOwnerType.values) {
        expect(
          await composite.anchorUtc(
            profileId: 'p',
            ownerType: owner,
            ownerId: 'x',
          ),
          isNull,
          reason: owner.name,
        );
      }
    });
  });

  group('anchorUtc dispatch', () {
    test(
      'forwards the exact profile/owner/id to the owning resolver',
      () async {
        final _FakeAnchorResolver task = _FakeAnchorResolver(42);
        final CompositeReminderAnchorResolver composite =
            CompositeReminderAnchorResolver.of(task: task);

        final int? anchor = await composite.anchorUtc(
          profileId: 'profile-9',
          ownerType: ReminderOwnerType.task,
          ownerId: 'task-7',
        );

        expect(anchor, 42);
        expect(task.calls, 1);
        expect(task.lastProfileId, 'profile-9');
        expect(task.lastOwnerType, ReminderOwnerType.task);
        expect(task.lastOwnerId, 'task-7');
      },
    );

    test('propagates a null anchor returned by the owning resolver', () async {
      final _FakeAnchorResolver task = _FakeAnchorResolver(null);
      final CompositeReminderAnchorResolver composite =
          CompositeReminderAnchorResolver.of(task: task);

      expect(
        await composite.anchorUtc(
          profileId: 'p',
          ownerType: ReminderOwnerType.task,
          ownerId: 't',
        ),
        isNull,
      );
      expect(task.calls, 1);
    });

    test('a missing owner resolver never calls any resolver', () async {
      final _FakeAnchorResolver task = _FakeAnchorResolver(1);
      final CompositeReminderAnchorResolver composite =
          CompositeReminderAnchorResolver.of(task: task);

      expect(
        await composite.anchorUtc(
          profileId: 'p',
          ownerType: ReminderOwnerType.habit,
          ownerId: 'h',
        ),
        isNull,
      );
      expect(task.calls, 0);
    });
  });

  test('the default constructor uses the supplied map directly', () async {
    final _FakeAnchorResolver habit = _FakeAnchorResolver(7);
    final CompositeReminderAnchorResolver composite =
        CompositeReminderAnchorResolver(
          <ReminderOwnerType, ReminderAnchorResolver>{
            ReminderOwnerType.habit: habit,
          },
        );

    expect(
      await composite.anchorUtc(
        profileId: 'p',
        ownerType: ReminderOwnerType.habit,
        ownerId: 'h',
      ),
      7,
    );
  });
}
