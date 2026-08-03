import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/home/domain/inbound_capture.dart';
import 'package:forge/features/home/infrastructure/share_intent_capture_port.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';

/// Verifies the mobile share-intent adapter (task 14.7, iOS Share Extension;
/// task 4.7, Android `ACTION_SEND`) maps inbound shared media into validated,
/// idempotent capture requests and degrades honestly for unsupported payloads.
///
/// The adapter is platform-agnostic: it consumes `receive_sharing_intent`
/// deliveries identically whether they originate from the Android
/// `text/plain` intent filter or the iOS `public.text`/`public.url` Share
/// Extension, so this suite exercises the exact code path the iOS extension
/// feeds.
///
/// **Validates: Requirements R-SEARCH-004, R-SEC-005, R-GEN-005**
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// Drives the adapter with a fixed set of initial deliveries (as the OS does
  /// when a share launches the app) and returns everything it emitted.
  Future<List<InboundCaptureRequest>> capturesFor(
    List<SharedMediaFile> initial,
  ) async {
    ReceiveSharingIntent.setMockValues(
      initialMedia: initial,
      mediaStream: const Stream<List<SharedMediaFile>>.empty(),
    );
    final ShareIntentCapturePort port = ShareIntentCapturePort();
    final List<InboundCaptureRequest> received = <InboundCaptureRequest>[];
    final StreamSubscription<InboundCaptureRequest> sub = port.captures.listen(
      received.add,
    );
    // Let the asynchronous initial-media drain complete.
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await sub.cancel();
    await port.dispose();
    return received;
  }

  SharedMediaFile text(String value) =>
      SharedMediaFile(path: value, type: SharedMediaType.text, message: value);

  SharedMediaFile url(String value) =>
      SharedMediaFile(path: value, type: SharedMediaType.url);

  group('supported text/URL shares become tagged captures', () {
    test('a shared text payload becomes one shareIntent capture', () async {
      final List<InboundCaptureRequest> got = await capturesFor(
        <SharedMediaFile>[text('Follow up with Dana')],
      );

      expect(got, hasLength(1));
      expect(got.single.source, CaptureSource.shareIntent);
      expect(got.single.sharedText, 'Follow up with Dana');
      expect(got.single.uri, isNull);
      expect(got.single.deliveryId, startsWith('share-'));
    });

    test('a shared web URL becomes one shareIntent capture', () async {
      final List<InboundCaptureRequest> got = await capturesFor(
        <SharedMediaFile>[url('https://example.com/article')],
      );

      expect(got, hasLength(1));
      expect(got.single.source, CaptureSource.shareIntent);
      expect(got.single.sharedText, 'https://example.com/article');
    });

    test('surrounding whitespace is trimmed from the content', () async {
      final List<InboundCaptureRequest> got = await capturesFor(
        <SharedMediaFile>[text('   Buy milk   ')],
      );

      expect(got.single.sharedText, 'Buy milk');
    });
  });

  group('honest degradation: unsupported/empty payloads are dropped', () {
    test('image, video, and file shares produce no capture', () async {
      final List<InboundCaptureRequest> got =
          await capturesFor(<SharedMediaFile>[
            SharedMediaFile(path: '/tmp/a.jpg', type: SharedMediaType.image),
            SharedMediaFile(path: '/tmp/b.mp4', type: SharedMediaType.video),
            SharedMediaFile(path: '/tmp/c.pdf', type: SharedMediaType.file),
          ]);

      expect(got, isEmpty);
    });

    test('empty and whitespace-only text shares produce no capture', () async {
      final List<InboundCaptureRequest> got = await capturesFor(
        <SharedMediaFile>[text(''), text('   \t\n  ')],
      );

      expect(got, isEmpty);
    });

    test('a mixed batch keeps only the valid text/URL entries', () async {
      final List<InboundCaptureRequest> got =
          await capturesFor(<SharedMediaFile>[
            SharedMediaFile(path: '/tmp/a.jpg', type: SharedMediaType.image),
            text('Keep me'),
            text('   '),
            url('https://example.com'),
          ]);

      expect(got.map((InboundCaptureRequest r) => r.sharedText), <String>[
        'Keep me',
        'https://example.com',
      ]);
    });
  });

  group('idempotency: stable content-derived delivery id (R-GEN-005)', () {
    test('the same content always yields the same deliveryId', () async {
      final List<InboundCaptureRequest> got = await capturesFor(
        <SharedMediaFile>[text('Recurring idea'), text('Recurring idea')],
      );

      expect(got, hasLength(2));
      expect(got[0].deliveryId, got[1].deliveryId);
    });

    test('distinct content yields distinct delivery ids', () async {
      final List<InboundCaptureRequest> got = await capturesFor(
        <SharedMediaFile>[text('First'), text('Second')],
      );

      expect(got[0].deliveryId, isNot(got[1].deliveryId));
    });
  });
}
