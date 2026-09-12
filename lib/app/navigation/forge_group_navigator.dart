/// Grouped-navigation switchers (`UXR-IA-004`, design.md "Information
/// architecture").
///
/// On compact/medium, the primary navigation exposes exactly five destinations;
/// two of them — **Progress** and **More** — are *groups* that reveal their
/// member destinations through a switcher rather than routing directly. This
/// file defines:
///
///  * [ForgeNavGroup] — the two grouped primary destinations and their member
///    lists (which differ by shell class, since `large` promotes Planner/Focus
///    to direct destinations and therefore omits them from the More group).
///  * [ForgeGroupItem] — one member destination within a group, with its route
///    location and semantic icon.
///  * [forgeGroupPresentationFor] — the pure per-shell-class presentation
///    selection (compact → modal bottom sheet, medium → side sheet,
///    expanded/large → persistent context navigator when pane minima hold, else
///    the side sheet).
///  * [showForgeGroupSwitcher] — opens the switcher with the resolved
///    presentation and returns the chosen item (or `null` when cancelled).
///  * [ForgeGroupSwitcherView] / [ForgeContextNavigator] — the presentation
///    widgets with the full keyboard/position/focus semantics.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge/app/navigation/forge_primary_destination.dart';
import 'package:forge/app/navigation/forge_shell_class.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/icons/forge_icon.dart';
import 'package:forge/core/ui/icons/forge_icon_token.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Minimum available width (logical px) at which a persistent context navigator
/// can appear beside the main content: the context sidebar minimum (216 dp) plus
/// the main operational content minimum (480 dp), from design.md "Pane
/// constants". Below this the switcher falls back to the side sheet.
///
/// The full [PaneHost] constant set and minimum-driven pane appearance are owned
/// by task 4.3; this single derived minimum is all the switcher needs to decide
/// between the context navigator and the side-sheet fallback.
const double forgeContextNavigatorMinWidth = 696;

/// Default width (logical px) of the leading context navigator panel — the
/// context sidebar default from design.md "Pane constants".
const double _contextNavigatorWidth = 240;

/// Default width (logical px) of the trailing side sheet — the inspector
/// default from design.md "Pane constants".
const double _sideSheetWidth = 320;

/// How a grouped-navigation switcher is presented for a given shell class
/// (`UXR-IA-004`).
enum ForgeGroupPresentation {
  /// Compact: a complete, labeled modal bottom sheet.
  modalSheet,

  /// Medium (and the expanded/large fallback): a trailing modal side sheet.
  sideSheet,

  /// Expanded/large with pane minima satisfied: a persistent leading context
  /// navigator.
  contextNavigator,
}

/// The pure per-shell-class presentation selection (`UXR-IA-004`).
///
/// Compact resolves to a modal bottom sheet and medium to a side sheet.
/// Expanded and large resolve to the persistent context navigator when
/// [paneMinimaHold] (the context sidebar and main content minimums both fit),
/// otherwise they fall back to the side sheet so the switcher never clips.
ForgeGroupPresentation forgeGroupPresentationFor(
  ForgeShellClass shellClass, {
  required bool paneMinimaHold,
}) => switch (shellClass) {
  ForgeShellClass.compact => ForgeGroupPresentation.modalSheet,
  ForgeShellClass.medium => ForgeGroupPresentation.sideSheet,
  ForgeShellClass.expanded || ForgeShellClass.large =>
    paneMinimaHold
        ? ForgeGroupPresentation.contextNavigator
        : ForgeGroupPresentation.sideSheet,
};

/// The two grouped primary destinations that own a switcher (`UXR-IA-004`).
enum ForgeNavGroup {
  /// Progress groups Goals, Learning Resources, and Habits.
  progress(ForgePrimaryDestination.progress),

  /// More groups Planner, Focus, Dashboard, Insights, Fitness, Settings,
  /// Account & Sync, and Recovery (Planner/Focus omitted on `large`).
  more(ForgePrimaryDestination.more);

  const ForgeNavGroup(this.primary);

  /// The primary destination this group is selected for.
  final ForgePrimaryDestination primary;

  /// The already-localized group heading (the primary destination's label).
  String heading(AppLocalizations strings) => switch (this) {
    ForgeNavGroup.progress => strings.navProgress,
    ForgeNavGroup.more => strings.navMore,
  };

  /// The member destinations shown in the switcher for this group.
  ///
  /// Progress always lists Goals, Learning Resources, and Habits. More lists
  /// Planner, Focus, Dashboard, Insights, Widgets, Fitness, Settings, Account &
  /// Sync, and Recovery on compact/medium; at `large`, Planner and Focus are
  /// direct destinations, so the group omits them (`UXR-IA-004`).
  ///
  /// Widgets sits beside Insights rather than inside Settings: it is a surface a
  /// user visits to read and arrange their home screen, not a preference they
  /// set once (R-WIDGET-001).
  List<ForgeGroupItem> items({required bool isLarge}) => switch (this) {
    ForgeNavGroup.progress => const <ForgeGroupItem>[
      ForgeGroupItem.goals,
      ForgeGroupItem.learningResources,
      ForgeGroupItem.habits,
    ],
    ForgeNavGroup.more =>
      isLarge
          ? const <ForgeGroupItem>[
              ForgeGroupItem.dashboard,
              ForgeGroupItem.insights,
              ForgeGroupItem.widgets,
              ForgeGroupItem.fitness,
              ForgeGroupItem.settings,
              ForgeGroupItem.accountSync,
              ForgeGroupItem.recovery,
            ]
          : const <ForgeGroupItem>[
              ForgeGroupItem.widgets,
              ForgeGroupItem.planner,
              ForgeGroupItem.focus,
              ForgeGroupItem.dashboard,
              ForgeGroupItem.insights,
              ForgeGroupItem.fitness,
              ForgeGroupItem.settings,
              ForgeGroupItem.accountSync,
              ForgeGroupItem.recovery,
            ],
  };
}

/// One member destination within a group switcher (`UXR-IA-004`).
enum ForgeGroupItem {
  goals('/goals', ForgeIconToken.goals),
  learningResources('/learn', ForgeIconToken.learn),
  habits('/habits', ForgeIconToken.habits),
  planner('/planner', ForgeIconToken.planner),
  focus('/focus', ForgeIconToken.focus),
  dashboard('/dashboard', ForgeIconToken.dashboard),
  insights('/insights', ForgeIconToken.insights),
  widgets('/widgets', ForgeIconToken.widgets),
  fitness('/fitness', ForgeIconToken.fitness),
  settings('/settings', ForgeIconToken.settings),
  accountSync('/account-sync', ForgeIconToken.accountSync),
  recovery('/recovery', ForgeIconToken.recovery);

  const ForgeGroupItem(this.location, this.iconToken);

  /// The route location this item activates to.
  final String location;

  /// The semantic icon meaning rendered via [ForgeIcon].
  final ForgeIconToken iconToken;

  /// The already-localized destination label. Learning Resources uses its full
  /// public term in the switcher; every other item reuses its navigation label.
  String label(AppLocalizations strings) => switch (this) {
    ForgeGroupItem.goals => strings.navGoals,
    ForgeGroupItem.learningResources => strings.navLearningResources,
    ForgeGroupItem.habits => strings.navHabits,
    ForgeGroupItem.planner => strings.navPlanner,
    ForgeGroupItem.focus => strings.navFocus,
    ForgeGroupItem.dashboard => strings.navDashboard,
    ForgeGroupItem.insights => strings.navInsights,
    ForgeGroupItem.widgets => strings.navWidgets,
    ForgeGroupItem.fitness => strings.navFitness,
    ForgeGroupItem.settings => strings.navSettings,
    ForgeGroupItem.accountSync => strings.navAccountSync,
    ForgeGroupItem.recovery => strings.navRecovery,
  };

  /// Whether [activeLocation] is the currently active route for this item. A
  /// route is current when it equals the item location or is a sub-route
  /// beneath it (e.g. `/goals/123` is under `/goals`).
  bool isCurrent(String activeLocation) =>
      activeLocation == location || activeLocation.startsWith('$location/');
}

/// Opens the grouped-navigation switcher for [group] using [presentation] and
/// returns the item the user chose, or `null` if the switcher was cancelled
/// (`UXR-IA-004`).
///
/// The caller is responsible for navigating to the returned item's location and
/// for restoring focus to the invoker when the result is `null` (invoker focus
/// after cancel).
Future<ForgeGroupItem?> showForgeGroupSwitcher(
  BuildContext context, {
  required ForgeNavGroup group,
  required ForgeGroupPresentation presentation,
  required bool isLarge,
  required String currentLocation,
}) {
  final List<ForgeGroupItem> items = group.items(isLarge: isLarge);
  switch (presentation) {
    case ForgeGroupPresentation.modalSheet:
      return showModalBottomSheet<ForgeGroupItem>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        useSafeArea: true,
        builder: (BuildContext sheetContext) => ForgeGroupSwitcherView(
          group: group,
          items: items,
          currentLocation: currentLocation,
          onSelect: (ForgeGroupItem item) =>
              Navigator.of(sheetContext).pop(item),
          onCancel: () => Navigator.of(sheetContext).pop(),
        ),
      );
    case ForgeGroupPresentation.sideSheet:
      return _showSidePanel(
        context,
        group: group,
        items: items,
        currentLocation: currentLocation,
        alignment: AlignmentDirectional.centerEnd,
        width: _sideSheetWidth,
        barrierOpacity: ForgeScrim.opacity,
      );
    case ForgeGroupPresentation.contextNavigator:
      return _showSidePanel(
        context,
        group: group,
        items: items,
        currentLocation: currentLocation,
        alignment: AlignmentDirectional.centerStart,
        width: _contextNavigatorWidth,
        // The context navigator reads as a persistent pane, so it uses a
        // transparent barrier rather than the modal scrim.
        barrierOpacity: 0,
      );
  }
}

Future<ForgeGroupItem?> _showSidePanel(
  BuildContext context, {
  required ForgeNavGroup group,
  required List<ForgeGroupItem> items,
  required String currentLocation,
  required AlignmentGeometry alignment,
  required double width,
  required double barrierOpacity,
}) {
  final ColorScheme colors = Theme.of(context).colorScheme;
  return showGeneralDialog<ForgeGroupItem>(
    context: context,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: colors.scrim.withValues(alpha: barrierOpacity),
    transitionDuration: ForgeDurations.spatial,
    pageBuilder:
        (
          BuildContext dialogContext,
          Animation<double> animation,
          Animation<double> secondaryAnimation,
        ) {
          return Align(
            alignment: alignment,
            child: SizedBox(
              width: width,
              height: double.infinity,
              child: Material(
                elevation: ForgeElevation.level1,
                child: SafeArea(
                  child: ForgeGroupSwitcherView(
                    group: group,
                    items: items,
                    currentLocation: currentLocation,
                    onSelect: (ForgeGroupItem item) =>
                        Navigator.of(dialogContext).pop(item),
                    onCancel: () => Navigator.of(dialogContext).pop(),
                  ),
                ),
              ),
            ),
          );
        },
    transitionBuilder:
        (
          BuildContext dialogContext,
          Animation<double> animation,
          Animation<double> secondaryAnimation,
          Widget child,
        ) {
          final bool fromEnd = alignment == AlignmentDirectional.centerEnd;
          final Offset begin = Offset(fromEnd ? 1 : -1, 0);
          return SlideTransition(
            position: Tween<Offset>(begin: begin, end: Offset.zero).animate(
              CurvedAnimation(parent: animation, curve: Curves.easeOut),
            ),
            child: child,
          );
        },
  );
}

// ---------------------------------------------------------------------------
// Keyboard intents for the switcher list.
// ---------------------------------------------------------------------------

class _NextItemIntent extends Intent {
  const _NextItemIntent();
}

class _PreviousItemIntent extends Intent {
  const _PreviousItemIntent();
}

class _FirstItemIntent extends Intent {
  const _FirstItemIntent();
}

class _LastItemIntent extends Intent {
  const _LastItemIntent();
}

class _ActivateItemIntent extends Intent {
  const _ActivateItemIntent();
}

class _CancelIntent extends Intent {
  const _CancelIntent();
}

/// The inner content of a grouped-navigation switcher, shared by all three
/// presentations (`UXR-IA-004`).
///
/// The view renders a focusable heading (semantic header) followed by the
/// member destinations as a keyboard-navigable list. It implements the full
/// switcher keyboard/position/focus contract:
///
///  * **Arrow Up/Down** move focus between items; **Home/End** jump to the
///    first/last item.
///  * **Enter/Space** activate the focused item (emit [onSelect]).
///  * **Escape** cancels (emit [onCancel]); the caller returns focus to the
///    invoker.
///  * Each item exposes **current-item position semantics** ("n of total") and
///    the item matching the active route is marked selected.
///  * On open, focus moves to the heading so assistive technology announces the
///    group before the list.
final class ForgeGroupSwitcherView extends StatefulWidget {
  const ForgeGroupSwitcherView({
    required this.group,
    required this.items,
    required this.currentLocation,
    required this.onSelect,
    required this.onCancel,
    super.key,
  });

  /// The group whose members are listed.
  final ForgeNavGroup group;

  /// The member destinations to present (already resolved for the shell class).
  final List<ForgeGroupItem> items;

  /// The active route location, used to mark the current item.
  final String currentLocation;

  /// Emitted when the user activates an item.
  final ValueChanged<ForgeGroupItem> onSelect;

  /// Emitted when the user cancels the switcher (Escape / barrier dismiss).
  final VoidCallback onCancel;

  @override
  State<ForgeGroupSwitcherView> createState() => _ForgeGroupSwitcherViewState();
}

class _ForgeGroupSwitcherViewState extends State<ForgeGroupSwitcherView> {
  late final FocusNode _headingFocus;
  late final List<FocusNode> _itemFocusNodes;
  int _focusedIndex = 0;

  @override
  void initState() {
    super.initState();
    _headingFocus = FocusNode(debugLabel: 'ForgeGroupSwitcher.heading');
    _itemFocusNodes = List<FocusNode>.generate(
      widget.items.length,
      (int index) => FocusNode(debugLabel: 'ForgeGroupSwitcher.item.$index'),
      growable: false,
    );
    // Start the focused index on the current item when present so Arrow keys
    // continue from the active destination.
    final int currentIndex = widget.items.indexWhere(
      (ForgeGroupItem item) => item.isCurrent(widget.currentLocation),
    );
    if (currentIndex >= 0) {
      _focusedIndex = currentIndex;
    }
    // Heading focus on open (assistive technology announces the group first).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _headingFocus.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _headingFocus.dispose();
    for (final FocusNode node in _itemFocusNodes) {
      node.dispose();
    }
    super.dispose();
  }

  void _focusItem(int index) {
    if (_itemFocusNodes.isEmpty) {
      return;
    }
    final int clamped = index.clamp(0, _itemFocusNodes.length - 1);
    setState(() => _focusedIndex = clamped);
    _itemFocusNodes[clamped].requestFocus();
  }

  void _activateFocused() {
    if (_focusedIndex >= 0 && _focusedIndex < widget.items.length) {
      widget.onSelect(widget.items[_focusedIndex]);
    }
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations strings = context.l10n;
    final ThemeData theme = Theme.of(context);

    return Shortcuts(
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.arrowDown): _NextItemIntent(),
        SingleActivator(LogicalKeyboardKey.arrowUp): _PreviousItemIntent(),
        SingleActivator(LogicalKeyboardKey.home): _FirstItemIntent(),
        SingleActivator(LogicalKeyboardKey.end): _LastItemIntent(),
        SingleActivator(LogicalKeyboardKey.enter): _ActivateItemIntent(),
        SingleActivator(LogicalKeyboardKey.numpadEnter): _ActivateItemIntent(),
        SingleActivator(LogicalKeyboardKey.space): _ActivateItemIntent(),
        SingleActivator(LogicalKeyboardKey.escape): _CancelIntent(),
      },
      child: Actions(
        actions: <Type, Action<Intent>>{
          _NextItemIntent: CallbackAction<_NextItemIntent>(
            onInvoke: (_) {
              _focusItem(_focusedIndex + 1);
              return null;
            },
          ),
          _PreviousItemIntent: CallbackAction<_PreviousItemIntent>(
            onInvoke: (_) {
              _focusItem(_focusedIndex - 1);
              return null;
            },
          ),
          _FirstItemIntent: CallbackAction<_FirstItemIntent>(
            onInvoke: (_) {
              _focusItem(0);
              return null;
            },
          ),
          _LastItemIntent: CallbackAction<_LastItemIntent>(
            onInvoke: (_) {
              _focusItem(_itemFocusNodes.length - 1);
              return null;
            },
          ),
          _ActivateItemIntent: CallbackAction<_ActivateItemIntent>(
            onInvoke: (_) {
              _activateFocused();
              return null;
            },
          ),
          _CancelIntent: CallbackAction<_CancelIntent>(
            onInvoke: (_) {
              widget.onCancel();
              return null;
            },
          ),
        },
        child: FocusTraversalGroup(
          policy: OrderedTraversalPolicy(),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _SwitcherHeading(
                focusNode: _headingFocus,
                label: widget.group.heading(strings),
              ),
              const Divider(height: 1),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(
                    vertical: ForgeSpacing.xs,
                  ),
                  itemCount: widget.items.length,
                  itemBuilder: (BuildContext context, int index) {
                    final ForgeGroupItem item = widget.items[index];
                    final bool current = item.isCurrent(widget.currentLocation);
                    return _SwitcherTile(
                      focusNode: _itemFocusNodes[index],
                      icon: item.iconToken,
                      label: item.label(strings),
                      positionLabel: strings.navGroupSwitcherItemPosition(
                        index + 1,
                        widget.items.length,
                      ),
                      selected: current,
                      onFocused: () {
                        if (_focusedIndex != index) {
                          setState(() => _focusedIndex = index);
                        }
                      },
                      onActivate: () => widget.onSelect(item),
                      theme: theme,
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The focusable switcher heading with a semantic header role.
class _SwitcherHeading extends StatelessWidget {
  const _SwitcherHeading({required this.focusNode, required this.label});

  final FocusNode focusNode;
  final String label;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return FocusTraversalOrder(
      order: const NumericFocusOrder(0),
      child: Focus(
        focusNode: focusNode,
        child: Semantics(
          header: true,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              ForgeSpacing.md,
              ForgeSpacing.sm,
              ForgeSpacing.md,
              ForgeSpacing.sm,
            ),
            child: Text(label, style: theme.textTheme.titleMedium),
          ),
        ),
      ),
    );
  }
}

/// A single switcher row: icon + label with current-item position semantics.
class _SwitcherTile extends StatelessWidget {
  const _SwitcherTile({
    required this.focusNode,
    required this.icon,
    required this.label,
    required this.positionLabel,
    required this.selected,
    required this.onFocused,
    required this.onActivate,
    required this.theme,
  });

  final FocusNode focusNode;
  final ForgeIconToken icon;
  final String label;
  final String positionLabel;
  final bool selected;
  final VoidCallback onFocused;
  final VoidCallback onActivate;
  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    return FocusTraversalOrder(
      order: const NumericFocusOrder(1),
      child: Semantics(
        selected: selected,
        value: positionLabel,
        child: ListTile(
          focusNode: focusNode,
          onFocusChange: (bool hasFocus) {
            if (hasFocus) {
              onFocused();
            }
          },
          leading: ForgeIcon.decorative(icon, selected: selected),
          title: Text(label),
          selected: selected,
          trailing: selected
              ? const ExcludeSemantics(child: Icon(Icons.check))
              : null,
          minLeadingWidth: ForgeSpacing.lg,
          onTap: onActivate,
        ),
      ),
    );
  }
}

/// A persistent context navigator pane rendering a group's member destinations
/// (`UXR-IA-004`).
///
/// This is the embeddable form of the switcher used at expanded/large when pane
/// minima hold. It wraps [ForgeGroupSwitcherView] in a fixed-width [Material]
/// panel suitable for hosting inside the shell's context pane. Task 4.3's
/// `PaneHost` will place it as a true persistent pane; until then the
/// switcher-open action presents it as a leading panel.
final class ForgeContextNavigator extends StatelessWidget {
  const ForgeContextNavigator({
    required this.group,
    required this.currentLocation,
    required this.onSelect,
    this.isLarge = true,
    this.width = _contextNavigatorWidth,
    super.key,
  });

  /// The group whose members this navigator lists.
  final ForgeNavGroup group;

  /// The active route location, used to mark the current item.
  final String currentLocation;

  /// Emitted when the user activates a member destination.
  final ValueChanged<ForgeGroupItem> onSelect;

  /// Whether the hosting shell is at `large` (drops Planner/Focus from More).
  final bool isLarge;

  /// The pane width.
  final double width;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      child: Material(
        type: MaterialType.transparency,
        child: ForgeGroupSwitcherView(
          group: group,
          items: group.items(isLarge: isLarge),
          currentLocation: currentLocation,
          onSelect: onSelect,
          // A persistent pane has no invoker to return to; cancel is a no-op.
          onCancel: () {},
        ),
      ),
    );
  }
}
