import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/redesign/application/redesign_flag_store.dart';
import 'package:forge/features/redesign/application/redesign_rollout_service.dart';
import 'package:forge/features/redesign/domain/flag_provenance.dart';
import 'package:forge/features/redesign/domain/flag_resolution.dart';
import 'package:forge/features/redesign/domain/foundry_release_manifest.dart';
import 'package:forge/features/redesign/domain/redesign_flag_state.dart';
import 'package:forge/features/redesign/domain/redesign_route.dart';
import 'package:forge/features/redesign/domain/redesign_startup_override.dart';
import 'package:forge/features/redesign/domain/release_channel.dart';

/// Application-service tests for the device-local rollout controller
/// (`UXR-ROL-002`, `UXR-ROL-003`, `UXR-ROL-004`): resolve-for-start, the
/// **Use previous interface** atomic pin, explicit-opt-in leaving, and the
/// never-silently-overwritten guard.
///
/// **Validates: Requirements UXR-ROL-002, UXR-ROL-003, UXR-ROL-004**
void main() {
  final RedesignRoute today = RedesignRoute('/today');
  final RedesignRoute tasks = RedesignRoute('/tasks');
  final ProfileId profile = ProfileId('p1');

  late InMemoryRedesignFlagStore store;

  FoundryReleaseManifest promotedManifest() => FoundryReleaseManifest(
    manifestVersion: 5,
    preferenceSchemaVersion: 1,
    eligibleRoutes: <RedesignRoute>{today, tasks},
    releaseDefault: ReleaseChannel.promoted,
  );

  setUp(() {
    store = InMemoryRedesignFlagStore();
  });

  group('resolveForStart', () {
    test(
      'a fresh device resolves old-only under the dormant manifest',
      () async {
        final RedesignRolloutService service = RedesignRolloutService(store);
        final FlagResolution r = await service.resolveForStart(profile);
        expect(r.shellIsNew, isFalse);
        expect(r.newRoutes, isEmpty);
      },
    );

    test(
      'resolves the manifest default without any stored preference',
      () async {
        final RedesignRolloutService service = RedesignRolloutService(
          store,
          manifest: promotedManifest(),
        );
        final FlagResolution r = await service.resolveForStart(profile);
        expect(r.shellIsNew, isTrue);
        expect(r.newRoutes, <RedesignRoute>{today, tasks});
      },
    );

    test('an ephemeral override forces old-only and never persists', () async {
      final RedesignRolloutService service = RedesignRolloutService(
        store,
        manifest: promotedManifest(),
      );

      final FlagResolution overridden = await service.resolveForStart(
        profile,
        startupOverride: const RedesignStartupOverride(forceOldOnly: true),
      );
      expect(overridden.shellIsNew, isFalse);
      expect(overridden.startupOverrideActive, isTrue);

      // The next start with no override resolves new again: nothing persisted.
      final FlagResolution next = await service.resolveForStart(profile);
      expect(next.shellIsNew, isTrue);
      expect(next.startupOverrideActive, isFalse);
    });
  });

  group('Use previous interface (atomic pin)', () {
    test('writes a userPinnedOldOnly state that resolves old-only', () async {
      final RedesignRolloutService service = RedesignRolloutService(
        store,
        manifest: promotedManifest(),
      );

      await service.usePreviousInterface(profile);

      expect(await service.isPinnedToPreviousInterface(profile), isTrue);
      final RedesignFlagState stored = await store.load(profile);
      expect(stored.provenance, FlagProvenance.userPinnedOldOnly);
      expect(stored.enabledRoutes, isEmpty);

      final FlagResolution r = await service.resolveForStart(profile);
      expect(r.userPinActive, isTrue);
      expect(r.shellIsNew, isFalse);
    });

    test('is idempotent', () async {
      final RedesignRolloutService service = RedesignRolloutService(store);
      await service.usePreviousInterface(profile);
      await service.usePreviousInterface(profile);
      expect(await service.isPinnedToPreviousInterface(profile), isTrue);
    });
  });

  group('leaving the pin requires explicit opt-in (UXR-ROL-004)', () {
    test('throws and preserves the pin without confirmation', () async {
      final RedesignRolloutService service = RedesignRolloutService(store);
      await service.usePreviousInterface(profile);

      await expectLater(
        service.leavePreviousInterface(profile, confirmedByUser: false),
        throwsStateError,
      );
      expect(await service.isPinnedToPreviousInterface(profile), isTrue);
    });

    test('clears the pin to the release default when confirmed', () async {
      final RedesignRolloutService service = RedesignRolloutService(
        store,
        manifest: promotedManifest(),
      );
      await service.usePreviousInterface(profile);

      await service.leavePreviousInterface(profile, confirmedByUser: true);

      expect(await service.isPinnedToPreviousInterface(profile), isFalse);
      final RedesignFlagState stored = await store.load(profile);
      expect(stored.provenance, FlagProvenance.manifestDefault);
      // Resolution follows the manifest again.
      final FlagResolution r = await service.resolveForStart(profile);
      expect(r.shellIsNew, isTrue);
    });

    test('leaving is a no-op on an unpinned device', () async {
      final RedesignRolloutService service = RedesignRolloutService(store);
      await service.leavePreviousInterface(profile, confirmedByUser: true);
      expect(await service.isPinnedToPreviousInterface(profile), isFalse);
    });
  });

  group('never silently overwritten (UXR-ROL-002/004)', () {
    test(
      'applyChannelState refuses to clobber a pin with a non-pin write',
      () async {
        final RedesignRolloutService service = RedesignRolloutService(
          store,
          manifest: promotedManifest(),
        );
        await service.usePreviousInterface(profile);

        await expectLater(
          service.applyChannelState(
            profile,
            RedesignFlagState(
              appliedVersion: 5,
              enabledRoutes: <RedesignRoute>{today},
              provenance: FlagProvenance.promoted,
            ),
          ),
          throwsStateError,
        );
        // The pin survives the rejected write.
        expect(await service.isPinnedToPreviousInterface(profile), isTrue);
      },
    );

    test('applyChannelState succeeds on an unpinned device', () async {
      final RedesignRolloutService service = RedesignRolloutService(
        store,
        manifest: promotedManifest(),
      );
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
    });
  });
}
