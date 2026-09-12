import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/local_date_time.dart';
import 'package:forge/core/ui/forge_messenger.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/notifications/application/notification_settings_writer.dart';
import 'package:forge/features/notifications/domain/notification_settings.dart';
import 'package:forge/features/notifications/domain/reminder.dart';
import 'package:forge/features/notifications/presentation/in_app_due_reminders_section.dart';
import 'package:forge/features/notifications/presentation/reminder_labels.dart';
import 'package:forge/features/notifications/presentation/reminder_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// The quiet-hours and per-category reminder settings surface (R-NOTIFY-006).
///
/// Reached from the Settings hub ("Reminders & notifications"). Edits are held
/// locally and persisted durably on save through the [MutableNotificationSettingsStore];
/// the next reconciliation pass honors the saved value (R-NOTIFY-004). All copy
/// is localized and every control meets the minimum touch-target size.
final class NotificationSettingsScreen extends ConsumerWidget {
  const NotificationSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final bool configured = ref.watch(remindersConfiguredProvider);
    if (!configured) {
      return _Unavailable(message: l10n.remindersUnavailable);
    }
    final AsyncValue<NotificationSettings> settings = ref.watch(
      notificationSettingsProvider,
    );
    return settings.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (Object error, _) => _Unavailable(message: l10n.errorUnexpected),
      data: (NotificationSettings value) => _SettingsForm(initial: value),
    );
  }
}

final class _SettingsForm extends ConsumerStatefulWidget {
  const _SettingsForm({required this.initial});

  final NotificationSettings initial;

  @override
  ConsumerState<_SettingsForm> createState() => _SettingsFormState();
}

class _SettingsFormState extends ConsumerState<_SettingsForm> {
  late bool _quietEnabled;
  late LocalTime _quietStart;
  late LocalTime _quietEnd;
  late Map<ReminderCategory, bool> _categoryEnabled;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final NotificationSettings s = widget.initial;
    _quietEnabled = s.quietHours.enabled;
    _quietStart = s.quietHours.start;
    _quietEnd = s.quietHours.end;
    _categoryEnabled = <ReminderCategory, bool>{
      for (final ReminderCategory c in ReminderCategory.values)
        c: s.isCategoryEnabled(c),
    };
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    return ListView(
      restorationId: 'content-notification-settings',
      padding: const EdgeInsets.all(ForgeSpacing.lg),
      children: <Widget>[
        ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: ForgeSizes.readableContentMaxWidth,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              // On platforms with no OS-notification transport (Windows), the
              // due reminders are surfaced in-app here; this renders nothing on
              // OS-notification platforms (design §17, R-NOTIFY-003).
              const InAppDueRemindersSection(),
              _sectionHeader(context, l10n.notificationSettingsQuietHours),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.notificationSettingsQuietHours),
                subtitle: Text(l10n.notificationSettingsQuietHoursSubtitle),
                value: _quietEnabled,
                onChanged: _saving
                    ? null
                    : (bool value) => setState(() => _quietEnabled = value),
              ),
              if (_quietEnabled)
                Row(
                  children: <Widget>[
                    Expanded(
                      child: _timeTile(
                        context,
                        label: l10n.notificationSettingsQuietStart,
                        value: _quietStart,
                        onPick: (LocalTime t) =>
                            setState(() => _quietStart = t),
                      ),
                    ),
                    const SizedBox(width: ForgeSpacing.sm),
                    Expanded(
                      child: _timeTile(
                        context,
                        label: l10n.notificationSettingsQuietEnd,
                        value: _quietEnd,
                        onPick: (LocalTime t) => setState(() => _quietEnd = t),
                      ),
                    ),
                  ],
                ),
              const SizedBox(height: ForgeSpacing.md),
              const Divider(),
              _sectionHeader(context, l10n.notificationSettingsCategories),
              Text(
                l10n.notificationSettingsCategoriesSubtitle,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              for (final ReminderCategory c in ReminderCategory.values)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(ReminderLabels.category(l10n, c)),
                  value: _categoryEnabled[c] ?? true,
                  onChanged: _saving
                      ? null
                      : (bool value) =>
                            setState(() => _categoryEnabled[c] = value),
                ),
              const SizedBox(height: ForgeSpacing.lg),
              FilledButton.icon(
                onPressed: _saving ? null : _save,
                icon: _saving
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.save_outlined),
                label: Text(l10n.notificationSettingsSave),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _sectionHeader(BuildContext context, String label) => Padding(
    padding: const EdgeInsets.only(
      top: ForgeSpacing.sm,
      bottom: ForgeSpacing.xxs,
    ),
    child: Semantics(
      header: true,
      child: Text(label, style: Theme.of(context).textTheme.titleMedium),
    ),
  );

  Widget _timeTile(
    BuildContext context, {
    required String label,
    required LocalTime value,
    required ValueChanged<LocalTime> onPick,
  }) {
    return OutlinedButton(
      onPressed: _saving
          ? null
          : () async {
              final TimeOfDay? picked = await showTimePicker(
                context: context,
                initialTime: TimeOfDay(hour: value.hour, minute: value.minute),
              );
              if (picked != null) {
                onPick(LocalTime(picked.hour, picked.minute));
              }
            },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(label, style: Theme.of(context).textTheme.labelSmall),
          Text(
            TimeOfDay(hour: value.hour, minute: value.minute).format(context),
          ),
        ],
      ),
    );
  }

  Future<void> _save() async {
    final MutableNotificationSettingsStore? store = ref.read(
      notificationSettingsStoreProvider,
    );
    final ProfileId? profile = ref.read(remindersProfileProvider);
    if (store == null || profile == null) {
      return;
    }
    setState(() => _saving = true);
    final NotificationSettings next = widget.initial.copyWith(
      quietHours: QuietHours(
        enabled: _quietEnabled,
        start: _quietStart,
        end: _quietEnd,
      ),
      categoryEnabled: Map<ReminderCategory, bool>.of(_categoryEnabled),
    );
    try {
      await store.save(profile.value, next);
      // Reflect the change only after the durable save: reconcile the horizon
      // and re-read settings (R-NOTIFY-004, R-NOTIFY-006).
      reconcileAfterCommitWidget(ref);
      ref.invalidate(notificationSettingsProvider);
      if (mounted) {
        showForgeMessage(context, context.l10n.notificationSettingsSaved);
      }
    } on Object {
      if (mounted) {
        showForgeMessage(
          context,
          context.l10n.notificationSettingsSaveFailed,
          tier: ForgeMessageTier.blocking,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }
}

final class _Unavailable extends StatelessWidget {
  const _Unavailable({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(ForgeSpacing.xl),
        child: Text(message, textAlign: TextAlign.center),
      ),
    );
  }
}
