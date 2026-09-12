/// Per-surface widget preferences and their codec (R-WIDGET-001).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/widgets/domain/widget_preferences.dart';
import 'package:forge/features/widgets/domain/widget_surface.dart';

void main() {
  group('row limits', () {
    test('an unset surface uses the default', () {
      expect(
        WidgetPreferences.defaults.rowLimitFor(WidgetSurface.todayTasks),
        WidgetPreferences.defaultRowLimit,
      );
    });

    test('every surface has a usable default', () {
      for (final WidgetSurface surface in WidgetSurface.values) {
        final int rows = WidgetPreferences.defaults.rowLimitFor(surface);
        expect(rows, greaterThanOrEqualTo(WidgetPreferences.minRowLimit));
        expect(rows, lessThanOrEqualTo(WidgetPreferences.maxRowLimit));
      }
    });

    test('setting one surface leaves the others alone', () {
      final WidgetPreferences prefs = WidgetPreferences.defaults.withRowLimit(
        WidgetSurface.quickNote,
        5,
      );

      expect(prefs.rowLimitFor(WidgetSurface.quickNote), 5);
      expect(
        prefs.rowLimitFor(WidgetSurface.todayTasks),
        WidgetPreferences.defaultRowLimit,
      );
    });

    test('a value below the floor is clamped, not stored raw', () {
      // Zero rows is a widget that renders nothing and looks broken.
      final WidgetPreferences prefs = WidgetPreferences.defaults.withRowLimit(
        WidgetSurface.todayTasks,
        0,
      );

      expect(
        prefs.rowLimitFor(WidgetSurface.todayTasks),
        WidgetPreferences.minRowLimit,
      );
    });

    test('a value above the ceiling is clamped', () {
      // The ceiling is the snapshot item cap, so a limit can never promise more
      // rows than the shared container actually carries.
      final WidgetPreferences prefs = WidgetPreferences.defaults.withRowLimit(
        WidgetSurface.todayTasks,
        99,
      );

      expect(
        prefs.rowLimitFor(WidgetSurface.todayTasks),
        WidgetPreferences.maxRowLimit,
      );
    });
  });

  group('codec', () {
    test('round-trips every surface', () {
      WidgetPreferences prefs = WidgetPreferences.defaults;
      for (final WidgetSurface surface in WidgetSurface.values) {
        prefs = prefs.withRowLimit(surface, 2);
      }

      final WidgetPreferences decoded = WidgetPreferencesCodec.decode(
        WidgetPreferencesCodec.encode(prefs),
      );

      expect(decoded, prefs);
      for (final WidgetSurface surface in WidgetSurface.values) {
        expect(decoded.rowLimitFor(surface), 2);
      }
    });

    test('an absent row decodes to defaults', () {
      // The state of every existing install before this shipped.
      expect(WidgetPreferencesCodec.decode(null), WidgetPreferences.defaults);
      expect(WidgetPreferencesCodec.decode(''), WidgetPreferences.defaults);
    });

    test('encoding is stable so the stored row does not churn', () {
      final WidgetPreferences prefs = WidgetPreferences.defaults
          .withRowLimit(WidgetSurface.roadmapProgress, 4)
          .withRowLimit(WidgetSurface.todayTasks, 2);

      // Surface order, not insertion order.
      expect(
        WidgetPreferencesCodec.encode(prefs),
        'today_tasks=2;roadmap_progress=4',
      );
      expect(
        WidgetPreferencesCodec.encode(prefs),
        WidgetPreferencesCodec.encode(prefs),
      );
    });

    test('an unknown surface is dropped, not fatal', () {
      // A row written by a newer build must not break an older reader.
      final WidgetPreferences decoded = WidgetPreferencesCodec.decode(
        'today_tasks=2;a_future_surface=4',
      );

      expect(decoded.rowLimitFor(WidgetSurface.todayTasks), 2);
      expect(decoded.rowLimits.containsKey('a_future_surface'), isFalse);
    });

    test('garbage decodes to defaults rather than throwing', () {
      for (final String raw in <String>[
        'not-a-pair',
        '=5',
        'today_tasks=',
        'today_tasks=abc',
        ';;;',
        'today_tasks=0',
        'today_tasks=99',
      ]) {
        final WidgetPreferences decoded = WidgetPreferencesCodec.decode(raw);
        expect(
          decoded.rowLimitFor(WidgetSurface.todayTasks),
          WidgetPreferences.defaultRowLimit,
          reason: 'decoding "$raw" must fall back, not store nonsense',
        );
      }
    });
  });
}
