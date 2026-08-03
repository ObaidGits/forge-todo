/// Session-local last-safe Progress subdestination (`UXR-IA-005`, design.md
/// "Compact and medium primary navigation" → Progress "Default on activation:
/// Last safe subdestination, else `/goals`").
///
/// The Progress primary destination groups Goals, Learning Resources, and
/// Habits. Its *static* table default is `/goals`
/// ([ForgePrimaryDestination.progress]); this file layers the session-local
/// refinement on top: when the user activates Progress, the shell resolves to
/// the last **safe** subdestination visited within Progress this session, and
/// only falls back to `/goals` when nothing safe is remembered.
///
/// What "safe" means, and the storage guarantees:
///
///  * **Route shape / opaque ID only.** A value is recorded only when it is one
///    of the Progress-owned route shapes — `/goals`, `/goals/:id`,
///    `/goals/:id/roadmap`, `/learn`, `/learn/:id`, `/learn/:id/item/:id`,
///    `/habits`, `/habits/:id` — validated through the same [UriPolicy] the
///    router uses. Because `UriPolicy` admits only canonical segments and
///    opaque UUID identifiers, the store can never hold search text, note
///    content, tokens, or file paths (`UXR-IA-005` privacy obligation).
///  * **Session-local.** The value lives in memory for the app session only. It
///    is never persisted, never synced, and clears at session end
///    ([clear]); the design's state-scope table classifies "last safe Progress
///    subdestination" as session navigation, opaque IDs only.
///  * **Fail-safe resolution.** If the remembered value is invalid, or an
///    injected availability check reports it deleted / locked / unavailable /
///    release-inapplicable, resolution falls back to the table default
///    `/goals`.
///
/// The store performs no navigation and touches no tables, network, secure
/// storage, or plugins; it is a pure in-memory presentation-selection helper.
library;

import 'package:forge/app/routing/uri_policy.dart';

/// Reports whether the remembered Progress subdestination [location] is still
/// available for navigation this run (`UXR-IA-005`).
///
/// The store already rejects structurally invalid values via [UriPolicy]; this
/// predicate covers the *runtime* fallback conditions the store cannot know on
/// its own — the target record was deleted, the route is locked or otherwise
/// unavailable, or it is inapplicable to the current release/build. Returning
/// `false` forces resolution to the table default `/goals`.
typedef ProgressSubdestinationAvailability = bool Function(String location);

/// A session-local record of the last safe Progress subdestination
/// (`UXR-IA-005`).
///
/// One instance is shared for the app session (see
/// [forgeProgressSubdestinationSession]); it is injectable so tests and the
/// shell can supply an isolated store.
final class ForgeProgressSubdestinationStore {
  ForgeProgressSubdestinationStore({UriPolicy? policy})
    : _policy = policy ?? UriPolicy();

  /// The route→shape validator. Sharing the router's policy keeps the set of
  /// admissible Progress subdestinations identical to what the router accepts.
  final UriPolicy _policy;

  /// The last safe subdestination recorded this session, or `null` when none
  /// has been visited yet. Only ever holds a value that passed
  /// [isSafeProgressSubdestination].
  String? _lastSafe;

  /// The table default the Progress destination resolves to when no safe
  /// subdestination is remembered (design.md IA table).
  static const String tableDefault = '/goals';

  /// The Progress-owned leading route segments. A subdestination is Progress's
  /// to remember only when its first path segment is one of these.
  static const Set<String> _progressSegments = <String>{
    'goals',
    'learn',
    'habits',
  };

  /// The remembered value, exposed for diagnostics and tests. `null` until a
  /// safe subdestination is recorded.
  String? get lastSafe => _lastSafe;

  /// Records [location] as the last safe Progress subdestination when it is a
  /// safe Progress-owned route shape; otherwise leaves the stored value
  /// unchanged (`UXR-IA-005`).
  ///
  /// Callers may invoke this with any current route location — a non-Progress
  /// route (`/today`, `/search`), a malformed value, or a route carrying a
  /// non-opaque identifier is silently ignored, so the store can only ever hold
  /// a route shape / opaque ID allowed by the restoration policy.
  void record(String location) {
    if (isSafeProgressSubdestination(location, _policy)) {
      _lastSafe = location;
    }
  }

  /// Resolves the Progress default on activation (`UXR-IA-005`).
  ///
  /// Returns the remembered last safe subdestination when it is still a valid
  /// Progress route shape and — when [isAvailable] is supplied — that check
  /// reports it available. In every other case (nothing remembered, the value
  /// no longer validates, or it is reported deleted / locked / unavailable /
  /// release-inapplicable) it returns the table default [tableDefault].
  String resolveDefault({ProgressSubdestinationAvailability? isAvailable}) {
    final String? candidate = _lastSafe;
    if (candidate == null) {
      return tableDefault;
    }
    // Re-validate on read: the admissible shape set is authoritative at
    // resolution time, so an otherwise-stale value can never be returned.
    if (!isSafeProgressSubdestination(candidate, _policy)) {
      return tableDefault;
    }
    if (isAvailable != null && !isAvailable(candidate)) {
      return tableDefault;
    }
    return candidate;
  }

  /// Clears the remembered subdestination. Called at session end; the value is
  /// never durable, so a fresh session always begins with the table default.
  void clear() {
    _lastSafe = null;
  }

  /// Whether [location] is a safe Progress-owned subdestination: it passes the
  /// [UriPolicy] route-location check (canonical shape, opaque IDs only) *and*
  /// its leading segment is Progress-owned (`goals`, `learn`, or `habits`).
  ///
  /// This is the single gate for both recording and resolution, so the two can
  /// never disagree about what is safe.
  static bool isSafeProgressSubdestination(
    String location, [
    UriPolicy? policy,
  ]) {
    final UriPolicy effectivePolicy = policy ?? UriPolicy();
    if (effectivePolicy.validateRouteLocation(location) != null) {
      return false;
    }
    final List<String> segments = location.split('/');
    final String firstSegment = segments.length > 1 ? segments[1] : '';
    return _progressSegments.contains(firstSegment);
  }
}

/// The app-session-scoped store shared by the shell (`UXR-IA-005`).
///
/// Session navigation state lives for the process lifetime only; this single
/// instance holds the last safe Progress subdestination until the session ends.
/// Tests construct their own [ForgeProgressSubdestinationStore] instead of
/// depending on this shared value.
final ForgeProgressSubdestinationStore forgeProgressSubdestinationSession =
    ForgeProgressSubdestinationStore();
