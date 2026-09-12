import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/routing/uri_policy.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/components/section.dart';
import 'package:forge/core/ui/forge_messenger.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/notes/application/attachments/attachment_store.dart';
import 'package:forge/features/notes/domain/attachments/attachment.dart';
import 'package:forge/features/notes/domain/attachments/attachment_content_type.dart';
import 'package:forge/features/notes/domain/attachments/attachment_quota.dart';
import 'package:forge/features/notes/domain/attachments/attachment_rejection.dart';
import 'package:forge/features/notes/presentation/attachment_providers.dart';
import 'package:forge/features/notes/presentation/attachment_thumbnail.dart';
import 'package:forge/features/notes/presentation/note_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// The note-editor attachment section (R-NOTE-006, R-SEC-005).
///
/// It surfaces the security-first `StagedAttachmentStore` pipeline: importing a
/// file through a platform picker with allowlist/quota enforcement, inline
/// image thumbnails and PDF indicators, a confirmed and `UriPolicy`-gated
/// external open, and confirmed deletion. Every rejection is mapped to a
/// localized message and, because the staged-write pipeline is atomic, a failed
/// import adds nothing to the note and leaves its other content unchanged
/// (R2.8). The section renders nothing until the attachment store and an active
/// profile are wired.
///
/// Migrated to the Forge Foundry composed anatomy in Tranche B (`UXR-SCR-005`):
/// the heading, "Add attachment" action, empty state, and error state are now
/// composed through the shared [Section] contract, so the section presents its
/// states consistently (text + icon + shape, never color alone) and its heading
/// carries the standard semantic role. The staged-import/open/delete behavior,
/// quota enforcement, and messages are unchanged.
final class AttachmentSection extends ConsumerStatefulWidget {
  const AttachmentSection({required this.noteId, super.key});

  final String noteId;

  @override
  ConsumerState<AttachmentSection> createState() => _AttachmentSectionState();
}

class _AttachmentSectionState extends ConsumerState<AttachmentSection> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    if (!ref.watch(noteAttachmentsConfiguredProvider)) {
      return const SizedBox.shrink();
    }
    final AppLocalizations l10n = context.l10n;
    final AsyncValue<List<Attachment>> attachments = ref.watch(
      noteAttachmentListProvider(widget.noteId),
    );

    final SectionIntents intents = _AttachmentSectionIntents(
      onAdd: _import,
      onRetry: () => ref.invalidate(noteAttachmentListProvider(widget.noteId)),
    );
    final SectionViewState state = attachments.when(
      loading: () => SectionViewState(
        title: l10n.attachmentSectionTitle,
        actionLabel: l10n.attachmentAdd,
      ),
      error: (Object _, _) => SectionViewState(
        title: l10n.attachmentSectionTitle,
        actionLabel: l10n.attachmentAdd,
        kind: SectionKind.error,
        errorLabel: l10n.attachmentListError,
        retryLabel: l10n.actionRetry,
      ),
      data: (List<Attachment> items) => items.isEmpty
          ? SectionViewState(
              title: l10n.attachmentSectionTitle,
              actionLabel: l10n.attachmentAdd,
              kind: SectionKind.empty,
              emptyLabel: l10n.attachmentEmpty,
            )
          : SectionViewState(
              title: l10n.attachmentSectionTitle,
              actionLabel: l10n.attachmentAdd,
              count: items.length,
            ),
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        ForgeSpacing.md,
        ForgeSpacing.sm,
        ForgeSpacing.md,
        ForgeSpacing.md,
      ),
      child: Section(
        state: state,
        intents: intents,
        child: attachments.maybeWhen(
          data: (List<Attachment> items) => items.isEmpty
              ? null
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    for (final Attachment attachment in items)
                      _AttachmentTile(
                        attachment: attachment,
                        onOpen: _busy ? null : () => _openExternal(attachment),
                        onDelete: _busy ? null : () => _delete(attachment),
                      ),
                  ],
                ),
          loading: () => const Padding(
            padding: EdgeInsets.all(ForgeSpacing.sm),
            child: Center(child: CircularProgressIndicator()),
          ),
          orElse: () => null,
        ),
      ),
    );
  }

  Future<void> _import() async {
    if (_busy) {
      // The staged import is single-flight; ignore a repeat tap while one is in
      // progress so a second import can never race the first (R2.8).
      return;
    }
    final AppLocalizations l10n = context.l10n;
    final AttachmentStore? store = ref.read(noteAttachmentStoreProvider);
    final ProfileId? profile = ref.read(notesProfileProvider);
    if (store == null || profile == null) {
      _showMessage(l10n.attachmentUnavailable);
      return;
    }
    final AttachmentPick? pick = await ref.read(noteAttachmentPickerProvider)();
    if (pick == null || !mounted) {
      // The user cancelled: nothing is staged or persisted.
      return;
    }
    setState(() => _busy = true);
    try {
      await store.importAttachment(
        AttachmentImportRequest(
          attachmentId: ref.read(noteAttachmentIdFactoryProvider)(),
          profileId: profile.value,
          noteId: widget.noteId,
          sourcePath: pick.sourcePath,
          displayName: pick.displayName,
          declaredMime: pick.declaredMime,
        ),
      );
      ref.invalidate(noteAttachmentListProvider(widget.noteId));
    } on AttachmentRejected catch (rejection) {
      final String message = await _rejectionMessage(l10n, rejection, profile);
      if (mounted) {
        _showMessage(message);
      }
    } on Object {
      // A failed stage/persist adds nothing to the note (R2.8).
      if (mounted) {
        _showMessage(l10n.attachmentImportFailed);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _openExternal(Attachment attachment) async {
    final AppLocalizations l10n = context.l10n;
    final AttachmentStore? store = ref.read(noteAttachmentStoreProvider);
    final ProfileId? profile = ref.read(notesProfileProvider);
    if (store == null || profile == null) {
      _showMessage(l10n.attachmentUnavailable);
      return;
    }

    // The open requires an explicit user confirmation first (R-SEC-005, R2.4).
    final bool confirmed = await _confirm(
      title: l10n.attachmentOpenTitle,
      body: l10n.attachmentOpenBody(attachment.displayName),
      confirmLabel: l10n.attachmentOpen,
    );
    if (!confirmed || !mounted) {
      // A declined confirmation opens nothing and leaves the note unchanged.
      return;
    }

    // The confirmed request is gated by the central URI policy boundary
    // (R-SEC-005, R2.9). A denial opens nothing.
    final UriPolicy policy = ref.read(notesUriPolicyProvider);
    final UriPolicyDecision decision = policy.evaluateAttachmentOpen(
      detectedMime: attachment.detectedMime,
      userConfirmed: true,
    );
    if (!decision.allowed) {
      _showMessage(l10n.attachmentOpenBlocked);
      return;
    }

    setState(() => _busy = true);
    AttachmentExternalOpen? open;
    try {
      open = await store.openExternally(
        profileId: profile.value,
        attachmentId: attachment.id,
        confirmed: true,
      );
      final bool opened = await ref.read(noteAttachmentOpenerProvider)(
        open.tempPath,
      );
      if (mounted && !opened) {
        _showMessage(l10n.attachmentOpenFailed);
      }
    } on Object {
      if (mounted) {
        _showMessage(l10n.attachmentOpenFailed);
      }
    } finally {
      // Release the least-lived temp grant regardless of outcome.
      await open?.dispose();
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _delete(Attachment attachment) async {
    final AppLocalizations l10n = context.l10n;
    final AttachmentStore? store = ref.read(noteAttachmentStoreProvider);
    final ProfileId? profile = ref.read(notesProfileProvider);
    if (store == null || profile == null) {
      _showMessage(l10n.attachmentUnavailable);
      return;
    }
    final bool confirmed = await _confirm(
      title: l10n.attachmentDeleteTitle,
      body: l10n.attachmentDeleteBody(attachment.displayName),
      confirmLabel: l10n.attachmentDelete,
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      await store.deleteAttachment(
        profileId: profile.value,
        attachmentId: attachment.id,
      );
      ref.invalidate(noteAttachmentListProvider(widget.noteId));
      if (mounted) {
        showForgeMessage(context, l10n.attachmentDeleted);
      }
    } on Object {
      if (mounted) {
        _showMessage(l10n.attachmentImportFailed);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<String> _rejectionMessage(
    AppLocalizations l10n,
    AttachmentRejected rejection,
    ProfileId profile,
  ) async {
    final AttachmentQuota quota = ref.read(noteAttachmentQuotaProvider);
    switch (rejection.reason) {
      case AttachmentRejectionReason.unsupportedType:
      case AttachmentRejectionReason.declaredTypeMismatch:
        return l10n.attachmentRejectedType(_permittedTypes());
      case AttachmentRejectionReason.emptyFile:
        return l10n.attachmentRejectedEmpty;
      case AttachmentRejectionReason.perFileTooLarge:
        return l10n.attachmentRejectedTooLarge(
          _formatBytes(quota.maxFileBytes),
        );
      case AttachmentRejectionReason.profileQuotaExceeded:
        final AttachmentUsage usage = await ref.read(
          noteAttachmentUsageProvider,
        )(profile);
        final int remaining = (quota.maxProfileBytes - usage.bytes).clamp(
          0,
          quota.maxProfileBytes,
        );
        return l10n.attachmentRejectedStorageFull(
          _formatBytes(quota.maxProfileBytes),
          _formatBytes(remaining),
        );
      case AttachmentRejectionReason.countQuotaExceeded:
        final AttachmentUsage usage = await ref.read(
          noteAttachmentUsageProvider,
        )(profile);
        final int remaining = (quota.maxFileCount - usage.count).clamp(
          0,
          quota.maxFileCount,
        );
        return l10n.attachmentRejectedCount(quota.maxFileCount, remaining);
      case AttachmentRejectionReason.notRegularFile:
      case AttachmentRejectionReason.sourceChangedDuringImport:
      case AttachmentRejectionReason.hashMismatch:
        return l10n.attachmentImportFailed;
    }
  }

  /// The permitted preview types as a human-readable, localization-safe list
  /// derived from the single-source allowlist.
  String _permittedTypes() {
    const Map<String, String> labels = <String, String>{
      'image/png': 'PNG',
      'image/jpeg': 'JPEG',
      'image/gif': 'GIF',
      'image/webp': 'WebP',
      'application/pdf': 'PDF',
    };
    final List<String> names = <String>[
      for (final String mime in AttachmentTypePolicy.previewAllowlist)
        labels[mime] ?? mime,
    ]..sort();
    return names.join(', ');
  }

  static String _formatBytes(int bytes) {
    const int kib = 1024;
    const int mib = kib * 1024;
    const int gib = mib * 1024;
    if (bytes >= gib) {
      return '${_trim(bytes / gib)} GiB';
    }
    if (bytes >= mib) {
      return '${_trim(bytes / mib)} MiB';
    }
    if (bytes >= kib) {
      return '${_trim(bytes / kib)} KiB';
    }
    return '$bytes B';
  }

  static String _trim(double value) {
    final String fixed = value.toStringAsFixed(1);
    return fixed.endsWith('.0') ? fixed.substring(0, fixed.length - 2) : fixed;
  }

  Future<bool> _confirm({
    required String title,
    required String body,
    required String confirmLabel,
    bool destructive = false,
  }) async {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final bool? ok = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.dialogCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: destructive
                ? FilledButton.styleFrom(
                    backgroundColor: theme.colorScheme.error,
                    foregroundColor: theme.colorScheme.onError,
                  )
                : null,
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  /// An unavailable / blocked / failed attachment outcome.
  ///
  /// Blocking tier: every caller reports something that did not happen, so the
  /// message carries a close affordance and does not vanish on a timer. Plain
  /// confirmations call [showForgeMessage] directly.
  void _showMessage(String message) =>
      showForgeMessage(context, message, tier: ForgeMessageTier.blocking);
}

/// A [SectionIntents] for the attachment section: the heading action imports a
/// file and the error state retries the list read. There is no collapse.
final class _AttachmentSectionIntents implements SectionIntents {
  const _AttachmentSectionIntents({required this.onAdd, required this.onRetry});

  final VoidCallback onAdd;
  final VoidCallback onRetry;

  @override
  void actionInvoked() => onAdd();

  @override
  void collapseToggled() {}

  @override
  void retryRequested() => onRetry();
}

/// One row: thumbnail/indicator, name + type, and open/delete actions.
final class _AttachmentTile extends StatelessWidget {
  const _AttachmentTile({
    required this.attachment,
    required this.onOpen,
    required this.onDelete,
  });

  final Attachment attachment;
  final VoidCallback? onOpen;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: ForgeSpacing.xxs),
      child: Row(
        children: <Widget>[
          AttachmentThumbnail(attachment: attachment),
          const SizedBox(width: ForgeSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  attachment.displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium,
                ),
                Text(
                  attachment.detectedMime,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: onOpen,
            icon: const Icon(Icons.open_in_new),
            tooltip: l10n.attachmentOpen,
          ),
          IconButton(
            onPressed: onDelete,
            icon: const Icon(Icons.delete_outline),
            tooltip: l10n.attachmentDelete,
          ),
        ],
      ),
    );
  }
}
