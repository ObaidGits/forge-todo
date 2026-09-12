/// Per-surface home-screen widget preferences (R-WIDGET-001).
///
/// One knob per surface: how many rows it shows. That is the setting that
/// actually matters on a home screen, because the widget's height is chosen by
/// the launcher, not by Forge — a five-row snapshot in a two-row widget is simply
/// clipped, and a one-row snapshot in a tall widget wastes the space the user
/// gave it.
///
/// Pure data with no Flutter, plugin or database dependency so it round-trips
/// deterministically and is fully unit-testable.
library;

import 'package:forge/features/widgets/domain/widget_surface.dart';

/// How many rows each surface publishes.
final class WidgetPreferences {
  const WidgetPreferences({this.rowLimits = const <String, int>{}});

  /// Row limit per surface wire name. A surface absent from the map uses
  /// [defaultRowLimit], so an older stored row stays valid when a surface is
  /// added.
  final Map<String, int> rowLimits;

  /// The default number of rows. Three fits the common medium widget without
  /// clipping and still shows more than a single item.
  static const int defaultRowLimit = 3;

  /// The clamp bounds. One row is the smallest useful widget; the ceiling is the
  /// snapshot item cap, so a limit can never promise more than the container
  /// carries.
  static const int minRowLimit = 1;
  static const int maxRowLimit = 5;

  static const WidgetPreferences defaults = WidgetPreferences();

  /// The effective row limit for [surface], always within bounds.
  int rowLimitFor(WidgetSurface surface) =>
      _clamp(rowLimits[surface.wireName] ?? defaultRowLimit);

  WidgetPreferences withRowLimit(WidgetSurface surface, int rows) {
    return WidgetPreferences(
      rowLimits: <String, int>{...rowLimits, surface.wireName: _clamp(rows)},
    );
  }

  static int _clamp(int rows) => rows < minRowLimit
      ? minRowLimit
      : rows > maxRowLimit
      ? maxRowLimit
      : rows;

  @override
  bool operator ==(Object other) =>
      other is WidgetPreferences && _sameLimits(other.rowLimits, rowLimits);

  @override
  int get hashCode => Object.hashAllUnordered(
    rowLimits.entries.map((MapEntry<String, int> e) => '${e.key}=${e.value}'),
  );

  static bool _sameLimits(Map<String, int> a, Map<String, int> b) {
    if (a.length != b.length) {
      return false;
    }
    for (final MapEntry<String, int> entry in a.entries) {
      if (b[entry.key] != entry.value) {
        return false;
      }
    }
    return true;
  }
}

/// Encodes [WidgetPreferences] as a compact `surface=rows;` string.
///
/// Deliberately not JSON: the value is a flat map of small integers, and the
/// existing settings rows use the same shape. Decoding is unknown-safe — an
/// unrecognised surface, a non-integer, or an out-of-range value is dropped
/// rather than throwing, so a newer or corrupt row degrades to defaults instead
/// of breaking the widgets screen.
abstract final class WidgetPreferencesCodec {
  static String encode(WidgetPreferences prefs) {
    final List<String> parts = <String>[];
    // Stable order so the stored value does not churn between saves.
    for (final WidgetSurface surface in WidgetSurface.values) {
      final int? rows = prefs.rowLimits[surface.wireName];
      if (rows != null) {
        parts.add('${surface.wireName}=$rows');
      }
    }
    return parts.join(';');
  }

  static WidgetPreferences decode(String? raw) {
    if (raw == null || raw.isEmpty) {
      return WidgetPreferences.defaults;
    }
    final Map<String, int> limits = <String, int>{};
    for (final String part in raw.split(';')) {
      final int split = part.indexOf('=');
      if (split <= 0) {
        continue;
      }
      final String wire = part.substring(0, split).trim();
      final int? rows = int.tryParse(part.substring(split + 1).trim());
      if (rows == null || WidgetSurface.fromWire(wire) == null) {
        continue;
      }
      if (rows < WidgetPreferences.minRowLimit ||
          rows > WidgetPreferences.maxRowLimit) {
        continue;
      }
      limits[wire] = rows;
    }
    return WidgetPreferences(rowLimits: limits);
  }
}
