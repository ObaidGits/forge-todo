import 'package:flutter/material.dart';
import 'package:forge/core/ui/icons/material_symbols_manifest.dart';

/// Semantic icon meanings consumed by feature code (`UXR-TKN-010`).
///
/// Feature code requests a *meaning* (e.g. [ForgeIconToken.today]) rather than
/// a concrete glyph class. The rendering layer ([ForgeIcon]/`ForgeIconResolver`)
/// resolves the meaning to a glyph, preferring the deterministic
/// repository-bundled Material Symbols subset and falling back to the
/// Flutter-bundled Material Icons glyph when the Symbols glyph is absent (see
/// `material_symbols_manifest.dart`).
///
/// Each token carries:
///  * [symbol] — the Material Symbols glyph name (the reproducible manifest key
///    and the axis-driven source of truth for the bundled subset).
///  * [outlined] / [filled] — the Flutter Material Icons fallback pair used when
///    the Material Symbols glyph is unavailable. The pinned subset binary is
///    committed, so the Symbols path is the active one; the fallback covers a
///    symbol missing from the subset or a family that fails to load at runtime,
///    keeping the app fully functional and deterministic either way.
///  * [isStatePair] — true when the token labels a navigation destination or a
///    toggleable control, which MUST expose a *distinct* outlined-unselected /
///    filled-selected pair (`UXR-TKN-010`); such tokens SHALL NOT reuse one
///    glyph for both states.
enum ForgeIconToken {
  // ---- Navigation destinations (distinct outlined/filled pair required) ----
  today(
    symbol: 'today',
    symbolsIcon: IconData(
      0xe8df,
      fontFamily: MaterialSymbolsManifest.familyName,
    ),
    outlined: Icons.today_outlined,
    filled: Icons.today,
    isStatePair: true,
  ),
  tasks(
    symbol: 'checklist',
    symbolsIcon: IconData(
      0xe6b1,
      fontFamily: MaterialSymbolsManifest.familyName,
    ),
    outlined: Icons.checklist_outlined,
    filled: Icons.checklist,
    isStatePair: true,
  ),
  goals(
    symbol: 'flag',
    symbolsIcon: IconData(
      0xf0c6,
      fontFamily: MaterialSymbolsManifest.familyName,
    ),
    outlined: Icons.flag_outlined,
    filled: Icons.flag,
    isStatePair: true,
  ),
  learn(
    symbol: 'school',
    symbolsIcon: IconData(
      0xe80c,
      fontFamily: MaterialSymbolsManifest.familyName,
    ),
    outlined: Icons.school_outlined,
    filled: Icons.school,
    isStatePair: true,
  ),
  habits(
    symbol: 'event_repeat',
    symbolsIcon: IconData(
      0xeb7b,
      fontFamily: MaterialSymbolsManifest.familyName,
    ),
    outlined: Icons.event_repeat_outlined,
    filled: Icons.event_repeat,
    isStatePair: true,
  ),
  notes(
    symbol: 'note',
    symbolsIcon: IconData(
      0xe66d,
      fontFamily: MaterialSymbolsManifest.familyName,
    ),
    outlined: Icons.note_outlined,
    filled: Icons.note,
    isStatePair: true,
  ),
  planner(
    symbol: 'calendar_month',
    symbolsIcon: IconData(
      0xebcc,
      fontFamily: MaterialSymbolsManifest.familyName,
    ),
    outlined: Icons.calendar_month_outlined,
    filled: Icons.calendar_month,
    isStatePair: true,
  ),
  focus(
    symbol: 'timer',
    symbolsIcon: IconData(
      0xe425,
      fontFamily: MaterialSymbolsManifest.familyName,
    ),
    outlined: Icons.timer_outlined,
    filled: Icons.timer,
    isStatePair: true,
  ),

  /// The "More" destination. In the Material Symbols delivery the `FILL` axis
  /// produces the distinct selected variant of `more_horiz`; in the Material
  /// Icons fallback the outlined `more_horiz` pairs with the filled `more`
  /// glyph so the destination never reuses one glyph for both states
  /// (`UXR-TKN-010`).
  more(
    symbol: 'more_horiz',
    symbolsIcon: IconData(
      0xe5d3,
      fontFamily: MaterialSymbolsManifest.familyName,
    ),
    outlined: Icons.more_horiz,
    filled: Icons.more,
    isStatePair: true,
  ),

  // ---- Shell / global action icons (single-state meanings) ----
  search(
    symbol: 'search',
    symbolsIcon: IconData(
      0xe8b6,
      fontFamily: MaterialSymbolsManifest.familyName,
    ),
    outlined: Icons.search,
    filled: Icons.search,
  ),
  capture(
    symbol: 'add_task',
    symbolsIcon: IconData(
      0xf23a,
      fontFamily: MaterialSymbolsManifest.familyName,
    ),
    outlined: Icons.add_task,
    filled: Icons.add_task,
  ),
  commandPalette(
    symbol: 'bolt',
    symbolsIcon: IconData(
      0xea0b,
      fontFamily: MaterialSymbolsManifest.familyName,
    ),
    outlined: Icons.bolt_outlined,
    filled: Icons.bolt,
  ),
  keyboardShortcuts(
    symbol: 'keyboard',
    symbolsIcon: IconData(
      0xe312,
      fontFamily: MaterialSymbolsManifest.familyName,
    ),
    outlined: Icons.keyboard_outlined,
    filled: Icons.keyboard,
  ),
  dashboard(
    symbol: 'dashboard',
    symbolsIcon: IconData(
      0xe871,
      fontFamily: MaterialSymbolsManifest.familyName,
    ),
    outlined: Icons.dashboard_outlined,
    filled: Icons.dashboard,
  ),
  insights(
    symbol: 'insights',
    symbolsIcon: IconData(
      0xf092,
      fontFamily: MaterialSymbolsManifest.familyName,
    ),
    outlined: Icons.insights_outlined,
    filled: Icons.insights,
  ),
  fitness(
    symbol: 'exercise',
    symbolsIcon: IconData(
      0xf6e6,
      fontFamily: MaterialSymbolsManifest.familyName,
    ),
    outlined: Icons.fitness_center_outlined,
    filled: Icons.fitness_center,
  ),
  settings(
    symbol: 'settings',
    symbolsIcon: IconData(
      0xe8b8,
      fontFamily: MaterialSymbolsManifest.familyName,
    ),
    outlined: Icons.settings_outlined,
    filled: Icons.settings,
    isStatePair: true,
  ),
  accountSync(
    symbol: 'cloud_sync',
    symbolsIcon: IconData(
      0xeb5a,
      fontFamily: MaterialSymbolsManifest.familyName,
    ),
    outlined: Icons.cloud_sync_outlined,
    filled: Icons.cloud_sync,
  ),
  recovery(
    symbol: 'settings_backup_restore',
    symbolsIcon: IconData(
      0xe8ba,
      fontFamily: MaterialSymbolsManifest.familyName,
    ),
    outlined: Icons.settings_backup_restore_outlined,
    filled: Icons.settings_backup_restore,
  ),
  customize(
    symbol: 'tune',
    symbolsIcon: IconData(
      0xe429,
      fontFamily: MaterialSymbolsManifest.familyName,
    ),
    outlined: Icons.tune,
    filled: Icons.tune,
  ),
  widgets(
    symbol: 'widgets',
    symbolsIcon: IconData(
      0xe1bd,
      fontFamily: MaterialSymbolsManifest.familyName,
    ),
    outlined: Icons.widgets_outlined,
    filled: Icons.widgets,
  );

  const ForgeIconToken({
    required this.symbol,
    required this.symbolsIcon,
    required this.outlined,
    required this.filled,
    this.isStatePair = false,
  });

  /// The Material Symbols glyph name — the reproducible-manifest key.
  final String symbol;

  /// The glyph in the bundled Material Symbols subset, as a **const**
  /// [IconData] over [MaterialSymbolsManifest.familyName].
  ///
  /// It must be const: Flutter's release icon tree-shaker refuses to subset a
  /// font when it finds non-constant `IconData` instances. The codepoint is
  /// therefore duplicated here from the reproducible manifest, and
  /// `material_symbols_manifest_test.dart` asserts the two never diverge — the
  /// manifest stays the source of truth.
  final IconData symbolsIcon;

  /// Material Icons fallback for the unselected/outlined state.
  final IconData outlined;

  /// Material Icons fallback for the selected/filled state.
  final IconData filled;

  /// Whether this token labels a navigation destination or toggleable control
  /// and therefore requires a distinct outlined/filled pair (`UXR-TKN-010`).
  final bool isStatePair;

  /// The fallback [IconData] for the requested [selected] state.
  IconData fallback({required bool selected}) => selected ? filled : outlined;
}
