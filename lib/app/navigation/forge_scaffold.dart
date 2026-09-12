import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:forge/app/capture/quick_capture_dialog.dart';
import 'package:forge/app/navigation/desktop_menu_bar.dart';
import 'package:forge/app/navigation/forge_account_chip.dart';
import 'package:forge/app/navigation/forge_bottom_chrome_budget.dart';
import 'package:forge/app/navigation/forge_destination.dart';
import 'package:forge/app/navigation/forge_group_navigator.dart';
import 'package:forge/app/navigation/forge_navigation_safety.dart';
import 'package:forge/app/navigation/forge_primary_destination.dart';
import 'package:forge/app/navigation/forge_progress_subdestination.dart';
import 'package:forge/app/navigation/forge_shell_class.dart';
import 'package:forge/app/navigation/forge_shell_insets.dart';
import 'package:forge/app/navigation/forge_shell_selector.dart';
import 'package:forge/app/navigation/forge_shell_state.dart';
import 'package:forge/app/navigation/forge_shortcuts.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_glow.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/global_capture_shortcut.dart';
import 'package:forge/core/ui/icons/forge_icon.dart';
import 'package:forge/core/ui/icons/forge_icon_token.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/core/ui/motifs/forge_ember.dart';
import 'package:forge/features/redesign/presentation/capture_recent_activity.dart';
import 'package:forge/features/redesign/presentation/capture_undo_host.dart';
import 'package:forge/features/redesign/presentation/quick_capture_bottom_sheet.dart';
import 'package:forge/features/search/presentation/command_palette.dart';
import 'package:go_router/go_router.dart';

final class ForgeScaffold extends StatelessWidget {
  const ForgeScaffold({
    required this.child,
    this.onQuickCapture,
    this.onRequestQuit,
    this.showMenuBar,
    this.progressSubdestinations,
    this.progressSubdestinationGuard,
    this.shellState = ForgeShellState.normal,
    this.captureShortcut,
    super.key,
  });

  final Widget child;
  final VoidCallback? onQuickCapture;

  /// The resolved global capture shortcut state (`UXR-CAP-011`). When supplied,
  /// the shell binds the resolved chord (or, when "Not assigned", binds no
  /// capture chord at all) and the shortcuts help dialog reflects it. When
  /// null the shell uses the default `Ctrl+N` / `Cmd+N` binding
  /// ([forgeShortcuts]); the app-bar action, File menu, command palette, and
  /// compact FAB open Quick Capture regardless of this state.
  final GlobalCaptureShortcut? captureShortcut;

  /// The effective shell shortcut map: the resolved capture binding when a
  /// [captureShortcut] state is supplied, else the default map.
  Map<ShortcutActivator, Intent> get _shortcuts => captureShortcut == null
      ? forgeShortcuts
      : forgeShortcutsFor(captureShortcut!);

  /// The gating state of the shell (`UXR-CMP-003`, `UXR-STA-006`). In
  /// [ForgeShellState.normal] the route body is interactive and the adaptive
  /// navigation surfaces render normally. In [ForgeShellState.locked] and
  /// [ForgeShellState.maintenance] a focused gate is layered over the shell:
  /// it states the reason and a safe next step, while the underlying content
  /// stays mounted but non-interactive so no in-flight edit or draft is
  /// discarded and durable work remains encrypted/intact.
  final ForgeShellState shellState;

  /// The session-local store of the last safe Progress subdestination
  /// (`UXR-IA-005`). Defaults to the shared session store
  /// ([forgeProgressSubdestinationSession]); tests inject an isolated instance.
  final ForgeProgressSubdestinationStore? progressSubdestinations;

  /// Optional runtime availability check consulted when resolving the Progress
  /// default on activation (`UXR-IA-005`). Returning `false` for a remembered
  /// subdestination (deleted / locked / unavailable / release-inapplicable)
  /// forces the fallback to `/goals`. When null the remembered value is used as
  /// long as it remains a valid Progress route shape.
  final ProgressSubdestinationAvailability? progressSubdestinationGuard;

  /// The effective session store: the injected one, else the shared session
  /// instance.
  ForgeProgressSubdestinationStore get _progressStore =>
      progressSubdestinations ?? forgeProgressSubdestinationSession;

  /// Routes a File ▸ Quit request through the app's configured close behavior.
  /// When null the menu item is disabled (e.g. non-desktop or tests).
  final VoidCallback? onRequestQuit;

  /// Forces the desktop menu bar on/off. When null it is shown on desktop
  /// platforms only. Tests set this explicitly.
  final bool? showMenuBar;

  // Desktop menu bar shows on Windows and Linux (supported) and on the macOS
  // preview/unsigned target (design.md §17); the Wave 13 `macos/` runner makes
  // this guard live on macOS without altering the other four targets.
  bool get _menuBarVisible =>
      showMenuBar ??
      (defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.linux ||
          defaultTargetPlatform == TargetPlatform.macOS);

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // The deterministic four-state shell class is a pure function of the
        // available logical width and the crowding inputs (`UXR-SHL-001`,
        // `UXR-SHL-002`). `constraints.maxWidth` is the width available to the
        // shell after safe areas/hinges; crowding (text scale, platform bold
        // text, high contrast) is read from the ambient media query. Label
        // overflow is a task-4.2 navigation-geometry concern, so it stays at
        // its `false` default here. This replaces the former three-state
        // `_layoutFor` and closes the `BASE-001` gap.
        final ForgeShellClass layout = ForgeShellSelector.select(
          availableWidth: constraints.maxWidth,
          crowding: ForgeShellCrowding.fromMediaQuery(MediaQuery.of(context)),
        );
        final String location = GoRouterState.of(context).uri.path;
        // Selected tab, restoration id, and app-bar title all resolve from the
        // single authoritative route→destination map (`UXR-IA-003`).
        final ForgeDestination selected = ForgeDestination.forLocation(
          location,
        );
        // Recording navigation within Progress updates the session value
        // (`UXR-IA-005`). The store ignores anything that is not a safe
        // Progress route shape, so recording the current location on every
        // rebuild captures deep navigation (e.g. opening a goal) regardless of
        // how it was triggered, and never stores a non-Progress route.
        _progressStore.record(location);
        return Shortcuts(
          shortcuts: _shortcuts,
          child: Actions(
            actions: <Type, Action<Intent>>{
              SearchIntent: CallbackAction<SearchIntent>(
                onInvoke: (SearchIntent intent) {
                  context.go('/search');
                  return null;
                },
              ),
              CommandPaletteIntent: CallbackAction<CommandPaletteIntent>(
                onInvoke: (CommandPaletteIntent intent) {
                  _openCommandPalette(context);
                  return null;
                },
              ),
              QuickCaptureIntent: CallbackAction<QuickCaptureIntent>(
                onInvoke: (QuickCaptureIntent intent) {
                  _invokeQuickCapture(context);
                  return null;
                },
              ),
              NewNoteIntent: CallbackAction<NewNoteIntent>(
                onInvoke: (NewNoteIntent intent) {
                  context.go('/notes');
                  return null;
                },
              ),
              ShowShortcutsIntent: CallbackAction<ShowShortcutsIntent>(
                onInvoke: (ShowShortcutsIntent intent) {
                  _showShortcuts(context);
                  return null;
                },
              ),
            },
            child: FocusTraversalGroup(
              policy: OrderedTraversalPolicy(),
              // Fold-hinge behaviour (`UXR-SHL-007`): a dividing fold/hinge
              // splits the usable region and is never crossed by a control, so
              // the whole shell (its navigation chrome and body) is inset to the
              // largest control-safe region. On the common no-hinge device this
              // is a transparent pass-through. It sits at the full-screen
              // `LayoutBuilder` scope so the hinge geometry (in logical pixels
              // after safe areas/hinges) aligns with the shell's own bounds.
              child: ForgeHingeAware(
                // The shell is the Ember viewport scope: it enforces "at most
                // one dominant Ember element per viewport" (`UXR-MTF-003`), the
                // reserved capture FAB being that element on compact.
                child: ForgeEmberScope(
                  child: _applyShellGate(
                    context,
                    _wrapWithMenuBar(
                      context,
                      _buildScaffold(
                        context,
                        layout,
                        selected,
                        location,
                        constraints.maxWidth,
                        constraints.maxHeight,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _wrapWithMenuBar(BuildContext context, Widget scaffold) {
    if (!_menuBarVisible) {
      return scaffold;
    }
    return DesktopMenuBar(
      actions: DesktopMenuActions(
        onQuickCapture: () => _invokeQuickCapture(context),
        onNewNote: () => context.go('/notes'),
        onSearch: () => context.go('/search'),
        onCommandPalette: () => _openCommandPalette(context),
        // The guaranteed visible non-palette path for the palette's Recent
        // activity command (`UXR-A11Y-002`, `UXR-SCR-011`).
        onRecentActivity: () =>
            unawaited(showCaptureRecentActivitySheet(context)),
        onShowShortcuts: () => _showShortcuts(context),
        onAbout: () => _showAbout(context),
        onQuit: onRequestQuit ?? () {},
      ),
      child: scaffold,
    );
  }

  Widget _buildScaffold(
    BuildContext context,
    ForgeShellClass layout,
    ForgeDestination selected,
    String location,
    double width,
    double height,
  ) {
    final List<ForgeDestination> destinations = layout == ForgeShellClass.large
        ? ForgeDestination.values
        : _compactDestinations;
    final int selectedIndex = _selectedIndex(destinations, selected);
    final bool isCompact = layout == ForgeShellClass.compact;
    // Navigation depth (`E5`): the chrome sits on its own tonal plane
    // (`surfaceContainerLow`, one step off the canvas), the selected
    // destination carries an ember indicator plus a subtle ember glow, and
    // unselected destinations are clearly recessed (`onSurfaceVariant`, with a
    // muted icon). High contrast collapses to the deterministic Material
    // selection pair with a 2 dp indicator outline and no glow
    // (`UXR-TKN-009`); the resolution lives in `ForgeNavigationTokens` so no
    // raw design value appears here (`UXR-TKN-001`).
    final ThemeData theme = Theme.of(context);
    final ForgeNavigationColors navColors = ForgeNavigationTokens.resolve(
      theme.colorScheme,
      theme.extension<ForgeSemanticColors>(),
      highContrast: MediaQuery.highContrastOf(context),
    );
    final TextStyle? navLabelStyle = theme.textTheme.labelMedium;
    // Compact bottom-chrome budget (`UXR-SHL-009`): the bottom bar grows for
    // two-line labels (never shrinks), and where a viewport is too short the
    // FAB is the first element suppressed while the bar is never suppressed.
    // The budget's content scroll padding is injected below so scroll views
    // keep the FAB clear of the last item.
    final double compactBarHeight = isCompact
        ? _compactBarHeight(context, width)
        : ForgeNavigationTokens.compactBarMinHeight;
    final ForgeBottomChromeBudget? budget = isCompact
        ? ForgeBottomChromeBudget.resolve(
            safeViewportHeight: height,
            navBarHeight: compactBarHeight,
          )
        : null;
    // IME-inset behaviour (`UXR-SHL-007`): the enclosing `Scaffold` reduces the
    // body height by the keyboard inset (`resizeToAvoidBottomInset` is true), so
    // the content region shrinks when the IME appears; wrapping the body in
    // [ForgeKeepFocusedFieldVisible] scrolls the focused field back into that
    // reduced region so it stays visible rather than sitting behind the
    // keyboard.
    // The capture success-feedback host overlays the content region: it shows
    // the single transient Undo notice on commit, routes `Ctrl+Z`/`Cmd+Z` to
    // Undo while a notice is active, and keeps focus at the origin
    // (`UXR-CAP-007`, `UXR-CAP-009`, `UXR-SAFE-001`).
    final Widget content = CaptureUndoHost(
      child: ForgeKeepFocusedFieldVisible(
        child: isCompact
            ? _compactContent(context, budget!)
            : SafeArea(child: child),
      ),
    );
    // There is deliberately NO capture FAB.
    //
    // Capture used to move: the app bar on Today and on medium-and-wider, a
    // bottom-right FAB on every other narrow route. Each placement was locally
    // defensible — the FAB sits in the thumb zone — but the result was that the
    // primary action changed position depending on which page you were on, and
    // Today's exception made the rule impossible to infer. A user cannot learn
    // "this screen has inline capture, so the button moved to the corner".
    //
    // One fixed home for Add task, on every route and every width, beats a
    // per-screen reachability optimisation. See `_captureAction` below.

    // A keyboard-first shell. Read from the platform rather than from observed
    // key events so the app bar is identical on two identical phones
    // (NFR-A11Y-003); see the command-palette comment below.
    final bool isDesktopShell =
        defaultTargetPlatform == TargetPlatform.linux ||
        defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.windows;
    return Scaffold(
      appBar: AppBar(
        // The visible title matches the active screen: it reads the owning
        // destination's label, except Search (routed under Today) reads
        // "Search" so the label matches the screen (`UXR-IA-003`).
        title: Text(forgeRouteTitle(location, context.l10n)),
        actions: <Widget>[
          _orderedAction(
            order: 1,
            child: IconButton(
              onPressed: () => context.go('/search'),
              tooltip: context.l10n.actionSearch,
              icon: const ForgeIcon.decorative(ForgeIconToken.search),
            ),
          ),
          // Add task. Unconditional: same icon, same slot, every route and every
          // width, so the primary action is somewhere the user has already
          // learned. Today also offers an inline capture field; that is an
          // additional convenience on one screen, not a replacement, and this
          // button stays put either way.
          _orderedAction(
            order: 2,
            child: IconButton(
              // Same button everywhere, but the sheet-versus-dialog choice
              // still follows the width: a centred dialog on a phone fights the
              // on-screen keyboard, and a bottom sheet on a wide desktop window
              // is a long throw from the pointer. Consistent POSITION was the
              // goal, not an identical presentation.
              onPressed: () => _invokeCapture(context, compact: isCompact),
              tooltip: context.l10n.actionQuickCapture,
              icon: const ForgeIcon.decorative(ForgeIconToken.capture),
            ),
          ),
          // The command palette is a keyboard accelerator. Its bolt icon means
          // nothing on its own, its tooltip never appears on touch, and every
          // command it offers is reachable from a visible path anyway
          // (`CommandVisiblePath`).
          //
          // Gated on the PLATFORM, not on observed keyboard input. The old
          // `keyboardAvailable` gate latched: a phone that ever saw one physical
          // key event grew a bolt icon that never went away, so the header
          // differed between two identical phones for reasons the user could not
          // see. A desktop shell is keyboard-first and a phone is not, and that
          // does not change mid-session.
          if (isDesktopShell)
            _orderedAction(
              order: 3,
              child: IconButton(
                onPressed: () => _openCommandPalette(context),
                tooltip: context.l10n.actionCommandPalette,
                icon: const ForgeIcon.decorative(ForgeIconToken.commandPalette),
              ),
            ),
          // The shortcuts cheatsheet is NOT in the app bar. It is reference
          // material read once, not an action taken repeatedly, and it occupied a
          // top-bar slot on every screen to say something that never changes. It
          // now lives in Settings, where a user looks for reference and where it
          // is findable on a phone too. The shortcuts themselves stay bound
          // regardless — moving the hint must never unbind a working key.
          // The account control is last so the four working actions keep their
          // established positions and focus order. It renders nothing at all in
          // a build without sync configured, so the app bar is unchanged there.
          //
          // Deliberately NOT wrapped in [_orderedAction]: that helper imposes a
          // 48 dp minimum, which would hold an empty 48 dp gap in the app bar
          // whenever the chip is hidden. The chip supplies its own 48 dp target
          // when visible and collapses to zero when not.
          const FocusTraversalOrder(
            order: NumericFocusOrder(5),
            child: ForgeAccountChip(),
          ),
          const SizedBox(width: ForgeSpacing.xs),
        ],
      ),
      // Navigation surface per class (design.md "Adaptive shell algorithm"):
      // compact → bottom navigation bar; medium and expanded → 80 dp labeled
      // rail; large → 216 dp extended rail. Medium and expanded render the
      // identical labeled rail, matching the pre-redesign rendering at those
      // widths while the class distinction drives pane capacity elsewhere.
      body: layout == ForgeShellClass.compact
          ? content
          : Row(
              children: <Widget>[
                NavigationRail(
                  extended: layout == ForgeShellClass.large,
                  // Depth: the rail is its own plane, and selection reads as
                  // heat rather than a flat tint (`E5`).
                  backgroundColor: navColors.background,
                  indicatorColor: navColors.indicator,
                  indicatorShape: navColors.indicatorShape,
                  selectedIconTheme: IconThemeData(
                    color: navColors.selectedForeground,
                  ),
                  unselectedIconTheme: IconThemeData(
                    color: navColors.unselectedIcon,
                  ),
                  selectedLabelTextStyle: navLabelStyle?.copyWith(
                    color: navColors.selectedForeground,
                  ),
                  unselectedLabelTextStyle: navLabelStyle?.copyWith(
                    color: navColors.unselectedForeground,
                  ),
                  // Bind the rail widths to the navigation component tokens
                  // rather than Material defaults (`UXR-SHL-003`,
                  // `UXR-TKN-001`): medium/expanded render the 80 dp rail and
                  // large the 216 dp extended rail, per the design pane
                  // constants.
                  minWidth: ForgeNavigationTokens.railWidth,
                  minExtendedWidth: ForgeNavigationTokens.extendedRailWidth,
                  selectedIndex: selectedIndex,
                  labelType: layout == ForgeShellClass.large
                      ? NavigationRailLabelType.none
                      : NavigationRailLabelType.all,
                  onDestinationSelected: (int index) => _onDestinationSelected(
                    context,
                    destinations,
                    index,
                    layout,
                    width,
                    location,
                  ),
                  destinations: destinations
                      .map(
                        (ForgeDestination destination) =>
                            NavigationRailDestination(
                              icon: ForgeIcon.decorative(destination.iconToken),
                              selectedIcon: _selectedRailIcon(
                                context,
                                destination,
                                navColors,
                              ),
                              // Rail labels stay visible and wrap (never
                              // truncate a primary label into ambiguity),
                              // per `UXR-IA-007`.
                              label: forgeNavigationLabel(
                                _labelFor(context, destination, layout),
                              ),
                            ),
                      )
                      .toList(growable: false),
                ),
                const VerticalDivider(width: 1),
                Expanded(child: content),
              ],
            ),
      bottomNavigationBar: isCompact
          ? NavigationBarTheme(
              // The bar mirrors the rail's depth treatment (`E5`): its own
              // tonal plane, an ember indicator, a recessed unselected pair.
              data: NavigationBarThemeData(
                backgroundColor: navColors.background,
                indicatorColor: navColors.indicator,
                indicatorShape: navColors.indicatorShape,
                iconTheme: WidgetStateProperty.resolveWith(
                  (Set<WidgetState> states) => IconThemeData(
                    color: states.contains(WidgetState.selected)
                        ? navColors.selectedForeground
                        : navColors.unselectedIcon,
                  ),
                ),
                labelTextStyle: WidgetStateProperty.resolveWith(
                  (Set<WidgetState> states) =>
                      (navLabelStyle ?? const TextStyle()).copyWith(
                        color: states.contains(WidgetState.selected)
                            ? navColors.selectedForeground
                            : navColors.unselectedForeground,
                      ),
                ),
              ),
              child: NavigationBar(
                // Compact bottom-label integrity (`UXR-SHL-004`): the bar height
                // is bound to the navigation token floor (80 dp) and grows for
                // two-line labels rather than truncating, scaling text down,
                // scrolling, or hiding labels. `alwaysShow` keeps every label
                // visible; NavigationBar keeps all five destinations equal width
                // with ≥48 dp hit regions.
                height: compactBarHeight,
                labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
                selectedIndex: selectedIndex,
                onDestinationSelected: (int index) => _onDestinationSelected(
                  context,
                  destinations,
                  index,
                  layout,
                  width,
                  location,
                ),
                destinations: destinations
                    .map(
                      (ForgeDestination destination) => NavigationDestination(
                        icon: ForgeIcon.decorative(destination.iconToken),
                        selectedIcon: _glowingSelectedIcon(
                          destination,
                          navColors,
                        ),
                        label: _labelFor(context, destination, layout),
                      ),
                    )
                    .toList(growable: false),
              ),
            )
          : null,
    );
  }

  /// The selected destination's filled glyph wrapped in the ember selection
  /// glow (`E5`, `A5`).
  ///
  /// [ForgeGlow] resolves the policy itself: the halo is dropped entirely in
  /// high contrast (where [ForgeNavigationColors.glow] is false) and it never
  /// pulses, so reduced motion changes nothing here. Selection is still carried
  /// by the indicator container, the filled glyph, the foreground color, and
  /// the platform selected state — never by the glow alone.
  Widget _glowingSelectedIcon(
    ForgeDestination destination,
    ForgeNavigationColors navColors,
  ) => ForgeGlow(
    enabled: navColors.glow,
    radius: ForgeNavigationTokens.indicatorRadius,
    child: ForgeIcon.decorative(destination.iconToken, selected: true),
  );

  /// The selected **rail** destination: the glowing glyph plus a struck ember
  /// edge marker on its leading side, so the active section is unmistakable at a
  /// glance rather than a tint difference between five identical pills (`E5`).
  ///
  /// The marker is a 2 dp capsule — a **non-dominant** ember accent, so the
  /// one-dominant-ember-per-viewport budget is untouched (`UXR-MTF-003`). It is
  /// purely additive: the indicator container, the filled glyph, the foreground
  /// colour, and the platform selected state all still say "selected", so nothing
  /// here is carried by colour alone (`NFR-A11Y-003`). Under high contrast
  /// [ForgeNavigationColors.edgeMarker] resolves to the mandatory outline tone
  /// rather than ember, alongside the deterministic Material selection pair
  /// (`UXR-TKN-009`). It is static, so reduced motion has nothing to suppress
  /// (`UXR-TKN-007`).
  ///
  /// It rides in the `selectedIcon` slot and is positioned *outside* the glyph's
  /// box with `Clip.none`, so the indicator pill keeps its Material geometry and
  /// the marker sits between the rail edge and the pill. `Positioned.directional`
  /// keeps it on the leading side in RTL.
  Widget _selectedRailIcon(
    BuildContext context,
    ForgeDestination destination,
    ForgeNavigationColors navColors,
  ) {
    final Widget glyph = _glowingSelectedIcon(destination, navColors);
    final Color? marker = navColors.edgeMarker;
    if (marker == null) {
      return glyph;
    }
    return Stack(
      clipBehavior: Clip.none,
      alignment: Alignment.center,
      children: <Widget>[
        glyph,
        Positioned.directional(
          textDirection: Directionality.of(context),
          start: -ForgeNavigationTokens.selectedEdgeGap,
          child: SizedBox(
            width: ForgeNavigationTokens.selectedEdgeWidth,
            height: ForgeNavigationTokens.selectedEdgeHeight,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: marker,
                borderRadius: const BorderRadius.all(
                  Radius.circular(ForgeNavigationTokens.selectedEdgeRadius),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _orderedAction({required double order, required Widget child}) {
    return FocusTraversalOrder(
      order: NumericFocusOrder(order),
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minWidth: ForgeSizes.minimumInteractiveDimension,
          minHeight: ForgeSizes.minimumInteractiveDimension,
        ),
        child: child,
      ),
    );
  }

  String _labelFor(
    BuildContext context,
    ForgeDestination destination,
    ForgeShellClass layout,
  ) {
    if (layout != ForgeShellClass.large &&
        destination == ForgeDestination.goals) {
      return context.l10n.navProgress;
    }
    return destination.label(context.l10n);
  }

  /// Wraps the compact route body with the bottom scroll padding the
  /// bottom-chrome budget reserves (`UXR-SHL-009`): scroll views inside the
  /// body read `MediaQuery.padding.bottom`, so adding the budget's
  /// `contentBottomPadding` keeps the last list item clear of the capture FAB
  /// where it is shown, and never overlaps content hit regions. The value is 0
  /// where the FAB is suppressed (Today compact or too-short viewports).
  Widget _compactContent(BuildContext context, ForgeBottomChromeBudget budget) {
    final MediaQueryData media = MediaQuery.of(context);
    return SafeArea(
      child: MediaQuery(
        data: media.copyWith(
          padding: media.padding.copyWith(
            bottom: media.padding.bottom + budget.contentBottomPadding,
          ),
        ),
        child: child,
      ),
    );
  }

  /// The compact bottom navigation bar height (`UXR-SHL-004`).
  ///
  /// The bar never drops below the 80 dp navigation token floor and grows to
  /// fit a second label line rather than truncating. The label line count is
  /// measured against each destination's equal-width slot at the current text
  /// metrics; a second line adds one scaled label line-height on top of the
  /// icon region. NavigationBar clamps label text scaling to 1.3×, so the
  /// height is computed at the same clamped scale it will actually render.
  double _compactBarHeight(BuildContext context, double width) {
    final MediaQueryData media = MediaQuery.of(context);
    final TextScaler scaler = _clampedLabelScaler(media.textScaler);
    final TextStyle style =
        Theme.of(context).textTheme.labelMedium ??
        const TextStyle(fontSize: 12);
    final TextDirection direction = Directionality.of(context);
    final int count = _compactDestinations.length;
    // NavigationBar lays out five equal-width tiles and gives each label the
    // full tile width (`BoxConstraints.loose(tileSize)`, only a 4 dp top
    // padding). Measuring against the tile width matches the width the label
    // actually wraps within.
    final double labelMaxWidth = count == 0 ? width : width / count;
    int lines = 1;
    for (final ForgeDestination destination in _compactDestinations) {
      final int measured = _labelLineCount(
        _labelFor(context, destination, ForgeShellClass.compact),
        style,
        scaler,
        labelMaxWidth,
        direction,
      );
      if (measured > lines) {
        lines = measured;
      }
    }
    final double lineHeight = _labelLineHeight(style, scaler);
    // Icon + indicator + top padding fit alongside one label line inside the
    // 80 dp floor; each additional line grows the bar.
    const double iconRegion = 56;
    const double bottomPadding = ForgeSpacing.xs;
    final double content = iconRegion + lineHeight * lines + bottomPadding;
    return math.max(ForgeNavigationTokens.compactBarMinHeight, content);
  }

  /// Clamps a text scaler to the 1.3× ceiling NavigationBar applies to its
  /// labels, so height measurement matches the rendered label size.
  TextScaler _clampedLabelScaler(TextScaler scaler) {
    final double scaled = scaler.scale(1);
    if (scaled <= _navigationLabelMaxTextScale) {
      return scaler;
    }
    return const TextScaler.linear(_navigationLabelMaxTextScale);
  }

  /// The number of lines [text] occupies in [maxWidth], capped at the
  /// navigation label two-line maximum (`UXR-IA-007`, `UXR-SHL-004`).
  int _labelLineCount(
    String text,
    TextStyle style,
    TextScaler scaler,
    double maxWidth,
    TextDirection direction,
  ) {
    if (maxWidth <= 0) {
      return 1;
    }
    final TextPainter painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: direction,
      textScaler: scaler,
      maxLines: forgeNavigationLabelMaxLines,
    )..layout(maxWidth: maxWidth);
    final int lines = painter.computeLineMetrics().length;
    painter.dispose();
    return lines.clamp(1, forgeNavigationLabelMaxLines);
  }

  /// One scaled line-height of the navigation label style.
  double _labelLineHeight(TextStyle style, TextScaler scaler) {
    final double fontSize = style.fontSize ?? 12;
    final double heightFactor = style.height ?? (16 / 12);
    return scaler.scale(fontSize * heightFactor);
  }

  int _selectedIndex(
    List<ForgeDestination> destinations,
    ForgeDestination selected,
  ) {
    // On compact/medium the five destinations are primary buckets, so the
    // selected tab is the one whose primary destination owns the active route
    // (`UXR-IA-001`). This derives the index from the authoritative
    // `ForgeDestination.primary` grouping instead of hardcoded indices, while
    // preserving the previous selection behavior exactly.
    if (destinations == _compactDestinations) {
      final ForgePrimaryDestination primary = selected.primary;
      final int primaryIndex = destinations.indexWhere(
        (ForgeDestination destination) => destination.primary == primary,
      );
      if (primaryIndex >= 0) {
        return primaryIndex;
      }
    }
    final int index = destinations.indexOf(selected);
    return index < 0 ? 0 : index;
  }

  /// Routes a primary-navigation activation. Grouped destinations (Progress on
  /// compact/medium, More on every class) open their switcher instead of
  /// navigating directly; every other destination navigates to its location
  /// (`UXR-IA-004`).
  void _onDestinationSelected(
    BuildContext context,
    List<ForgeDestination> destinations,
    int index,
    ForgeShellClass layout,
    double width,
    String currentLocation,
  ) {
    final ForgeDestination destination = destinations[index];
    final ForgeNavGroup? group = _navGroupFor(destination, layout);
    if (group != null) {
      // Progress honors its session-local default on activation (`UXR-IA-005`):
      // activating Progress when it is *not* the selected destination navigates
      // to the last safe subdestination (else `/goals`); re-activating the
      // already-selected group opens its switcher (`UXR-IA-004`). More keeps
      // its 2.4 switcher-on-activation behavior.
      final ForgePrimaryDestination currentPrimary =
          ForgeDestination.forLocation(currentLocation).primary;
      if (group == ForgeNavGroup.progress &&
          currentPrimary != ForgePrimaryDestination.progress) {
        context.go(
          _progressStore.resolveDefault(
            isAvailable: progressSubdestinationGuard,
          ),
        );
        return;
      }
      _openGroupSwitcher(context, group, layout, width, currentLocation);
      return;
    }
    context.go(destination.location);
  }

  /// The switcher group a destination activates, or `null` when the destination
  /// routes directly.
  ///
  /// More (`ForgeDestination.settings`) is always a group. Progress is a group
  /// only on compact/medium, where `ForgeDestination.goals` fills the Progress
  /// slot; at `large`, Goals/Learn/Habits are direct destinations
  /// (`UXR-IA-002`, `UXR-IA-004`).
  ForgeNavGroup? _navGroupFor(
    ForgeDestination destination,
    ForgeShellClass layout,
  ) {
    if (destination == ForgeDestination.settings) {
      return ForgeNavGroup.more;
    }
    if (layout != ForgeShellClass.large &&
        destination == ForgeDestination.goals) {
      return ForgeNavGroup.progress;
    }
    return null;
  }

  /// Opens [group]'s switcher with the presentation resolved for the current
  /// shell class, then navigates to the chosen item or — when cancelled —
  /// returns focus to the invoker (`UXR-IA-004`).
  void _openGroupSwitcher(
    BuildContext context,
    ForgeNavGroup group,
    ForgeShellClass layout,
    double width,
    String currentLocation,
  ) {
    final GoRouter router = GoRouter.of(context);
    final FocusNode? invoker = FocusManager.instance.primaryFocus;
    final ForgeGroupPresentation presentation = forgeGroupPresentationFor(
      layout,
      paneMinimaHold: width >= forgeContextNavigatorMinWidth,
    );
    unawaited(
      showForgeGroupSwitcher(
        context,
        group: group,
        presentation: presentation,
        isLarge: layout == ForgeShellClass.large,
        currentLocation: currentLocation,
      ).then((ForgeGroupItem? selected) {
        if (selected != null) {
          router.go(selected.location);
        } else {
          invoker?.requestFocus();
        }
      }),
    );
  }

  void _openCommandPalette(BuildContext context) {
    unawaited(
      showCommandPalette(
        context,
        onQuickCapture: () => _invokeQuickCapture(context),
        // Keeps the persistent Undo-creation path reachable after the timed
        // notice dismisses (`UXR-CAP-008`).
        onRecentActivity: () =>
            unawaited(showCaptureRecentActivitySheet(context)),
      ),
    );
  }

  void _invokeQuickCapture(BuildContext context) {
    if (onQuickCapture case final VoidCallback callback) {
      callback();
      return;
    }
    unawaited(showQuickCaptureDialog(context));
  }

  /// Opens Quick Capture from the app-bar action.
  ///
  /// [compact] selects the bottom-sheet variant the design specifies for narrow
  /// widths (`UXR-CAP-001`, `UXR-CAP-002`); wider shells get the dialog. A
  /// test-supplied [onQuickCapture] override intercepts the invocation so the tap
  /// can be asserted without a live provider scope.
  void _invokeCapture(BuildContext context, {required bool compact}) {
    if (onQuickCapture case final VoidCallback callback) {
      callback();
      return;
    }
    unawaited(
      compact
          ? showQuickCaptureBottomSheet(context)
          : showQuickCaptureDialog(context),
    );
  }

  void _showShortcuts(BuildContext context) {
    unawaited(
      showDialog<void>(
        context: context,
        builder: (BuildContext dialogContext) => AlertDialog(
          title: Text(dialogContext.l10n.actionShowShortcuts),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                for (final String entry in forgeShortcutHelpEntries(
                  dialogContext.l10n,
                  capture: captureShortcut,
                )) ...<Widget>[
                  Text(entry),
                  const SizedBox(height: ForgeSpacing.sm),
                ],
              ],
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(dialogContext.l10n.actionClose),
            ),
          ],
        ),
      ),
    );
  }

  /// Layers the locked/maintenance gate over the shell (`UXR-CMP-003`,
  /// `UXR-STA-006`).
  ///
  /// In [ForgeShellState.normal] the shell is returned unchanged. Otherwise the
  /// built shell stays mounted beneath the gate — hidden from assistive
  /// technology and non-interactive — so no in-flight edit or draft is
  /// discarded and durable work remains encrypted/intact. The gate itself is a
  /// focused surface that states the reason and a safe next step.
  Widget _applyShellGate(BuildContext context, Widget shell) {
    if (shellState == ForgeShellState.normal) {
      return shell;
    }
    return Stack(
      children: <Widget>[
        // Keep the shell mounted (drafts survive) but inert while gated.
        ExcludeSemantics(child: IgnorePointer(child: shell)),
        _ForgeShellGate(state: shellState),
      ],
    );
  }

  void _showAbout(BuildContext context) {
    showAboutDialog(
      context: context,
      applicationName: context.l10n.appName,
      applicationVersion: _appVersion,
      applicationLegalese: context.l10n.tagline,
    );
  }

  /// The user-facing app version shown in the About dialog. Kept in sync with
  /// pubspec via the release build; hardcoded here for the shell.
  static const String _appVersion = '0.1.0';

  /// The ceiling NavigationBar applies to its label text scaling (Material's
  /// internal `_kMaxLabelTextScaleFactor`). Mirrored here so the computed bar
  /// height matches the size labels actually render at.
  static const double _navigationLabelMaxTextScale = 1.3;

  static const List<ForgeDestination> _compactDestinations = <ForgeDestination>[
    ForgeDestination.today,
    ForgeDestination.tasks,
    ForgeDestination.goals,
    ForgeDestination.notes,
    ForgeDestination.settings,
  ];
}

/// The focused locked/maintenance gate (`UXR-STA-006`).
///
/// A route-scoped, focus-trapping surface that states the reason for the gate
/// and a safe next step, and reassures that durable work is intact. It carries
/// no capability to mutate or discard data — the underlying shell stays mounted
/// beneath it so in-flight edits and drafts survive. The gate never renders a
/// custom hue as the sole carrier of meaning: it is a text + shape surface.
final class _ForgeShellGate extends StatelessWidget {
  const _ForgeShellGate({required this.state});

  final ForgeShellState state;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final TextTheme textTheme = theme.textTheme;
    final (String title, String message) = switch (state) {
      ForgeShellState.locked => (
        context.l10n.shellLockedTitle,
        context.l10n.shellLockedMessage,
      ),
      ForgeShellState.maintenance => (
        context.l10n.shellMaintenanceTitle,
        context.l10n.shellMaintenanceMessage,
      ),
      // The gate is only mounted for locked/maintenance; normal never reaches
      // here, but the switch stays exhaustive.
      ForgeShellState.normal => ('', ''),
    };
    return FocusScope(
      autofocus: true,
      child: Semantics(
        scopesRoute: true,
        explicitChildNodes: true,
        label: title,
        child: Material(
          // A dimming scrim over the (inert) shell; the gate card carries the
          // content at full surface contrast.
          color: colors.scrim.withValues(alpha: ForgeScrim.opacity),
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(ForgeSpacing.lg),
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: ForgeSizes.formMaxWidth,
                ),
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.all(ForgeSpacing.lg),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        ForgeHeadingFocus(
                          child: Text(
                            title,
                            textAlign: TextAlign.center,
                            style: textTheme.headlineSmall,
                          ),
                        ),
                        const SizedBox(height: ForgeSpacing.sm),
                        Text(
                          message,
                          textAlign: TextAlign.center,
                          style: textTheme.bodyLarge,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
