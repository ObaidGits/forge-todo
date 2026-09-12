import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/core/ui/components/section.dart';
import 'package:forge/core/ui/forge_messenger.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/notifications/application/reminder_command_service.dart';
import 'package:forge/features/notifications/domain/reminder.dart';
import 'package:forge/features/notifications/domain/reminder_diagnostics.dart';
import 'package:forge/features/notifications/presentation/notification_permission_section.dart';
import 'package:forge/features/notifications/presentation/reminder_editor_screen.dart';
import 'package:forge/features/notifications/presentation/reminder_labels.dart';
import 'package:forge/features/notifications/presentation/reminder_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Opens the per-owner reminder manager as a modal bottom sheet, reachable from
/// each task/habit/workout/study/deadline detail flow (R-NOTIFY-001).
Future<void> showRemindersSheet(
  BuildContext context, {
  required ReminderOwnerRef owner,
  required List<ReminderCategory> allowedCategories,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => Padding(
      padding: EdgeInsets.only(
        left: ForgeSpacing.lg,
        right: ForgeSpacing.lg,
        top: ForgeSpacing.sm,
        bottom: MediaQuery.viewInsetsOf(context).bottom + ForgeSpacing.lg,
      ),
      child: ReminderListSection(
        owner: owner,
        allowedCategories: allowedCategories,
      ),
    ),
  );
}

/// A compact affordance that opens the reminder manager for an owner. Detail
/// screens embed this to make reminders reachable (R-NOTIFY-001).
final class RemindersEntryButton extends StatelessWidget {
  const RemindersEntryButton({
    required this.owner,
    required this.allowedCategories,
    super.key,
  });

  final ReminderOwnerRef owner;
  final List<ReminderCategory> allowedCategories;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      onPressed: () => showRemindersSheet(
        context,
        owner: owner,
        allowedCategories: allowedCategories,
      ),
      icon: const Icon(Icons.notifications_outlined),
      label: Text(context.l10n.remindersManage),
    );
  }
}

/// Lists an owner's reminders with an enable toggle and delete, and an
/// "Add reminder" action (R-NOTIFY-001, R-NOTIFY-003, R-NOTIFY-006).
///
/// Every mutation flows through the durable [ReminderCommandService]; the list
/// is re-read from the active local generation after a committed result, so it
/// only ever reflects committed state (R-GEN-005). Each row surfaces the
/// reminder's honest delivery status and last diagnostic (R-NOTIFY-003).
final class ReminderListSection extends ConsumerWidget {
  const ReminderListSection({
    required this.owner,
    required this.allowedCategories,
    super.key,
  });

  final ReminderOwnerRef owner;
  final List<ReminderCategory> allowedCategories;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final bool configured = ref.watch(remindersConfiguredProvider);
    final AsyncValue<List<Reminder>> reminders = ref.watch(
      ownerRemindersProvider(owner),
    );

    final SectionIntents intents = _ReminderSectionIntents(
      onRetry: () => ref.invalidate(ownerRemindersProvider(owner)),
    );

    // Unavailable, loading, error, empty, and populated states compose through
    // the shared Section contract (Tranche B visual migration, `UXR-SCR-003`).
    final SectionViewState sectionState;
    Widget? sectionChild;
    if (!configured) {
      sectionState = SectionViewState(
        title: l10n.remindersTitle,
        kind: SectionKind.empty,
        emptyLabel: l10n.remindersUnavailable,
      );
    } else {
      sectionState = reminders.when(
        loading: () => SectionViewState(title: l10n.remindersTitle),
        error: (Object error, _) => SectionViewState(
          title: l10n.remindersTitle,
          kind: SectionKind.error,
          errorLabel: l10n.errorUnexpected,
          retryLabel: l10n.actionRetry,
        ),
        data: (List<Reminder> list) => list.isEmpty
            ? SectionViewState(
                title: l10n.remindersTitle,
                kind: SectionKind.empty,
                emptyLabel: l10n.remindersEmpty,
              )
            : SectionViewState(title: l10n.remindersTitle, count: list.length),
      );
      sectionChild = reminders.maybeWhen(
        loading: () => const Padding(
          padding: EdgeInsets.all(ForgeSpacing.lg),
          child: Center(child: CircularProgressIndicator()),
        ),
        data: (List<Reminder> list) => list.isEmpty ? null : _list(list),
        orElse: () => null,
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        // Above the list, not inside a row. A blocked permission stops EVERY
        // reminder, so it is a property of the screen rather than of one item —
        // and the per-row diagnostic it replaces only appeared after a reconcile
        // had already failed, which is too late to be useful.
        if (configured) const NotificationPermissionSection(),
        Section(state: sectionState, intents: intents, child: sectionChild),
        const SizedBox(height: ForgeSpacing.sm),
        FilledButton.icon(
          onPressed: configured ? () => _add(context, ref) : null,
          icon: const Icon(Icons.add),
          label: Text(l10n.remindersAdd),
        ),
      ],
    );
  }

  Widget _list(List<Reminder> list) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        for (final Reminder reminder in list)
          _ReminderRow(
            key: ValueKey<String>('reminder-${reminder.id.value}'),
            owner: owner,
            reminder: reminder,
          ),
      ],
    );
  }

  Future<void> _add(BuildContext context, WidgetRef ref) async {
    final bool created = await showReminderEditor(
      context,
      owner: owner,
      allowedCategories: allowedCategories,
    );
    if (created) {
      ref.invalidate(ownerRemindersProvider(owner));
    }
  }
}

final class _ReminderRow extends ConsumerStatefulWidget {
  const _ReminderRow({required this.owner, required this.reminder, super.key});

  final ReminderOwnerRef owner;
  final Reminder reminder;

  @override
  ConsumerState<_ReminderRow> createState() => _ReminderRowState();
}

class _ReminderRowState extends ConsumerState<_ReminderRow> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final Reminder reminder = widget.reminder;
    final ReminderDiagnosticCode? diagnostic =
        ReminderLabels.diagnosticFromWire(reminder.lastDiagnosticCode);

    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(_triggerSummary(context, l10n, reminder)),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '${ReminderLabels.category(l10n, reminder.category)} · '
            '${ReminderLabels.deliveryStatus(l10n, reminder.deliveryStatus)}',
          ),
          if (diagnostic != null)
            Text(
              ReminderLabels.diagnostic(l10n, diagnostic),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      ),
      leading: Switch(
        value: reminder.enabled,
        onChanged: _busy ? null : (bool value) => _setEnabled(value),
      ),
      trailing: IconButton(
        icon: const Icon(Icons.delete_outline),
        tooltip: l10n.reminderDeleteLabel,
        onPressed: _busy ? null : _delete,
      ),
    );
  }

  String _triggerSummary(
    BuildContext context,
    AppLocalizations l10n,
    Reminder reminder,
  ) {
    final ReminderTrigger trigger = reminder.trigger;
    return switch (trigger) {
      AbsoluteLocalTrigger(:final local) => l10n.reminderAt(local.iso),
      OffsetTrigger(:final offsetMinutes) => l10n.reminderBeforeDue(
        offsetMinutes,
      ),
    };
  }

  Future<void> _setEnabled(bool enabled) async {
    final ReminderCommandService? commands = ref.read(
      reminderCommandServiceProvider,
    );
    final ProfileId? profile = ref.read(remindersProfileProvider);
    if (commands == null || profile == null) {
      return;
    }
    setState(() => _busy = true);
    final Result<CommittedCommandResult> result = await commands.setEnabled(
      commandId: ref.read(reminderCommandIdFactoryProvider)(),
      profileId: profile,
      reminderId: widget.reminder.id,
      enabled: enabled,
    );
    // Enabling a reminder is a contextual trigger for the notification
    // permission request, matching the create flow (R-NOTIFY-002). Only after
    // the committed result, and only when turning a reminder on, do we ask; the
    // request is idempotent and no-ops when permission is already resolved.
    if (enabled && result is Success<CommittedCommandResult>) {
      await ref.read(reminderServiceProvider)?.requestPermissionAfterEnable();
    }
    _afterMutation(result);
  }

  Future<void> _delete() async {
    final ReminderCommandService? commands = ref.read(
      reminderCommandServiceProvider,
    );
    final ProfileId? profile = ref.read(remindersProfileProvider);
    if (commands == null || profile == null) {
      return;
    }
    setState(() => _busy = true);
    final Result<CommittedCommandResult> result = await commands.delete(
      commandId: ref.read(reminderCommandIdFactoryProvider)(),
      profileId: profile,
      reminderId: widget.reminder.id,
    );
    _afterMutation(result, deleted: true);
  }

  void _afterMutation(
    Result<CommittedCommandResult> result, {
    bool deleted = false,
  }) {
    if (!mounted) {
      return;
    }
    switch (result) {
      case Success<CommittedCommandResult>():
        // Reflect the change only after the committed result: re-read the list
        // and reconcile the rolling horizon (R-GEN-005, R-NOTIFY-004).
        reconcileAfterCommitWidget(ref);
        ref.invalidate(ownerRemindersProvider(widget.owner));
        if (deleted) {
          showForgeMessage(context, context.l10n.reminderDeletedConfirm);
        }
      case Failed<CommittedCommandResult>():
        setState(() => _busy = false);
        showForgeMessage(
          context,
          context.l10n.reminderSaveFailed,
          tier: ForgeMessageTier.blocking,
        );
    }
  }
}

/// A [SectionIntents] for the reminder manager: it honors only the error-state
/// retry. Adding a reminder is a dedicated primary button, not a heading
/// action, so [actionInvoked]/[collapseToggled] are inert.
final class _ReminderSectionIntents implements SectionIntents {
  const _ReminderSectionIntents({required this.onRetry});

  final VoidCallback onRetry;

  @override
  void actionInvoked() {}

  @override
  void collapseToggled() {}

  @override
  void retryRequested() => onRetry();
}
