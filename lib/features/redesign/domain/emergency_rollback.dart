import 'package:forge/core/domain/id.dart';
import 'package:forge/features/redesign/domain/creation_area_context.dart';
import 'package:forge/features/redesign/domain/flag_provenance.dart';
import 'package:forge/features/redesign/domain/redesign_flag_state.dart';
import 'package:forge/features/redesign/domain/redesign_route.dart';

// The creation-area vocabulary is defined canonically in
// `creation_area_context.dart` (task 5.1). This library re-exports it so the
// rollback-scoped API keeps its historical surface: `CreationAreaSource` and
// the `CreationAreaResolution` alias below.
export 'package:forge/features/redesign/domain/creation_area_context.dart'
    show CreationAreaContext, CreationAreaSource;

/// The deterministic creation-area a rollback resolves to (`UXR-ROL-005`).
///
/// Superseded by the canonical [CreationAreaContext]; retained as a type alias
/// so existing rollback callers and tests keep compiling. It is the same value
/// type: an opaque non-archived Life Area id (or `null` for the Personal
/// fallback) plus the [CreationAreaSource] it resolved from.
typedef CreationAreaResolution = CreationAreaContext;

/// When an emergency rollback takes effect relative to the app session
/// (`UXR-ROL-005`).
///
/// Emergency rollback disables the route flags "before shell selection at the
/// next safe frame/startup". The two timings differ only in what *session*
/// presentation state survives — the durable flag-state transform is identical
/// for both:
///
///   * [sameSessionSafeFrame] — the rollback is applied mid-session at the next
///     safe frame (no rebuild is torn through a dirty commit). The session
///     `CreationAreaContext` survives, because the session has not ended.
///   * [nextStartup] — the rollback is applied at the next process start. The
///     session-local creation context did not survive the restart (it clears
///     at session end), so the creation area is resolved deterministically
///     from durable parent/draft context or the Personal fallback.
enum RollbackTiming { sameSessionSafeFrame, nextStartup }

/// The presentation-only outcome of an emergency rollback (`UXR-ROL-005`).
///
/// It records the durable [nextState] to persist plus the deterministic
/// resolution of the session-scoped presentation state the rollback touches. By
/// construction it can only ever *weaken* the redesign toward old; it never
/// downgrades a schema or migrates content.
final class EmergencyRollbackOutcome {
  const EmergencyRollbackOutcome({
    required this.nextState,
    required this.timing,
    required this.creationArea,
    required this.userPinPreserved,
  });

  /// The flag state to persist. Route flags are disabled; a pre-existing user
  /// pin is preserved unchanged.
  final RedesignFlagState nextState;

  /// When the rollback takes effect.
  final RollbackTiming timing;

  /// The deterministically resolved creation area after rollback.
  final CreationAreaResolution creationArea;

  /// Whether the input already carried a user pin that the rollback preserved
  /// (rather than replacing with an emergency-rollback state).
  final bool userPinPreserved;

  /// Whether the session `CreationAreaContext` survived. True only for a
  /// same-session safe-frame rollback (`UXR-ROL-005`).
  bool get creationAreaContextSurvived =>
      timing == RollbackTiming.sameSessionSafeFrame;

  /// Emergency rollback is presentation-only: unsupported multi-pane state
  /// always collapses to a single-pane layout. Always true.
  bool get panesCollapsed => true;

  /// Emergency rollback never downgrades the preference/content schema. Always
  /// false (`UXR-ROL-005`).
  bool get schemaDowngraded => false;

  /// Emergency rollback never migrates content. Always false (`UXR-ROL-005`).
  bool get contentMigrated => false;
}

/// The device-local emergency-rollback mechanism for the behavior-preserving
/// rollout layer (`UXR-ROL-001`, `UXR-ROL-005`).
///
/// Emergency rollback is the escape hatch that disables the redesigned route
/// flags "before shell selection at the next safe frame/startup". It is a pure,
/// deterministic transform with no network, sync, telemetry, or remote-config
/// participation. It changes *presentation only*:
///
///   * opaque routes, committed records, encrypted drafts, valid
///     filters/selection, and scroll restoration all survive untouched (this
///     mechanism never reads or writes any of them);
///   * a pre-existing **Use previous interface** pin is *never* cleared;
///   * the session `CreationAreaContext` survives only a same-session
///     safe-frame rollback, and a restart resolves the creation area
///     deterministically from parent/draft context or Personal;
///   * unsupported multi-pane state collapses; and
///   * no schema downgrade or content migration occurs — [rollBackState]
///     preserves [RedesignFlagState.appliedVersion] rather than decrementing
///     it.
///
/// ### Interaction with the resolver
/// A rolled-back state carries [FlagProvenance.emergencyRolledBack], whose
/// channel the resolver renders old-only *without* following the manifest
/// default. This is what guarantees the flags are disabled before the shell is
/// chosen: the resolver reads the rolled-back state first and selects the old
/// shell. Because it is not a pin, it can be re-promoted locally later without
/// explicit user opt-in.
abstract final class EmergencyRollback {
  /// Produces the flag state to persist for an emergency rollback.
  ///
  /// If [current] is a user pin ([RedesignFlagState.isUserPinnedOldOnly]) it is
  /// returned unchanged — the rollback already resolves old-only and MUST NEVER
  /// clear the pin (`UXR-ROL-005`). Otherwise the route flags are disabled: the
  /// enabled-route set is emptied and provenance becomes
  /// [FlagProvenance.emergencyRolledBack]. [RedesignFlagState.appliedVersion]
  /// is preserved so no schema downgrade occurs.
  static RedesignFlagState rollBackState(RedesignFlagState current) {
    if (current.isUserPinnedOldOnly) {
      return current;
    }
    return RedesignFlagState(
      appliedVersion: current.appliedVersion,
      enabledRoutes: const <RedesignRoute>{},
      provenance: FlagProvenance.emergencyRolledBack,
    );
  }

  /// Deterministically resolves the creation area for a rollback of the given
  /// [timing] (`UXR-ROL-005`).
  ///
  /// Precedence follows the design's creation contract — parent → draft →
  /// session-explicit → Personal — with one rollback-specific rule: the
  /// session-explicit source is only considered for a
  /// [RollbackTiming.sameSessionSafeFrame] rollback. On a
  /// [RollbackTiming.nextStartup] rollback the session context did not survive
  /// the restart, so it is ignored and resolution deterministically uses
  /// durable parent/draft context or the Personal fallback.
  ///
  /// The result is total: any combination of null inputs yields a defined
  /// resolution, defaulting to [CreationAreaResolution.personal].
  static CreationAreaResolution resolveCreationArea({
    required RollbackTiming timing,
    LifeAreaId? parentAreaId,
    LifeAreaId? draftAreaId,
    LifeAreaId? sessionExplicitAreaId,
  }) {
    if (parentAreaId != null) {
      return CreationAreaResolution(
        areaId: parentAreaId,
        source: CreationAreaSource.parent,
      );
    }
    if (draftAreaId != null) {
      return CreationAreaResolution(
        areaId: draftAreaId,
        source: CreationAreaSource.draft,
      );
    }
    if (timing == RollbackTiming.sameSessionSafeFrame &&
        sessionExplicitAreaId != null) {
      return CreationAreaResolution(
        areaId: sessionExplicitAreaId,
        source: CreationAreaSource.sessionExplicit,
      );
    }
    return CreationAreaResolution.personal;
  }

  /// Computes the complete presentation-only outcome of an emergency rollback:
  /// the flag state to persist plus the deterministic session-state resolution.
  static EmergencyRollbackOutcome apply({
    required RedesignFlagState current,
    required RollbackTiming timing,
    LifeAreaId? parentAreaId,
    LifeAreaId? draftAreaId,
    LifeAreaId? sessionExplicitAreaId,
  }) {
    final RedesignFlagState next = rollBackState(current);
    return EmergencyRollbackOutcome(
      nextState: next,
      timing: timing,
      creationArea: resolveCreationArea(
        timing: timing,
        parentAreaId: parentAreaId,
        draftAreaId: draftAreaId,
        sessionExplicitAreaId: sessionExplicitAreaId,
      ),
      userPinPreserved: current.isUserPinnedOldOnly,
    );
  }
}
