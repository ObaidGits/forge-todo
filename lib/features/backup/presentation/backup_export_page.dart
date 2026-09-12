import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/ui/forge_messenger.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/backup/application/backup_export.dart';
import 'package:forge/features/backup/domain/document_transfer.dart';
import 'package:forge/features/backup/presentation/backup_export_screen.dart';
import 'package:forge/features/backup/presentation/backup_providers.dart';
import 'package:go_router/go_router.dart';

/// The routed backup export surface (`R-BACKUP-001`).
///
/// The thin stateful shell that binds the pure [BackupExportScreen] to the
/// application [BackupExportService] port. It holds no backup logic: it converts
/// the typed passphrase to bytes, drives the port, maps the typed failure onto a
/// message the screen renders, and zeroes its copy of the passphrase.
///
/// No destructive-preview gate here, unlike restore. Export only reads the live
/// store and writes a new file; there is nothing to confirm away. The one
/// consequence that *is* irreversible — losing the passphrase — is stated on the
/// surface before the fields.
final class BackupExportPage extends ConsumerStatefulWidget {
  const BackupExportPage({super.key});

  @override
  ConsumerState<BackupExportPage> createState() => _BackupExportPageState();
}

class _BackupExportPageState extends ConsumerState<BackupExportPage> {
  BackupExportStatus _status = BackupExportStatus.idle;
  BackupExportFailureReason? _failureReason;
  BackupExportSummary? _summary;

  Future<void> _export(String passphrase) async {
    final BackupExportService? service = ref.read(backupExportServiceProvider);
    if (service == null || _status == BackupExportStatus.running) {
      return;
    }
    setState(() {
      _status = BackupExportStatus.running;
      _failureReason = null;
      _summary = null;
    });
    // A mutable copy so the bytes can be zeroed once the export returns. The
    // String the user typed is still interned by the framework's text field;
    // this only limits how long a second, byte-level copy survives.
    final List<int> bytes = utf8.encode(passphrase);
    try {
      final BackupExportSummary summary = await service.exportNow(
        passphrase: bytes,
      );
      if (mounted) {
        setState(() {
          _status = BackupExportStatus.done;
          _summary = summary;
        });
      }
    } on BackupExportFailure catch (failure) {
      if (mounted) {
        setState(() {
          _status = BackupExportStatus.failed;
          _failureReason = failure.reason;
        });
      }
    } on Object {
      // Export never mutates the live store, so an unexpected error is still a
      // safe outcome for the user's data; report it as a snapshot failure rather
      // than letting it escape as an unhandled error.
      if (mounted) {
        setState(() {
          _status = BackupExportStatus.failed;
          _failureReason = BackupExportFailureReason.snapshotFailed;
        });
      }
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  /// Copies the just-exported archive into storage the user chooses.
  ///
  /// The archive is already sealed, so handing the bytes to a document chooser
  /// does not widen exposure. Cancelling is a normal outcome and reports nothing.
  Future<void> _saveCopy() async {
    final BackupExportSummary? summary = _summary;
    final BackupExportService? service = ref.read(backupExportServiceProvider);
    if (summary == null || service == null) {
      return;
    }
    final DocumentTransfer transfer = ref.read(documentTransferProvider);
    try {
      final List<int>? bytes = await service.archiveBytes(summary.fileName);
      if (bytes == null) {
        if (mounted) {
          showForgeMessage(
            context,
            context.l10n.backupExportCopyMissing,
            tier: ForgeMessageTier.blocking,
          );
        }
        return;
      }
      final String? saved = await transfer.save(
        fileName: summary.fileName,
        bytes: bytes,
      );
      if (!mounted || saved == null) {
        return;
      }
      showForgeMessage(context, context.l10n.backupExportCopySaved(saved));
    } on DocumentTransferException {
      if (mounted) {
        showForgeMessage(
          context,
          context.l10n.backupExportCopyFailed,
          tier: ForgeMessageTier.blocking,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool available = ref.watch(backupExportConfiguredProvider);
    return BackupExportScreen(
      onExport: (String passphrase) => _export(passphrase),
      status: _status,
      available: available,
      failureReason: _failureReason,
      summary: _summary,
      onOpenRecoveryCenter: () => context.go('/recovery'),
      // Only offered where the platform can hand a document to storage the app
      // does not own. Everything Forge writes under its own directories is
      // deleted on uninstall, so this is what makes a backup outlive the app.
      onSaveCopy: ref.watch(documentTransferProvider).isSupported
          ? _saveCopy
          : null,
    );
  }
}
