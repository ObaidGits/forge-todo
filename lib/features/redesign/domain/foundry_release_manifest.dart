import 'package:forge/features/redesign/domain/redesign_route.dart';
import 'package:forge/features/redesign/domain/release_channel.dart';

/// The checked-in, device-local description of a redesign release
/// (`UXR-ROL-002`).
///
/// The manifest is a build-time *artifact*, not runtime state: it ships inside
/// the app with no remote config, telemetry, server cohort, account, or
/// network participation. It declares four things:
///
///   * [manifestVersion] — a monotonically increasing version for this
///     checked-in artifact, used to detect that a persisted flag state was
///     applied against an older manifest.
///   * [preferenceSchemaVersion] — the schema version stamped on the durable
///     [RedesignFlagState] preference row, so the typed settings store can
///     read forward-compatibly (the atomic/versioned guarantees proven for the
///     preference service in `UXR-ROL-006`).
///   * [eligibleRoutes] — the allowlist of route shapes the redesign is
///     permitted to enable. A route that is not eligible can never be turned
///     on, regardless of any stored flag state (enforced by the resolver in
///     task 1.4).
///   * [releaseDefault] — the [ReleaseChannel] this release defaults to when no
///     stronger device-local choice (promotion or a user pin) applies.
///
/// This is a pure value: it computes nothing and reaches nothing. The
/// deterministic resolution that *uses* the manifest lives in task 1.4.
final class FoundryReleaseManifest {
  FoundryReleaseManifest({
    required this.manifestVersion,
    required this.preferenceSchemaVersion,
    required Set<RedesignRoute> eligibleRoutes,
    required this.releaseDefault,
  }) : eligibleRoutes = Set<RedesignRoute>.unmodifiable(eligibleRoutes) {
    if (manifestVersion < 1) {
      throw ArgumentError.value(
        manifestVersion,
        'manifestVersion',
        'Must be >= 1.',
      );
    }
    if (preferenceSchemaVersion < 1) {
      throw ArgumentError.value(
        preferenceSchemaVersion,
        'preferenceSchemaVersion',
        'Must be >= 1.',
      );
    }
  }

  final int manifestVersion;
  final int preferenceSchemaVersion;
  final Set<RedesignRoute> eligibleRoutes;
  final ReleaseChannel releaseDefault;

  /// Whether [route] is on the redesign allowlist for this release.
  bool isEligible(RedesignRoute route) => eligibleRoutes.contains(route);

  /// The canonical checked-in manifest for the current build.
  ///
  /// It declares [ReleaseChannel.releaseDefault] with an empty eligibility
  /// allowlist, which — *if this manifest were consulted at runtime* — would
  /// resolve every route to the existing (old) shell.
  ///
  /// ## IMPORTANT: this manifest has no runtime effect in the current build
  ///
  /// This rollout layer is **not wired into the running application**.
  /// [RedesignRolloutService]/[RedesignFlagResolver] are referenced only from
  /// within `lib/features/redesign/` and from tests; `lib/app/bootstrap.dart`,
  /// `lib/main.dart`, and `lib/app/routing/app_router.dart` never consult them.
  /// Meanwhile the Tranche A/B/C migrations rewrote the production screens **in
  /// place**, `main.dart` applies the Foundry token theme app-wide, and
  /// `app_router.dart` wraps every route in the new `ForgeScaffold`.
  ///
  /// So the redesign is **live and unconditional for every user**, and this
  /// empty allowlist does NOT keep the build behavior-preserving. Do not rely on
  /// it as a kill switch: the user-facing rollback paths
  /// (`usePreviousInterface`, `emergencyRollback`) are unit-tested against the
  /// service directly but cannot change what any route renders.
  ///
  /// See `docs/evidence/tranche-c/RELEASE-PROMOTION-READINESS.md` for the
  /// runtime-wiring audit and the accepted-risk record. Making this manifest
  /// authoritative requires wiring the resolver into the composition root and
  /// router first.
  static FoundryReleaseManifest get checkedIn => FoundryReleaseManifest(
    manifestVersion: 1,
    preferenceSchemaVersion: 1,
    eligibleRoutes: const <RedesignRoute>{},
    releaseDefault: ReleaseChannel.releaseDefault,
  );

  /// The opaque route shapes covered by **Tranche A** of the redesign
  /// (Foundry tokens/adaptive shell + the highest-frequency surfaces): Today,
  /// the Tasks list routes and saved filters, the Task detail/form, Search, and
  /// the Notes list/editor foundation, plus the retained first-run/onboarding
  /// flow the tranche re-hosts.
  ///
  /// These are *route shapes only* — the same opaque route/ID space the
  /// existing router already uses (`UXR-ROL-001`). The adaptive shell, Quick
  /// Capture, and the command palette are not standalone route flags: they are
  /// presentation surfaces hosted by the new shell, which activates whenever any
  /// of these routes resolves new (the coexistence rule in
  /// [RedesignFlagResolver]).
  ///
  /// This list is the eligibility allowlist a Tranche A promotion would use. It
  /// is defined here so the promotion path is a single checked-in source of
  /// truth, but declaring these routes does **not** by itself enable anything:
  /// [checkedIn] still ships an empty allowlist and the release default, so the
  /// production build stays behavior-preserving until a human-verified
  /// promotion adopts [trancheAPromotionCandidate].
  static Set<RedesignRoute> get trancheARoutes => <RedesignRoute>{
    RedesignRoute('/today'),
    RedesignRoute('/tasks'),
    RedesignRoute('/tasks/today'),
    RedesignRoute('/tasks/upcoming'),
    RedesignRoute('/tasks/completed'),
    RedesignRoute('/tasks/filter/:filterId'),
    RedesignRoute('/tasks/:taskId'),
    RedesignRoute('/notes'),
    RedesignRoute('/notes/:noteId'),
    RedesignRoute('/search'),
    RedesignRoute('/onboarding'),
  };

  /// The **Tranche A promotion candidate** manifest (task 8.3).
  ///
  /// This is the manifest the release would adopt to promote Tranche A: it puts
  /// the [trancheARoutes] on the eligibility allowlist and sets the release
  /// default to [ReleaseChannel.promoted], so a device following the release
  /// default would render the redesigned Tranche A routes.
  ///
  /// It is deliberately **not** [checkedIn]. Per `design.md` -> "Rollout and
  /// rollback design", promotion requires all promotion gates to pass first —
  /// dependency leaves complete, trace/evidence green, no P0/P1, **both premium
  /// reviewers scoring 2 in every category**, applicable usability/AT/
  /// localization/performance/security/originality gates, packaged evidence,
  /// full repository gates, and verified realistic-data route rollback. Those
  /// gates are human-verified (tasks 7.5, 8.1, 8.2, and the premium rubric in
  /// 8.3). Until they are all signed off, the production build resolves against
  /// [checkedIn] and this candidate exists only to make the promotion path
  /// wired, reviewable, and testable without flipping the production default.
  ///
  /// Adopting the promotion after sign-off is a one-line, separately approved
  /// change: return this candidate (or fold its [eligibleRoutes]/[releaseDefault]
  /// into [checkedIn]) as the checked-in manifest. Promotion is always local
  /// manifest/config state — never a remote cohort.
  static FoundryReleaseManifest get trancheAPromotionCandidate =>
      FoundryReleaseManifest(
        manifestVersion: 1,
        preferenceSchemaVersion: 1,
        eligibleRoutes: trancheARoutes,
        releaseDefault: ReleaseChannel.promoted,
      );

  /// The opaque route shapes covered by **Tranche B** of the redesign
  /// (connected progress): the Goal/Roadmap routes, the Learning routes
  /// (list -> resource -> item), the Habit routes, the Planner routes, and the
  /// Focus routes.
  ///
  /// As with Tranche A these are *route shapes only* — the same opaque
  /// route/ID space the existing router already uses (`UXR-ROL-001`). The
  /// migrated backlink, reminder-management, and local-attachment controls are
  /// **not** standalone route flags: they are presentation surfaces hosted
  /// inside the Notes editor and Task detail routes (already covered by
  /// [trancheARoutes]) and by the relationship inspectors on the Goal/Learning
  /// routes below. They render new whenever their owning route resolves new
  /// (the coexistence rule in [RedesignFlagResolver]).
  ///
  /// Declaring these routes does **not** by itself enable anything: [checkedIn]
  /// still ships an empty allowlist and the release default, so the production
  /// build stays behavior-preserving until a human-verified promotion adopts
  /// [trancheBPromotionCandidate].
  static Set<RedesignRoute> get trancheBRoutes => <RedesignRoute>{
    RedesignRoute('/goals'),
    RedesignRoute('/goals/:goalId'),
    RedesignRoute('/goals/:goalId/roadmap'),
    RedesignRoute('/learn'),
    RedesignRoute('/learn/:resourceId'),
    RedesignRoute('/learn/:resourceId/item/:itemId'),
    RedesignRoute('/habits'),
    RedesignRoute('/habits/:habitId'),
    RedesignRoute('/planner'),
    RedesignRoute('/planner/:planningPeriodId'),
    RedesignRoute('/focus'),
    RedesignRoute('/focus/:sessionId'),
  };

  /// The **Tranche B promotion candidate** manifest (task 9.7).
  ///
  /// Tranche B builds on a promoted Tranche A (its leaves depend on 8.3), so a
  /// device following this candidate's release default would render the
  /// redesigned Tranche A **and** Tranche B routes: its eligibility allowlist
  /// is the union of [trancheARoutes] and [trancheBRoutes], and the release
  /// default is [ReleaseChannel.promoted]. Promoting Tranche B never rolls back
  /// Tranche A.
  ///
  /// It is deliberately **not** [checkedIn]. Per `design.md` -> "Rollout and
  /// rollback design", promotion requires all promotion gates to pass first —
  /// dependency leaves complete, trace/evidence green, no P0/P1, **both premium
  /// reviewers scoring 2 in every category**, applicable usability/AT/
  /// localization/performance/security/originality gates, packaged evidence,
  /// full repository gates, and verified realistic-data route rollback. Those
  /// gates are human-verified (the Tranche B manual evidence, ratification,
  /// originality, and premium rubric artifacts). Until they are all signed off,
  /// the production build resolves against [checkedIn] and this candidate
  /// exists only to make the promotion path wired, reviewable, and testable
  /// without flipping the production default.
  ///
  /// Adopting the promotion after sign-off is a one-line, separately approved
  /// change: return this candidate (or fold its [eligibleRoutes]/
  /// [releaseDefault] into [checkedIn]) as the checked-in manifest. Promotion is
  /// always local manifest/config state — never a remote cohort.
  static FoundryReleaseManifest get trancheBPromotionCandidate =>
      FoundryReleaseManifest(
        manifestVersion: 1,
        preferenceSchemaVersion: 1,
        eligibleRoutes: <RedesignRoute>{...trancheARoutes, ...trancheBRoutes},
        releaseDefault: ReleaseChannel.promoted,
      );

  /// The opaque route shapes covered by **Tranche C** of the redesign
  /// (trust and reflection): the Dashboard and Insights routes, the Fitness
  /// routes (list + logged-session detail), the Settings hub and its
  /// section/App-Lock routes, the Account & Sync route, and the Recovery
  /// Center route (which hosts the backup / import / export destructive flows).
  ///
  /// As with the earlier tranches these are *route shapes only* — the same
  /// opaque route/ID space the existing router already uses (`UXR-ROL-001`).
  /// The backup / import / export surfaces are **not** standalone route flags:
  /// they are presentation surfaces hosted inside the Recovery Center
  /// (`/recovery`) and the Settings data category (`/settings/:section`), so
  /// they render new whenever their owning route resolves new (the coexistence
  /// rule in [RedesignFlagResolver]). Likewise App Lock is reached through
  /// `/settings/:section` (the `app-lock` section) rather than a separate flag.
  ///
  /// The single-instance OAuth callback the Account & Sync surface relies on is
  /// a route-shape concern already governed by the router/URI policy; enabling
  /// `/account-sync` here only changes its *presentation*, never the callback
  /// contract (proven by the route-and-callback-safety property test and the
  /// rollback proof).
  ///
  /// Declaring these routes does **not** by itself enable anything: [checkedIn]
  /// still ships an empty allowlist and the release default, so the production
  /// build stays behavior-preserving until a human-verified promotion adopts
  /// [trancheCPromotionCandidate] / [fullReleasePromotionCandidate].
  static Set<RedesignRoute> get trancheCRoutes => <RedesignRoute>{
    RedesignRoute('/dashboard'),
    RedesignRoute('/insights'),
    RedesignRoute('/fitness'),
    RedesignRoute('/fitness/:workoutId'),
    RedesignRoute('/settings'),
    RedesignRoute('/settings/:section'),
    RedesignRoute('/account-sync'),
    RedesignRoute('/recovery'),
  };

  /// The **Tranche C promotion candidate** manifest (task 10.7).
  ///
  /// Tranche C is the final tranche and builds on a promoted Tranche A + B (its
  /// leaves depend on 9.7), so a device following this candidate's release
  /// default would render the redesigned Tranche A, B, **and** C routes: its
  /// eligibility allowlist is the union of [trancheARoutes], [trancheBRoutes],
  /// and [trancheCRoutes], and the release default is
  /// [ReleaseChannel.promoted]. Promoting Tranche C never rolls back Tranche A
  /// or B.
  ///
  /// Because Tranche C is the last tranche, its allowlist is the complete set
  /// of redesigned routes; [fullReleasePromotionCandidate] is an alias for this
  /// same manifest that names the full-release intent explicitly.
  ///
  /// It is deliberately **not** [checkedIn]. Per `design.md` -> "Rollout and
  /// rollback design", promotion requires all promotion gates to pass first —
  /// dependency leaves complete, trace/evidence green, no P0/P1, **both premium
  /// reviewers scoring 2 in every category**, applicable usability/AT/
  /// localization/performance/security/originality gates, packaged evidence
  /// (including the packaged Linux OAuth callback), full repository gates, and
  /// verified realistic-data route rollback. Those gates are human-verified
  /// (the Tranche C manual evidence, ratification, originality, and premium
  /// rubric artifacts). Until they are all signed off, the production build
  /// resolves against [checkedIn] and this candidate exists only to make the
  /// full-release promotion path wired, reviewable, and testable without
  /// flipping the production default.
  ///
  /// Adopting the promotion after sign-off is a one-line, separately approved
  /// change: return this candidate (or fold its [eligibleRoutes]/
  /// [releaseDefault] into [checkedIn]) as the checked-in manifest. Promotion is
  /// always local manifest/config state — never a remote cohort. The final flip
  /// of the checked-in default is deferred to that separate governance step; it
  /// is not performed by task 10.7.
  static FoundryReleaseManifest get trancheCPromotionCandidate =>
      FoundryReleaseManifest(
        manifestVersion: 1,
        preferenceSchemaVersion: 1,
        eligibleRoutes: <RedesignRoute>{
          ...trancheARoutes,
          ...trancheBRoutes,
          ...trancheCRoutes,
        },
        releaseDefault: ReleaseChannel.promoted,
      );

  /// The **full-release promotion candidate** manifest (task 10.7).
  ///
  /// This is the manifest the release would adopt to complete the redesign
  /// rollout to *all* end users: it is the union of every tranche's routes
  /// ([trancheARoutes] + [trancheBRoutes] + [trancheCRoutes]) with the release
  /// default set to [ReleaseChannel.promoted]. Since Tranche C is the final
  /// tranche it is value-equal to [trancheCPromotionCandidate]; it is provided
  /// as a separately named entry point so the full-release promotion is an
  /// explicit, self-documenting artifact.
  ///
  /// It is deliberately **not** [checkedIn]. Flipping the production release
  /// default to this candidate is the real end-user promotion decision, which
  /// remains **deferred and human-gated** — it requires every Tranche A/B/C
  /// human gate (manual AT evidence including the packaged OAuth callback,
  /// ratification studies, originality review, and the premium quality rubric
  /// with both reviewers scoring 2 in every category) to be signed off first.
  /// Task 10.7 wires and verifies this mechanism but does not adopt it.
  static FoundryReleaseManifest get fullReleasePromotionCandidate =>
      trancheCPromotionCandidate;

  @override
  bool operator ==(Object other) =>
      other is FoundryReleaseManifest &&
      other.manifestVersion == manifestVersion &&
      other.preferenceSchemaVersion == preferenceSchemaVersion &&
      other.releaseDefault == releaseDefault &&
      _setEquals(other.eligibleRoutes, eligibleRoutes);

  @override
  int get hashCode => Object.hash(
    manifestVersion,
    preferenceSchemaVersion,
    releaseDefault,
    Object.hashAllUnordered(eligibleRoutes),
  );

  @override
  String toString() =>
      'FoundryReleaseManifest(v$manifestVersion, '
      'prefSchema=$preferenceSchemaVersion, '
      'default=${releaseDefault.wire}, '
      'eligible=${eligibleRoutes.map((RedesignRoute r) => r.value).toList()})';

  static bool _setEquals(Set<RedesignRoute> a, Set<RedesignRoute> b) =>
      a.length == b.length && a.containsAll(b);
}
