import 'package:forge/features/notifications/domain/reminder.dart';
import 'package:forge/features/notifications/domain/reminder_diagnostics.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Maps reminder enums to localized, presentation-safe strings (design §15,
/// R-NOTIFY-003/006). All copy is neutral and non-shaming (R-HABIT-006 spirit).
final class ReminderLabels {
  const ReminderLabels._();

  static String category(AppLocalizations l10n, ReminderCategory category) =>
      switch (category) {
        ReminderCategory.task => l10n.reminderCategoryTask,
        ReminderCategory.habit => l10n.reminderCategoryHabit,
        ReminderCategory.study => l10n.reminderCategoryStudy,
        ReminderCategory.deadline => l10n.reminderCategoryDeadline,
        ReminderCategory.workout => l10n.reminderCategoryWorkout,
      };

  static String triggerKind(AppLocalizations l10n, ReminderTriggerKind kind) =>
      switch (kind) {
        ReminderTriggerKind.absolute => l10n.reminderTriggerAbsolute,
        ReminderTriggerKind.offset => l10n.reminderTriggerOffset,
      };

  static String deliveryStatus(
    AppLocalizations l10n,
    ReminderDeliveryStatus status,
  ) => switch (status) {
    ReminderDeliveryStatus.pending => l10n.reminderStatusPending,
    ReminderDeliveryStatus.scheduled => l10n.reminderStatusScheduled,
    ReminderDeliveryStatus.skipped => l10n.reminderStatusSkipped,
    ReminderDeliveryStatus.failed => l10n.reminderStatusFailed,
  };

  static String diagnostic(
    AppLocalizations l10n,
    ReminderDiagnosticCode code,
  ) => switch (code) {
    ReminderDiagnosticCode.permissionDenied =>
      l10n.reminderDiagnosticPermissionDenied,
    ReminderDiagnosticCode.osQuotaExceeded =>
      l10n.reminderDiagnosticOsQuotaExceeded,
    ReminderDiagnosticCode.exactAlarmUnavailable =>
      l10n.reminderDiagnosticExactAlarmUnavailable,
    ReminderDiagnosticCode.unsupportedActions =>
      l10n.reminderDiagnosticUnsupportedActions,
    ReminderDiagnosticCode.schedulerFailure =>
      l10n.reminderDiagnosticSchedulerFailure,
    ReminderDiagnosticCode.categoryDisabled =>
      l10n.reminderDiagnosticCategoryDisabled,
    ReminderDiagnosticCode.schedulerUnavailable =>
      l10n.reminderDiagnosticSchedulerUnavailable,
    ReminderDiagnosticCode.osNotificationsUnavailable =>
      l10n.reminderDiagnosticOsNotificationsUnavailable,
  };

  /// Parses a persisted diagnostic wire code back to its enum for display, or
  /// null when the code is unknown (forward-compatible).
  static ReminderDiagnosticCode? diagnosticFromWire(String? wire) {
    if (wire == null) {
      return null;
    }
    for (final ReminderDiagnosticCode code in ReminderDiagnosticCode.values) {
      if (code.wire == wire) {
        return code;
      }
    }
    return null;
  }
}
