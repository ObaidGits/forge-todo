import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/notes/application/attachments/attachment_store.dart';
import 'package:forge/features/notes/domain/attachments/attachment.dart';
import 'package:forge/features/notes/presentation/attachment_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// The visual representation of one managed attachment inside the note editor
/// (R-NOTE-006). Image attachments render an inline thumbnail decrypted through
/// `readForPreview` when the type is safe for preview (R2.3); PDFs (and any
/// other non-image accepted type) render a file-type icon plus the file name
/// (R2.10). Rendering never opens the attachment externally.
final class AttachmentThumbnail extends ConsumerWidget {
  const AttachmentThumbnail({
    required this.attachment,
    this.size = 72,
    super.key,
  });

  final Attachment attachment;
  final double size;

  bool get _isImage => attachment.detectedMime.startsWith('image/');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final BorderRadius radius = BorderRadius.circular(ForgeSpacing.xs);

    if (!_isImage) {
      // PDF / non-image accepted type: file-type indicator + name (R2.10).
      return Semantics(
        label: l10n.attachmentPdfLabel(attachment.displayName),
        image: true,
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest,
            borderRadius: radius,
          ),
          alignment: Alignment.center,
          child: Icon(
            Icons.picture_as_pdf_outlined,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }

    final AsyncValue<AttachmentReadResult?> preview = ref.watch(
      noteAttachmentPreviewProvider(attachment.id),
    );
    return Semantics(
      label: l10n.attachmentImageLabel(attachment.displayName),
      image: true,
      child: ClipRRect(
        borderRadius: radius,
        child: SizedBox(
          width: size,
          height: size,
          child: preview.when(
            loading: () => _placeholder(theme),
            error: (Object _, _) => _broken(theme, l10n),
            data: (AttachmentReadResult? result) {
              if (result == null || !result.safeForPreview) {
                return _broken(theme, l10n);
              }
              return Image.memory(
                result.bytes,
                fit: BoxFit.cover,
                gaplessPlayback: true,
                errorBuilder: (BuildContext context, Object _, _) =>
                    _broken(theme, l10n),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _placeholder(ThemeData theme) => ColoredBox(
    color: theme.colorScheme.surfaceContainerHighest,
    child: const Center(
      child: SizedBox(
        width: 18,
        height: 18,
        child: CircularProgressIndicator(strokeWidth: 2),
      ),
    ),
  );

  Widget _broken(ThemeData theme, AppLocalizations l10n) => Tooltip(
    message: l10n.attachmentPreviewUnavailable,
    child: ColoredBox(
      color: theme.colorScheme.surfaceContainerHighest,
      child: Icon(
        Icons.broken_image_outlined,
        color: theme.colorScheme.onSurfaceVariant,
      ),
    ),
  );
}
