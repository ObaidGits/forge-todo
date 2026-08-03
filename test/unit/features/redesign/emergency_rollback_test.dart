import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/redesign/application/redesign_flag_store.dart';
import 'package:forge/features/redesign/application/redesign_rollout_service.dart';
import 'package:forge/features/redesign/domain/emergency_rollback.dart';
import 'package:forge/features/redesign/domain/flag_provenance.dart';
import 'package:forge/features/redesign/domain/flag_resolution.dart';
import 'package:forge/features/redesign/domain/foundry_release_manifest.dart';
import 'package:forge/features/redesign/domain/redesign_flag_resolver.dart';
import 'package:forge/features/redesign/domain/redesign_flag_state.dart';
import 'package:forge/features/redesign/domain/redesign_route.dart';
import 'package:forge/features/redesign/domain/release_channel.dart';

/// Emergency-rollback unit tests for the behavior-preserving rollout layer
/// (`UXR-ROL-001`, `UXR-ROL-005`): route flags are disabled before shell
/// selection at the next safe frame/startup, a user pin is never cleared, the
/// creation area resolves deterministically, unsupported pane state collapses,
/// and no schema downgrade or content migration occurs.
///
/// **Validates: Requirements UXR-ROL-001, UXR-ROL-005**
void main() {
  final RedesignRoute today = RedesignRoute('/today');
  final RedesignRoute tasks = RedesignRoute('/tasks');
  final ProfileId profile = ProfileId('p1');
  final LifeAreaId parentArea = LifeAreaId('area-parent');
  final LifeAreaId draftArea = LifeAreaId('area-draft');
  final LifeAreaId sessionArea = LifeAreaId('area-session');

  FoundryReleaseManifest promotedManifest() => FoundryReleaseManifest(
    manifestVersion: 5,
    preferenceSchemaVersion: 1,
    eligibleRoutes: <RedesignRoute>{today, tasks},
    releaseDefault: ReleaseChannel.promoted,
  );

  group('rollBackState disables route flags (UXR-ROL-005)', () {
    test('a promoted state becomes emergency-rolled-back with no routes', () {
      final RedesignFlagState promoted = RedesignFlagState(
        appliedVersion: 5,
        enabledRoutes: <RedesignRoute>{today, tasks},
        provenance: FlagProvenance.promoted,
      );

      final RedesignFlagState next = EmergencyRollback.rollBackState(promoted);

      expect(next.enabledRoutes, isEmpty);
      expect(next.provenance, FlagProvenance.emergencyRolledBack);
      expect(next.isOldOnly, isTrue);
    });

    test('preserves appliedVersion — no schema downgrade', () {
      final RedesignFlagState promoted = RedesignFlagState(
        appliedVersion: 7,
        enabledRoutes: <RedesignRoute>{today},
        provenance: FlagProvenance.promoted,
      );

      final RedesignFlagState next = EmergencyRollback.rollBackState(promoted);

      expect(next.appliedVersion, 7);
    });

    test('a fresh manifest-default state rolls back to old-only', () {
      final RedesignFlagState next = EmergencyRollback.rollBackState(
        RedesignFlagState.oldOnly,
      );
      expect(next.provenance, FlagProvenance.emergencyRolledBack);
      expect(next.enabledRoutes, isEmpty);
    });
  });

  group('never clears a user pin (UXR-ROL-005)', () {
    test('a userPinnedOldOnly state is returned unchanged', () {
      final RedesignFlagState pin = RedesignFlagState.pinnedOldOnly(
        appliedVersion: 3,
      );

      final RedesignFlagState next = EmergencyRollback.rollBackState(pin);

      expect(next, pin);
      expect(next.provenance, FlagProvenance.userPinnedOldOnly);
      expect(next.isUserPinnedOldOnly, isTrue);
    });
  });

  group(
    'resolver renders a rolled-back state old-only before shell selection',
    () {
      test('emergency-rolled-back never follows the manifest default', () {
        // Even under a fully promoted manifest, the rolled-back state resolves
        // old-only: the flags are disabled before shell selection.
        final RedesignFlagState rolledBack = EmergencyRollback.rollBackState(
          RedesignFlagState(
            appliedVersion: 5,
            enabledRoutes: <RedesignRoute>{today, tasks},
            provenance: FlagProvenance.promoted,
          ),
        );

        final FlagResolution r = RedesignFlagResolver.resolve(
          manifest: promotedManifest(),
          state: rolledBack,
        );

        expect(r.shellIsNew, isFalse);
        expect(r.newRoutes, isEmpty);
        expect(r.emergencyRollbackActive, isTrue);
        expect(r.userPinActive, isFalse);
        expect(r.presentationFor(today), RoutePresentation.old);
        // Coexistence holds: no new route under the old shell.
        expect(
          FlagResolution.isCoexistenceAllowed(
            shellIsNew: r.shellIsNew,
            routeIsNew: r.isRouteNew(today),
          ),
          isTrue,
        );
      });
    },
  );

  group('deterministic CreationAreaContext resolution (UXR-ROL-005)', () {
    test(
      'same-session safe-frame rollback keeps the session-explicit area',
      () {
        final CreationAreaResolution r = EmergencyRollback.resolveCreationArea(
          timing: RollbackTiming.sameSessionSafeFrame,
          sessionExplicitAreaId: sessionArea,
        );
        expect(r.source, CreationAreaSource.sessionExplicit);
        expect(r.areaId, sessionArea);
      },
    );

    test('restart drops the session context and falls back to Personal', () {
      final CreationAreaResolution r = EmergencyRollback.resolveCreationArea(
        timing: RollbackTiming.nextStartup,
        sessionExplicitAreaId: sessionArea,
      );
      expect(r.isPersonalFallback, isTrue);
      expect(r.areaId, isNull);
    });

    test('restart still resolves durable parent context deterministically', () {
      final CreationAreaResolution r = EmergencyRollback.resolveCreationArea(
        timing: RollbackTiming.nextStartup,
        parentAreaId: parentArea,
        sessionExplicitAreaId: sessionArea,
      );
      expect(r.source, CreationAreaSource.parent);
      expect(r.areaId, parentArea);
    });

    test('precedence is parent → draft → sessionExplicit → Personal', () {
      expect(
        EmergencyRollback.resolveCreationArea(
          timing: RollbackTiming.sameSessionSafeFrame,
          parentAreaId: parentArea,
          draftAreaId: draftArea,
          sessionExplicitAreaId: sessionArea,
        ).source,
        CreationAreaSource.parent,
      );
      expect(
        EmergencyRollback.resolveCreationArea(
          timing: RollbackTiming.sameSessionSafeFrame,
          draftAreaId: draftArea,
          sessionExplicitAreaId: sessionArea,
        ).source,
        CreationAreaSource.draft,
      );
      expect(
        EmergencyRollback.resolveCreationArea(
          timing: RollbackTiming.sameSessionSafeFrame,
        ).source,
        CreationAreaSource.personalFallback,
      );
    });
  });

  group('apply() presentation-only outcome (UXR-ROL-001/005)', () {
    test('collapses panes and performs no schema/content migration', () {
      final EmergencyRollbackOutcome outcome = EmergencyRollback.apply(
        current: RedesignFlagState(
          appliedVersion: 5,
          enabledRoutes: <RedesignRoute>{today},
          provenance: FlagProvenance.promoted,
        ),
        timing: RollbackTiming.sameSessionSafeFrame,
        sessionExplicitAreaId: sessionArea,
      );

      expect(outcome.panesCollapsed, isTrue);
      expect(outcome.schemaDowngraded, isFalse);
      expect(outcome.contentMigrated, isFalse);
      expect(outcome.creationAreaContextSurvived, isTrue);
      expect(outcome.userPinPreserved, isFalse);
      expect(outcome.nextState.provenance, FlagProvenance.emergencyRolledBack);
    });

    test('restart outcome reports the session context did not survive', () {
      final EmergencyRollbackOutcome outcome = EmergencyRollback.apply(
        current: RedesignFlagState.oldOnly,
        timing: RollbackTiming.nextStartup,
        sessionExplicitAreaId: sessionArea,
      );
      expect(outcome.creationAreaContextSurvived, isFalse);
      expect(outcome.creationArea.isPersonalFallback, isTrue);
    });

    test('a pinned device preserves the pin in the outcome', () {
      final EmergencyRollbackOutcome outcome = EmergencyRollback.apply(
        current: RedesignFlagState.pinnedOldOnly(appliedVersion: 2),
        timing: RollbackTiming.nextStartup,
      );
      expect(outcome.userPinPreserved, isTrue);
      expect(outcome.nextState.isUserPinnedOldOnly, isTrue);
    });
  });

  group('RedesignRolloutService.emergencyRollback (device-local)', () {
    late InMemoryRedesignFlagStore store;

    setUp(() {
      store = InMemoryRedesignFlagStore();
    });

    test(
      'persists old-only and the next start resolves the old shell',
      () async {
        final RedesignRolloutService service = RedesignRolloutService(
          store,
          manifest: promotedManifest(),
        );

        // Sanity: without rollback this device resolves new.
        expect((await service.resolveForStart(profile)).shellIsNew, isTrue);

        await service.emergencyRollback(profile);

        final FlagResolution r = await service.resolveForStart(profile);
        expect(r.shellIsNew, isFalse);
        expect(r.emergencyRollbackActive, isTrue);
        final RedesignFlagState stored = await store.load(profile);
        expect(stored.provenance, FlagProvenance.emergencyRolledBack);
      },
    );

    test('never clears an existing user pin', () async {
      final RedesignRolloutService service = RedesignRolloutService(
        store,
        manifest: promotedManifest(),
      );
      await service.usePreviousInterface(profile);

      final EmergencyRollbackOutcome outcome = await service.emergencyRollback(
        profile,
      );

      expect(outcome.userPinPreserved, isTrue);
      expect(await service.isPinnedToPreviousInterface(profile), isTrue);
      final RedesignFlagState stored = await store.load(profile);
      expect(stored.provenance, FlagProvenance.userPinnedOldOnly);
    });

    test(
      'a rolled-back device can be re-promoted without explicit opt-in',
      () async {
        final RedesignRolloutService service = RedesignRolloutService(
          store,
          manifest: promotedManifest(),
        );
        await service.emergencyRollback(profile);

        // Not a pin: applyChannelState is allowed to re-enable routes.
        await service.applyChannelState(
          profile,
          RedesignFlagState(
            appliedVersion: 5,
            enabledRoutes: <RedesignRoute>{today},
            provenance: FlagProvenance.promoted,
          ),
        );

        final FlagResolution r = await service.resolveForStart(profile);
        expect(r.newRoutes, <RedesignRoute>{today});
      },
    );

    test('rollback state round-trips through the codec', () {
      final RedesignFlagState rolledBack = EmergencyRollback.rollBackState(
        RedesignFlagState(
          appliedVersion: 5,
          enabledRoutes: <RedesignRoute>{today},
          provenance: FlagProvenance.promoted,
        ),
      );
      final RedesignFlagState decoded = RedesignFlagStateCodec.decode(
        RedesignFlagStateCodec.encode(rolledBack),
      );
      expect(decoded.provenance, FlagProvenance.emergencyRolledBack);
      expect(decoded.enabledRoutes, isEmpty);
      expect(decoded.appliedVersion, 5);
    });
  });
}
