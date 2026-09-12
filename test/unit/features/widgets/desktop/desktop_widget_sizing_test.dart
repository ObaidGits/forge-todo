/// Desktop sticky-widget sizing (R-WIDGET-005).
///
/// ## The bugs these pin
///
///  * **Dragging the widget's edge did nothing.** `enterWidgetMode` calls
///    `setResizable(true)`, but it also calls `setAsFrameless`, which removes the
///    OS resize border along with the title bar. The window was resizable in name
///    only, with nothing for the user to grab.
///  * **The size was never remembered.** `WidgetWindowSpec` defaulted to 320x420
///    on every summon, so any size the user managed to set was discarded.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/desktop/desktop_widget_preferences.dart';
import 'package:forge/app/desktop/desktop_window_manager.dart';

void main() {
  group('the widget window spec', () {
    test('carries the size it was asked for, not a fixed default', () {
      const WidgetWindowSpec spec = WidgetWindowSpec(width: 480, height: 640);

      expect(spec.width, 480);
      expect(spec.height, 640);
    });
  });

  group('remembered size', () {
    test('defaults are used when nothing has been stored', () {
      expect(
        DesktopWidgetPreferences.defaults.width,
        DesktopWidgetPreferences.defaultWidth,
      );
      expect(
        DesktopWidgetPreferences.defaults.height,
        DesktopWidgetPreferences.defaultHeight,
      );
    });

    test('a resize round-trips through the codec', () {
      final DesktopWidgetPreferences resized = DesktopWidgetPreferences.defaults
          .copyWith(width: 500, height: 700);

      final DesktopWidgetPreferences decoded =
          DesktopWidgetPreferences.fromJson(resized.toJson());

      expect(decoded.width, 500);
      expect(decoded.height, 700);
      expect(decoded, resized);
    });

    test('an older stored row without a size decodes to the default', () {
      // Every existing install is in this state.
      final DesktopWidgetPreferences decoded =
          DesktopWidgetPreferences.fromJson(<String, Object?>{
            'enabled': true,
            'alwaysOnTop': true,
          });

      expect(decoded.width, DesktopWidgetPreferences.defaultWidth);
      expect(decoded.height, DesktopWidgetPreferences.defaultHeight);
      expect(decoded.enabled, isTrue);
    });

    test('a size below the floor is clamped so the window stays operable', () {
      // A frameless window too small to show its own grip could never be resized
      // back, so the floor is what stops a resize becoming permanent.
      final DesktopWidgetPreferences tiny = DesktopWidgetPreferences.defaults
          .copyWith(width: 10, height: 10);

      expect(tiny.width, DesktopWidgetPreferences.minWidth);
      expect(tiny.height, DesktopWidgetPreferences.minHeight);
    });

    test('a size stored below the floor is also clamped on read', () {
      final DesktopWidgetPreferences decoded =
          DesktopWidgetPreferences.fromJson(<String, Object?>{
            'width': 5,
            'height': 5,
          });

      expect(decoded.width, DesktopWidgetPreferences.minWidth);
      expect(decoded.height, DesktopWidgetPreferences.minHeight);
    });
  });

  group('the window port exposes interactive resizing', () {
    test('startResizing is part of the contract and is recorded', () async {
      // Without this the grip has nothing to call, which is why the frameless
      // window could not be sized at all.
      final NoopDesktopWindowManager manager = NoopDesktopWindowManager();

      expect(manager.resizeStarted, isFalse);
      await manager.startResizing();

      expect(manager.resizeStarted, isTrue);
    });

    test('entering widget mode passes the remembered size through', () async {
      final NoopDesktopWindowManager manager = NoopDesktopWindowManager();

      await manager.enterWidgetMode(
        const WidgetWindowSpec(width: 512, height: 384),
      );

      expect(manager.lastWidgetSpec?.width, 512);
      expect(manager.lastWidgetSpec?.height, 384);
    });
  });
}
