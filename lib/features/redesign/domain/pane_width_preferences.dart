import 'package:forge/core/ui/forge_component_tokens.dart';

/// The device-local, non-synced pane width preferences (`UXR-SHL-006`).
///
/// The redesign lets a user resize the context sidebar and inspector panes; the
/// chosen widths are a *device-local presentation preference*, not user content
/// and not sync-eligible domain data. This value is the pure model persisted by
/// the settings-backed `SettingsPaneWidthPreferencesStore`; it holds only two
/// clamped logical-pixel widths and nothing else.
///
/// Every constructor and mutator clamps to the pane-constant bounds
/// ([ForgePaneTokens]), so a [PaneWidthPreferences] can never hold an
/// out-of-range value — "widths clamp on every resize" is an invariant of the
/// value itself, independent of the widget. The main pane width is derived at
/// render time and is therefore never stored here.
final class PaneWidthPreferences {
  const PaneWidthPreferences._(this.contextSidebar, this.inspector);

  /// Builds a clamped [PaneWidthPreferences] from raw logical-pixel widths.
  factory PaneWidthPreferences({
    double contextSidebar = ForgePaneTokens.contextSidebarDefault,
    double inspector = ForgePaneTokens.inspectorDefault,
  }) => PaneWidthPreferences._(
    contextSidebar.clamp(
      ForgePaneTokens.contextSidebarMin,
      ForgePaneTokens.contextSidebarMax,
    ),
    inspector.clamp(ForgePaneTokens.inspectorMin, ForgePaneTokens.inspectorMax),
  );

  /// The clamped context-sidebar width in logical pixels.
  final double contextSidebar;

  /// The clamped inspector width in logical pixels.
  final double inspector;

  /// The default widths (context sidebar 240 dp, inspector 320 dp) — the value
  /// a missing/absent preference resolves to.
  static const PaneWidthPreferences defaults = PaneWidthPreferences._(
    ForgePaneTokens.contextSidebarDefault,
    ForgePaneTokens.inspectorDefault,
  );

  /// Returns a copy with the context sidebar set to the clamped [value].
  PaneWidthPreferences withContextSidebar(double value) =>
      PaneWidthPreferences(contextSidebar: value, inspector: inspector);

  /// Returns a copy with the inspector set to the clamped [value].
  PaneWidthPreferences withInspector(double value) =>
      PaneWidthPreferences(contextSidebar: contextSidebar, inspector: value);

  /// Whether these are exactly the [defaults].
  bool get isDefault =>
      contextSidebar == ForgePaneTokens.contextSidebarDefault &&
      inspector == ForgePaneTokens.inspectorDefault;

  /// Restores the [defaults] (the keyboard-reset / double-click behavior).
  PaneWidthPreferences reset() => defaults;

  @override
  bool operator ==(Object other) =>
      other is PaneWidthPreferences &&
      other.contextSidebar == contextSidebar &&
      other.inspector == inspector;

  @override
  int get hashCode => Object.hash(contextSidebar, inspector);

  @override
  String toString() =>
      'PaneWidthPreferences(contextSidebar: $contextSidebar, '
      'inspector: $inspector)';
}
