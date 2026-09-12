import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/features/backup/application/automatic_backup.dart';
import 'package:forge/features/backup/application/backup_export.dart';
import 'package:forge/features/backup/application/recovery_center.dart';
import 'package:forge/features/backup/domain/backup_folder_grant.dart';
import 'package:forge/features/backup/domain/document_transfer.dart';
import 'package:forge/features/backup/domain/pending_reset.dart';

/// Moves a sealed archive to and from storage the user chooses (R-BACKUP-001,
/// R-BACKUP-003).
///
/// Defaults to the unsupported port, so a build without a platform document
/// bridge omits the affordance instead of offering a control that cannot work.
final Provider<DocumentTransfer> documentTransferProvider =
    Provider<DocumentTransfer>(
      (Ref ref) => const UnsupportedDocumentTransfer(),
    );

// ---------------------------------------------------------------------------
// Backup / recovery composition seams. Defaults keep the running app honest
// before the encrypted runtime is wired; the composition root and tests
// override them. The backup feature owns its own seams so its presentation
// never imports another feature's presentation, and never touches backup
// infrastructure directly (design.md §4). The presentation depends only on the
// application port [RecoveryCenter] plus the pure application/domain types.
// ---------------------------------------------------------------------------

/// The recovery-center port backing the Recovery Center surface (R-BACKUP-003,
/// R-BACKUP-004). Null until the composition root binds a concrete
/// implementation, in which case the surface shows an honest "no recovery
/// points" state rather than blanking.
final Provider<RecoveryCenter?> recoveryCenterProvider =
    Provider<RecoveryCenter?>((Ref ref) => null);

/// Whether the recovery center is wired at all. Used by the surface to
/// distinguish "not configured in this build" from "configured but empty".
final Provider<bool> recoveryCenterConfiguredProvider = Provider<bool>(
  (Ref ref) => ref.watch(recoveryCenterProvider) != null,
);

/// The backup-export port backing the "Create a backup" surface
/// (`R-BACKUP-001`). Null until the composition root binds a concrete
/// implementation, in which case the surface says export is unavailable rather
/// than offering a button that cannot work.
final Provider<BackupExportService?> backupExportServiceProvider =
    Provider<BackupExportService?>((Ref ref) => null);

/// Whether backup export is wired at all.
final Provider<bool> backupExportConfiguredProvider = Provider<bool>(
  (Ref ref) => ref.watch(backupExportServiceProvider) != null,
);

/// The automatic-backup service, for surfaces that need to list or destroy
/// archives (`R-BACKUP-004`). Null when automatic backup is not composed, in which
/// case the reset surface offers no backup deletion rather than a failing button.
final Provider<AutomaticBackupService?> automaticBackupServiceProvider =
    Provider<AutomaticBackupService?>((Ref ref) => null);

/// Records a reset to be carried out on the next launch (`R-BACKUP-004`).
///
/// Null leaves the reset action inert. That is the correct failure: without a
/// durable record the app would have to erase the database live, which is exactly
/// the unsafe operation this indirection exists to avoid.
final Provider<PendingResetStore?> pendingResetStoreProvider =
    Provider<PendingResetStore?>((Ref ref) => null);

/// Whether a cloud copy exists to delete.
///
/// Defaults to false so the cloud scope is hidden rather than offered when no
/// account is linked — an option that cannot do anything is worse than no option.
final Provider<bool> resetCloudAvailableProvider = Provider<bool>(
  (Ref ref) => false,
);

/// The persisted backup-folder grant (`R-BACKUP-003`).
///
/// Defaults to the unsupported grant, which reports no capability and refuses every
/// operation. That is the honest default: a build with no platform bridge must not
/// appear to have somewhere durable to put backups.
final Provider<BackupFolderGrant> backupFolderGrantProvider =
    Provider<BackupFolderGrant>(
      (Ref ref) => const UnsupportedBackupFolderGrant(),
    );
