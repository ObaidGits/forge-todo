/// `home_widget` host channel tests (R-WIDGET-002).
///
/// [HomeWidgetHostChannel] is the transport the app actually wires on mobile, so
/// it — not the raw method-channel host — is what decides whether a published
/// snapshot ever reaches a native widget. Both of its platform-addressing halves
/// fail **silently** when wrong: the plugin call succeeds, the write lands
/// somewhere the widget does not read, and the widget simply keeps showing
/// nothing. Nothing throws, so only an argument-level assertion catches it.
///
/// These tests intercept the `home_widget` plugin channel and pin, for every
/// publishing call:
///
///   * **iOS container.** `appGroupId` is sent, and equals
///     [WidgetPlatformContract.iosAppGroup]. Without it the plugin writes to
///     standard `UserDefaults` instead of the App Group suite the WidgetKit
///     extension reads, so the extension sees no snapshot at all.
///   * **iOS re-render.** `updateWidget` sends the surface wire name as the iOS
///     widget name, because WidgetKit reloads a timeline by widget *kind* and
///     the extension registers each widget with `kind` == the wire name. Without
///     it a correctly written snapshot still never appears until the system
///     happens to refresh.
///   * **Android re-render.** `updateWidget` sends the fully-qualified
///     `AppWidgetProvider` class for the surface.
///
/// Real native storage and rendering remain the device follow-ups
/// (MANUAL-WIDGET-ANDROID-RENDER, MANUAL-WIDGET-IOS-RENDER); these tests pin the
/// Dart half of the contract that must hold before those can pass.
///
/// **Validates: Requirements R-WIDGET-002, R-WIDGET-004**
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/widgets/domain/widget_platform_contract.dart';
import 'package:forge/features/widgets/domain/widget_snapshot.dart';
import 'package:forge/features/widgets/domain/widget_surface.dart';
import 'package:forge/features/widgets/infrastructure/home_widget_host_channel.dart';

import '../../../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix, List<String> requirements) =>
    EvidenceMetadata(
      evidenceId: EvidenceId('WIDGET-HOMEWIDGET-$suffix'),
      releaseTag: ReleaseTag.v1,
      taskId: SpecTaskId('11.2'),
      requirements: <RequirementId>[
        for (final String requirement in requirements)
          RequirementId(requirement),
      ],
    );

/// The channel name `package:home_widget` invokes on. Pinned here so an upstream
/// rename surfaces as a failing test rather than a silently no-op transport.
const MethodChannel _pluginChannel = MethodChannel('home_widget');

WidgetSnapshot _snapshot(WidgetSurface surface) => WidgetSnapshot(
  version: WidgetSnapshot.currentVersion,
  surfaceWire: surface.wireName,
  profileId: 'profile-1',
  generatedAtUtcMicros: 1730000000000000,
  stalenessThresholdSeconds: 1800,
  redacted: false,
  items: <WidgetSnapshotItem>[
    WidgetSnapshotItem(id: 'task-1', title: 'Ship it'),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const HomeWidgetHostChannel host = HomeWidgetHostChannel();
  final List<MethodCall> calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_pluginChannel, (MethodCall call) async {
          calls.add(call);
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_pluginChannel, null);
  });

  MethodCall callTo(String method) =>
      calls.firstWhere((MethodCall call) => call.method == method);

  Map<Object?, Object?> argsOf(String method) =>
      callTo(method).arguments as Map<Object?, Object?>;

  group('iOS shared container addressing', () {
    testWithEvidence(
      _evidence('PUBLISH-APPGROUP', <String>['R-WIDGET-002']),
      'publish sends the App Group id so the write lands in the suite the '
      'WidgetKit extension reads',
      () async {
        await host.publish(_snapshot(WidgetSurface.todayTasks));

        final Map<Object?, Object?> args = argsOf('saveWidgetData');
        expect(
          args['appGroupId'],
          WidgetPlatformContract.iosAppGroup,
          reason:
              'Without an explicit appGroupId the plugin writes to standard '
              'UserDefaults, a different container from the App Group suite '
              'the extension reads, and the widget silently shows nothing.',
        );
      },
    );

    testWithEvidence(
      _evidence('CLEAR-APPGROUP', <String>['R-WIDGET-002']),
      'clear sends the App Group id so the removal targets the same container '
      'the publish wrote to',
      () async {
        await host.clear(WidgetSurface.quickNote);

        expect(
          argsOf('saveWidgetData')['appGroupId'],
          WidgetPlatformContract.iosAppGroup,
        );
      },
    );

    testWithEvidence(
      _evidence('SECRET-APPGROUP', <String>['R-WIDGET-002']),
      'publishSecret sends the App Group id so the native signer can read the '
      'shared bridge secret',
      () async {
        await host.publishSecret('forge-widget-secret-profile-1');

        final Map<Object?, Object?> args = argsOf('saveWidgetData');
        expect(args['appGroupId'], WidgetPlatformContract.iosAppGroup);
        expect(args['id'], WidgetPlatformContract.secretStorageKey);
        expect(args['data'], 'forge-widget-secret-profile-1');
      },
    );

    testWithEvidence(
      _evidence('ALL-CALLS-APPGROUP', <String>['R-WIDGET-002']),
      'every publishing call addresses the container the same way',
      () async {
        await host.publish(_snapshot(WidgetSurface.habitChecklist));
        await host.clear(WidgetSurface.habitChecklist);
        await host.publishSecret('forge-widget-secret-profile-1');

        final Iterable<MethodCall> saves = calls.where(
          (MethodCall call) => call.method == 'saveWidgetData',
        );
        expect(saves, hasLength(3));
        for (final MethodCall save in saves) {
          expect(
            (save.arguments as Map<Object?, Object?>)['appGroupId'],
            WidgetPlatformContract.iosAppGroup,
          );
        }
      },
    );
  });

  group('re-render addressing', () {
    testWithEvidence(
      _evidence('PUBLISH-IOS-KIND', <String>['R-WIDGET-002']),
      'publish asks WidgetKit to reload the kind matching the surface wire name',
      () async {
        await host.publish(_snapshot(WidgetSurface.studyFocusCountdown));

        expect(
          argsOf('updateWidget')['ios'],
          WidgetSurface.studyFocusCountdown.wireName,
          reason:
              'The extension registers each widget with kind == the surface '
              'wire name, so that is what WidgetKit reloads by.',
        );
      },
    );

    testWithEvidence(
      _evidence('PUBLISH-ANDROID-PROVIDER', <String>['R-WIDGET-002']),
      'publish asks Android to update the provider class for the surface',
      () async {
        await host.publish(_snapshot(WidgetSurface.todayTasks));

        expect(
          argsOf('updateWidget')['qualifiedAndroidName'],
          'app.forge.forge.widgets.TodayTasksWidgetProvider',
        );
      },
    );

    testWithEvidence(
      _evidence('CLEAR-RERENDER', <String>['R-WIDGET-002', 'R-WIDGET-004']),
      'clear also requests a re-render on both platforms so a cleared surface '
      'stops showing stale content',
      () async {
        await host.clear(WidgetSurface.roadmapProgress);

        final Map<Object?, Object?> args = argsOf('updateWidget');
        expect(args['ios'], WidgetSurface.roadmapProgress.wireName);
        expect(
          args['qualifiedAndroidName'],
          'app.forge.forge.widgets.RoadmapProgressWidgetProvider',
        );
      },
    );

    testWithEvidence(
      _evidence('ALL-SURFACES-PROVIDER', <String>['R-WIDGET-001']),
      'every surface maps to a distinct Android provider class',
      () async {
        for (final WidgetSurface surface in WidgetSurface.values) {
          await host.publish(_snapshot(surface));
        }

        final List<Object?> providers = calls
            .where((MethodCall call) => call.method == 'updateWidget')
            .map(
              (MethodCall call) =>
                  (call.arguments
                      as Map<Object?, Object?>)['qualifiedAndroidName'],
            )
            .toList(growable: false);
        expect(providers, hasLength(WidgetSurface.values.length));
        expect(providers.whereType<String>(), hasLength(providers.length));
        expect(providers.toSet(), hasLength(providers.length));
      },
    );
  });

  group('canonical payload', () {
    testWithEvidence(
      _evidence('PUBLISH-CANONICAL', <String>['R-WIDGET-002']),
      'publish writes the canonical snapshot bytes under the shared storage key',
      () async {
        final WidgetSnapshot snapshot = _snapshot(WidgetSurface.todayTasks);
        await host.publish(snapshot);

        final Map<Object?, Object?> args = argsOf('saveWidgetData');
        expect(
          args['id'],
          WidgetPlatformContract.snapshotStorageKey(WidgetSurface.todayTasks),
        );
        expect(args['data'], WidgetSnapshotCodec.encode(snapshot));
        expect(
          WidgetSnapshotCodec.decode(args['data']! as String),
          snapshot,
          reason: 'The bytes the native container decodes must round-trip.',
        );
      },
    );

    testWithEvidence(
      _evidence('CLEAR-NULL', <String>['R-WIDGET-002']),
      'clear removes the key rather than writing an empty snapshot, and skips '
      'the plugin file probe these JSON-only keys never need',
      () async {
        await host.clear(WidgetSurface.quickNote);

        final Map<Object?, Object?> args = argsOf('saveWidgetData');
        expect(
          args['id'],
          WidgetPlatformContract.snapshotStorageKey(WidgetSurface.quickNote),
        );
        expect(args['data'], isNull);
        expect(
          calls.where((MethodCall call) => call.method == 'getWidgetData'),
          isEmpty,
          reason:
              'deleteFile: false keeps clear a pure container removal; these '
              'keys only ever hold snapshot JSON, never a managed file path.',
        );
      },
    );

    testWithEvidence(
      _evidence('PUBLISH-REDACTED', <String>['R-WIDGET-004']),
      'a redacted snapshot publishes with no item content',
      () async {
        final WidgetSnapshot redacted = WidgetSnapshot(
          version: WidgetSnapshot.currentVersion,
          surfaceWire: WidgetSurface.todayTasks.wireName,
          profileId: 'profile-1',
          generatedAtUtcMicros: 1730000000000000,
          stalenessThresholdSeconds: 1800,
          redacted: true,
          items: const <WidgetSnapshotItem>[],
        );
        await host.publish(redacted);

        final String payload = argsOf('saveWidgetData')['data']! as String;
        expect(payload, contains('"redacted":true'));
        expect(payload, contains('"items":[]'));
        expect(payload, isNot(contains('Ship it')));
      },
    );
  });
}
