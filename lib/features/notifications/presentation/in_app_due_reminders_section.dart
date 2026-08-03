import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/notifications/application/reminder_service.dart';
import 'package:forge/features/notifications/presentation/reminder_labels.dart';
import 'package:forge/features/notifications/presentation/reminder_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// The in-app due-reminders list surfaced on platforms with no OS-notification
/// transport (Windows; design §17, R-NOTIFY-003).
///
/// Because Windows has no OS-notification transport, Forge surfaces reminders
/// that have come due in this list instead. The list is derived from committed,
/// encrypted-store state through the scheduling service, so it is always
/// available offline and reflects the last reconciled state (R-GEN-001). It
/// renders nothing on platforms that do deliver OS notifications, so
/// Android/iOS/Linux/macOS are unaffected.
final class InAppDueRemindersSection extends ConsumerWidget {
  const InAppDueRemindersSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bool inAppOnly = ref.watch(remindersInAppOnlyProvider);
    final bool configured = ref.watch(remindersConfiguredProvider);
    if (!inAppOnly || !configured) {
      return const SizedBox.shrink();
    }

    final AppLocalizations l10n = context.l10n;
    final AsyncValue<List<DueReminder>> due = ref.watch(dueRemindersProvider);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Semantics(
          header: true,
          child: Text(
            l10n.inAppRemindersTitle,
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        const SizedBox(height: ForgeSpacing.xxs),
        Text(
          l10n.inAppRemindersDescription,
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: ForgeSpacing.sm),
        due.when(
          loading: () => const Padding(
            padding: EdgeInsets.all(ForgeSpacing.lg),
            child: Center(child: CircularProgressIndicator()),
          ),
          error: (Object error, _) => Padding(
            padding: const EdgeInsets.symmetric(vertical: ForgeSpacing.md),
            child: Text(l10n.errorUnexpected),
          ),
          data: (List<DueReminder> list) => _list(context, l10n, list),
        ),
      ],
    );
  }

  Widget _list(
    BuildContext context,
    AppLocalizations l10n,
    List<DueReminder> list,
  ) {
    if (list.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: ForgeSpacing.md),
        child: Text(l10n.inAppRemindersEmpty),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        for (final DueReminder due in list)
          ListTile(
            key: ValueKey<String>('due-reminder-${due.reminder.id.value}'),
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.notifications_active_outlined),
            title: Text(ReminderLabels.category(l10n, due.reminder.category)),
            subtitle: Text(l10n.inAppReminderDue(_formatDue(due.dueAtUtc))),
          ),
      ],
    );
  }

  /// Formats a due instant (UTC micros) as a local, human-readable timestamp.
  /// Kept deterministic and locale-agnostic (minute precision) so the list is
  /// stable across rebuilds and tests.
  String _formatDue(int dueAtUtc) {
    final DateTime local = DateTime.fromMicrosecondsSinceEpoch(
      dueAtUtc,
      isUtc: true,
    ).toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}';
  }
}
