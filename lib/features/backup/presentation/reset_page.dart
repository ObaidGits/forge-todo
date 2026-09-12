/// The routed delete-and-reset surface (R-BACKUP-004).
///
/// A thin shell: it reads how many backups exist and whether an account is linked,
/// then performs the two side effects the screen asks for. It holds no deletion
/// logic of its own.
///
/// ## Why the reset closes the app
///
/// Erasing the local database while it is open is unsafe — handles are held, a write
/// can land between the delete and the close, and on some platforms a
/// deleted-but-open file lingers until the last handle drops. So the request is
/// recorded and the app exits; `bootstrapForge` performs the erase on the next
/// launch, before anything is opened. The screen tells the user this will happen
/// before they confirm.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/backup/application/automatic_backup.dart';
import 'package:forge/features/backup/domain/pending_reset.dart';
import 'package:forge/features/backup/presentation/backup_folder_section.dart';
import 'package:forge/features/backup/presentation/backup_providers.dart';
import 'package:forge/features/backup/presentation/reset_screen.dart';

final class ResetPage extends ConsumerStatefulWidget {
  const ResetPage({super.key});

  @override
  ConsumerState<ResetPage> createState() => _ResetPageState();
}

class _ResetPageState extends ConsumerState<ResetPage>
    implements ResetScreenIntents {
  int _backupCount = 0;
  bool _busy = false;
  bool _loaded = false;
  String? _completed;
  String? _error;

  @override
  void initState() {
    super.initState();
    // Counted rather than assumed: the count decides whether the reset is
    // presented as recoverable, and getting that wrong misleads the user about
    // whether they can undo it.
    unawaited(_refreshBackupCount());
  }

  Future<void> _refreshBackupCount() async {
    final AutomaticBackupService? service = ref.read(
      automaticBackupServiceProvider,
    );
    if (service == null) {
      if (mounted) {
        setState(() => _loaded = true);
      }
      return;
    }
    int count = 0;
    try {
      count = (await service.listBackups()).length;
    } on Object {
      // Unreadable is reported as none, which hides the delete action rather than
      // offering one that would fail.
      count = 0;
    }
    if (mounted) {
      setState(() {
        _backupCount = count;
        _loaded = true;
      });
    }
  }

  @override
  Future<void> deleteBackups() async {
    final AutomaticBackupService? service = ref.read(
      automaticBackupServiceProvider,
    );
    if (service == null || _busy) {
      return;
    }
    setState(() {
      _busy = true;
      _completed = null;
      _error = null;
    });
    try {
      final int destroyed = await service.deleteAllBackups();
      if (!mounted) {
        return;
      }
      setState(() {
        _backupCount = 0;
        _completed = context.l10n.resetBackupsDone(destroyed);
      });
    } on Object {
      if (!mounted) {
        return;
      }
      setState(() => _error = context.l10n.resetBackupsFailed);
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Future<void> requestReset(ResetScopes scopes) async {
    final PendingResetStore? store = ref.read(pendingResetStoreProvider);
    if (store == null || _busy || !scopes.isAnything) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await store.write(scopes);
    } on Object {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = context.l10n.resetBackupsFailed;
        });
      }
      return;
    }
    // Recorded durably; now close so the erase runs before the database opens.
    // Nothing is deleted yet, so a user who never reopens the app keeps their data
    // — the request is simply still pending.
    await SystemNavigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return ResetScreen(
      state: ResetScreenState(
        backupCount: _backupCount,
        cloudAvailable: ref.watch(resetCloudAvailableProvider),
        busy: _busy,
        completedMessage: _completed,
        errorMessage: _error,
      ),
      intents: this,
      folderSection: const BackupFolderSection(),
    );
  }
}
