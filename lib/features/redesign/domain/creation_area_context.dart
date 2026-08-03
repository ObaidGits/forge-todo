/// The canonical typed **creation-area context** contract (`UXR-CTX-001`,
/// `UXR-CTX-003`, `UXR-CTX-004`, `UXR-CTX-007`; design.md "Life Area context
/// contract").
///
/// Life Area is *classification/filter context*, never a navigation hierarchy
/// (`UXR-CTX-001`). When a new classifiable record is created, the Life Area it
/// inherits is resolved into a typed [CreationAreaContext] — an opaque area id
/// plus the [CreationAreaSource] it resolved from. The four sources form the
/// fixed precedence the design mandates:
///
///   parent → draft → session `creationAreaId` → Personal fallback
///
/// This file is the single source of truth for that vocabulary. The
/// rollback-scoped view in `emergency_rollback.dart` reuses these types (its
/// `CreationAreaResolution` is a type alias of [CreationAreaContext]); the
/// session-local store in `creation_area_context_store.dart` and the
/// capture-surface providers build on the pure [CreationAreaContext.resolve]
/// precedence defined here.
///
/// It is a **presentation/classification** value only: it holds an opaque Life
/// Area id and never any record content, and it touches no tables, network,
/// secure storage, or plugins.
library;

import 'package:forge/core/domain/id.dart';

/// The precedence source a creation area resolved from, mirroring the design's
/// `CreationAreaContext(areaId, source)` contract
/// (`source ∈ {parent, draft, sessionExplicit, personalFallback}`,
/// `UXR-CTX-001`).
enum CreationAreaSource {
  /// Inherited from the parent-owned context area (highest precedence).
  parent,

  /// The area explicitly selected in the in-flight capture draft.
  draft,

  /// The last area explicitly selected in any creation surface this session
  /// (the session `creationAreaId`).
  sessionExplicit,

  /// The Personal fallback used when no stronger source resolves
  /// (lowest precedence).
  personalFallback,
}

/// Whether [areaId] currently refers to a Life Area that a new record MAY
/// inherit: it exists and is **not archived** (`UXR-CTX-004`, `UXR-CTX-006`).
///
/// Resolution consults this predicate for every candidate so an invalid,
/// deleted, or archived area is never inherited by a new record; such a
/// candidate is skipped and precedence falls through toward Personal.
typedef LifeAreaValidity = bool Function(LifeAreaId areaId);

/// The typed, session-local resolution of the Life Area a newly created record
/// inherits (`UXR-CTX-001`).
///
/// [areaId] is the resolved non-archived opaque Life Area id, or `null` when
/// resolution fell back to Personal ([source] == [CreationAreaSource.personalFallback]).
final class CreationAreaContext {
  const CreationAreaContext({required this.areaId, required this.source});

  /// The Personal fallback resolution (no explicit area).
  static const CreationAreaContext personal = CreationAreaContext(
    areaId: null,
    source: CreationAreaSource.personalFallback,
  );

  /// The resolved opaque Life Area id, or `null` for the Personal fallback.
  final LifeAreaId? areaId;

  /// The precedence source [areaId] resolved from.
  final CreationAreaSource source;

  /// Whether resolution fell back to Personal.
  bool get isPersonalFallback => source == CreationAreaSource.personalFallback;

  /// Whether a concrete, non-Personal area resolved.
  ///
  /// The capture surface shows the editable resolved-area chip exactly when
  /// this is true (`UXR-CTX-005`): a Personal fallback carries no chip.
  bool get hasResolvedArea => areaId != null && !isPersonalFallback;

  /// Resolves the creation area by the fixed precedence — parent → draft →
  /// session-explicit → Personal — returning the **first valid** candidate
  /// (`UXR-CTX-003`).
  ///
  /// A candidate is "valid" only when it is non-null *and* [isValidNonArchived]
  /// accepts it, so an invalid / deleted / archived area is skipped rather than
  /// inherited (`UXR-CTX-004`, `UXR-CTX-006`: "new records SHALL NOT inherit an
  /// archived area"). When no candidate is valid the result is
  /// [CreationAreaContext.personal] (`UXR-CTX-007`).
  ///
  /// The function is total and pure: any combination of null inputs yields a
  /// defined resolution.
  static CreationAreaContext resolve({
    required LifeAreaValidity isValidNonArchived,
    LifeAreaId? parentAreaId,
    LifeAreaId? draftAreaId,
    LifeAreaId? sessionExplicitAreaId,
  }) {
    if (parentAreaId != null && isValidNonArchived(parentAreaId)) {
      return CreationAreaContext(
        areaId: parentAreaId,
        source: CreationAreaSource.parent,
      );
    }
    if (draftAreaId != null && isValidNonArchived(draftAreaId)) {
      return CreationAreaContext(
        areaId: draftAreaId,
        source: CreationAreaSource.draft,
      );
    }
    if (sessionExplicitAreaId != null &&
        isValidNonArchived(sessionExplicitAreaId)) {
      return CreationAreaContext(
        areaId: sessionExplicitAreaId,
        source: CreationAreaSource.sessionExplicit,
      );
    }
    return CreationAreaContext.personal;
  }

  @override
  bool operator ==(Object other) =>
      other is CreationAreaContext &&
      other.source == source &&
      other.areaId == areaId;

  @override
  int get hashCode => Object.hash(source, areaId);

  @override
  String toString() =>
      'CreationAreaContext(source: ${source.name}, area: ${areaId?.value})';
}
