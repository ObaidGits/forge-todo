import 'dart:convert';

import 'package:forge/core/domain/local_date_time.dart';
import 'package:forge/features/notifications/domain/notification_settings.dart';
import 'package:forge/features/notifications/domain/reminder.dart';

/// Pure, deterministic JSON round-trip for [NotificationSettings].
///
/// Kept free of any Flutter/plugin/Drift dependency so it is fully unit
/// testable and so the durable store is a thin persistence shim. Decoding is
/// defensive: an absent, empty, or partially-shaped value degrades to
/// [NotificationSettings.defaults] rather than throwing, so a corrupt or
/// forward-versioned row never blocks the app (R-GEN-001, R-NOTIFY-006).
final class NotificationSettingsCodec {
  const NotificationSettingsCodec._();

  /// The persisted payload schema version. Bumped only on a breaking shape
  /// change; new optional fields decode with a default.
  static const int schemaVersion = 1;

  static String encode(NotificationSettings settings) {
    final QuietHours quiet = settings.quietHours;
    return jsonEncode(<String, Object?>{
      'v': schemaVersion,
      'quiet_hours': <String, Object?>{
        'enabled': quiet.enabled,
        'start': quiet.start.iso,
        'end': quiet.end.iso,
      },
      'category_enabled': <String, Object?>{
        for (final ReminderCategory c in ReminderCategory.values)
          c.wire: settings.isCategoryEnabled(c),
      },
      'horizon_days': settings.horizonDays,
      'max_scheduled': settings.maxScheduled,
    });
  }

  static NotificationSettings decode(String? raw) {
    if (raw == null || raw.isEmpty) {
      return NotificationSettings.defaults();
    }
    final Object? parsed = _tryParse(raw);
    if (parsed is! Map<String, Object?>) {
      return NotificationSettings.defaults();
    }
    return NotificationSettings(
      quietHours: _decodeQuietHours(parsed['quiet_hours']),
      categoryEnabled: _decodeCategories(parsed['category_enabled']),
      horizonDays: _asPositiveInt(
        parsed['horizon_days'],
        NotificationSettings.defaultHorizonDays,
      ),
      maxScheduled: _asPositiveInt(
        parsed['max_scheduled'],
        NotificationSettings.defaultMaxScheduled,
      ),
    );
  }

  static Object? _tryParse(String raw) {
    try {
      return jsonDecode(raw);
    } on FormatException {
      return null;
    }
  }

  static QuietHours _decodeQuietHours(Object? value) {
    if (value is! Map<String, Object?>) {
      return QuietHours.disabled();
    }
    final bool enabled = value['enabled'] == true;
    final LocalTime start = _decodeTime(value['start']);
    final LocalTime end = _decodeTime(value['end']);
    return QuietHours(enabled: enabled, start: start, end: end);
  }

  static LocalTime _decodeTime(Object? value) {
    if (value is String) {
      try {
        return LocalTime.parse(value);
      } on FormatException {
        return LocalTime.midnight;
      }
    }
    return LocalTime.midnight;
  }

  static Map<ReminderCategory, bool> _decodeCategories(Object? value) {
    final Map<ReminderCategory, bool> result = <ReminderCategory, bool>{
      for (final ReminderCategory c in ReminderCategory.values) c: true,
    };
    if (value is Map<String, Object?>) {
      for (final ReminderCategory c in ReminderCategory.values) {
        final Object? enabled = value[c.wire];
        if (enabled is bool) {
          result[c] = enabled;
        }
      }
    }
    return result;
  }

  static int _asPositiveInt(Object? value, int fallback) {
    if (value is int && value > 0) {
      return value;
    }
    return fallback;
  }
}
