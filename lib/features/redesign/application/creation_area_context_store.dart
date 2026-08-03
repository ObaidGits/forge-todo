/// The session-local **creation-area context** store (`UXR-CTX-003`,
/// `UXR-CTX-004`; design.md "Life Area context contract").
///
/// This store owns the session `creationAreaId` — "the last area explicitly
/// selected in any creation surface" — and resolves the typed
/// [CreationAreaContext] a new record inherits. Its guarantees:
///
///  * **Session-local.** The selection lives in memory for the app session
///    only. It is never persisted, never synced, and clears at session end
///    ([clear]); the design's state-scope table classifies the session
///    creation context as session state, opaque id only.
///  * **Valid, non-archived ids only.** [recordExplicitSelection] stores an id
///    only when the injected [LifeAreaValidity] accepts it (exists and is not
///    archived, `UXR-CTX-004`). [resolve] re-validates on read and *self-heals*
///    — a stored id that has since been deleted or archived is dropped and
///    resolution falls through toward Personal (`UXR-CTX-004`, `UXR-CTX-007`).
///  * **Filters never touch it (`UXR-CTX-003`).** Only an explicit selection
///    inside a creation surface updates the session id. This is enforced
///    structurally by exposing two narrow capability interfaces —
///    [CreationAreaSelectionSink] for creation surfaces (the *only* mutator)
///    and [CreationAreaResolver] for capture resolution — and by never wiring
///    the store to any list-filter provider. List filters depend on neither
///    interface, so they cannot read or mutate the creation context.
///
/// The store performs no navigation and touches no tables, network, secure
/// storage, or plugins; it is a pure in-memory presentation-selection helper.
library;

import 'package:forge/core/domain/id.dart';
import 'package:forge/features/redesign/domain/creation_area_context.dart';

/// The write capability a **creation surface** holds: it may record the area a
/// user explicitly selected, and clear the session at session end
/// (`UXR-CTX-003`, `UXR-CTX-004`).
///
/// Deliberately narrow: it exposes no read/resolve, and list filters are never
/// handed this sink, so "only an explicit selection inside a creation surface
/// SHALL update session `creationAreaId`" holds by construction.
abstract interface class CreationAreaSelectionSink {
  /// Records [areaId] as the session `creationAreaId`, but only when
  /// [isValidNonArchived] accepts it. An invalid, deleted, or archived id is
  /// ignored, leaving the previous selection unchanged (`UXR-CTX-004`).
  void recordExplicitSelection(
    LifeAreaId areaId, {
    required LifeAreaValidity isValidNonArchived,
  });

  /// Clears the session `creationAreaId`. Called at session end; the value is
  /// never durable, so a fresh session always resolves without it.
  void clear();
}

/// The read capability the **capture surface** holds: it resolves the typed
/// [CreationAreaContext] a new record inherits (`UXR-CTX-003`).
abstract interface class CreationAreaResolver {
  /// Resolves the creation area by the fixed precedence — parent → draft →
  /// session `creationAreaId` → Personal — returning the first valid candidate
  /// (`UXR-CTX-003`).
  ///
  /// Candidates are validated with [isValidNonArchived]; an invalid session id
  /// is dropped (self-heal) and precedence falls through. When nothing valid
  /// resolves the result is [CreationAreaContext.personal] (`UXR-CTX-007`).
  CreationAreaContext resolve({
    required LifeAreaValidity isValidNonArchived,
    LifeAreaId? parentAreaId,
    LifeAreaId? draftAreaId,
  });
}

/// A session-local record of the last explicitly-selected creation area
/// (`UXR-CTX-003`, `UXR-CTX-004`).
///
/// One instance is shared for the app session (see
/// [creationAreaContextSession]); it is injectable so tests and the shell can
/// supply an isolated store.
final class CreationAreaContextStore
    implements CreationAreaSelectionSink, CreationAreaResolver {
  /// The session `creationAreaId`: the last valid, non-archived area explicitly
  /// selected in a creation surface this session, or `null` when none has been
  /// selected. Only ever holds a value that passed validation at record time.
  LifeAreaId? _sessionCreationAreaId;

  /// The session `creationAreaId`, exposed for diagnostics and tests. `null`
  /// until an explicit selection is recorded.
  LifeAreaId? get sessionCreationAreaId => _sessionCreationAreaId;

  @override
  void recordExplicitSelection(
    LifeAreaId areaId, {
    required LifeAreaValidity isValidNonArchived,
  }) {
    // UXR-CTX-004: store only a valid, non-archived opaque area id. An invalid
    // selection is ignored rather than overwriting a good prior value.
    if (isValidNonArchived(areaId)) {
      _sessionCreationAreaId = areaId;
    }
  }

  @override
  CreationAreaContext resolve({
    required LifeAreaValidity isValidNonArchived,
    LifeAreaId? parentAreaId,
    LifeAreaId? draftAreaId,
  }) {
    // Self-heal: if the stored session id is no longer valid (deleted or
    // archived mid-session), drop it so it can never be inherited and so a
    // later resolve is not re-checking a dead id (`UXR-CTX-004`).
    final LifeAreaId? session = _sessionCreationAreaId;
    if (session != null && !isValidNonArchived(session)) {
      _sessionCreationAreaId = null;
    }

    return CreationAreaContext.resolve(
      isValidNonArchived: isValidNonArchived,
      parentAreaId: parentAreaId,
      draftAreaId: draftAreaId,
      sessionExplicitAreaId: _sessionCreationAreaId,
    );
  }

  @override
  void clear() {
    _sessionCreationAreaId = null;
  }
}

/// The app-session-scoped store shared by the creation surfaces (`UXR-CTX-003`).
///
/// Session creation context lives for the process lifetime only; this single
/// instance holds the session `creationAreaId` until the session ends. Tests
/// construct their own [CreationAreaContextStore] instead of depending on this
/// shared value.
final CreationAreaContextStore creationAreaContextSession =
    CreationAreaContextStore();
