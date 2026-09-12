/// Typed remote appliers for the notifications / reminders feature
/// (R-NOTIFY-001, R-SYNC-002, R-SYNC-003, R-SYNC-004).
///
/// `reminder` rows are mutable and soft-deleted. A non-delete change upserts
/// the row (last-writer-wins, ordered delivery) and clears `deleted_at_utc`
/// so a resurrection after an out-of-order tombstone is handled correctly.
/// `delivery_status` is device-local (the OS scheduler owns it) and is always
/// defaulted to `'pending'` on upsert — the applier never receives a scheduler
/// projection from another device.
library;

import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/notifications/infrastructure/reminder_repositories.dart';
import 'package:forge/features/sync/application/remote_applier.dart';

// ---------------------------------------------------------------------------
// Codec
// ---------------------------------------------------------------------------

/// Decoded `reminder` wire fields.
final class ReminderReplicationRow {
  const ReminderReplicationRow({
    required this.id,
    required this.ownerType,
    required this.ownerId,
    required this.category,
    required this.triggerKind,
    required this.absoluteLocal,
    required this.offsetMinutes,
    required this.timezoneId,
    required this.dstPolicy,
    required this.enabled,
    required this.revision,
  });

  final String id;
  final String ownerType;
  final String ownerId;
  final String category;
  final String triggerKind;
  final String? absoluteLocal;
  final int? offsetMinutes;
  final String timezoneId;
  final String dstPolicy;
  final bool enabled;
  final int revision;
}

/// Reads and repairs replicated `reminder` payloads.
abstract final class ReminderReplicationPayload {
  static const Set<String> _ownerTypes = <String>{
    'task',
    'habit',
    'study',
    'deadline',
    'workout',
  };

  static const Set<String> _categories = <String>{
    'task',
    'habit',
    'study',
    'deadline',
    'workout',
  };

  static const Set<String> _triggerKinds = <String>{'absolute', 'offset'};

  static const Set<String> _dstPolicies = <String>{
    'forward_gap_earlier_overlap',
    'backward_gap_later_overlap',
  };

  static ReminderReplicationRow? from(
    Map<String, Object?> payload,
    String fallbackId,
  ) {
    final String id = _str(payload['id']) ?? fallbackId;
    final String? ownerId = _str(payload['owner_id']);
    if (ownerId == null) {
      return null;
    }
    final String ownerType = _enumOr(
      payload['owner_type'],
      _ownerTypes,
      'task',
    );
    final String category = _enumOr(
      payload['category'],
      _categories,
      ownerType,
    );
    final String triggerKind = _enumOr(
      payload['trigger_kind'],
      _triggerKinds,
      'absolute',
    );
    // Trigger XOR: absolute ↔ absolute_local present; offset ↔ offset_minutes.
    final String? absoluteLocal = _str(payload['absolute_local']);
    final int? offsetMinutes = _int(payload['offset_minutes']);
    // If the trigger_kind and data disagree, trust the data presence.
    final bool hasAbsolute = absoluteLocal != null;
    final bool hasOffset = offsetMinutes != null;
    final String repairedKind;
    final String? repairedAbsolute;
    final int? repairedOffset;
    if (triggerKind == 'absolute' && hasAbsolute) {
      repairedKind = 'absolute';
      repairedAbsolute = absoluteLocal;
      repairedOffset = null;
    } else if (triggerKind == 'offset' && hasOffset) {
      repairedKind = 'offset';
      repairedAbsolute = null;
      repairedOffset = offsetMinutes;
    } else if (hasAbsolute) {
      repairedKind = 'absolute';
      repairedAbsolute = absoluteLocal;
      repairedOffset = null;
    } else if (hasOffset) {
      repairedKind = 'offset';
      repairedAbsolute = null;
      repairedOffset = offsetMinutes;
    } else {
      // No usable trigger data — skip the row.
      return null;
    }
    return ReminderReplicationRow(
      id: id,
      ownerType: ownerType,
      ownerId: ownerId,
      category: category,
      triggerKind: repairedKind,
      absoluteLocal: repairedAbsolute,
      offsetMinutes: repairedOffset,
      timezoneId: _str(payload['timezone_id']) ?? 'Etc/UTC',
      dstPolicy: _enumOr(
        payload['dst_policy'],
        _dstPolicies,
        'forward_gap_earlier_overlap',
      ),
      enabled: _bool(payload['enabled']) ?? true,
      // `revision >= 1` is a CHECK. Unlike the append-only tables this writer is
      // a plain INSERT ... ON CONFLICT, so a zero would raise and abort every
      // other entity on the same pull page.
      revision: _max1(_int(payload['revision']) ?? 1),
    );
  }

  static int _max1(int v) => v < 1 ? 1 : v;

  static String _enumOr(Object? value, Set<String> allowed, String fallback) {
    final String? c = _str(value);
    return c != null && allowed.contains(c) ? c : fallback;
  }

  static String? _str(Object? value) =>
      value is String && value.isNotEmpty ? value : null;

  static int? _int(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  static bool? _bool(Object? value) {
    if (value is bool) return value;
    if (value is int) return value != 0;
    if (value is String) return value == '1' || value == 'true';
    return null;
  }
}

// ---------------------------------------------------------------------------
// Applier
// ---------------------------------------------------------------------------

/// Applies replicated `reminder` changes.
final class ReminderApplier implements RemoteApplier {
  const ReminderApplier(this.profileId);

  final ProfileId profileId;

  @override
  String get entityType => 'reminder';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    final ReminderWriteRepository repo = tx.repositories
        .resolve<ReminderWriteRepository>();

    if (change.tombstone || change.kind == SyncOperationKind.delete) {
      await repo.tombstoneReplicated(
        profileId: profileId.value,
        id: change.entityId,
        deletedAtUtc: change.serverSeq.value,
      );
      return;
    }

    final ReminderReplicationRow? row = ReminderReplicationPayload.from(
      change.payload,
      change.entityId,
    );
    if (row == null) {
      return;
    }
    final int stamp = change.serverSeq.value;
    await repo.upsertReplicated(
      profileId: profileId.value,
      id: row.id,
      ownerType: row.ownerType,
      ownerId: row.ownerId,
      category: row.category,
      triggerKind: row.triggerKind,
      absoluteLocal: row.absoluteLocal,
      offsetMinutes: row.offsetMinutes,
      timezoneId: row.timezoneId,
      dstPolicy: row.dstPolicy,
      enabled: row.enabled,
      revision: row.revision,
      nowUtc: stamp,
    );
  }
}

/// The notifications feature's typed remote appliers.
List<RemoteApplier> reminderRemoteAppliers(ProfileId profileId) =>
    <RemoteApplier>[ReminderApplier(profileId)];
