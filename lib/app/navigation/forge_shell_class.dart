/// The four deterministic shell size classes (`UXR-SHL-001`, design.md
/// "Adaptive shell algorithm").
///
/// The redesign chooses one of these classes from the available width (in
/// logical pixels, after safe areas/hinges) and the crowding inputs (text
/// scale, platform bold text, high contrast, label overflow). This enum is the
/// shared vocabulary those decisions produce.
///
/// Task 2.4 (grouped-navigation switchers) consumes this class to pick a
/// switcher presentation; the full deterministic selection algorithm and the
/// `ForgeScaffold` per-class navigation surfaces are owned by the Phase 3 shell
/// tasks (4.1/4.2). Keeping the enum here lets both features share one
/// definition instead of duplicating it.
enum ForgeShellClass {
  /// `< 600` logical px: bottom navigation, single pane.
  compact,

  /// `600–839` logical px: 80 dp labeled rail, single pane.
  medium,

  /// `840–1199` logical px: 80 dp rail plus one secondary pane when minima
  /// hold.
  expanded,

  /// `≥ 1200` logical px: 216 dp extended rail plus optional inspector.
  large,
}
