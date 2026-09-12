/// Permanent guard: every widget capability must be CONNECTED, not merely built.
///
/// ## Why this file exists
///
/// "Built but never wired" has now shipped six times in this project: note
/// attachments, the Android widget receivers, the onboarding permission ask,
/// `/fitness/template/:id`, `/reset`, and the widget deep-link handler. Each time
/// the unit tests passed, because each piece worked in isolation — what was
/// missing was the line connecting it to the composition root.
///
/// Unit tests cannot catch that by construction. These assertions read the real
/// source and fail when a connection is absent, which is the only kind of test
/// that could have caught any of the six.
library;

import 'dart:io' as io;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/widgets/application/widget_link_dispatcher.dart';
import 'package:forge/features/widgets/domain/widget_surface.dart';

void main() {
  String read(String path) {
    final io.File file = io.File(path);
    expect(file.existsSync(), isTrue, reason: 'missing source: $path');
    return file.readAsStringSync();
  }

  group('the widget deep link is consumed', () {
    test('the router hands widget links to a resolver', () {
      // The defect: go_router had no widget branch, so every tap fell through
      // onException to the invalid-link page.
      final String router = read('lib/app/routing/app_router.dart');

      expect(
        router.contains('WidgetLinkDispatcher.isWidgetLink'),
        isTrue,
        reason: 'the router must recognise widget links before reporting them',
      );
      expect(
        router.contains('onWidgetLink'),
        isTrue,
        reason: 'the router needs a seam to resolve widget links through',
      );
    });

    test('the composition root supplies the resolver', () {
      // A seam nobody fills is the same bug one layer up.
      final String main = read('lib/main.dart');

      expect(main.contains('onWidgetLink:'), isTrue);
      expect(
        main.contains('WidgetLinkDispatcher'),
        isTrue,
        reason: 'main must construct the dispatcher, not just import it',
      );
    });

    test('a cold-start widget tap is read from the platform route', () {
      // `overridePlatformDefaultLocation: true` discards the platform's initial
      // route, so a cold start had to be handled explicitly or a tap on a widget
      // while Forge was closed — the normal case — opened Today instead.
      final String main = read('lib/main.dart');

      expect(main.contains('defaultRouteName'), isTrue);
    });
  });

  group('every surface is publishable and openable', () {
    test('the publisher iterates all surfaces', () {
      // The defect: publishAll covered two of five, so three surfaces never had
      // a snapshot and their widgets could only show "open Forge".
      final String publisher = read(
        'lib/features/widgets/application/widget_publisher.dart',
      );

      expect(
        publisher.contains(
          'for (final WidgetSurface surface in WidgetSurface.values)',
        ),
        isTrue,
        reason: 'publishing must enumerate the enum, not a hand-written subset',
      );
    });

    test('every surface has an allowlisted route', () {
      // A route missing from the policy is refused before its screen builds,
      // which is exactly how /reset and /fitness/template became unreachable.
      final String policy = read('lib/app/routing/uri_policy.dart');

      for (final WidgetSurface surface in WidgetSurface.values) {
        final String route = WidgetLinkDispatcher.routeFor(surface);
        expect(
          policy.contains("'$route'"),
          isTrue,
          reason:
              '$route is not allowlisted, so ${surface.wireName} cannot open',
        );
      }
    });
  });

  group('the Widgets screen is reachable', () {
    test('the route is declared and allowlisted', () {
      expect(
        read('lib/app/routing/app_router.dart').contains("'/widgets'"),
        isTrue,
      );
      expect(
        read('lib/app/routing/uri_policy.dart').contains("'/widgets'"),
        isTrue,
      );
    });

    test('Settings links to it', () {
      // Otherwise the screen exists and nothing points at it.
      final String settings = read(
        'lib/features/settings/presentation/settings_screen.dart',
      );

      expect(settings.contains("context.go('/widgets')"), isTrue);
    });
  });

  group('the Android manifest can host the widgets', () {
    test('receivers stay exported', () {
      // A non-exported AppWidgetProvider is invisible to the launcher: the widget
      // never appears in the picker and APPWIDGET_UPDATE is never delivered.
      final String manifest = read('android/app/src/main/AndroidManifest.xml');
      final Iterable<RegExpMatch> receivers = RegExp(
        r'<receiver android:name="\.widgets\.(\w+WidgetProvider)" '
        r'android:exported="(\w+)"',
      ).allMatches(manifest);

      expect(receivers, hasLength(5));
      for (final RegExpMatch match in receivers) {
        expect(
          match.group(2),
          'true',
          reason: '${match.group(1)} would be invisible to the launcher',
        );
      }
    });

    test('the action receiver is NOT exported', () {
      // The inverse of the rule above, and it matters more. The providers must be
      // reachable by the launcher, which is a different app. The action receiver
      // is only ever the target of PendingIntents Forge created for its own
      // widgets, so exporting it would let any app on the device post a forged
      // action. Every action is signed and re-verified regardless, but the
      // surface should not exist (R-WIDGET-003).
      final String manifest = read('android/app/src/main/AndroidManifest.xml');

      expect(
        manifest.contains(
          '<receiver android:name=".widgets.ForgeWidgetActionReceiver" '
          'android:exported="false"/>',
        ),
        isTrue,
        reason: 'widget actions must arrive on a private receiver',
      );
    });

    test('the headless background receiver is declared', () {
      // The home_widget plugin ships an EMPTY manifest and contributes no
      // receiver, so without this entry the OS starts no engine, the Dart
      // callback never runs, and every widget action silently does nothing —
      // indistinguishable, from the home screen, from a broken widget.
      final String manifest = read('android/app/src/main/AndroidManifest.xml');

      expect(
        manifest.contains(
          'es.antonborri.home_widget.HomeWidgetBackgroundReceiver',
        ),
        isTrue,
        reason: 'widget actions would never reach Dart',
      );
      expect(
        manifest.contains('es.antonborri.home_widget.action.BACKGROUND'),
        isTrue,
        reason: 'the background receiver needs its intent filter',
      );
    });

    test('both quick-capture windows are declared and private', () {
      // Capture needs a window because an app widget cannot contain a text
      // field. Two entries for one class because window translucency is fixed at
      // construction: a visible composer and an invisible one.
      final String manifest = read('android/app/src/main/AndroidManifest.xml');

      for (final String activity in <String>[
        '.widgets.QuickCaptureActivity',
        '.widgets.QuickCaptureSilentActivity',
      ]) {
        expect(
          manifest.contains(
            '<activity android:name="$activity" '
            'android:exported="false"',
          ),
          isTrue,
          reason: '$activity must exist and stay private',
        );
      }
    });

    test('the widget deep-link scheme is declared', () {
      final String manifest = read('android/app/src/main/AndroidManifest.xml');

      expect(
        manifest.contains('android:scheme="forge" android:host="widget"'),
        isTrue,
        reason: 'without this filter a widget tap never reaches the app at all',
      );
    });

    test('the launcher names match the app names', () {
      // They had drifted: the picker said "Focus" while the app said
      // "Focus countdown", so a user could not find what they had just added.
      final String strings = read(
        'android/app/src/main/res/values/widget_strings.xml',
      );

      for (final String title in <String>[
        'Today\\&apos;s tasks',
        'Habit checklist',
        'Quick note',
        'Focus countdown',
        'Roadmap progress',
      ]) {
        final String plain = title.replaceAll('\\&apos;', "'");
        expect(
          strings.contains(plain) || strings.contains(title),
          isTrue,
          reason: 'launcher is missing the app-facing name "$plain"',
        );
      }
    });
  });
}
