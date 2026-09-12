/// Widget deep-link dispatch (R-WIDGET-003).
///
/// ## The bug these pin
///
/// Tapping a home-screen widget showed **"This link cannot be opened"** on every
/// device, for every surface, for the entire life of the feature. The parser, the
/// signer and the verifying bridge all shipped and all had tests — but nothing in
/// the app ever called the parser, so `go_router` received
/// `forge://widget/open?surface=…`, could not match it as a route, and fell
/// through `onException` to the invalid-link page.
///
/// Unit tests could not catch that: every piece worked in isolation. What was
/// missing was a test that the *composition* exists. That is the last group here.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/widgets/application/widget_link_dispatcher.dart';
import 'package:forge/features/widgets/domain/widget_deep_link.dart';
import 'package:forge/features/widgets/domain/widget_intent.dart';
import 'package:forge/features/widgets/domain/widget_surface.dart';

void main() {
  const WidgetLinkDispatcher dispatcher = WidgetLinkDispatcher();

  group('recognising a widget link', () {
    test('accepts the canonical open link', () {
      expect(
        WidgetLinkDispatcher.isWidgetLink(
          Uri.parse('forge://widget/open?surface=today_tasks'),
        ),
        isTrue,
      );
    });

    test('accepts the signed intent link', () {
      expect(
        WidgetLinkDispatcher.isWidgetLink(
          Uri.parse('forge://widget/intent?action=complete_task'),
        ),
        isTrue,
      );
    });

    test('accepts the warm-start form with scheme and host consumed', () {
      // Android can redeliver an intent with the scheme already stripped,
      // leaving only the path as the pushed location. The OAuth callback hit
      // exactly this and showed the invalid-link page over a working sign-in.
      expect(
        WidgetLinkDispatcher.isWidgetLink(Uri.parse('/open?surface=notes')),
        isTrue,
      );
    });

    test('leaves an OAuth callback alone', () {
      // Must not swallow another handler's link.
      expect(
        WidgetLinkDispatcher.isWidgetLink(
          Uri.parse('forge://auth/callback?code=abc'),
        ),
        isFalse,
      );
    });

    test('leaves an ordinary in-app route alone', () {
      expect(WidgetLinkDispatcher.isWidgetLink(Uri.parse('/tasks')), isFalse);
    });
  });

  group('every surface has a destination', () {
    test('routeFor covers all five surfaces with allowlisted routes', () {
      // The route table is a switch over a sealed enum, so a new surface without
      // a destination fails to compile. This asserts the values are real routes
      // the URI policy permits — an unlisted route is refused before the screen
      // builds, which is how /fitness/template and /reset became unreachable.
      const Set<String> allowlisted = <String>{
        '/tasks/today',
        '/habits',
        '/notes',
        '/focus',
        '/goals',
      };
      for (final WidgetSurface surface in WidgetSurface.values) {
        expect(
          allowlisted.contains(WidgetLinkDispatcher.routeFor(surface)),
          isTrue,
          reason: '${surface.wireName} has no allowlisted destination',
        );
      }
    });

    test('each surface resolves to its own route', () {
      final Set<String> routes = WidgetSurface.values
          .map(WidgetLinkDispatcher.routeFor)
          .toSet();
      expect(
        routes.length,
        WidgetSurface.values.length,
        reason: 'two surfaces sharing a route would make one undiscoverable',
      );
    });
  });

  group('resolving an open link', () {
    test('navigates to the surface', () {
      final WidgetLinkResolution r = dispatcher.resolve(
        WidgetDeepLink.buildOpenUri(WidgetSurface.studyFocusCountdown),
      );

      expect(r.action, WidgetLinkAction.navigate);
      expect(r.route, '/focus');
      expect(r.hasCommand, isFalse);
    });

    test('resolves the warm-start form identically', () {
      final Uri canonical = WidgetDeepLink.buildOpenUri(
        WidgetSurface.habitChecklist,
      );
      final Uri stripped = Uri(
        path: canonical.path,
        queryParameters: canonical.queryParameters,
      );

      expect(dispatcher.resolve(stripped).route, '/habits');
    });

    test('an unknown surface is malformed, not an error page', () {
      final WidgetLinkResolution r = dispatcher.resolve(
        Uri.parse('forge://widget/open?surface=not_a_surface'),
      );

      expect(r.action, WidgetLinkAction.malformed);
      expect(r.route, isNull);
    });

    test('a non-widget link is passed over untouched', () {
      final WidgetLinkResolution r = dispatcher.resolve(
        Uri.parse('forge://auth/callback?code=abc'),
      );

      expect(r.action, WidgetLinkAction.notAWidgetLink);
    });
  });

  group('resolving a signed action link', () {
    WidgetIntent intentFor(WidgetSurface surface) => WidgetIntent(
      intentId: 'intent-1',
      profileId: 'profile-1',
      action: WidgetIntentAction.completeTask,
      surfaceWire: surface.wireName,
      targetEntityId: 'task-1',
      issuedAtUtcMicros: 1700000000000000,
      token: 'signature-token',
    );

    test('navigates AND carries the command', () {
      final WidgetLinkResolution r = dispatcher.resolve(
        WidgetDeepLink.buildActionUri(intentFor(WidgetSurface.todayTasks)),
      );

      expect(r.action, WidgetLinkAction.navigate);
      expect(r.route, '/tasks/today');
      expect(r.hasCommand, isTrue);
      expect(r.intent!.targetEntityId, 'task-1');
    });

    test('a truncated action link is malformed, never a partial command', () {
      final WidgetLinkResolution r = dispatcher.resolve(
        Uri.parse('forge://widget/intent?action=complete_task'),
      );

      expect(r.action, WidgetLinkAction.malformed);
      expect(r.hasCommand, isFalse);
    });

    test(
      'executing without a wired bridge returns null, never throws',
      () async {
        // A build with no widget host must still open the screen.
        expect(
          await dispatcher.execute(intentFor(WidgetSurface.todayTasks)),
          isNull,
        );
      },
    );
  });
}
