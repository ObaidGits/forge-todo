/// The backup-folder grant section (R-BACKUP-003).
///
/// Only meaningful on Android, and it says so on other platforms rather than
/// vanishing: a control that silently disappears reads as a missing feature.
///
/// ## Capability is re-checked, not remembered
///
/// The state is read from the grant on every build trigger, because the grant is
/// revocable from system settings — outside the app entirely. A section that cached
/// "granted" would keep claiming automatic backups were protected long after they
/// had stopped working, which is the exact failure this surface exists to prevent.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/backup/domain/backup_folder_grant.dart';
import 'package:forge/features/backup/presentation/backup_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

final class BackupFolderSection extends ConsumerStatefulWidget {
  const BackupFolderSection({super.key});

  @override
  ConsumerState<BackupFolderSection> createState() =>
      _BackupFolderSectionState();
}

class _BackupFolderSectionState extends ConsumerState<BackupFolderSection> {
  bool _granted = false;
  String? _label;
  bool _busy = false;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final BackupFolderGrant grant = ref.read(backupFolderGrantProvider);
    if (!grant.isSupported) {
      if (mounted) {
        setState(() => _loaded = true);
      }
      return;
    }
    final bool granted = await grant.isGranted();
    final String? label = granted ? await grant.label() : null;
    if (mounted) {
      setState(() {
        _granted = granted;
        _label = label;
        _loaded = true;
      });
    }
  }

  Future<void> _choose() async {
    final BackupFolderGrant grant = ref.read(backupFolderGrantProvider);
    setState(() => _busy = true);
    try {
      await grant.request();
      // Re-read rather than trusting the returned label: the authority on whether
      // the app holds a usable grant is the platform, not the chooser's reply.
      await _refresh();
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _forget() async {
    final BackupFolderGrant grant = ref.read(backupFolderGrantProvider);
    setState(() => _busy = true);
    try {
      await grant.forget();
      await _refresh();
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final BackupFolderGrant grant = ref.watch(backupFolderGrantProvider);

    if (!grant.isSupported) {
      return Padding(
        padding: const EdgeInsets.all(ForgeSpacing.md),
        child: Text(
          l10n.backupFolderUnsupported,
          key: const Key('backup-folder-unsupported'),
          style: theme.textTheme.bodySmall,
        ),
      );
    }
    if (!_loaded) {
      return const Padding(
        padding: EdgeInsets.all(ForgeSpacing.md),
        child: Center(child: CircularProgressIndicator()),
      );
    }

    return Padding(
      padding: const EdgeInsets.all(ForgeSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(l10n.backupFolderTitle, style: theme.textTheme.titleMedium),
          const SizedBox(height: ForgeSpacing.xs),
          Text(l10n.backupFolderWhy, style: theme.textTheme.bodyMedium),
          const SizedBox(height: ForgeSpacing.sm),
          Text(
            _granted
                ? l10n.backupFolderGranted(_label ?? '')
                : l10n.backupFolderNotSet,
            key: const Key('backup-folder-status'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: _granted
                  ? theme.colorScheme.onSurfaceVariant
                  : theme.colorScheme.error,
            ),
          ),
          const SizedBox(height: ForgeSpacing.sm),
          Wrap(
            spacing: 8,
            children: <Widget>[
              FilledButton.icon(
                key: const Key('backup-folder-choose'),
                onPressed: _busy ? null : _choose,
                icon: const Icon(Icons.folder_open_outlined),
                label: Text(
                  _granted ? l10n.backupFolderChange : l10n.backupFolderChoose,
                ),
              ),
              if (_granted)
                OutlinedButton(
                  key: const Key('backup-folder-forget'),
                  onPressed: _busy ? null : _forget,
                  child: Text(l10n.backupFolderForget),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
