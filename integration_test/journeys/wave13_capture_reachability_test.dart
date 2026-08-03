// Wave 13 reachability journey — inbound share/capture path (task 14.7).
//
// The iOS share-extension entry point feeds the existing share-intent capture
// path. This journey drives that path end-to-end over a real command bus: an
// OS-delivered share intent commits exactly one durable task (idempotent,
// lock-gated). The iOS share *extension* container itself is verified manually
// on device (see docs/platform-test-matrix.md); the capture/commit path is
// automated here and runs on Android and Linux.
//
// Requirements: NFR-REL-004, NFR-A11Y-001.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/security/app_lock.dart';
import 'package:forge/features/home/application/inbound_capture_service.dart';
import 'package:forge/features/home/domain/inbound_capture.dart';
import 'package:forge/features/home/presentation/home_providers.dart';
import 'package:forge/features/home/presentation/inbound_capture_providers.dart';
import 'package:integration_test/integration_test.dart';

import '../../test/database/tasks/task_test_support.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  group('14.7 iOS share-extension capture path', () {
    late TaskHarness h;
    late _FakeCapturePort port;

    setUp(() async {
      h = await TaskHarness.open();
      port = _FakeCapturePort();
    });
    tearDown(() async {
      await port.dispose();
      await h.close();
    });

    test(
      'reachable: an OS-delivered share intent commits one durable task',
      () async {
        final ProviderContainer container = ProviderContainer(
          overrides: <Override>[
            activeProfileProvider.overrideWithValue(h.profileId),
            quickCaptureAreaProvider.overrideWithValue(h.lifeAreaId),
            taskCommandServiceProvider.overrideWith((Ref ref) => h.service),
            appLockGateProvider.overrideWithValue(
              AppLockGate(elapsed: () => Duration.zero, configured: true)
                ..markUnlocked(),
            ),
            inboundCapturePortProvider.overrideWithValue(port),
          ],
        );
        addTearDown(container.dispose);

        // Keep the controller alive so it subscribes to the port.
        final ProviderSubscription<CaptureOutcome?> sub = container.listen(
          inboundCaptureControllerProvider,
          (_, _) {},
        );
        addTearDown(sub.close);

        port.add(
          const InboundCaptureRequest(
            source: CaptureSource.shareIntent,
            deliveryId: 'shared-e2e-1',
            sharedText: 'Follow up with Dana',
          ),
        );
        await pumpEventQueue();

        expect(
          container.read(inboundCaptureControllerProvider),
          isA<CaptureCommitted>(),
        );
        expect(
          await h.scalar(
            "SELECT COUNT(*) FROM tasks WHERE title = 'Follow up with Dana'",
          ),
          1,
        );
      },
    );
  });
}

final class _FakeCapturePort implements InboundCapturePort {
  final StreamController<InboundCaptureRequest> _controller =
      StreamController<InboundCaptureRequest>.broadcast();

  @override
  Stream<InboundCaptureRequest> get captures => _controller.stream;

  void add(InboundCaptureRequest request) => _controller.add(request);

  Future<void> dispose() => _controller.close();
}
