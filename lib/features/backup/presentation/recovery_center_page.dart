import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/ui/components/destructive_preview.dart';
import 'package:forge/core/ui/components/state_view.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/backup/application/recovery_center.dart';
import 'package:forge/features/backup/domain/document_transfer.dart';
import 'package:forge/features/backup/presentation/backup_providers.dart';
import 'package:forge/features/backup/presentation/recovery_center_screen.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// The routed, composed Recovery Center.
///
/// This is the thin stateful shell that binds the pure [RecoveryCenterScreen]
/// to the application [RecoveryCenter] port (R-BACKUP-003, R-BACKUP-004). It
/// loads the available recovery points, and — because a restore replaces the
/// data currently on this device with the backup contents — it gates the
/// high-impact replace-restore behind the shared [DestructivePreview] before it
/// prompts for the backup passphrase and drives the existing staged generation
/// restore through the port (`UXR-SAFE-002`). It never forks that machinery and
/// never resets keys or data. When the port is not wired in this build, it
/// shows the screen's honest empty state instead of blanking (`UXR-SCR-009`).
///
/// The destructive flow follows the pattern
/// `requested → preview → confirm → committing → committed/report → failure
/// with unchanged live state`: the preview names the selected backup, the
/// replace consequence, the automatic-safety-backup implication, and that the
/// current data can be restored back; Cancel is the initial focus and default
/// keyboard action; and any restore failure leaves (or rolls back to) the live
/// generation active.
final class RecoveryCenterPage extends ConsumerStatefulWidget {
  const RecoveryCenterPage({super.key});

  @override
  ConsumerState<RecoveryCenterPage> createState() => _RecoveryCenterPageState();
}

class _RecoveryCenterPageState extends ConsumerState<RecoveryCenterPage> {
  List<RecoveryPoint> _points = const <RecoveryPoint>[];
  RecoveryCenterStatus _status = RecoveryCenterStatus.idle;
  String? _busyPointId;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    // Defer to after first frame so the provider scope is ready and any error
    // surfaces against a live context.
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final RecoveryCenter? center = ref.read(recoveryCenterProvider);
    if (center == null) {
      if (mounted) {
        setState(() {
          _points = const <RecoveryPoint>[];
          _loading = false;
        });
      }
      return;
    }
    try {
      final List<RecoveryPoint> points = await center.listRecoveryPoints();
      if (mounted) {
        setState(() {
          _points = points;
          _loading = false;
        });
      }
    } on Object {
      if (mounted) {
        setState(() {
          _points = const <RecoveryPoint>[];
          _loading = false;
        });
      }
    }
  }

  Future<void> _onRestore(RecoveryPoint point) async {
    final RecoveryCenter? center = ref.read(recoveryCenterProvider);
    if (center == null || _status == RecoveryCenterStatus.restoring) {
      return;
    }
    // Replace-restore is high-impact: gate it behind the shared destructive
    // preview before anything is touched (`UXR-SAFE-002`). Cancel is the safe
    // default; nothing is read or written until the user explicitly confirms.
    final bool confirmed = await _confirmReplaceRestore(point);
    if (!confirmed || !mounted) {
      return;
    }
    final String? passphrase = await _promptPassphrase();
    if (passphrase == null || !mounted) {
      // The user cancelled; nothing is touched.
      return;
    }
    setState(() {
      _status = RecoveryCenterStatus.restoring;
      _busyPointId = point.id;
    });
    try {
      await center.restore(point: point, passphrase: utf8.encode(passphrase));
      if (mounted) {
        setState(() {
          _status = RecoveryCenterStatus.restored;
          _busyPointId = null;
        });
      }
      await _load();
    } on Object {
      // Every restore failure is non-destructive: the live generation stays
      // (or is rolled back to) active. Surface the calm failure banner.
      if (mounted) {
        setState(() {
          _status = RecoveryCenterStatus.failed;
          _busyPointId = null;
        });
      }
    }
  }

  /// Restores from an archive the user picks from outside the app's own storage.
  ///
  /// This is the path that actually matters after a reinstall: the app's own
  /// directories are wiped with the package, so the only archive that can still
  /// exist is one the user kept elsewhere. The Recovery Center's empty state has
  /// always offered to "open a backup file" — until now there was no picker behind
  /// that sentence.
  ///
  /// It runs the same staged restore as a listed point: authenticated validation,
  /// verification in an unexposed generation, one atomic switch, rollback on
  /// failure. Only the source of the bytes differs.
  Future<void> _onOpenFile() async {
    final RecoveryCenter? center = ref.read(recoveryCenterProvider);
    final DocumentTransfer transfer = ref.read(documentTransferProvider);
    if (center == null || _status == RecoveryCenterStatus.restoring) {
      return;
    }
    final List<int>? archive;
    try {
      archive = await transfer.open(
        mimeTypes: const <String>['application/octet-stream'],
      );
    } on DocumentTransferException {
      if (mounted) {
        setState(() => _status = RecoveryCenterStatus.failed);
      }
      return;
    }
    // Cancelling the chooser is a normal outcome, not a failure.
    if (archive == null || !mounted) {
      return;
    }
    final bool confirmed = await _confirmReplaceRestore(
      RecoveryPoint(
        id: _openedFilePointId,
        label: context.l10n.recoveryCenterOpenedFileLabel,
        source: RecoverySource.userBackup,
        sizeBytes: archive.length,
      ),
    );
    if (!confirmed || !mounted) {
      return;
    }
    final String? passphrase = await _promptPassphrase();
    if (passphrase == null || !mounted) {
      return;
    }
    setState(() {
      _status = RecoveryCenterStatus.restoring;
      _busyPointId = _openedFilePointId;
    });
    try {
      await center.restoreArchive(
        archive: archive,
        passphrase: utf8.encode(passphrase),
      );
      if (mounted) {
        setState(() {
          _status = RecoveryCenterStatus.restored;
          _busyPointId = null;
        });
      }
      await _load();
    } on Object {
      // Non-destructive by construction: the live generation stays (or is rolled
      // back to) active.
      if (mounted) {
        setState(() {
          _status = RecoveryCenterStatus.failed;
          _busyPointId = null;
        });
      }
    }
  }

  /// A synthetic point id for an archive that came from the document chooser, so
  /// the busy state can be tracked without it appearing in the scanned list.
  static const String _openedFilePointId = 'opened-file';

  /// Shows the shared [DestructivePreview] for the replace-restore and resolves
  /// to `true` only when the user explicitly confirms (`UXR-SAFE-002`).
  Future<bool> _confirmReplaceRestore(RecoveryPoint point) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) =>
          _ReplaceRestoreDialog(point: point),
    );
    return confirmed ?? false;
  }

  Future<String?> _promptPassphrase() {
    return showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => const _PassphraseDialog(),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      final AppLocalizations l10n = context.l10n;
      return Scaffold(
        appBar: AppBar(title: Text(l10n.recoveryCenterTitle)),
        body: SafeArea(
          child: StateView(
            autofocus: false,
            state: StateViewState(
              kind: StateViewKind.loading,
              title: l10n.recoveryCenterTitle,
              explanation: l10n.recoveryCenterPointsHeader,
              hasLocalProjection: true,
            ),
            intents: const _InertStateIntents(),
          ),
        ),
      );
    }
    return RecoveryCenterScreen(
      points: _points,
      onRestore: _onRestore,
      // Offered only where the platform has a document chooser.
      onOpenFile: ref.watch(documentTransferProvider).isSupported
          ? () => unawaited(_onOpenFile())
          : null,
      status: _status,
      busyPointId: _busyPointId,
    );
  }
}

/// The replace-restore destructive preview host. Hosts the shared
/// [DestructivePreview] in a modal and pops `true` on confirm, `false` on
/// cancel. Confirmation is a simple explicit press (the affected record counts
/// live inside the still-encrypted archive and are only known after the
/// passphrase is entered, so they are honestly omitted here rather than
/// guessed). Cancel is initial focus and the Escape default via the component.
final class _ReplaceRestoreDialog extends StatelessWidget {
  const _ReplaceRestoreDialog({required this.point});

  final RecoveryPoint point;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    return Dialog(
      child: Padding(
        padding: const EdgeInsets.all(ForgeSpacing.lg),
        child: DestructivePreview(
          state: DestructivePreviewState(
            actionLabel: l10n.recoveryCenterReplaceAction,
            kind: DestructivePreviewKind.ready,
            title: l10n.recoveryCenterReplaceTitle,
            consequences: <String>[
              l10n.recoveryCenterReplaceSelected(point.label),
              l10n.recoveryCenterReplaceConsequence,
            ],
            // Stated as irreversible, because it is. The previous claim was that
            // the current data is "saved as an automatic safety backup" and could
            // be restored from it — no code writes such an archive, and the
            // `safetyBackup` recovery source can never be listed (the scan matches
            // archive files, while the only automatic safety copies the app makes
            // are schema-migration *directories*). Promising an undo that does not
            // exist is worse than stating the action is final.
            undoAvailable: false,
            noUndoLabel: l10n.recoveryCenterReplaceNoUndo,
            backupImplication: l10n.recoveryCenterReplaceBackupImplication,
            confirmLabel: l10n.recoveryCenterReplaceAction,
            cancelLabel: l10n.dialogCancel,
          ),
          intents: _ReplaceRestoreIntents(context),
        ),
      ),
    );
  }
}

/// Routes the [DestructivePreview] intents to the modal result. Confirmation is
/// simple, so the text-changed intent is inert.
final class _ReplaceRestoreIntents implements DestructivePreviewIntents {
  const _ReplaceRestoreIntents(this._context);

  final BuildContext _context;

  @override
  void cancelRequested() => Navigator.of(_context).pop(false);

  @override
  void confirmRequested() => Navigator.of(_context).pop(true);

  @override
  void confirmationTextChanged(String value) {}
}

/// An inert [StateViewIntents] for the loading state, which offers no action.
final class _InertStateIntents implements StateViewIntents {
  const _InertStateIntents();

  @override
  void primaryActionInvoked() {}

  @override
  void secondaryActionInvoked() {}
}

/// The passphrase prompt. It owns its own [TextEditingController] and disposes
/// it in [dispose] (after the route's exit animation completes), avoiding a
/// use-after-dispose during the dialog's close transition.
final class _PassphraseDialog extends StatefulWidget {
  const _PassphraseDialog();

  @override
  State<_PassphraseDialog> createState() => _PassphraseDialogState();
}

class _PassphraseDialogState extends State<_PassphraseDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.recoveryCenterPassphraseTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(l10n.recoveryCenterPassphraseMessage),
          const SizedBox(height: ForgeSpacing.md),
          TextField(
            controller: _controller,
            autofocus: true,
            obscureText: true,
            decoration: InputDecoration(
              labelText: l10n.recoveryCenterPassphraseLabel,
            ),
            onSubmitted: (String value) => Navigator.of(context).pop(value),
          ),
        ],
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.dialogCancel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: Text(l10n.recoveryCenterRestoreShort),
        ),
      ],
    );
  }
}
