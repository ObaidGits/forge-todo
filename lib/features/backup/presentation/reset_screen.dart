/// Delete data & reset (R-BACKUP-004).
///
/// The most destructive surface in the app. Three principles shape it:
///
/// **Scopes are independent and never implicit.** Deleting backups must not erase
/// data, and erasing data must not silently destroy the backups that could undo it.
/// Each is its own tick, and the screen states which ones are NOT selected.
///
/// **The safe choice is the easy one.** Confirmation cancels by default, the
/// cancelling button says what it preserves ("Keep my data") rather than "Cancel",
/// and the irreversible reset additionally requires typing a word — a destructive
/// action reachable by one stray tap is a bug waiting to be reported as data loss.
///
/// **It never overstates what it achieved.** Deleting backups is a crypto-shred:
/// copies the user moved elsewhere still exist as files, and the copy says so. A
/// cloud erase needs a signed-in session, so when one is missing the screen says
/// when it will happen instead of implying it is done.
library;

import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/backup/domain/pending_reset.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// What the screen renders. Held by the page, which owns the side effects.
final class ResetScreenState {
  const ResetScreenState({
    required this.backupCount,
    required this.cloudAvailable,
    this.busy = false,
    this.completedMessage,
    this.errorMessage,
  });

  /// How many automatic backups exist. Zero hides the delete action and turns the
  /// reset warning from "recoverable" into "cannot be undone".
  final int backupCount;

  /// Whether an account is linked. False hides the cloud scope rather than offering
  /// a deletion that cannot happen.
  final bool cloudAvailable;

  final bool busy;
  final String? completedMessage;
  final String? errorMessage;
}

/// The actions the screen can ask for.
abstract interface class ResetScreenIntents {
  /// Destroys the automatic backups now. Safe to do live: no open handle is
  /// involved, unlike the database.
  Future<void> deleteBackups();

  /// Records [scopes] and closes the app so the erase can run before the database
  /// is opened on the next launch.
  Future<void> requestReset(ResetScopes scopes);
}

final class ResetScreen extends StatefulWidget {
  const ResetScreen({
    required this.state,
    required this.intents,
    this.folderSection,
    super.key,
  });

  final ResetScreenState state;
  final ResetScreenIntents intents;

  /// The backup-folder grant control, injected so this screen stays a pure
  /// function of its state and does not reach for a provider.
  final Widget? folderSection;

  @override
  State<ResetScreen> createState() => _ResetScreenState();
}

class _ResetScreenState extends State<ResetScreen> {
  bool _eraseLocalData = true;
  bool _eraseBackups = false;
  bool _eraseCloud = false;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final ResetScreenState state = widget.state;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.settingsResetTitle)),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(ForgeSpacing.md),
          children: <Widget>[
            Text(l10n.resetIntro, style: theme.textTheme.bodyMedium),
            const SizedBox(height: ForgeSpacing.lg),
            if (state.completedMessage != null)
              _Banner(
                key: const Key('reset-completed-banner'),
                message: state.completedMessage!,
                icon: Icons.check_circle_outline,
                background: colors.secondaryContainer,
                foreground: colors.onSecondaryContainer,
              ),
            if (state.errorMessage != null)
              _Banner(
                key: const Key('reset-error-banner'),
                message: state.errorMessage!,
                icon: Icons.error_outline,
                background: colors.errorContainer,
                foreground: colors.onErrorContainer,
              ),
            // The folder grant sits ABOVE the deletion actions: it is the reason
            // backups exist to delete on Android, and a user who has not granted
            // one should learn that before being offered a delete.
            widget.folderSection ?? const SizedBox.shrink(),
            _Card(
              title: l10n.resetBackupsTitle,
              body: l10n.resetBackupsBody,
              child: state.backupCount == 0
                  ? Text(
                      l10n.resetBackupsNone,
                      key: const Key('reset-no-backups'),
                      style: theme.textTheme.bodySmall,
                    )
                  : Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton.icon(
                        key: const Key('reset-delete-backups'),
                        onPressed: state.busy ? null : _confirmDeleteBackups,
                        icon: const Icon(Icons.delete_outline),
                        label: Text(l10n.resetBackupsAction),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: colors.error,
                        ),
                      ),
                    ),
            ),
            const SizedBox(height: ForgeSpacing.md),
            _Card(
              title: l10n.resetAppDataTitle,
              body: l10n.resetAppDataBody,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  CheckboxListTile(
                    key: const Key('reset-scope-local-data'),
                    value: _eraseLocalData,
                    onChanged: state.busy
                        ? null
                        : (bool? on) =>
                              setState(() => _eraseLocalData = on ?? false),
                    title: Text(l10n.resetScopeLocalData),
                    contentPadding: EdgeInsets.zero,
                  ),
                  CheckboxListTile(
                    key: const Key('reset-scope-backups'),
                    value: _eraseBackups,
                    onChanged: state.busy || state.backupCount == 0
                        ? null
                        : (bool? on) =>
                              setState(() => _eraseBackups = on ?? false),
                    title: Text(l10n.resetScopeLocalBackups),
                    contentPadding: EdgeInsets.zero,
                  ),
                  if (state.cloudAvailable)
                    CheckboxListTile(
                      key: const Key('reset-scope-cloud'),
                      value: _eraseCloud,
                      onChanged: state.busy
                          ? null
                          : (bool? on) =>
                                setState(() => _eraseCloud = on ?? false),
                      title: Text(l10n.resetScopeCloudCopy),
                      subtitle: Text(l10n.resetScopeCloudCopyHint),
                      contentPadding: EdgeInsets.zero,
                    )
                  else
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: ForgeSpacing.xs,
                      ),
                      child: Text(
                        l10n.resetScopeCloudUnavailable,
                        key: const Key('reset-cloud-unavailable'),
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                  const SizedBox(height: ForgeSpacing.xs),
                  // Recoverability is the single most important fact here, so it is
                  // stated for whichever case applies rather than left implied.
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Icon(
                        state.backupCount == 0 || _eraseBackups
                            ? Icons.warning_amber_outlined
                            : Icons.info_outline,
                        size: 18,
                        color: state.backupCount == 0 || _eraseBackups
                            ? colors.error
                            : colors.onSurfaceVariant,
                      ),
                      const SizedBox(width: ForgeSpacing.xs),
                      Expanded(
                        child: Text(
                          state.backupCount == 0 || _eraseBackups
                              ? l10n.resetNoBackupsWarning
                              : l10n.resetKeepBackupsNote,
                          key: const Key('reset-recoverability-note'),
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: ForgeSpacing.xs),
                  Text(
                    l10n.resetRestartRequired,
                    style: theme.textTheme.bodySmall,
                  ),
                  const SizedBox(height: ForgeSpacing.sm),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton.icon(
                      key: const Key('reset-app-data'),
                      onPressed: state.busy || !_anyScopeSelected
                          ? null
                          : _confirmReset,
                      icon: const Icon(Icons.delete_forever_outlined),
                      label: Text(l10n.resetAppDataAction),
                      style: FilledButton.styleFrom(
                        backgroundColor: colors.error,
                        foregroundColor: colors.onError,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  bool get _anyScopeSelected => _eraseLocalData || _eraseBackups || _eraseCloud;

  Future<void> _confirmDeleteBackups() async {
    final AppLocalizations l10n = context.l10n;
    final bool ok = await _confirm(
      title: l10n.resetConfirmTitle,
      body: l10n.resetBackupsBody,
      requireTypedWord: false,
    );
    if (ok) {
      await widget.intents.deleteBackups();
    }
  }

  Future<void> _confirmReset() async {
    final AppLocalizations l10n = context.l10n;
    final bool ok = await _confirm(
      title: l10n.resetConfirmTitle,
      body: '${l10n.resetAppDataBody}\n\n${l10n.resetRestartRequired}',
      // Typing a word is required only for the irreversible one. Asking for it on
      // every action would train the user to type it without reading.
      requireTypedWord: true,
    );
    if (ok) {
      await widget.intents.requestReset(
        ResetScopes(
          localData: _eraseLocalData,
          localBackups: _eraseBackups,
          cloudCopy: _eraseCloud,
        ),
      );
    }
  }

  Future<bool> _confirm({
    required String title,
    required String body,
    required bool requireTypedWord,
  }) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => _ConfirmDialog(
        title: title,
        body: body,
        requireTypedWord: requireTypedWord,
      ),
    );
    // Dismissing the dialog is a refusal, not a confirmation.
    return confirmed ?? false;
  }
}

final class _ConfirmDialog extends StatefulWidget {
  const _ConfirmDialog({
    required this.title,
    required this.body,
    required this.requireTypedWord,
  });

  final String title;
  final String body;
  final bool requireTypedWord;

  @override
  State<_ConfirmDialog> createState() => _ConfirmDialogState();
}

class _ConfirmDialogState extends State<_ConfirmDialog> {
  final TextEditingController _typed = TextEditingController();

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ColorScheme colors = Theme.of(context).colorScheme;
    final bool unlocked =
        !widget.requireTypedWord ||
        _typed.text.trim() == l10n.resetTypeToConfirmWord;

    return AlertDialog(
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(widget.body),
          if (widget.requireTypedWord) ...<Widget>[
            const SizedBox(height: ForgeSpacing.md),
            TextField(
              key: const Key('reset-typed-confirmation'),
              controller: _typed,
              autofocus: true,
              decoration: InputDecoration(
                labelText: l10n.resetTypeToConfirm,
                border: const OutlineInputBorder(),
              ),
              onChanged: (String _) => setState(() {}),
            ),
          ],
        ],
      ),
      actions: <Widget>[
        TextButton(
          key: const Key('reset-cancel'),
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l10n.resetConfirmCancel),
        ),
        FilledButton(
          key: const Key('reset-confirm'),
          onPressed: unlocked ? () => Navigator.of(context).pop(true) : null,
          style: FilledButton.styleFrom(
            backgroundColor: colors.error,
            foregroundColor: colors.onError,
          ),
          child: Text(l10n.resetConfirmAction),
        ),
      ],
    );
  }
}

final class _Card extends StatelessWidget {
  const _Card({required this.title, required this.body, required this.child});

  final String title;
  final String body;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(ForgeSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(title, style: theme.textTheme.titleMedium),
            const SizedBox(height: ForgeSpacing.xs),
            Text(body, style: theme.textTheme.bodyMedium),
            const SizedBox(height: ForgeSpacing.sm),
            child,
          ],
        ),
      ),
    );
  }
}

final class _Banner extends StatelessWidget {
  const _Banner({
    required this.message,
    required this.icon,
    required this.background,
    required this.foreground,
    super.key,
  });

  final String message;
  final IconData icon;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: ForgeSpacing.md),
    child: Container(
      padding: const EdgeInsets.all(ForgeSpacing.sm),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(ForgeRadii.control),
      ),
      child: Row(
        children: <Widget>[
          Icon(icon, color: foreground, size: 20),
          const SizedBox(width: ForgeSpacing.xs),
          Expanded(
            child: Text(message, style: TextStyle(color: foreground)),
          ),
        ],
      ),
    ),
  );
}
