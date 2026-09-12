import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/ui/components/section.dart';
import 'package:forge/core/ui/components/state_view.dart';
import 'package:forge/core/ui/forge_messenger.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/learning/domain/learning_item.dart';
import 'package:forge/features/learning/domain/learning_item_type.dart';
import 'package:forge/features/learning/domain/study_session.dart';
import 'package:forge/features/learning/presentation/learning_providers.dart';
import 'package:forge/features/learning/presentation/learning_source_open.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// The detail surface for one item inside a Learning Resource, migrated to the
/// Forge Foundry composed anatomy (`UXR-SCR-006`, `UXR-SCR-001`, `UXR-SCR-009`).
///
/// It composes a focus-on-open route heading (`UXR-SCR-001` (a)), the item's
/// type and completion status as text (never color-only), a mark-complete /
/// reopen control for eligible leaves that records completion without
/// auto-completing anything else (R-LEARN-004, `UXR-SCR-006`), an explicit
/// **Open source** action for the item's stored source (`UXR-SCR-006`), and the
/// study sessions that named this item in a shared [Section] (R-LEARN-002,
/// R-LEARN-003). The item and its sessions are resolved from the already-wired
/// resource detail projection ([learningResourceDetailProvider]); content is
/// reconstructed from the local generation, so it is available offline
/// (R-GEN-001).
final class LearningItemScreen extends ConsumerStatefulWidget {
  const LearningItemScreen({
    required this.resourceId,
    required this.itemId,
    super.key,
  });

  final String resourceId;
  final String itemId;

  @override
  ConsumerState<LearningItemScreen> createState() => _LearningItemScreenState();
}

class _LearningItemScreenState extends ConsumerState<LearningItemScreen> {
  final FocusNode _headingFocus = FocusNode(debugLabel: 'learn-item-heading');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        // Opening the route moves focus to its heading (`UXR-SCR-001` (a)).
        _headingFocus.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _headingFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final AsyncValue<LearningResourceDetail?> detail = ref.watch(
      learningResourceDetailProvider(widget.resourceId),
    );

    ref.listen<LearningFeedback>(learningActionsProvider, (
      _,
      LearningFeedback next,
    ) {
      if (next is LearningFeedbackError) {
        // Blocking: a failure must not auto-dismiss while being read.
        showForgeMessage(
          context,
          l10n.errorUnexpected,
          tier: ForgeMessageTier.blocking,
        );
        ref.read(learningActionsProvider.notifier).dismiss();
      }
    });

    return detail.when(
      loading: () => StateView(
        autofocus: false,
        state: StateViewState(
          kind: StateViewKind.loading,
          title: l10n.navLearningResources,
          explanation: l10n.navLearningResources,
        ),
        intents: const _NoStateIntents(),
      ),
      error: (Object error, StackTrace _) => StateView(
        autofocus: false,
        state: StateViewState(
          kind: StateViewKind.error,
          title: l10n.navLearningResources,
          explanation: l10n.errorUnexpected,
        ),
        intents: const _NoStateIntents(),
      ),
      data: (LearningResourceDetail? data) {
        final LearningItem? item = _findItem(data);
        if (data == null || item == null) {
          return StateView(
            autofocus: false,
            state: StateViewState(
              kind: StateViewKind.empty,
              title: l10n.navLearningResources,
              explanation: l10n.learnItemNotFound,
            ),
            intents: const _NoStateIntents(),
          );
        }
        final List<StudySession> sessions = data.sessions
            .where((StudySession s) => s.itemId == widget.itemId)
            .toList(growable: false);
        return _Detail(
          resourceId: widget.resourceId,
          resourceTitle: data.resource.title,
          item: item,
          sessions: sessions,
          headingFocus: _headingFocus,
        );
      },
    );
  }

  LearningItem? _findItem(LearningResourceDetail? data) {
    if (data == null) {
      return null;
    }
    for (final LearningItem item in data.items) {
      if (item.id == widget.itemId) {
        return item;
      }
    }
    return null;
  }
}

final class _Detail extends ConsumerWidget {
  const _Detail({
    required this.resourceId,
    required this.resourceTitle,
    required this.item,
    required this.sessions,
    required this.headingFocus,
  });

  final String resourceId;
  final String resourceTitle;
  final LearningItem item;
  final List<StudySession> sessions;
  final FocusNode headingFocus;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final String status = item.isComplete
        ? l10n.learnItemStatusComplete
        : l10n.learnItemStatusIncomplete;

    return FocusTraversalGroup(
      child: ListView(
        restorationId: 'content-learn-item-${item.id}',
        padding: const EdgeInsets.all(ForgeSpacing.md),
        children: <Widget>[
          ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: ForgeSizes.readableContentMaxWidth,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  resourceTitle,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: ForgeSpacing.xxs),
                Focus(
                  focusNode: headingFocus,
                  child: Semantics(
                    header: true,
                    child: Text(
                      item.title,
                      style: theme.textTheme.headlineSmall,
                    ),
                  ),
                ),
                const SizedBox(height: ForgeSpacing.xs),
                // Type and completion status are text, never colour-only
                // (NFR-A11Y-003).
                Row(
                  children: <Widget>[
                    Icon(
                      item.isComplete
                          ? Icons.check_circle_outline
                          : Icons.radio_button_unchecked,
                      size: 20,
                    ),
                    const SizedBox(width: ForgeSpacing.xs),
                    Text(
                      '${_typeLabel(l10n, item.type)} · $status',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                if (item.isEligible) ...<Widget>[
                  const SizedBox(height: ForgeSpacing.md),
                  _CompletionButton(resourceId: resourceId, item: item),
                ],
                // A stored source URL is opened only by this explicit,
                // user-initiated action; it is never fetched or auto-opened
                // (`UXR-SCR-006`).
                if (item.sourceUri != null) ...<Widget>[
                  const SizedBox(height: ForgeSpacing.sm),
                  LearningSourceOpenButton(sourceUri: item.sourceUri),
                ],
                const SizedBox(height: ForgeSpacing.lg),
                Section(
                  state: SectionViewState(
                    title: l10n.learnSessionsLabel,
                    kind: sessions.isEmpty
                        ? SectionKind.empty
                        : SectionKind.normal,
                    count: sessions.isEmpty ? null : sessions.length,
                    emptyLabel: l10n.learnItemNoSessions,
                  ),
                  intents: const _NoSectionIntents(),
                  child: sessions.isEmpty
                      ? null
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            for (final StudySession session in sessions)
                              _SessionRow(
                                key: ValueKey<String>(
                                  'learn-session-${session.id}',
                                ),
                                session: session,
                              ),
                          ],
                        ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _typeLabel(AppLocalizations l10n, LearningItemType type) {
    return switch (type) {
      LearningItemType.section => l10n.learnItemTypeSection,
      LearningItemType.lesson => l10n.learnItemTypeLesson,
      LearningItemType.video => l10n.learnItemTypeVideo,
      LearningItemType.chapter => l10n.learnItemTypeChapter,
      LearningItemType.article => l10n.learnItemTypeArticle,
      LearningItemType.exercise => l10n.learnItemTypeExercise,
      LearningItemType.other => l10n.learnItemTypeOther,
    };
  }
}

final class _CompletionButton extends ConsumerWidget {
  const _CompletionButton({required this.resourceId, required this.item});

  final String resourceId;
  final LearningItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final LearningActionsController actions = ref.read(
      learningActionsProvider.notifier,
    );
    final ButtonStyle style = FilledButton.styleFrom(
      minimumSize: const Size.fromHeight(
        ForgeSizes.minimumInteractiveDimension,
      ),
    );
    if (item.isComplete) {
      return OutlinedButton.icon(
        key: const ValueKey<String>('learn-item-reopen'),
        style: OutlinedButton.styleFrom(
          minimumSize: const Size.fromHeight(
            ForgeSizes.minimumInteractiveDimension,
          ),
        ),
        onPressed: () => unawaited(actions.reopenItem(resourceId, item.id)),
        icon: const Icon(Icons.undo),
        label: Text(l10n.learnItemReopenAction),
      );
    }
    return FilledButton.icon(
      key: const ValueKey<String>('learn-item-complete'),
      style: style,
      onPressed: () => unawaited(actions.completeItem(resourceId, item.id)),
      icon: const Icon(Icons.check),
      label: Text(l10n.learnItemComplete),
    );
  }
}

final class _SessionRow extends StatelessWidget {
  const _SessionRow({required this.session, super.key});

  final StudySession session;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final String date = _formatDate(session.startedAtUtc);
    final String duration = _formatDuration(session.durationSec);
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: ForgeSizes.minimumInteractiveDimension,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: ForgeSpacing.xxs),
        child: Row(
          children: <Widget>[
            const Icon(Icons.timelapse, size: 20),
            const SizedBox(width: ForgeSpacing.xs),
            Expanded(
              child: Text(
                l10n.learnItemStudiedLine(date, duration),
                style: theme.textTheme.bodyMedium,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A [SectionIntents] for a static (non-collapsible, non-actionable) section.
final class _NoSectionIntents implements SectionIntents {
  const _NoSectionIntents();

  @override
  void actionInvoked() {}

  @override
  void collapseToggled() {}

  @override
  void retryRequested() {}
}

/// A [StateViewIntents] for states that expose no action.
final class _NoStateIntents implements StateViewIntents {
  const _NoStateIntents();

  @override
  void primaryActionInvoked() {}

  @override
  void secondaryActionInvoked() {}
}

String _formatDuration(int totalSec) {
  final int hours = totalSec ~/ 3600;
  final int minutes = (totalSec % 3600) ~/ 60;
  final int seconds = totalSec % 60;
  String two(int value) => value.toString().padLeft(2, '0');
  if (hours > 0) {
    return '${two(hours)}:${two(minutes)}:${two(seconds)}';
  }
  return '${two(minutes)}:${two(seconds)}';
}

String _formatDate(int utcMicros) {
  final DateTime dt = DateTime.fromMicrosecondsSinceEpoch(
    utcMicros,
    isUtc: true,
  );
  final String month = dt.month.toString().padLeft(2, '0');
  final String day = dt.day.toString().padLeft(2, '0');
  return '${dt.year}-$month-$day';
}
