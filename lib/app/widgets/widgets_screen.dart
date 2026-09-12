/// The dedicated Widgets screen (R-WIDGET-001..005).
///
/// ## Why a whole screen
///
/// Widgets were a paragraph of text buried at the bottom of Settings, and on
/// desktop a second unrelated paragraph somewhere else. Nothing showed what a
/// widget would look like, nothing said whether it was working, and the five
/// mobile surfaces were a bare list of names. A user reasonably concluded the
/// feature was broken — and for three of the five surfaces it genuinely was.
///
/// This screen is built around one idea: **show the thing, then let it be
/// changed.** Each surface gets a live preview rendered from the snapshot the
/// widget itself reads, so what is on this screen is what is on the home screen.
/// If a preview is empty, that is the truth about the widget, not a placeholder.
///
/// ## Honesty rules this screen follows
///
///  * A preview renders the **published snapshot**, never a mock. An empty
///    surface looks empty here too.
///  * When previews are hidden by the privacy control or the session is locked,
///    the preview says so rather than showing content the user asked to hide
///    (R-WIDGET-004).
///  * When the platform has no widget host, the screen says that plainly instead
///    of offering controls that would do nothing.
///  * Adding a widget is an OS action on every platform. The screen explains the
///    real gesture rather than pretending to place one.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/desktop/presentation/desktop_preferences_section.dart';
import 'package:forge/app/widgets/widget_preferences_providers.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/components/section.dart';
import 'package:forge/core/ui/forge_messenger.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/widgets/application/widget_publisher.dart';
import 'package:forge/features/widgets/domain/widget_preferences.dart';
import 'package:forge/features/widgets/domain/widget_snapshot.dart';
import 'package:forge/features/widgets/domain/widget_surface.dart';
import 'package:forge/features/widgets/presentation/widget_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Whether this build hosts OS home-screen widgets. Android and iOS only.
bool get forgeHostsHomeScreenWidgets =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

/// Whether this build hosts the desktop sticky widget.
bool get forgeHostsDesktopWidget =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.linux ||
        defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.macOS);

final class WidgetsScreen extends ConsumerWidget {
  const WidgetsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    return ListView(
      padding: const EdgeInsets.all(ForgeSpacing.md),
      children: <Widget>[
        _Intro(),
        if (forgeHostsHomeScreenWidgets) ...<Widget>[
          const SizedBox(height: ForgeSpacing.md),
          const _HomeScreenWidgets(),
        ],
        if (forgeHostsDesktopWidget) ...<Widget>[
          const SizedBox(height: ForgeSpacing.md),
          Section(
            state: SectionViewState(title: l10n.widgetsDesktopTitle),
            intents: const _WidgetsSectionIntents(),
            child: const DesktopPreferencesSection(),
          ),
        ],
        if (!forgeHostsHomeScreenWidgets && !forgeHostsDesktopWidget)
          Padding(
            padding: const EdgeInsets.only(top: ForgeSpacing.md),
            child: Text(l10n.widgetSettingsUnavailable),
          ),
      ],
    );
  }
}

/// A plain-language explanation of what widgets are for.
class _Intro extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(ForgeSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              context.l10n.widgetsIntroTitle,
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: ForgeSpacing.xs),
            Text(
              context.l10n.widgetsIntroBody,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The five mobile surfaces, each with a live preview and its row setting.
class _HomeScreenWidgets extends ConsumerWidget {
  const _HomeScreenWidgets();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final bool available = ref.watch(widgetHostAvailableProvider);
    return Section(
      state: SectionViewState(title: l10n.widgetsAvailableTitle),
      intents: const _WidgetsSectionIntents(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            available
                ? l10n.widgetSettingsHowTo
                : l10n.widgetSettingsUnavailable,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: ForgeSpacing.sm),
          for (final WidgetSurface surface in WidgetSurface.values)
            Padding(
              padding: const EdgeInsets.only(bottom: ForgeSpacing.sm),
              child: _SurfaceCard(surface: surface, enabled: available),
            ),
          if (available)
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                key: const Key('widgets-refresh'),
                onPressed: () => unawaited(_refresh(context, ref)),
                icon: const Icon(Icons.refresh),
                label: Text(l10n.widgetSettingsRefresh),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _refresh(BuildContext context, WidgetRef ref) async {
    final WidgetPublisher? publisher = ref.read(widgetPublisherProvider);
    final ProfileId? profile = ref.read(widgetProfileProvider);
    final AppLocalizations l10n = context.l10n;
    if (publisher == null || profile == null) {
      return;
    }
    final Set<WidgetSurface> failures = await publisher.publishAll(profile);
    ref.invalidate(widgetSnapshotPreviewProvider);
    if (context.mounted) {
      showForgeMessage(
        context,
        failures.isEmpty
            ? l10n.widgetsRefreshed
            : '${l10n.widgetsRefreshed} ${failures.length} widget(s) failed. Retry.',
      );
    }
  }
}

/// One surface: name, purpose, live preview, and its row count.
class _SurfaceCard extends ConsumerWidget {
  const _SurfaceCard({required this.surface, required this.enabled});

  final WidgetSurface surface;
  final bool enabled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ThemeData theme = Theme.of(context);
    final AppLocalizations l10n = context.l10n;
    final int rows = ref.watch(widgetPreferencesProvider).rowLimitFor(surface);

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(ForgeSpacing.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  _iconFor(surface),
                  size: 20,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: ForgeSpacing.xs),
                Expanded(
                  child: Text(
                    _titleFor(l10n, surface),
                    style: theme.textTheme.titleSmall,
                  ),
                ),
              ],
            ),
            const SizedBox(height: ForgeSpacing.xxs),
            Text(
              _descriptionFor(l10n, surface),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: ForgeSpacing.xs),
            _SurfaceCapability(surface: surface),
            const SizedBox(height: ForgeSpacing.sm),
            _SurfacePreview(surface: surface, rows: rows),
            if (enabled) ...<Widget>[
              const SizedBox(height: ForgeSpacing.xs),
              _RowLimitControl(surface: surface, rows: rows),
            ],
          ],
        ),
      ),
    );
  }
}

/// What this surface can do **on the home screen**, stated plainly.
///
/// The launcher's own description for the habits widget used to promise "tick
/// today's habits off without opening Forge" while every tap opened Forge. Now
/// that the actions are real, the app says which ones exist per surface — and for
/// a read-only surface it says that instead of implying an action it does not
/// have.
class _SurfaceCapability extends StatelessWidget {
  const _SurfaceCapability({required this.surface});

  final WidgetSurface surface;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AppLocalizations l10n = context.l10n;
    final String label = switch (surface) {
      WidgetSurface.todayTasks => l10n.widgetsActionCompleteTask,
      WidgetSurface.habitChecklist => l10n.widgetsActionCheckHabit,
      WidgetSurface.quickNote => l10n.widgetsActionCapture,
      WidgetSurface.studyFocusCountdown => l10n.widgetsActionFocusControls,
      WidgetSurface.roadmapProgress => l10n.widgetsActionOpenOnly,
    };
    final bool actionable = surface != WidgetSurface.roadmapProgress;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Icon(
          actionable ? Icons.touch_app_outlined : Icons.open_in_new,
          size: 14,
          color: actionable
              ? theme.colorScheme.primary
              : theme.colorScheme.onSurfaceVariant,
        ),
        const SizedBox(width: ForgeSpacing.xs),
        Expanded(
          child: Text(
            label,
            style: theme.textTheme.labelMedium?.copyWith(
              color: actionable
                  ? theme.colorScheme.primary
                  : theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}

/// The row-count stepper for one surface.
class _RowLimitControl extends ConsumerWidget {
  const _RowLimitControl({required this.surface, required this.rows});

  final WidgetSurface surface;
  final int rows;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    return Row(
      children: <Widget>[
        Expanded(child: Text(l10n.widgetsRowsLabel(rows))),
        IconButton(
          key: Key('widgets-rows-down-${surface.wireName}'),
          tooltip: l10n.widgetsRowsFewer,
          onPressed: rows <= WidgetPreferences.minRowLimit
              ? null
              : () => unawaited(
                  ref
                      .read(widgetPreferencesControllerProvider.notifier)
                      .setRowLimit(surface, rows - 1),
                ),
          icon: const Icon(Icons.remove_circle_outline),
        ),
        IconButton(
          key: Key('widgets-rows-up-${surface.wireName}'),
          tooltip: l10n.widgetsRowsMore,
          onPressed: rows >= WidgetPreferences.maxRowLimit
              ? null
              : () => unawaited(
                  ref
                      .read(widgetPreferencesControllerProvider.notifier)
                      .setRowLimit(surface, rows + 1),
                ),
          icon: const Icon(Icons.add_circle_outline),
        ),
      ],
    );
  }
}

/// Renders the surface's published snapshot the way the widget renders it.
class _SurfacePreview extends ConsumerWidget {
  const _SurfacePreview({required this.surface, required this.rows});

  final WidgetSurface surface;
  final int rows;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ThemeData theme = Theme.of(context);
    final AppLocalizations l10n = context.l10n;
    final AsyncValue<WidgetSnapshot?> snapshot = ref.watch(
      widgetSnapshotPreviewProvider(surface),
    );

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(ForgeSpacing.sm),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(ForgeRadii.card),
      ),
      child: switch (snapshot) {
        AsyncValue<WidgetSnapshot?>(hasError: true) => Text(
          l10n.widgetsPreviewUnavailable,
          style: theme.textTheme.bodySmall,
        ),
        AsyncValue<WidgetSnapshot?>(isLoading: true) => Text(
          l10n.widgetsPreviewLoading,
          style: theme.textTheme.bodySmall,
        ),
        AsyncValue<WidgetSnapshot?>(value: final WidgetSnapshot? value) =>
          _previewBody(context, value),
      },
    );
  }

  Widget _previewBody(BuildContext context, WidgetSnapshot? snapshot) {
    final ThemeData theme = Theme.of(context);
    final AppLocalizations l10n = context.l10n;
    if (snapshot == null) {
      // No snapshot at all is what the native provider turns into
      // "open Forge" — the exact state three surfaces were stuck in.
      return Text(
        l10n.widgetsPreviewNotPublished,
        style: theme.textTheme.bodySmall,
      );
    }
    if (snapshot.redacted) {
      return Text(l10n.widgetsPreviewHidden, style: theme.textTheme.bodySmall);
    }
    if (snapshot.items.isEmpty) {
      // Each surface names its OWN reason. One shared "Nothing to show right
      // now" told a user with no goals exactly as much as it told a user whose
      // read had failed, which is why the Roadmap widget read as broken.
      return Text(
        _emptyReasonFor(l10n, surface),
        style: theme.textTheme.bodySmall,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        for (final WidgetSnapshotItem item in snapshot.items.take(rows))
          Padding(
            padding: const EdgeInsets.only(bottom: ForgeSpacing.xxs),
            child: Row(
              children: <Widget>[
                Icon(
                  item.isComplete
                      ? Icons.check_circle
                      : Icons.radio_button_unchecked,
                  size: 14,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: ForgeSpacing.xs),
                Expanded(
                  child: Text(
                    item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
                if (item.subtitle != null)
                  Text(
                    item.subtitle!,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

IconData _iconFor(WidgetSurface surface) => switch (surface) {
  WidgetSurface.todayTasks => Icons.check_circle_outline,
  WidgetSurface.habitChecklist => Icons.repeat,
  WidgetSurface.quickNote => Icons.sticky_note_2_outlined,
  WidgetSurface.studyFocusCountdown => Icons.timer_outlined,
  WidgetSurface.roadmapProgress => Icons.flag_outlined,
};

String _titleFor(AppLocalizations l10n, WidgetSurface surface) =>
    switch (surface) {
      WidgetSurface.todayTasks => l10n.widgetSurfaceTodayTasksTitle,
      WidgetSurface.habitChecklist => l10n.widgetSurfaceHabitsTitle,
      WidgetSurface.quickNote => l10n.widgetSurfaceQuickNoteTitle,
      WidgetSurface.studyFocusCountdown => l10n.widgetSurfaceFocusTitle,
      WidgetSurface.roadmapProgress => l10n.widgetSurfaceRoadmapTitle,
    };

String _descriptionFor(AppLocalizations l10n, WidgetSurface surface) =>
    switch (surface) {
      WidgetSurface.todayTasks => l10n.widgetSurfaceTodayTasksBody,
      WidgetSurface.habitChecklist => l10n.widgetSurfaceHabitsBody,
      WidgetSurface.quickNote => l10n.widgetSurfaceQuickNoteBody,
      WidgetSurface.studyFocusCountdown => l10n.widgetSurfaceFocusBody,
      WidgetSurface.roadmapProgress => l10n.widgetSurfaceRoadmapBody,
    };

/// Why this surface is empty right now, in the surface's own terms.
///
/// Exhaustive on purpose: a new surface without a stated reason will not compile,
/// which is the guard that stops the generic blank line coming back.
String _emptyReasonFor(AppLocalizations l10n, WidgetSurface surface) =>
    switch (surface) {
      WidgetSurface.todayTasks => l10n.widgetsEmptyTodayTasks,
      WidgetSurface.habitChecklist => l10n.widgetsEmptyHabits,
      WidgetSurface.quickNote => l10n.widgetsEmptyQuickNote,
      WidgetSurface.studyFocusCountdown => l10n.widgetsEmptyFocus,
      WidgetSurface.roadmapProgress => l10n.widgetsEmptyRoadmap,
    };

/// The screen owns its own state, so the section's collapse/retry intents are
/// intentionally inert rather than pretending to offer a retry.
final class _WidgetsSectionIntents implements SectionIntents {
  const _WidgetsSectionIntents();

  @override
  void actionInvoked() {}

  @override
  void collapseToggled() {}

  @override
  void retryRequested() {}
}
