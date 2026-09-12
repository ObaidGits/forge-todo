import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/components/state_view.dart';
import 'package:forge/core/ui/forge_messenger.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/learning/domain/learning_resource_type.dart';
import 'package:forge/features/learning/presentation/learning_labels.dart';
import 'package:forge/features/learning/presentation/learning_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// The accessible, adaptive Learning Resources list, migrated to the Forge
/// Foundry composed anatomy (`UXR-SCR-006`, `UXR-SCR-001`, `UXR-SCR-009`).
///
/// One screen renders every non-deleted Learning Resource for the active
/// profile with its title, type, status, and transparent derived-or-manual
/// progress. The route composes the canonical anatomy: a route heading + count
/// that receives focus on open (`UXR-SCR-001` (a)), a keyboard/pointer-reachable
/// "New resource" action (`UXR-SCR-001` (b)), and a shared [StateView] for the
/// empty/loading/command-failure states its state-applicability entry marks `R`
/// (`UXR-SCR-009`). New resources are created title-first (with a type) and open
/// straight into the resource screen (list → resource, `UXR-SCR-006`). Content
/// is reconstructed from the local generation, so it is available offline
/// (R-GEN-001). Learning presents a single "Learning Resource" umbrella; the
/// internal `course` table name is never surfaced to the user (`UXR-FND-005`).
///
/// State-applicability `N/A` reasons for this route:
///  * Offline/sync — learning reads run against the local generation, so cached
///    content always stays visible; there is no separate offline empty screen.
///  * Permission/capability — the list gates no capability; external source
///    open lives on the resource/item detail.
///  * Locked/maintenance — gated by `ForgeScaffold`, not the list body.
///  * Draft/conflict — surfaced on the resource/item detail, not the list.
final class LearningListScreen extends ConsumerStatefulWidget {
  const LearningListScreen({super.key});

  @override
  ConsumerState<LearningListScreen> createState() => _LearningListScreenState();
}

class _LearningListScreenState extends ConsumerState<LearningListScreen> {
  final FocusNode _headingFocus = FocusNode(debugLabel: 'learn-heading');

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
    final AsyncValue<List<LearningResourceView>> resources = ref.watch(
      learningListProvider,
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

    final List<LearningResourceView> list =
        resources.value ?? const <LearningResourceView>[];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _Header(
          focusNode: _headingFocus,
          count: resources.hasValue ? list.length : null,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            ForgeSpacing.md,
            0,
            ForgeSpacing.md,
            ForgeSpacing.xs,
          ),
          child: Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(
              onPressed: ref.watch(learningDefaultAreaProvider) == null
                  ? null
                  : () => unawaited(_create(context, ref)),
              icon: const Icon(Icons.add),
              label: Text(l10n.learnNew),
            ),
          ),
        ),
        const Divider(height: 1),
        Expanded(child: _body(context, resources, list)),
      ],
    );
  }

  Widget _body(
    BuildContext context,
    AsyncValue<List<LearningResourceView>> resources,
    List<LearningResourceView> list,
  ) {
    final AppLocalizations l10n = context.l10n;

    if (!ref.read(learningConfiguredProvider) && !resources.isLoading) {
      return StateView(
        autofocus: false,
        state: StateViewState(
          kind: StateViewKind.empty,
          title: l10n.navLearningResources,
          explanation: l10n.learningUnavailable,
        ),
        intents: const _NoStateIntents(),
      );
    }

    // Loading with no cached projection shows a layout skeleton; a reload keeps
    // the current list visible (`UXR-STA-002`, `UXR-STA-003`).
    if (resources.isLoading && !resources.hasValue) {
      return StateView(
        autofocus: false,
        state: StateViewState(
          kind: StateViewKind.loading,
          title: l10n.navLearningResources,
          explanation: l10n.navLearningResources,
        ),
        intents: const _NoStateIntents(),
      );
    }

    // Command-failure fallback when there is nothing cached to fall back to
    // (`UXR-SCR-009`).
    if (resources.hasError && !resources.hasValue) {
      return StateView(
        autofocus: false,
        state: StateViewState(
          kind: StateViewKind.error,
          title: l10n.navLearningResources,
          explanation: l10n.errorUnexpected,
          primaryActionLabel: l10n.actionRetry,
        ),
        intents: _RetryStateIntents(
          onRetry: () => ref.read(learningListProvider.notifier).reload(),
        ),
      );
    }

    if (list.isEmpty) {
      // Empty view as a prompt to act (`E3`): a forge-voice title, one line
      // saying what the surface is *for*, and the create path as the single
      // primary action.
      final bool canCreate = ref.read(learningDefaultAreaProvider) != null;
      return StateView(
        autofocus: false,
        state: StateViewState(
          kind: StateViewKind.empty,
          title: l10n.learningEmptyTitle,
          explanation: l10n.learningEmpty,
          primaryActionLabel: canCreate ? l10n.learnEmptyCreateAction : null,
        ),
        intents: _RetryStateIntents(
          onRetry: canCreate ? () => unawaited(_create(context, ref)) : null,
        ),
      );
    }

    return _ResourceList(resources: list);
  }

  Future<void> _create(BuildContext context, WidgetRef ref) async {
    final LifeAreaId? area = ref.read(learningDefaultAreaProvider);
    if (area == null) {
      return;
    }
    final _CreateResult? result = await showDialog<_CreateResult>(
      context: context,
      builder: (BuildContext context) => const _CreateResourceDialog(),
    );
    if (result == null || result.title.trim().isEmpty) {
      return;
    }
    final String? id = await ref
        .read(learningActionsProvider.notifier)
        .create(
          title: result.title.trim(),
          type: result.type,
          lifeAreaId: area,
        );
    if (id != null && context.mounted) {
      unawaited(context.push('/learn/$id'));
    }
  }
}

/// The route heading + count. The heading is a semantic header and receives
/// focus on open (`UXR-SCR-001` (a)). Its localized title matches the
/// destination's voice-control/semantic name (`UXR-LOC-004`).
final class _Header extends StatelessWidget {
  const _Header({required this.focusNode, required this.count});

  final FocusNode focusNode;
  final int? count;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AppLocalizations l10n = context.l10n;
    final String title = l10n.navLearningResources;
    final String heading = count == null ? title : '$title ($count)';
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        ForgeSpacing.md,
        ForgeSpacing.sm,
        ForgeSpacing.md,
        ForgeSpacing.xs,
      ),
      child: Focus(
        focusNode: focusNode,
        child: Semantics(
          header: true,
          child: Text(heading, style: theme.textTheme.headlineSmall),
        ),
      ),
    );
  }
}

/// The virtualized list of Learning Resources. A resource is not a completable
/// leaf, so its row is an openable tile (no completion control) rather than an
/// [ActionRow]; it opens the resource detail (list → resource, `UXR-SCR-006`).
final class _ResourceList extends StatelessWidget {
  const _ResourceList({required this.resources});

  final List<LearningResourceView> resources;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    return FocusTraversalGroup(
      child: Semantics(
        label: l10n.learningListLabel,
        child: ListView.separated(
          restorationId: 'content-learn',
          padding: const EdgeInsets.symmetric(
            horizontal: ForgeSpacing.xs,
            vertical: ForgeSpacing.xs,
          ),
          itemCount: resources.length,
          separatorBuilder: (_, _) => const SizedBox(height: ForgeSpacing.xxs),
          itemBuilder: (BuildContext context, int index) {
            final LearningResourceView view = resources[index];
            return ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: ForgeSizes.readableContentMaxWidth,
              ),
              child: _ResourceTile(
                key: ValueKey<String>('learn-${view.resource.id.value}'),
                view: view,
              ),
            );
          },
        ),
      ),
    );
  }
}

final class _ResourceTile extends StatelessWidget {
  const _ResourceTile({required this.view, super.key});

  final LearningResourceView view;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    // Type, status, and transparent progress are always text, never color-only
    // (`UXR-CMP-004`, NFR-A11Y-003).
    final List<String> badges = <String>[
      LearningLabels.resourceType(l10n, view.resource.type),
      LearningLabels.status(l10n, view.resource.status),
      LearningLabels.progress(l10n, view.progress),
    ];
    final String subtitle = badges.join(' · ');
    return Semantics(
      button: true,
      label: view.resource.title,
      value: subtitle,
      child: Card(
        margin: EdgeInsets.zero,
        child: ListTile(
          title: Text(view.resource.title),
          subtitle: Text(subtitle),
          trailing: const Icon(Icons.chevron_right),
          onTap: () =>
              unawaited(context.push('/learn/${view.resource.id.value}')),
        ),
      ),
    );
  }
}

/// A [StateViewIntents] that offers a retryable primary action (retry/create).
final class _RetryStateIntents implements StateViewIntents {
  const _RetryStateIntents({this.onRetry});

  final VoidCallback? onRetry;

  @override
  void primaryActionInvoked() => onRetry?.call();

  @override
  void secondaryActionInvoked() {}
}

/// A [StateViewIntents] for states that expose no action.
final class _NoStateIntents implements StateViewIntents {
  const _NoStateIntents();

  @override
  void primaryActionInvoked() {}

  @override
  void secondaryActionInvoked() {}
}

/// The title + type entered when creating a Learning Resource.
final class _CreateResult {
  const _CreateResult({required this.title, required this.type});
  final String title;
  final LearningResourceType type;
}

/// A small stateful dialog owning its title controller and selected type so
/// they are disposed only after the dialog route is fully gone.
final class _CreateResourceDialog extends StatefulWidget {
  const _CreateResourceDialog();

  @override
  State<_CreateResourceDialog> createState() => _CreateResourceDialogState();
}

class _CreateResourceDialogState extends State<_CreateResourceDialog> {
  final TextEditingController _controller = TextEditingController();
  LearningResourceType _type = LearningResourceType.course;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    Navigator.of(
      context,
    ).pop(_CreateResult(title: _controller.text, type: _type));
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.learnCreateTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          TextField(
            controller: _controller,
            autofocus: true,
            decoration: InputDecoration(
              labelText: l10n.learnCreateTitleLabel,
              hintText: l10n.learnCreateTitleHint,
            ),
            onSubmitted: (_) => _submit(),
          ),
          const SizedBox(height: ForgeSpacing.md),
          DropdownButtonFormField<LearningResourceType>(
            initialValue: _type,
            decoration: InputDecoration(labelText: l10n.learnCreateTypeLabel),
            items: <DropdownMenuItem<LearningResourceType>>[
              for (final LearningResourceType type
                  in LearningResourceType.values)
                DropdownMenuItem<LearningResourceType>(
                  value: type,
                  child: Text(LearningLabels.resourceType(l10n, type)),
                ),
            ],
            onChanged: (LearningResourceType? value) {
              if (value != null) {
                setState(() => _type = value);
              }
            },
          ),
        ],
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.dialogCancel),
        ),
        FilledButton(onPressed: _submit, child: Text(l10n.learnCreate)),
      ],
    );
  }
}
