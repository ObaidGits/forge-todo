import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge/app/capture/global_capture_shortcut_providers.dart';
import 'package:forge/core/ui/components/forge_components.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/global_capture_shortcut.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// The command palette: a global *accelerator* for navigation and quick actions
/// (`UXR-SCR-011`, `R-SEARCH-004`).
///
/// The palette is a global action, not a destination (`UXR-IA-002`). It is
/// migrated to Foundry tokens and the shared component contracts — grouped
/// results render as [Section]s of [ActionRow]s and every non-result state
/// (empty, no-match, loading, error) renders through [StateView] — and it
/// **never replaces visible navigation** (`UXR-FND-001`). Every command it
/// exposes also has a guaranteed visible non-palette path (`UXR-A11Y-002`);
/// see [CommandVisiblePath] and [commandPaletteVisiblePaths].
///
/// It composes an autofocus query field, grouped command results with visible
/// group labels, and the resolved open shortcut; keyboard traversal follows the
/// list semantics of [ActionRow] (arrows move, Enter opens). Palette entries use
/// public terminology and localized keys only (`UXR-FND-005`, `UXR-LOC-002`).

/// The group a palette command belongs to. Results are presented grouped under
/// a visible, localized [Section] heading (`UXR-SCR-011`).
enum CommandGroup {
  /// Global actions (search, capture, recent activity).
  actions,

  /// Navigation to a place or management surface.
  navigation,
}

/// The guaranteed visible, non-palette affordance a command is *also* reachable
/// from (`UXR-A11Y-002`, `UXR-SCR-011`). The palette is only an accelerator, so
/// every command it exposes maps to exactly one of these always-discoverable
/// paths; none is palette-only.
enum CommandVisiblePath {
  /// A persistent app-bar action button in the shell.
  appBarAction,

  /// A primary navigation destination (bottom bar / rail / Navigate menu).
  navigationDestination,

  /// A desktop application menu-bar item.
  desktopMenu,

  /// A row reachable from within the Settings screen.
  settingsScreen,
}

/// One command in the palette. Presentation-only data: an id, a localized
/// public label, its [group], the guaranteed [visiblePath], and the action.
final class CommandPaletteEntry {
  const CommandPaletteEntry({
    required this.id,
    required this.label,
    required this.group,
    required this.visiblePath,
    required this.run,
  });

  /// Stable, non-localized identity used for keys and the visible-path map.
  final String id;

  /// The already-localized, public-terminology command label.
  final String label;

  /// The group this command is presented under.
  final CommandGroup group;

  /// The guaranteed visible non-palette path for this command (`UXR-A11Y-002`).
  final CommandVisiblePath visiblePath;

  /// Runs the command. Behavior is unchanged from the pre-migration palette.
  final void Function(BuildContext context) run;
}

/// The load status of the palette's command list. The default command set is
/// built synchronously, so production opens in [loaded]; [loading] and [error]
/// are implemented for a future async command source and are the states the
/// shared [StateView] renders (`UXR-SCR-011`).
enum CommandPaletteStatus { loading, loaded, error }

/// A group of already-filtered results plus its visible localized heading.
@immutable
final class CommandPaletteResultGroup {
  const CommandPaletteResultGroup({
    required this.group,
    required this.label,
    required this.entries,
  });

  final CommandGroup group;
  final String label;
  final List<CommandPaletteEntry> entries;
}

/// Typed intents the presentation-only [CommandPaletteView] emits.
abstract interface class CommandPaletteIntents {
  /// The query text changed.
  void queryChanged(String value);

  /// The query field was submitted (Enter): run the top match if any.
  void submitted();

  /// A result row was activated.
  void activated(CommandPaletteEntry entry);

  /// The error-state retry action was invoked.
  void retryRequested();
}

/// Opens the command palette dialog. Behavior is preserved: the same command
/// set and actions are exposed, only re-presented (`UXR-SCR-011`).
Future<void> showCommandPalette(
  BuildContext context, {
  VoidCallback? onQuickCapture,
  VoidCallback? onRecentActivity,
}) {
  return showDialog<void>(
    context: context,
    builder: (BuildContext dialogContext) => _CommandPaletteDialog(
      onQuickCapture: onQuickCapture,
      onRecentActivity: onRecentActivity,
    ),
  );
}

/// Builds the default command set: global actions plus navigation to each main
/// destination and management surface. The set and the actions are identical to
/// the pre-migration palette (behavior-preserving); only the [group] and
/// [visiblePath] presentation metadata is added.
List<CommandPaletteEntry> buildDefaultCommands(
  AppLocalizations l10n, {
  VoidCallback? onQuickCapture,
  VoidCallback? onRecentActivity,
}) {
  void go(BuildContext context, String location) => context.go(location);
  return <CommandPaletteEntry>[
    // ---- Actions ----
    CommandPaletteEntry(
      id: 'search',
      label: l10n.commandOpenSearch,
      group: CommandGroup.actions,
      visiblePath: CommandVisiblePath.appBarAction,
      run: (BuildContext c) => go(c, '/search'),
    ),
    CommandPaletteEntry(
      id: 'quick-capture',
      label: l10n.commandQuickCapture,
      group: CommandGroup.actions,
      visiblePath: CommandVisiblePath.appBarAction,
      run: (_) => onQuickCapture?.call(),
    ),
    if (onRecentActivity != null)
      CommandPaletteEntry(
        id: 'recent-activity',
        label: l10n.captureRecentActivityTitle,
        group: CommandGroup.actions,
        // Reachable outside the palette via the desktop View menu
        // (`UXR-A11Y-002`); see [DesktopMenuBar].
        visiblePath: CommandVisiblePath.desktopMenu,
        run: (_) => onRecentActivity(),
      ),
    // ---- Navigation ----
    CommandPaletteEntry(
      id: 'today',
      label: l10n.commandGoTo(l10n.navToday),
      group: CommandGroup.navigation,
      visiblePath: CommandVisiblePath.navigationDestination,
      run: (BuildContext c) => go(c, '/today'),
    ),
    CommandPaletteEntry(
      id: 'tasks',
      label: l10n.commandGoTo(l10n.navTasks),
      group: CommandGroup.navigation,
      visiblePath: CommandVisiblePath.navigationDestination,
      run: (BuildContext c) => go(c, '/tasks'),
    ),
    CommandPaletteEntry(
      id: 'goals',
      label: l10n.commandGoTo(l10n.navGoals),
      group: CommandGroup.navigation,
      visiblePath: CommandVisiblePath.navigationDestination,
      run: (BuildContext c) => go(c, '/goals'),
    ),
    CommandPaletteEntry(
      id: 'learn',
      label: l10n.commandGoTo(l10n.navLearn),
      group: CommandGroup.navigation,
      visiblePath: CommandVisiblePath.navigationDestination,
      run: (BuildContext c) => go(c, '/learn'),
    ),
    CommandPaletteEntry(
      id: 'habits',
      label: l10n.commandGoTo(l10n.navHabits),
      group: CommandGroup.navigation,
      visiblePath: CommandVisiblePath.navigationDestination,
      run: (BuildContext c) => go(c, '/habits'),
    ),
    CommandPaletteEntry(
      id: 'notes',
      label: l10n.commandGoTo(l10n.navNotes),
      group: CommandGroup.navigation,
      visiblePath: CommandVisiblePath.navigationDestination,
      run: (BuildContext c) => go(c, '/notes'),
    ),
    CommandPaletteEntry(
      id: 'planner',
      label: l10n.commandGoTo(l10n.navPlanner),
      group: CommandGroup.navigation,
      visiblePath: CommandVisiblePath.navigationDestination,
      run: (BuildContext c) => go(c, '/planner'),
    ),
    CommandPaletteEntry(
      id: 'focus',
      label: l10n.commandGoTo(l10n.navFocus),
      group: CommandGroup.navigation,
      visiblePath: CommandVisiblePath.navigationDestination,
      run: (BuildContext c) => go(c, '/focus'),
    ),
    CommandPaletteEntry(
      id: 'settings',
      label: l10n.commandOpenSettings,
      group: CommandGroup.navigation,
      visiblePath: CommandVisiblePath.navigationDestination,
      run: (BuildContext c) => go(c, '/settings'),
    ),
    CommandPaletteEntry(
      id: 'areas',
      label: l10n.commandManageAreas,
      group: CommandGroup.navigation,
      visiblePath: CommandVisiblePath.settingsScreen,
      run: (BuildContext c) => go(c, '/settings/areas'),
    ),
  ];
}

/// The guaranteed visible non-palette path for every command the palette can
/// expose (`UXR-A11Y-002`, `UXR-SCR-011`). The palette is an accelerator, so no
/// command is palette-only: this map is the single source of truth the shell
/// and the reachability test assert against.
Map<String, CommandVisiblePath> commandPaletteVisiblePaths(
  AppLocalizations l10n,
) {
  final Map<String, CommandVisiblePath> paths = <String, CommandVisiblePath>{};
  for (final CommandPaletteEntry entry in buildDefaultCommands(
    l10n,
    // Force every conditional command (e.g. recent activity) into the set so
    // the map covers the full palette surface.
    onQuickCapture: () {},
    onRecentActivity: () {},
  )) {
    paths[entry.id] = entry.visiblePath;
  }
  return paths;
}

/// The resolved shortcut that opens the palette (`UXR-SCR-011`).
///
/// The open chord (`Ctrl+Shift+P` on Linux/Windows, `Cmd+Shift+P` on Apple) is
/// resolved through the same conflict-resolution policy the global capture
/// shortcut uses (`UXR-CAP-011`): an OS-reserved / higher-priority binding wins
/// the chord and yields "Not assigned" rather than shadowing it. The palette's
/// visible paths remain regardless of this state.
GlobalCaptureShortcut resolvePaletteOpenShortcut({
  TargetPlatform? platform,
  List<ForgeCommandBinding> reserved = const <ForgeCommandBinding>[],
}) {
  final CapturePlatform family = capturePlatformFor(
    platform ?? defaultTargetPlatform,
  );
  final CaptureChord chord = captureChordFrom(
    LogicalKeyboardKey.keyP,
    label: 'P',
    modifiers: <CaptureModifier>{
      family == CapturePlatform.apple
          ? CaptureModifier.meta
          : CaptureModifier.control,
      CaptureModifier.shift,
    },
  );
  return GlobalCaptureShortcutResolver(reserved: reserved).resolve(chord);
}

/// The localized label for the resolved open [shortcut] (`UXR-SCR-011`).
String paletteOpenShortcutLabel(
  AppLocalizations l10n,
  GlobalCaptureShortcut shortcut,
) {
  return switch (shortcut) {
    CaptureShortcutAssigned(:final CaptureChord chord) =>
      l10n.commandPaletteOpenShortcut(chord.label),
    CaptureShortcutNotAssigned() => l10n.commandPaletteShortcutUnassigned,
  };
}

class _CommandPaletteDialog extends StatefulWidget {
  const _CommandPaletteDialog({this.onQuickCapture, this.onRecentActivity});

  final VoidCallback? onQuickCapture;
  final VoidCallback? onRecentActivity;

  @override
  State<_CommandPaletteDialog> createState() => _CommandPaletteDialogState();
}

class _CommandPaletteDialogState extends State<_CommandPaletteDialog>
    implements CommandPaletteIntents {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final List<CommandPaletteEntry> all = buildDefaultCommands(
      l10n,
      onQuickCapture: widget.onQuickCapture,
      onRecentActivity: widget.onRecentActivity,
    );
    final List<CommandPaletteResultGroup> groups = _groupAndFilter(
      l10n,
      all,
      _query,
    );
    return CommandPaletteView(
      status: CommandPaletteStatus.loaded,
      query: _query,
      groups: groups,
      openShortcut: resolvePaletteOpenShortcut(),
      intents: this,
    );
  }

  @override
  void queryChanged(String value) => setState(() => _query = value);

  @override
  void submitted() {
    final CommandPaletteEntry? first = _firstMatch();
    if (first != null) {
      activated(first);
    }
  }

  @override
  void activated(CommandPaletteEntry entry) {
    Navigator.of(context).pop();
    entry.run(context);
  }

  @override
  void retryRequested() {
    // The default command set is built synchronously and cannot fail, so the
    // error state is not reachable in production; a rebuild is the safe retry.
    setState(() {});
  }

  CommandPaletteEntry? _firstMatch() {
    final AppLocalizations l10n = context.l10n;
    final List<CommandPaletteResultGroup> groups = _groupAndFilter(
      l10n,
      buildDefaultCommands(
        l10n,
        onQuickCapture: widget.onQuickCapture,
        onRecentActivity: widget.onRecentActivity,
      ),
      _query,
    );
    for (final CommandPaletteResultGroup group in groups) {
      if (group.entries.isNotEmpty) {
        return group.entries.first;
      }
    }
    return null;
  }
}

/// Groups [all] into ordered [CommandPaletteResultGroup]s, filtering by [query]
/// (case-insensitive substring match on the label). Empty groups are dropped so
/// only groups with results render a heading.
List<CommandPaletteResultGroup> _groupAndFilter(
  AppLocalizations l10n,
  List<CommandPaletteEntry> all,
  String query,
) {
  final String q = query.trim().toLowerCase();
  bool matches(CommandPaletteEntry e) =>
      q.isEmpty || e.label.toLowerCase().contains(q);

  List<CommandPaletteEntry> inGroup(CommandGroup group) => all
      .where((CommandPaletteEntry e) => e.group == group && matches(e))
      .toList(growable: false);

  final List<CommandPaletteResultGroup> groups = <CommandPaletteResultGroup>[];
  final List<CommandPaletteEntry> actions = inGroup(CommandGroup.actions);
  if (actions.isNotEmpty) {
    groups.add(
      CommandPaletteResultGroup(
        group: CommandGroup.actions,
        label: l10n.commandGroupActions,
        entries: actions,
      ),
    );
  }
  final List<CommandPaletteEntry> navigation = inGroup(CommandGroup.navigation);
  if (navigation.isNotEmpty) {
    groups.add(
      CommandPaletteResultGroup(
        group: CommandGroup.navigation,
        label: l10n.commandGroupNavigation,
        entries: navigation,
      ),
    );
  }
  return groups;
}

/// The presentation-only command palette body: an autofocus query field, the
/// resolved open shortcut, and either the grouped results ([Section] +
/// [ActionRow]) or a [StateView] for the empty / no-match / loading / error
/// states (`UXR-SCR-011`). It receives immutable inputs and emits typed
/// [CommandPaletteIntents]; it owns no controllers or repositories.
final class CommandPaletteView extends StatelessWidget {
  const CommandPaletteView({
    required this.status,
    required this.query,
    required this.groups,
    required this.openShortcut,
    required this.intents,
    super.key,
  });

  final CommandPaletteStatus status;
  final String query;
  final List<CommandPaletteResultGroup> groups;
  final GlobalCaptureShortcut openShortcut;
  final CommandPaletteIntents intents;

  bool get _hasQuery => query.trim().isNotEmpty;

  int get _resultCount => groups.fold(
    0,
    (int sum, CommandPaletteResultGroup g) => sum + g.entries.length,
  );

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: ForgeSizes.formMaxWidth,
          maxHeight: _paletteMaxHeight,
        ),
        child: Semantics(
          label: l10n.commandPaletteLabel,
          container: true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.all(ForgeSpacing.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    TextField(
                      autofocus: true,
                      decoration: InputDecoration(
                        labelText: l10n.commandPaletteTitle,
                        hintText: l10n.commandPaletteHint,
                        prefixIcon: const Icon(Icons.bolt_outlined),
                        border: const OutlineInputBorder(),
                      ),
                      onChanged: intents.queryChanged,
                      onSubmitted: (_) => intents.submitted(),
                    ),
                    const SizedBox(height: ForgeSpacing.xs),
                    Text(
                      paletteOpenShortcutLabel(l10n, openShortcut),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Flexible(child: _body(context, l10n)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _body(BuildContext context, AppLocalizations l10n) {
    switch (status) {
      case CommandPaletteStatus.loading:
        return StateView(
          state: StateViewState(
            kind: StateViewKind.loading,
            title: l10n.commandPaletteLoadingTitle,
            explanation: l10n.commandPaletteLoadingBody,
            // The palette is a small overlay with no cached list to preserve;
            // use the quiet, non-replacing loading indicator (with a visible
            // title) rather than a full-height skeleton.
            hasLocalProjection: true,
          ),
          intents: const _NoStateViewIntents(),
        );
      case CommandPaletteStatus.error:
        return StateView(
          state: StateViewState(
            kind: StateViewKind.error,
            title: l10n.commandPaletteErrorTitle,
            explanation: l10n.commandPaletteErrorBody,
            primaryActionLabel: l10n.commandPaletteRetry,
          ),
          intents: _RetryStateViewIntents(intents.retryRequested),
        );
      case CommandPaletteStatus.loaded:
        if (_resultCount == 0) {
          // No-match when a query is present; otherwise there are genuinely no
          // commands to show (defensive). Both render via StateView.
          return StateView(
            state: _hasQuery
                ? StateViewState(
                    kind: StateViewKind.empty,
                    title: l10n.commandPaletteNoMatchTitle,
                    explanation: l10n.commandPaletteNoMatchBody(query.trim()),
                  )
                : StateViewState(
                    kind: StateViewKind.empty,
                    title: l10n.commandPaletteEmptyTitle,
                    explanation: l10n.commandPaletteEmptyBody,
                  ),
            intents: const _NoStateViewIntents(),
          );
        }
        return _Results(groups: groups, intents: intents);
    }
  }
}

/// The grouped results list: one [Section] per group, each holding the group's
/// [ActionRow]s. Keyboard list semantics (arrows move, Enter opens) come from
/// [ActionRow] (`UXR-SCR-011`).
class _Results extends StatelessWidget {
  const _Results({required this.groups, required this.intents});

  final List<CommandPaletteResultGroup> groups;
  final CommandPaletteIntents intents;

  @override
  Widget build(BuildContext context) {
    // Flatten to an id→entry lookup so the ActionRow open intent (which carries
    // only the opaque id) maps back to the command.
    final Map<String, CommandPaletteEntry> byId = <String, CommandPaletteEntry>{
      for (final CommandPaletteResultGroup g in groups)
        for (final CommandPaletteEntry e in g.entries) e.id: e,
    };
    final ActionRowIntents rowIntents = _CommandRowIntents((OpaqueRouteId id) {
      final CommandPaletteEntry? entry = byId[id.value];
      if (entry != null) {
        intents.activated(entry);
      }
    });
    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.symmetric(
        horizontal: ForgeSpacing.md,
        vertical: ForgeSpacing.sm,
      ),
      children: <Widget>[
        for (int i = 0; i < groups.length; i++) ...<Widget>[
          if (i > 0) const SizedBox(height: ForgeSpacing.md),
          Section(
            state: SectionViewState(
              title: groups[i].label,
              count: groups[i].entries.length,
            ),
            intents: const _NoSectionIntents(),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                for (final CommandPaletteEntry entry in groups[i].entries)
                  ActionRow(
                    key: ValueKey<String>('command-${entry.id}'),
                    state: ActionRowViewState(
                      id: OpaqueRouteId(entry.id),
                      title: entry.label,
                      canToggle: false,
                      hasMenu: false,
                    ),
                    intents: rowIntents,
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

/// Adapts [ActionRow]'s intents to the palette: only "open" is meaningful
/// (commands are not completable and carry no per-row menu).
class _CommandRowIntents implements ActionRowIntents {
  const _CommandRowIntents(this.onOpen);

  final void Function(OpaqueRouteId id) onOpen;

  @override
  Future<CommitResult<OpaqueRouteId>> toggleRequested(OpaqueRouteId id) async =>
      CommitCommitted<OpaqueRouteId>(id);

  @override
  void openRequested(OpaqueRouteId id) => onOpen(id);

  @override
  void menuRequested(OpaqueRouteId id) {}

  @override
  void moveRequested(OpaqueRouteId id, int delta) {}
}

/// A no-op [SectionIntents] — palette group headings are decorative labels with
/// no action, collapse, or retry.
class _NoSectionIntents implements SectionIntents {
  const _NoSectionIntents();

  @override
  void actionInvoked() {}

  @override
  void collapseToggled() {}

  @override
  void retryRequested() {}
}

/// A no-op [StateViewIntents] for states with no action (empty/no-match/loading).
class _NoStateViewIntents implements StateViewIntents {
  const _NoStateViewIntents();

  @override
  void primaryActionInvoked() {}

  @override
  void secondaryActionInvoked() {}
}

/// A [StateViewIntents] that routes the error-state primary action to retry.
class _RetryStateViewIntents implements StateViewIntents {
  const _RetryStateViewIntents(this.onRetry);

  final VoidCallback onRetry;

  @override
  void primaryActionInvoked() => onRetry();

  @override
  void secondaryActionInvoked() {}
}

/// Palette overlay max height. Not a design token (it is the palette's own
/// layout constant, not a shared spacing/radius value) and not flagged by the
/// token-discipline guard.
const double _paletteMaxHeight = 480;
