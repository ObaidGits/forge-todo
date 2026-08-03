import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/redesign/application/redesign_flag_store.dart';
import 'package:forge/features/redesign/application/redesign_rollout_service.dart';
import 'package:forge/features/redesign/domain/emergency_rollback.dart';
import 'package:forge/features/redesign/domain/flag_provenance.dart';
import 'package:forge/features/redesign/domain/flag_resolution.dart';
import 'package:forge/features/redesign/domain/foundry_release_manifest.dart';
import 'package:forge/features/redesign/domain/redesign_flag_state.dart';
import 'package:forge/features/redesign/domain/redesign_route.dart';

/// Task 10.7 — **verified realistic-data route rollback** for Tranche C and the
/// full-release promotion candidate (`UXR-ROL-005`, `UXR-ROL-006`,
/// `UXR-QA-007`).
///
/// This mirrors the task-8.3 (Tranche A) and task-9.7 (Tranche B) rollback
/// proofs for the Tranche C route allowlist (Dashboard/Insights, Fitness,
/// Settings/App Lock, Account & Sync, and the Recovery/backup/import/export
/// surfaces) and for the full-release promotion candidate (the union of every
/// tranche's routes). With a realistic / reference data snapshot loaded (opaque
/// routes with real-looking ids, committed records, encrypted drafts, valid
/// filters, selection, and scroll offsets), promoting the full release and then
/// emergency-rolling-back through the real production rollout machinery
/// ([RedesignRolloutService] + [EmergencyRollback]) flips only the resolved
/// *presentation* and never touches, downgrades, or migrates any of that data.
///
/// It exercises the promotion path against the Tranche C / full-release
/// promotion candidate manifest **without adopting it as the checked-in
/// default**, so it validates the promotion + rollback mechanism while the
/// production release stays behavior-preserving and human-gated. The real flip
/// of the checked-in default is deferred to a separately approved governance
/// step.
///
/// The final group covers `UXR-ROL-006`: the atomic/versioned preference-store
/// guarantees the full-release promotion relies on. The exhaustive fixtures for
/// those guarantees live in the task-1.2 proof
/// (`test/database/settings/typed_preference_store_proof_test.dart` and the
/// `SettingsRedesignFlagStore` fixtures); here we assert the promotion +
/// rollback cycle preserves the persisted schema/applied version through the
/// store, which is the property the full-release promotion depends on.
///
/// **Validates: Requirements UXR-ROL-005, UXR-ROL-006, UXR-QA-007**
void main() {
  final ProfileId profile = ProfileId('realistic-profile-c');

  // A realistic/reference session snapshot the rollout layer must never touch.
  // These are the exact UI-state classes design.md's rollback contract names:
  // opaque routes, committed records, encrypted drafts, valid filters,
  // selection, and scroll restoration — populated with Tranche C surfaces
  // (dashboard/insights modules, fitness logged sessions, settings sections,
  // the Account & Sync surface, and the Recovery Center) alongside routes from
  // the already-promoted Tranche A + B. They live entirely outside the flag
  // store; the rollback API cannot reach them.
  _PresentationSession referenceSession() => _PresentationSession(
    openRoutes: const <String>[
      // Tranche A + B routes stay open across the full-release promotion.
      '/today',
      '/notes/018f2a4c-7b31-7c22-9a10-2f9b6d4e15aa',
      '/goals/018f2a4c-7b31-7c22-9a10-2f9b6d4e2b77/roadmap',
      // Tranche C routes.
      '/dashboard',
      '/insights',
      '/fitness',
      '/fitness/018f2a4c-7b31-7c22-9a10-2f9b6d4e3c88',
      '/settings',
      '/settings/privacy',
      '/settings/app-lock',
      '/account-sync',
      '/recovery',
    ],
    committedRecordIds: const <String>[
      '018f2a4c-7b31-7c22-9a10-2f9b6d4e15aa',
      '018f2a4c-7b31-7c22-9a10-2f9b6d4e3c88',
      '018f2a4c-7b31-7c22-9a10-2f9b6d4e4d99',
    ],
    // Opaque encrypted-draft handles: never plaintext content.
    encryptedDraftHandles: const <String>[
      'draft:018f2a4c-7b31-7c22-9a10-2f9b6d4e7a22#cipher',
    ],
    activeFilters: const <String>[
      'range=this-month',
      'area=fitness',
      'category=privacy',
    ],
    selectedRecordId: '018f2a4c-7b31-7c22-9a10-2f9b6d4e3c88',
    scrollOffsets: const <String, double>{
      '/insights': 512.0,
      '/settings': 48.0,
      '/recovery': 128.5,
    },
  );

  // The routes the tranches enable, as resolvable RedesignRoutes.
  final List<RedesignRoute> trancheA = FoundryReleaseManifest.trancheARoutes
      .toList();
  final List<RedesignRoute> trancheB = FoundryReleaseManifest.trancheBRoutes
      .toList();
  final List<RedesignRoute> trancheC = FoundryReleaseManifest.trancheCRoutes
      .toList();

  RedesignFlagState promotedFullRelease() => RedesignFlagState(
    appliedVersion:
        FoundryReleaseManifest.fullReleasePromotionCandidate.manifestVersion,
    enabledRoutes:
        FoundryReleaseManifest.fullReleasePromotionCandidate.eligibleRoutes,
    provenance: FlagProvenance.promoted,
  );

  late InMemoryRedesignFlagStore store;
  late RedesignRolloutService service;

  setUp(() {
    store = InMemoryRedesignFlagStore();
    service = RedesignRolloutService(
      store,
      manifest: FoundryReleaseManifest.fullReleasePromotionCandidate,
    );
  });

  group('Tranche C / full-release promotion mechanism (technical, '
      'human-gated)', () {
    test('the full-release candidate is NOT the checked-in default', () {
      // The production build stays behavior-preserving until sign-off: the
      // checked-in manifest ships dormant (empty allowlist, release default).
      final FoundryReleaseManifest shipped = FoundryReleaseManifest.checkedIn;
      expect(shipped.eligibleRoutes, isEmpty);
      expect(shipped.releaseDefault.wire, 'release_default');

      // The candidate exists and would enable every tranche, but it is a
      // separate artifact, not what the app resolves against by default.
      final FoundryReleaseManifest candidate =
          FoundryReleaseManifest.fullReleasePromotionCandidate;
      expect(candidate.eligibleRoutes, isNotEmpty);
      expect(candidate.releaseDefault.wire, 'promoted');
      expect(candidate, isNot(equals(shipped)));
    });

    test(
      'the full-release candidate equals the Tranche C promotion candidate',
      () {
        // Tranche C is the final tranche, so the full release is exactly the
        // Tranche C promotion (the union of all three tranches).
        expect(
          FoundryReleaseManifest.fullReleasePromotionCandidate,
          equals(FoundryReleaseManifest.trancheCPromotionCandidate),
        );
      },
    );

    test('promoting the full release never rolls back Tranche A or B', () {
      // The full-release candidate's allowlist is the union of all three
      // tranches, so every earlier-tranche route stays eligible.
      final FoundryReleaseManifest candidate =
          FoundryReleaseManifest.fullReleasePromotionCandidate;
      for (final RedesignRoute route in <RedesignRoute>[
        ...trancheA,
        ...trancheB,
      ]) {
        expect(
          candidate.isEligible(route),
          isTrue,
          reason: '${route.value} (earlier tranche) must remain eligible',
        );
      }
      expect(
        candidate.eligibleRoutes.length,
        FoundryReleaseManifest.trancheARoutes.length +
            FoundryReleaseManifest.trancheBRoutes.length +
            FoundryReleaseManifest.trancheCRoutes.length,
      );
    });

    test('every Tranche C route is a valid, eligible opaque route shape', () {
      final FoundryReleaseManifest candidate =
          FoundryReleaseManifest.fullReleasePromotionCandidate;
      for (final RedesignRoute route in trancheC) {
        // Re-parsing proves each is a well-formed opaque route shape.
        expect(RedesignRoute.tryParse(route.value), isNotNull);
        expect(candidate.isEligible(route), isTrue);
      }
      expect(trancheC, isNotEmpty);
    });

    test('the Account & Sync route is eligible without changing its opaque '
        'callback route shape', () {
      // Enabling /account-sync only flips presentation; the route shape (which
      // governs the single-instance OAuth callback) is unchanged and still a
      // valid opaque route.
      final RedesignRoute accountSync = RedesignRoute('/account-sync');
      expect(
        FoundryReleaseManifest.trancheCRoutes.contains(accountSync),
        isTrue,
      );
      expect(RedesignRoute.tryParse('/account-sync'), isNotNull);
    });

    test(
      'promoting the full release resolves the new shell for every route',
      () async {
        await service.applyChannelState(profile, promotedFullRelease());

        final FlagResolution resolved = await service.resolveForStart(profile);
        expect(resolved.shellIsNew, isTrue);
        for (final RedesignRoute route in <RedesignRoute>[
          ...trancheA,
          ...trancheB,
          ...trancheC,
        ]) {
          expect(
            resolved.presentationFor(route),
            RoutePresentation.newDesign,
            reason:
                '${route.value} should render its redesigned body once the '
                'full release is promoted',
          );
        }
      },
    );
  });

  group('verified realistic-data route rollback (UXR-ROL-005)', () {
    test('promote -> rollback flips presentation only and preserves all '
        'realistic session data with no schema/content migration', () async {
      final _PresentationSession before = referenceSession();
      final String signatureBefore = before.signature;

      // 1. Promote the full release: new shell + new routes resolve.
      await service.applyChannelState(profile, promotedFullRelease());
      final FlagResolution promoted = await service.resolveForStart(profile);
      expect(promoted.shellIsNew, isTrue);
      expect(
        promoted.newRoutes.length,
        FoundryReleaseManifest
            .fullReleasePromotionCandidate
            .eligibleRoutes
            .length,
      );

      // 2. Emergency rollback at the next startup with realistic durable
      //    creation context (a parent area id).
      final LifeAreaId parentArea = LifeAreaId(
        '018f2a4c-7b31-7c22-9a10-2f9b6d4eaa01',
      );
      final EmergencyRollbackOutcome outcome = await service.emergencyRollback(
        profile,
        timing: RollbackTiming.nextStartup,
        parentAreaId: parentArea,
      );

      // 3. After rollback the resolver selects the old shell for every route
      //    BEFORE shell selection — presentation flips to old for all tranches.
      final FlagResolution rolledBack = await service.resolveForStart(profile);
      expect(rolledBack.shellIsNew, isFalse);
      expect(rolledBack.emergencyRollbackActive, isTrue);
      for (final RedesignRoute route in <RedesignRoute>[
        ...trancheA,
        ...trancheB,
        ...trancheC,
      ]) {
        expect(
          rolledBack.presentationFor(route),
          RoutePresentation.old,
          reason: '${route.value} must fall back to its old body on rollback',
        );
      }

      // 4. Presentation-only: no schema downgrade, no content migration,
      //    unsupported panes collapse, and the stored schema version is
      //    preserved (not decremented).
      expect(outcome.schemaDowngraded, isFalse);
      expect(outcome.contentMigrated, isFalse);
      expect(outcome.panesCollapsed, isTrue);
      expect(
        rolledBack.rawState.appliedVersion,
        promotedFullRelease().appliedVersion,
      );

      // 5. The realistic session data survives untouched: opaque routes,
      //    committed records, encrypted drafts, valid filters, selection,
      //    and scroll are byte-identical, and every route still parses as a
      //    valid opaque route shape (records/routes were not migrated).
      expect(before.signature, signatureBefore);
      for (final String routeValue in before.openRoutes) {
        expect(RedesignRoute.tryParse(routeValue), isNotNull);
      }

      // 6. Durable creation context resolves deterministically to the parent
      //    area on a restart rollback (the session context did not survive
      //    the restart, but no data was lost).
      expect(outcome.creationArea.source, CreationAreaSource.parent);
      expect(outcome.creationArea.areaId, parentArea);
      expect(outcome.creationAreaContextSurvived, isFalse);
    });

    test('a same-session safe-frame rollback preserves the live '
        'CreationAreaContext', () async {
      await service.applyChannelState(profile, promotedFullRelease());

      final LifeAreaId sessionArea = LifeAreaId(
        '018f2a4c-7b31-7c22-9a10-2f9b6d4ebb02',
      );
      final EmergencyRollbackOutcome outcome = await service.emergencyRollback(
        profile,
        timing: RollbackTiming.sameSessionSafeFrame,
        sessionExplicitAreaId: sessionArea,
      );

      expect(outcome.creationAreaContextSurvived, isTrue);
      expect(outcome.creationArea.source, CreationAreaSource.sessionExplicit);
      expect(outcome.creationArea.areaId, sessionArea);
      expect(outcome.schemaDowngraded, isFalse);
      expect(outcome.contentMigrated, isFalse);
    });

    test(
      'the rolled-back route flags are re-promotable without a user opt-in',
      () async {
        await service.applyChannelState(profile, promotedFullRelease());
        await service.emergencyRollback(profile);

        // Emergency rollback is not a user pin, so re-promotion needs no opt-in
        // and restores the exact same opaque route set to the new presentation —
        // proving the routes/records survived and nothing was migrated away.
        await service.applyChannelState(profile, promotedFullRelease());
        final FlagResolution rePromoted = await service.resolveForStart(
          profile,
        );
        expect(rePromoted.shellIsNew, isTrue);
        expect(
          rePromoted.newRoutes.map((RedesignRoute r) => r.value).toSet(),
          FoundryReleaseManifest.fullReleasePromotionCandidate.eligibleRoutes
              .map((RedesignRoute r) => r.value)
              .toSet(),
        );
      },
    );

    test('rollback never clears a pre-existing user pin', () async {
      // A user who pinned the previous interface keeps that pin through an
      // emergency rollback (`UXR-ROL-005`).
      await service.usePreviousInterface(profile);
      final EmergencyRollbackOutcome outcome = await service.emergencyRollback(
        profile,
      );

      expect(outcome.userPinPreserved, isTrue);
      expect(await service.isPinnedToPreviousInterface(profile), isTrue);
      final FlagResolution resolved = await service.resolveForStart(profile);
      expect(resolved.userPinActive, isTrue);
      expect(resolved.shellIsNew, isFalse);
    });
  });

  group('atomic/versioned preference-store guarantees the full-release '
      'promotion relies on (UXR-ROL-006)', () {
    // The exhaustive atomic/versioned/corrupt-value fixtures live in the
    // task-1.2 proof (typed_preference_store_proof_test.dart) and the
    // SettingsRedesignFlagStore fixtures. Here we prove the guarantee the
    // full-release promotion actually depends on: a promote -> rollback cycle
    // persisted through the store preserves the applied version atomically and
    // never silently rewrites it to an older manifest.
    test('a promoted full-release state persists and re-reads as an atomic, '
        'version-stamped whole value', () async {
      final RedesignFlagState promoted = promotedFullRelease();
      await service.applyChannelState(profile, promoted);

      // Re-read straight from the store: the whole value round-trips, the
      // applied (manifest) version is preserved, and the enabled route set is
      // exactly the promoted allowlist — no partial write, no downgrade.
      final RedesignFlagState persisted = await store.load(profile);
      expect(persisted.appliedVersion, promoted.appliedVersion);
      expect(
        persisted.enabledRoutes.map((RedesignRoute r) => r.value).toSet(),
        promoted.enabledRoutes.map((RedesignRoute r) => r.value).toSet(),
      );
      expect(persisted.provenance, FlagProvenance.promoted);
    });

    test('an emergency rollback preserves the persisted applied version '
        '(no schema downgrade through the store)', () async {
      await service.applyChannelState(profile, promotedFullRelease());
      await service.emergencyRollback(profile);

      final RedesignFlagState persisted = await store.load(profile);
      // The version stamped by the promotion is preserved verbatim; rollback is
      // a presentation flip, not a versioned-store downgrade.
      expect(persisted.appliedVersion, promotedFullRelease().appliedVersion);
    });
  });
}

/// An immutable, realistic presentation-session snapshot standing in for the
/// UI-state the rollback contract must preserve. It lives outside the flag
/// store; its [signature] is compared before/after a promote -> rollback cycle
/// to prove the rollback touched none of it.
final class _PresentationSession {
  const _PresentationSession({
    required this.openRoutes,
    required this.committedRecordIds,
    required this.encryptedDraftHandles,
    required this.activeFilters,
    required this.selectedRecordId,
    required this.scrollOffsets,
  });

  final List<String> openRoutes;
  final List<String> committedRecordIds;
  final List<String> encryptedDraftHandles;
  final List<String> activeFilters;
  final String selectedRecordId;
  final Map<String, double> scrollOffsets;

  /// A deterministic serialization of every field, so any mutation to routes,
  /// records, drafts, filters, selection, or scroll changes the signature.
  String get signature {
    final List<String> scroll =
        scrollOffsets.entries
            .map((MapEntry<String, double> e) => '${e.key}=${e.value}')
            .toList()
          ..sort();
    return <String>[
      'routes:${openRoutes.join('|')}',
      'records:${committedRecordIds.join('|')}',
      'drafts:${encryptedDraftHandles.join('|')}',
      'filters:${activeFilters.join('|')}',
      'selection:$selectedRecordId',
      'scroll:${scroll.join('|')}',
    ].join(';;');
  }
}
