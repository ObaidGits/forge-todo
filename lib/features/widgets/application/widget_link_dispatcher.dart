/// Resolves an inbound widget deep link into navigation plus an optional
/// verified command (R-WIDGET-003).
///
/// ## Why this exists
///
/// Every piece of the widget tap path shipped except this one. The native side
/// built `forge://widget/open?surface=…` and signed
/// `forge://widget/intent?…` links, [WidgetDeepLink] parsed them, and
/// [WidgetBridge.execute] verified and committed them — but **nothing in the app
/// ever called the parser**. So Android delivered the tap, `go_router` tried to
/// match the URI as a route, failed, and the user landed on the
/// "This link cannot be opened" screen. Every widget tap did that, on every
/// device, for the whole life of the feature.
///
/// This class is the missing seam. It is deliberately pure orchestration: the
/// surface→route table is a `switch` over a sealed enum, so adding a surface
/// without giving it a destination is a compile error rather than another
/// silently unopenable link.
///
/// ## Trust
///
/// Parsing is not authorization. An action link is re-verified in full by
/// [WidgetBridge.execute] — signature, profile binding, freshness — so a forged
/// or replayed link resolves to navigation only and never to a write. Navigation
/// is safe to perform before the command settles because opening a screen the
/// user already had a widget for reveals nothing new.
library;

import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/widgets/application/widget_bridge.dart';
import 'package:forge/features/widgets/domain/widget_deep_link.dart';
import 'package:forge/features/widgets/domain/widget_intent.dart';
import 'package:forge/features/widgets/domain/widget_platform_contract.dart';
import 'package:forge/features/widgets/domain/widget_surface.dart';

/// What the app should do about an inbound link.
enum WidgetLinkAction {
  /// Not a Forge widget link. The caller must leave it alone so other inbound
  /// handlers (OAuth callback, share intent) still see it.
  notAWidgetLink,

  /// A well-formed link: navigate to [WidgetLinkResolution.route].
  navigate,

  /// Shaped like a widget link but unusable (unknown surface, missing field).
  /// The app opens normally rather than reporting a failure the user cannot act
  /// on — a malformed link is not something they did wrong.
  malformed,
}

/// The outcome of resolving one inbound widget link.
final class WidgetLinkResolution {
  const WidgetLinkResolution({required this.action, this.route, this.intent});

  const WidgetLinkResolution.notAWidgetLink()
    : action = WidgetLinkAction.notAWidgetLink,
      route = null,
      intent = null;

  const WidgetLinkResolution.malformed()
    : action = WidgetLinkAction.malformed,
      route = null,
      intent = null;

  final WidgetLinkAction action;

  /// The in-app route to open, when [action] is [WidgetLinkAction.navigate].
  final String? route;

  /// The untrusted intent to execute, when the link carried one. Null for a
  /// plain "open this surface" tap.
  final WidgetIntent? intent;

  /// Whether a command still has to be verified and committed.
  bool get hasCommand => intent != null;
}

/// Maps widget links onto routes and verified commands.
final class WidgetLinkDispatcher {
  const WidgetLinkDispatcher({this.bridge});

  /// The verifying bridge. Null on a build with no widget host, in which case a
  /// tap still navigates — it simply cannot commit.
  final WidgetBridge? bridge;

  /// Whether [uri] is shaped like a Forge widget link.
  ///
  /// Accepts the warm-start form too. Android can redeliver an intent with the
  /// scheme and host already consumed, leaving only `/open` or `/action` as the
  /// pushed location — the same thing that once broke the OAuth callback and
  /// showed the invalid-link page over a sign-in that was succeeding.
  static bool isWidgetLink(Uri uri) {
    if (uri.scheme == WidgetPlatformContract.deepLinkScheme &&
        uri.host == WidgetPlatformContract.deepLinkHost) {
      return true;
    }
    if (uri.scheme.isNotEmpty || uri.host.isNotEmpty) {
      return false;
    }
    return uri.path == '/${WidgetPlatformContract.deepLinkOpenPath}' ||
        uri.path == '/${WidgetPlatformContract.deepLinkActionPath}';
  }

  /// The in-app destination for [surface].
  ///
  /// Exhaustive on purpose: a new surface without a route will not compile,
  /// which is the guard that would have caught this whole class of bug.
  static String routeFor(WidgetSurface surface) => switch (surface) {
    WidgetSurface.todayTasks => '/tasks/today',
    WidgetSurface.habitChecklist => '/habits',
    WidgetSurface.quickNote => '/notes',
    WidgetSurface.studyFocusCountdown => '/focus',
    WidgetSurface.roadmapProgress => '/goals',
  };

  /// Resolves [uri] without performing any write.
  WidgetLinkResolution resolve(Uri uri) {
    if (!isWidgetLink(uri)) {
      return const WidgetLinkResolution.notAWidgetLink();
    }
    final WidgetDeepLink? link = WidgetDeepLink.parse(_canonicalise(uri));
    switch (link) {
      case null:
        return const WidgetLinkResolution.malformed();
      case WidgetOpenDeepLink(surface: final WidgetSurface surface):
        return WidgetLinkResolution(
          action: WidgetLinkAction.navigate,
          route: routeFor(surface),
        );
      case WidgetActionDeepLink(intent: final WidgetIntent intent):
        final WidgetSurface? surface = WidgetSurface.fromWire(
          intent.surfaceWire,
        );
        if (surface == null) {
          return const WidgetLinkResolution.malformed();
        }
        return WidgetLinkResolution(
          action: WidgetLinkAction.navigate,
          route: routeFor(surface),
          intent: intent,
        );
    }
  }

  /// Verifies and commits [intent] through the bridge.
  ///
  /// Returns null when no bridge is wired. Never throws: a widget tap must not
  /// be able to crash the app it just opened.
  Future<Result<CommittedCommandResult>?> execute(WidgetIntent intent) async {
    final WidgetBridge? host = bridge;
    if (host == null) {
      return null;
    }
    try {
      return await host.execute(intent);
    } on Object {
      return null;
    }
  }

  /// Restores the scheme and host on a warm-start URI that arrived without
  /// them, so the strict domain parser sees the canonical form it expects.
  static Uri _canonicalise(Uri uri) {
    if (uri.scheme.isNotEmpty) {
      return uri;
    }
    return uri.replace(
      scheme: WidgetPlatformContract.deepLinkScheme,
      host: WidgetPlatformContract.deepLinkHost,
    );
  }
}
