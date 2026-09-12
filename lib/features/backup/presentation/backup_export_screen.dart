import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/backup/application/backup_export.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Transient state of an in-progress backup export.
enum BackupExportStatus { idle, running, done, failed }

/// The pure backup export surface (`R-BACKUP-001`).
///
/// Deliberately **not** a dialog. Export is not a confirmation, it is a task with
/// a decision in it: the user has to choose a passphrase that nothing else can
/// recover. That warning needs room to be read, and the fields need room to be
/// checked, so this is a routed surface with the consequence stated *before* the
/// inputs rather than a cramped modal.
///
/// It owns no data access. The routed page binds it to the
/// [BackupExportService] port, so this widget is testable without a store, a
/// filesystem, or crypto.
final class BackupExportScreen extends StatefulWidget {
  const BackupExportScreen({
    required this.onExport,
    this.status = BackupExportStatus.idle,
    this.available = true,
    this.failureReason,
    this.summary,
    this.onOpenRecoveryCenter,
    this.onSaveCopy,
    super.key,
  });

  /// Invoked with the validated passphrase when the user starts an export.
  final void Function(String passphrase) onExport;

  final BackupExportStatus status;

  /// False when the export port is not wired in this build, in which case the
  /// surface says so rather than offering a button that cannot work.
  final bool available;

  /// The failure to explain when [status] is [BackupExportStatus.failed].
  final BackupExportFailureReason? failureReason;

  /// The archive produced when [status] is [BackupExportStatus.done].
  final BackupExportSummary? summary;

  /// Opens the Recovery Center so the user can see the archive listed. Null hides
  /// the action.
  final VoidCallback? onOpenRecoveryCenter;

  /// Copies the exported archive into storage the user chooses. Null when the
  /// platform has no document chooser, in which case the action is not offered.
  final VoidCallback? onSaveCopy;

  @override
  State<BackupExportScreen> createState() => _BackupExportScreenState();
}

class _BackupExportScreenState extends State<BackupExportScreen> {
  final TextEditingController _passphrase = TextEditingController();
  final TextEditingController _confirmation = TextEditingController();

  /// Set only after a submit attempt, so the user is not scolded for a
  /// half-typed passphrase while still typing it.
  BackupPassphraseIssue? _issue;
  bool _submitted = false;

  @override
  void initState() {
    super.initState();
    // Re-validating on every keystroke *after* a failed submit lets the message
    // clear as soon as the input becomes acceptable.
    _passphrase.addListener(_revalidate);
    _confirmation.addListener(_revalidate);
  }

  @override
  void dispose() {
    _passphrase
      ..removeListener(_revalidate)
      ..dispose();
    _confirmation
      ..removeListener(_revalidate)
      ..dispose();
    super.dispose();
  }

  void _revalidate() {
    if (!_submitted) {
      return;
    }
    final BackupPassphraseIssue? next = BackupPassphrasePolicy.validate(
      _passphrase.text,
      confirmation: _confirmation.text,
    );
    if (next != _issue) {
      setState(() => _issue = next);
    }
  }

  void _submit() {
    final BackupPassphraseIssue? issue = BackupPassphrasePolicy.validate(
      _passphrase.text,
      confirmation: _confirmation.text,
    );
    setState(() {
      _submitted = true;
      _issue = issue;
    });
    if (issue != null) {
      return;
    }
    widget.onExport(_passphrase.text);
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final bool busy = widget.status == BackupExportStatus.running;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.backupExportTitle)),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: ForgeSizes.formMaxWidth,
            ),
            child: ListView(
              padding: const EdgeInsets.all(ForgeSpacing.lg),
              children: <Widget>[
                Text(l10n.backupExportIntro, style: theme.textTheme.bodyLarge),
                const SizedBox(height: ForgeSpacing.md),
                // The irreversible consequence is stated before the fields, not
                // under the button: a user who scrolls straight to "Create
                // backup" has still read it.
                _PassphraseWarning(message: l10n.backupExportPassphraseWarning),
                const SizedBox(height: ForgeSpacing.md),
                _StatusBanner(
                  status: widget.status,
                  failureReason: widget.failureReason,
                  summary: widget.summary,
                ),
                if (!widget.available) ...<Widget>[
                  Text(
                    l10n.backupExportUnavailable,
                    style: theme.textTheme.bodyMedium,
                  ),
                  const SizedBox(height: ForgeSpacing.md),
                ],
                TextField(
                  controller: _passphrase,
                  enabled: widget.available && !busy,
                  obscureText: true,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: l10n.backupExportPassphraseLabel,
                    helperText: l10n.backupExportPassphraseHint(
                      BackupPassphrasePolicy.minimumLength,
                    ),
                    // Only the length/emptiness issues belong on this field; a
                    // mismatch is the confirmation field's problem.
                    errorText: _issue == BackupPassphraseIssue.mismatch
                        ? null
                        : _issueMessage(l10n, _issue),
                  ),
                ),
                const SizedBox(height: ForgeSpacing.md),
                TextField(
                  controller: _confirmation,
                  enabled: widget.available && !busy,
                  obscureText: true,
                  decoration: InputDecoration(
                    labelText: l10n.backupExportPassphraseConfirmLabel,
                    errorText: _issue == BackupPassphraseIssue.mismatch
                        ? l10n.backupExportIssueMismatch
                        : null,
                  ),
                  onSubmitted: (String _) => _submit(),
                ),
                const SizedBox(height: ForgeSpacing.lg),
                FilledButton.icon(
                  onPressed: widget.available && !busy ? _submit : null,
                  icon: busy
                      ? const SizedBox.square(
                          dimension: ForgeSpacing.md,
                          child: CircularProgressIndicator(
                            strokeWidth: ForgeBorders.focus,
                          ),
                        )
                      : const Icon(Icons.save_outlined),
                  label: Text(l10n.backupExportAction),
                ),
                // Getting the archive off the device is what makes the backup
                // survive a reinstall, so it leads the post-export actions.
                if (widget.status == BackupExportStatus.done &&
                    widget.onSaveCopy != null) ...<Widget>[
                  const SizedBox(height: ForgeSpacing.sm),
                  FilledButton.tonalIcon(
                    key: const ValueKey<String>('backup-save-copy'),
                    onPressed: widget.onSaveCopy,
                    icon: const Icon(Icons.drive_file_move_outlined),
                    label: Text(l10n.backupExportSaveCopy),
                  ),
                ],
                if (widget.status == BackupExportStatus.done &&
                    widget.onOpenRecoveryCenter != null) ...<Widget>[
                  const SizedBox(height: ForgeSpacing.sm),
                  TextButton.icon(
                    onPressed: widget.onOpenRecoveryCenter,
                    icon: const Icon(Icons.settings_backup_restore),
                    label: Text(l10n.backupExportOpenRecovery),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  String? _issueMessage(AppLocalizations l10n, BackupPassphraseIssue? issue) =>
      switch (issue) {
        null => null,
        BackupPassphraseIssue.empty => l10n.backupExportIssueEmpty,
        BackupPassphraseIssue.tooShort => l10n.backupExportIssueTooShort(
          BackupPassphrasePolicy.minimumLength,
        ),
        BackupPassphraseIssue.mismatch => l10n.backupExportIssueMismatch,
      };
}

/// The "nothing else can open it" notice.
///
/// Carries an icon, a container, and text; the warning is never conveyed by
/// colour alone (`NFR-A11Y-003`), and high contrast adds the mandatory outline
/// (`UXR-TKN-009`).
final class _PassphraseWarning extends StatelessWidget {
  const _PassphraseWarning({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final ForgeHighContrastOutline? outline = MediaQuery.highContrastOf(context)
        ? ForgeHighContrastOutline.of(colors)
        : null;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.errorContainer,
        borderRadius: BorderRadius.circular(ForgeRadii.card),
        border: outline == null
            ? null
            : Border.all(color: outline.color, width: outline.width),
      ),
      child: Padding(
        padding: const EdgeInsets.all(ForgeSpacing.md),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            ExcludeSemantics(
              child: Icon(Icons.key_outlined, color: colors.onErrorContainer),
            ),
            const SizedBox(width: ForgeSpacing.sm),
            Expanded(
              child: Text(
                message,
                style: TextStyle(color: colors.onErrorContainer),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

final class _StatusBanner extends StatelessWidget {
  const _StatusBanner({
    required this.status,
    required this.failureReason,
    required this.summary,
  });

  final BackupExportStatus status;
  final BackupExportFailureReason? failureReason;
  final BackupExportSummary? summary;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ColorScheme colors = Theme.of(context).colorScheme;
    final bool highContrast = MediaQuery.highContrastOf(context);
    final (String, IconData, Color, Color)? banner = switch (status) {
      BackupExportStatus.idle => null,
      BackupExportStatus.running => (
        l10n.backupExportRunning,
        Icons.sync,
        colors.secondaryContainer,
        colors.onSecondaryContainer,
      ),
      // Names the archive AND says what still has to happen to it. A backup that
      // only ever lives in app storage is deleted with the app, so "saved"
      // on its own overstates how safe the data is.
      BackupExportStatus.done => (
        '${l10n.backupExportDone(summary?.fileName ?? '')} '
            '${l10n.backupExportCopyOffDevice}',
        Icons.check_circle_outline,
        colors.secondaryContainer,
        colors.onSecondaryContainer,
      ),
      BackupExportStatus.failed => (
        _failureMessage(l10n),
        Icons.error_outline,
        colors.errorContainer,
        colors.onErrorContainer,
      ),
    };
    if (banner == null) {
      return const SizedBox.shrink();
    }
    final (String message, IconData icon, Color background, Color foreground) =
        banner;
    final ForgeHighContrastOutline? outline = highContrast
        ? ForgeHighContrastOutline.of(colors)
        : null;
    return Padding(
      padding: const EdgeInsets.only(bottom: ForgeSpacing.md),
      child: Semantics(
        liveRegion: true,
        container: true,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(ForgeRadii.card),
            border: outline == null
                ? null
                : Border.all(color: outline.color, width: outline.width),
          ),
          child: Padding(
            padding: const EdgeInsets.all(ForgeSpacing.md),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                ExcludeSemantics(child: Icon(icon, color: foreground)),
                const SizedBox(width: ForgeSpacing.sm),
                Expanded(
                  child: Text(message, style: TextStyle(color: foreground)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Every failure message ends by stating that the user's data is unchanged.
  /// Export only reads, so that is a fact worth saying rather than leaving the
  /// user to wonder whether a failed backup damaged something.
  String _failureMessage(AppLocalizations l10n) => switch (failureReason) {
    BackupExportFailureReason.noActiveGeneration =>
      l10n.backupExportFailedNoStore,
    BackupExportFailureReason.writeFailed => l10n.backupExportFailedWrite,
    // A weak passphrase never reaches this banner — it is caught inline on the
    // field before any export runs — so it falls in with the snapshot message.
    _ => l10n.backupExportFailedSnapshot,
  };
}
