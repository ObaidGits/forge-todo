import 'package:flutter/material.dart';
import 'package:forge/core/ui/components/section.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/backup/application/recovery_center.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Transient status of an in-progress recovery-center restore.
enum RecoveryCenterStatus { idle, restoring, restored, failed }

/// The full recovery center surface (`R-BACKUP-003`, `R-BACKUP-004`, V1 "full
/// recovery center"), migrated to the Forge Foundry composed anatomy
/// (`UXR-SCR-008`, `UXR-SCR-009`, `UXR-SAFE-002`).
///
/// It lists available recovery points and drives the existing staged generation
/// restore. The surface is **diagnosis-first and non-destructive by default**:
/// it opens with a plain-language explanation that restore builds and verifies
/// a fresh copy before switching in one step and that the current data stays
/// active if anything fails. Browsing recovery points changes nothing; the
/// high-impact replace-restore itself is gated behind the shared
/// `DestructivePreview` in the routed page before any data is touched
/// (`UXR-SAFE-002`).
///
/// It composes the shared Foundry [Section] for the recovery-points group (with
/// a live count and an honest empty state that never blanks the screen,
/// `UXR-SCR-009`) and a quiet live-region status banner for transient progress.
/// Every point is a labeled, keyboard-reachable control with a 48 dp target,
/// status is announced via a live region, and nothing relies on color alone
/// (design §"Restore", §11, `UXR-CMP-004`, `UXR-A11Y-001`, `UXR-A11Y-003`). All
/// spacing/radius/shape values consume the typed Forge Foundry tokens
/// (`UXR-TKN-001`).
final class RecoveryCenterScreen extends StatelessWidget {
  const RecoveryCenterScreen({
    required this.points,
    required this.onRestore,
    this.onOpenFile,
    this.status = RecoveryCenterStatus.idle,
    this.busyPointId,
    super.key,
  });

  /// Recovery points to list, newest first.
  final List<RecoveryPoint> points;

  /// Invoked when the user chooses to restore a point.
  final void Function(RecoveryPoint point) onRestore;

  /// Restores from an archive the user picks from outside the app's own storage.
  ///
  /// Null when the platform has no document chooser, in which case the action is
  /// not offered. The empty state used to promise this and had nothing behind it.
  final VoidCallback? onOpenFile;

  final RecoveryCenterStatus status;

  /// The point currently being restored, if any, so its control shows progress.
  final String? busyPointId;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final bool busy = status == RecoveryCenterStatus.restoring;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.recoveryCenterTitle)),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: ForgeSizes.formMaxWidth,
            ),
            child: ListView(
              padding: const EdgeInsets.all(ForgeSpacing.lg),
              children: <Widget>[
                // Diagnosis-first, non-destructive framing before any
                // destructive path (`UXR-SCR-008`, `UXR-SAFE-002`). The route
                // title (in the app bar) is the surface heading; this opens
                // with a plain-language explanation of the non-destructive
                // staged restore.
                Text(
                  l10n.recoveryCenterIntro,
                  style: theme.textTheme.bodyLarge,
                ),
                const SizedBox(height: ForgeSpacing.md),
                _StatusBanner(status: status),
                const SizedBox(height: ForgeSpacing.md),
                Section(
                  state: SectionViewState(
                    title: l10n.recoveryCenterPointsHeader,
                    kind: points.isEmpty
                        ? SectionKind.empty
                        : SectionKind.normal,
                    count: points.isEmpty ? null : points.length,
                    emptyLabel: l10n.recoveryCenterEmpty,
                  ),
                  intents: const _InertSectionIntents(),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      for (final RecoveryPoint point in points)
                        _RecoveryPointTile(
                          point: point,
                          enabled: !busy,
                          busy: busy && busyPointId == point.id,
                          onRestore: () => onRestore(point),
                        ),
                      // The archive that matters after a reinstall is the one the user
                      // kept elsewhere: app storage is deleted with the package, so the
                      // scanned list is empty on a fresh install. This is the path to it.
                      if (onOpenFile != null) ...<Widget>[
                        const SizedBox(height: ForgeSpacing.sm),
                        OutlinedButton.icon(
                          key: const ValueKey<String>('recovery-open-file'),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size.fromHeight(
                              ForgeSizes.minimumInteractiveDimension,
                            ),
                          ),
                          onPressed: busy ? null : onOpenFile,
                          icon: const Icon(Icons.folder_open_outlined),
                          label: Text(l10n.recoveryCenterOpenFile),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// An inert [SectionIntents]: the recovery-points section is neither
/// collapsible nor actionable and never enters the error state, so it emits no
/// intents.
final class _InertSectionIntents implements SectionIntents {
  const _InertSectionIntents();

  @override
  void actionInvoked() {}

  @override
  void collapseToggled() {}

  @override
  void retryRequested() {}
}

final class _StatusBanner extends StatelessWidget {
  const _StatusBanner({required this.status});

  final RecoveryCenterStatus status;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final bool highContrast = MediaQuery.highContrastOf(context);
    // The banner pairs an icon + shape + text so the transient restore status
    // is never conveyed by color alone (`UXR-CMP-004`). It uses Material
    // ColorScheme roles so it renders correctly even before the Forge theme
    // extensions are attached, and adds the mandatory 2 dp outline in high
    // contrast (`UXR-TKN-009`).
    final (String message, IconData icon, Color background, Color foreground)?
    banner = switch (status) {
      RecoveryCenterStatus.idle => null,
      RecoveryCenterStatus.restoring => (
        l10n.recoveryCenterRestoring,
        Icons.sync,
        colors.secondaryContainer,
        colors.onSecondaryContainer,
      ),
      RecoveryCenterStatus.restored => (
        l10n.recoveryCenterRestored,
        Icons.check_circle_outline,
        colors.secondaryContainer,
        colors.onSecondaryContainer,
      ),
      RecoveryCenterStatus.failed => (
        l10n.recoveryCenterFailed,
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
    return Semantics(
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
    );
  }
}

final class _RecoveryPointTile extends StatelessWidget {
  const _RecoveryPointTile({
    required this.point,
    required this.enabled,
    required this.busy,
    required this.onRestore,
  });

  final RecoveryPoint point;
  final bool enabled;
  final bool busy;
  final VoidCallback onRestore;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final String sourceLabel = switch (point.source) {
      RecoverySource.userBackup => l10n.recoveryCenterSourceUserBackup,
    };
    return Card(
      margin: const EdgeInsets.only(bottom: ForgeSpacing.sm),
      child: Padding(
        padding: const EdgeInsets.all(ForgeSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(point.label, style: theme.textTheme.titleSmall),
            const SizedBox(height: ForgeSpacing.xs),
            Row(
              children: <Widget>[
                ExcludeSemantics(
                  child: Icon(
                    Icons.save_outlined,
                    size: 18,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: ForgeSpacing.xs),
                Text(sourceLabel, style: theme.textTheme.bodySmall),
                const SizedBox(width: ForgeSpacing.sm),
                Text(
                  l10n.recoveryCenterSize(point.sizeBytes),
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
            const SizedBox(height: ForgeSpacing.sm),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                onPressed: enabled ? onRestore : null,
                icon: busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.settings_backup_restore),
                // The visible action names the point so its accessible label is
                // unambiguous among sibling Restore controls (`UXR-LOC-004`).
                label: Text(l10n.recoveryCenterRestoreShort),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
