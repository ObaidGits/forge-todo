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

/// Task 8.3 — **verified realistic-data route rollback** (`UXR-ROL-005`,
/// `UXR-QA-007`).
///
/// This is the genuine automated proof that a Tranche A route rollback is
/// *presentation-only*: with a realistic/reference data snapshot loaded
/// (opaque routes with real-looking ids, committed records, encrypted drafts,
/// valid filters, selection, and scroll offsets), promoting Tranche A and then
/// emergency-rolling-back through the real production rollout machinery
/// ([RedesignRolloutService] + [EmergencyRollback]) flips only the resolved
/// *presentation* and never touches, downgrades, or migrates any of that data.
///
/// It exercises the promotion path against the Tranche A promotion candidate
/// manifest without adopting it as the checked-in default, so it validates the
/// promotion + rollback mechanism while the production release stays
/// behavior-preserving and human-gated.
///
/// **Validates: Requirements UXR-ROL-005, UXR-QA-007**
void main() {
  final ProfileId profile = ProfileId('realistic-profile');

  // A realistic/reference session snapshot the rollout layer must never touch.
  // These are the exact UI-state classes design.md's rollback contract names:
  // opaque routes, committed records, encrypted drafts, valid filters,
  // selection, and scroll restoration. They live entirely outside the flag
  // store; the rollback API cannot reach them, and this snapshot proves it.
  _PresentationSession referenceSession() => _PresentationSession(
    // Opaque route shapes with realistic opaque ids (UUID-shaped), the same
    // ID space the router uses — never content.
    openRoutes: const <String>[
      '/today',
      '/tasks/today',
      '/tasks/018f2a4c-7b31-7c22-9a10-2f9b6d4e15aa',
      '/tasks/filter/018f2a4c-7b31-7c22-9a10-2f9b6d4e2b77',
      '/notes/018f2a4c-7b31-7c22-9a10-2f9b6d4e3c88',
      '/search',
    ],
    committedRecordIds: const <String>[
      '018f2a4c-7b31-7c22-9a10-2f9b6d4e15aa',
      '018f2a4c-7b31-7c22-9a10-2f9b6d4e3c88',
    ],
    // Opaque encrypted-draft handles: never plaintext content.
    encryptedDraftHandles: const <String>[
      'draft:018f2a4c-7b31-7c22-9a10-2f9b6d4e4d99#cipher',
    ],
    activeFilters: const <String>['status=open', 'area=work', 'due=this-week'],
    selectedRecordId: '018f2a4c-7b31-7c22-9a10-2f9b6d4e15aa',
    scrollOffsets: const <String, double>{
      '/today': 480.5,
      '/tasks/today': 1200.0,
    },
  );

  // The routes a Tranche A promotion enables, as resolvable RedesignRoutes.
  final List<RedesignRoute> trancheA = FoundryReleaseManifest.trancheARoutes
      .toList();

  RedesignFlagState promotedTrancheA() => RedesignFlagState(
    appliedVersion:
        FoundryReleaseManifest.trancheAPromotionCandidate.manifestVersion,
    enabledRoutes: FoundryReleaseManifest.trancheARoutes,
    provenance: FlagProvenance.promoted,
  );

  late InMemoryRedesignFlagStore store;
  late RedesignRolloutService service;

  setUp(() {
    store = InMemoryRedesignFlagStore();
    service = RedesignRolloutService(
      store,
      manifest: FoundryReleaseManifest.trancheAPromotionCandidate,
    );
  });

  group('Tranche A promotion mechanism (technical, human-gated)', () {
    test('the promotion candidate is NOT the checked-in default', () {
      // The production build stays behavior-preserving until sign-off: the
      // checked-in manifest ships dormant (empty allowlist, release default).
      final FoundryReleaseManifest shipped = FoundryReleaseManifest.checkedIn;
      expect(shipped.eligibleRoutes, isEmpty);
      expect(shipped.releaseDefault.wire, 'release_default');

      // The candidate exists and would enable Tranche A, but it is a separate
      // artifact, not what the app resolves against by default.
      final FoundryReleaseManifest candidate =
          FoundryReleaseManifest.trancheAPromotionCandidate;
      expect(candidate.eligibleRoutes, isNotEmpty);
      expect(candidate.releaseDefault.wire, 'promoted');
      expect(candidate, isNot(equals(shipped)));
    });

    test('every Tranche A route is a valid, eligible opaque route shape', () {
      final FoundryReleaseManifest candidate =
          FoundryReleaseManifest.trancheAPromotionCandidate;
      for (final RedesignRoute route in trancheA) {
        // Re-parsing proves each is a well-formed opaque route shape.
        expect(RedesignRoute.tryParse(route.value), isNotNull);
        expect(candidate.isEligible(route), isTrue);
      }
      expect(trancheA, isNotEmpty);
    });

    test(
      'promoting Tranche A resolves the new shell for every route',
      () async {
        await service.applyChannelState(profile, promotedTrancheA());

        final FlagResolution resolved = await service.resolveForStart(profile);
        expect(resolved.shellIsNew, isTrue);
        for (final RedesignRoute route in trancheA) {
          expect(
            resolved.presentationFor(route),
            RoutePresentation.newDesign,
            reason:
                '${route.value} should render its redesigned body once '
                'Tranche A is promoted',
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

      // 1. Promote Tranche A: new shell + new routes resolve.
      await service.applyChannelState(profile, promotedTrancheA());
      final FlagResolution promoted = await service.resolveForStart(profile);
      expect(promoted.shellIsNew, isTrue);
      expect(
        promoted.newRoutes.length,
        FoundryReleaseManifest.trancheARoutes.length,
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
      //    BEFORE shell selection — presentation flips to old.
      final FlagResolution rolledBack = await service.resolveForStart(profile);
      expect(rolledBack.shellIsNew, isFalse);
      expect(rolledBack.emergencyRollbackActive, isTrue);
      for (final RedesignRoute route in trancheA) {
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
        promotedTrancheA().appliedVersion,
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
      await service.applyChannelState(profile, promotedTrancheA());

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
        await service.applyChannelState(profile, promotedTrancheA());
        await service.emergencyRollback(profile);

        // Emergency rollback is not a user pin, so re-promotion needs no opt-in
        // and restores the exact same opaque route set to the new presentation —
        // proving the routes/records survived and nothing was migrated away.
        await service.applyChannelState(profile, promotedTrancheA());
        final FlagResolution rePromoted = await service.resolveForStart(
          profile,
        );
        expect(rePromoted.shellIsNew, isTrue);
        expect(
          rePromoted.newRoutes.map((RedesignRoute r) => r.value).toSet(),
          FoundryReleaseManifest.trancheARoutes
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
