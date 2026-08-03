import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/ui/components/section.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/notes/application/note_link_read_service.dart';
import 'package:forge/features/notes/presentation/note_link_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// The entity-side surface listing the notes that link to a given entity — the
/// reverse of `NoteLinkSection` (R-NOTE-002).
///
/// Migrated to the Forge Foundry composed anatomy in Tranche B (`UXR-SCR-005`,
/// `UXR-SHL-005`): the heading, count, loading, empty, and error states are now
/// composed through the shared [Section] contract instead of a hand-rolled
/// heading + `AsyncValue.when` ladder, so every state pairs text with an icon
/// and shape (never color alone) and the heading carries a consistent semantic
/// role. Behavior is unchanged — it still reads through the additive
/// [NoteLinkReadService], renders nothing when the service is not wired,
/// scopes reads to the active profile, and opens the tapped note.
final class BacklinksPanel extends ConsumerWidget {
  const BacklinksPanel({
    required this.targetType,
    required this.targetId,
    super.key,
  });

  final String targetType;
  final String targetId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Honest gating: without a wired read service the panel shows nothing.
    if (ref.watch(noteLinkReadServiceProvider) == null) {
      return const SizedBox.shrink();
    }
    final AppLocalizations l10n = context.l10n;
    final BacklinkTarget target = BacklinkTarget(
      targetType: targetType,
      targetId: targetId,
    );
    final AsyncValue<List<NoteBacklink>> backlinks = ref.watch(
      backlinksProvider(target),
    );

    final SectionIntents intents = _BacklinksSectionIntents(
      onRetry: () => ref.invalidate(backlinksProvider(target)),
    );

    return backlinks.when(
      loading: () => Section(
        state: SectionViewState(title: l10n.backlinksHeading),
        intents: intents,
        child: const Padding(
          padding: EdgeInsets.symmetric(vertical: ForgeSpacing.sm),
          child: Center(child: CircularProgressIndicator()),
        ),
      ),
      error: (Object error, _) => Section(
        state: SectionViewState(
          title: l10n.backlinksHeading,
          kind: SectionKind.error,
          errorLabel: l10n.errorUnexpected,
          retryLabel: l10n.actionRetry,
        ),
        intents: intents,
      ),
      data: (List<NoteBacklink> notes) {
        if (notes.isEmpty) {
          return Section(
            state: SectionViewState(
              title: l10n.backlinksHeading,
              kind: SectionKind.empty,
              emptyLabel: l10n.backlinksEmpty,
            ),
            intents: intents,
          );
        }
        return Section(
          state: SectionViewState(
            title: l10n.backlinksHeading,
            count: notes.length,
          ),
          intents: intents,
          child: Column(
            children: <Widget>[
              for (final NoteBacklink note in notes)
                ListTile(
                  key: ValueKey<String>('backlink-${note.noteId.value}'),
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.description_outlined),
                  title: Text(note.title),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push('/notes/${note.noteId.value}'),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// A [SectionIntents] that only honors the error-state retry; a backlinks panel
/// has no heading action or collapse.
final class _BacklinksSectionIntents implements SectionIntents {
  const _BacklinksSectionIntents({required this.onRetry});

  final VoidCallback onRetry;

  @override
  void actionInvoked() {}

  @override
  void collapseToggled() {}

  @override
  void retryRequested() => onRetry();
}
