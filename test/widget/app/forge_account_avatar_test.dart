import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/avatar_image_cache.dart';
import 'package:forge/core/ui/components/forge_account_avatar.dart';
import 'package:forge/core/ui/components/forge_initials_avatar.dart';
import 'package:forge/core/ui/forge_theme.dart';

/// A cache that answers from a fixed map and records what it was asked for.
final class _FakeCache implements AvatarImageCache {
  _FakeCache(this._bytes);

  final Map<String, Uint8List> _bytes;
  final List<String?> asked = <String?>[];

  @override
  Future<Uint8List?> load(String? url) async {
    asked.add(url);
    return url == null ? null : _bytes[url];
  }
}

/// A 1x1 transparent PNG — real bytes, so `Image.memory` genuinely decodes.
final Uint8List _png = Uint8List.fromList(<int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
]);

/// Widget coverage for the account avatar (R-SYNC-001).
///
/// The behaviours that matter are the ones that keep a decorative photo from
/// becoming a privacy or reliability problem:
///
///  * the widget never takes a URL to a network image — the only way in is the
///    cache, so a per-paint provider request is not expressible;
///  * initials are the steady state, not a placeholder: no URL, an uncached URL,
///    and undecodable bytes all render initials;
///  * signing out drops the photo immediately, so a signed-out device never shows
///    the face of an account it is no longer linked to.
void main() {
  Future<void> pump(
    WidgetTester tester, {
    required AvatarImageCache cache,
    String displayName = 'Obaid Khan',
    String? avatarUrl,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ForgeTheme.light(),
        home: Scaffold(
          body: ForgeAccountAvatar(
            displayName: displayName,
            cache: cache,
            avatarUrl: avatarUrl,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('initials are the steady state', () {
    testWidgets('no URL renders initials and asks the cache for nothing', (
      WidgetTester tester,
    ) async {
      final _FakeCache cache = _FakeCache(<String, Uint8List>{});
      await pump(tester, cache: cache);

      expect(find.byType(ForgeInitialsAvatar), findsOneWidget);
      expect(find.byType(Image), findsNothing);
      expect(cache.asked, isEmpty);
    });

    testWidgets('an uncached URL renders initials', (
      WidgetTester tester,
    ) async {
      // The ordinary case for a rotated or expired provider URL, which recurs
      // over the life of an install and must look intentional.
      final _FakeCache cache = _FakeCache(<String, Uint8List>{});
      await pump(
        tester,
        cache: cache,
        avatarUrl: 'https://cdn.example.test/gone.png',
      );

      expect(find.byType(ForgeInitialsAvatar), findsOneWidget);
      expect(find.byType(Image), findsNothing);
      expect(cache.asked, <String>['https://cdn.example.test/gone.png']);
    });

    testWidgets('the null cache renders initials and never fetches', (
      WidgetTester tester,
    ) async {
      // The default in every build with no cache wired: behaviour identical to
      // initials-only, never a fallback to a per-paint network fetch.
      await pump(
        tester,
        cache: const NullAvatarImageCache(),
        avatarUrl: 'https://cdn.example.test/a.png',
      );
      expect(find.byType(ForgeInitialsAvatar), findsOneWidget);
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('undecodable cached bytes fall back to initials', (
      WidgetTester tester,
    ) async {
      // A truncated write from an older build, or a filesystem fault. Flutter's
      // broken-image glyph would read as an app defect.
      final _FakeCache cache = _FakeCache(<String, Uint8List>{
        'https://cdn.example.test/bad.png': Uint8List.fromList(<int>[
          0x89,
          0x50,
          0x4E,
          0x47,
          0x00,
        ]),
      });
      await pump(
        tester,
        cache: cache,
        avatarUrl: 'https://cdn.example.test/bad.png',
      );
      await tester.pump();

      expect(find.byType(ForgeInitialsAvatar), findsOneWidget);
    });
  });

  group('a cached photo is shown', () {
    testWidgets('cached bytes render as an image, not initials', (
      WidgetTester tester,
    ) async {
      final _FakeCache cache = _FakeCache(<String, Uint8List>{
        'https://cdn.example.test/a.png': _png,
      });
      await pump(
        tester,
        cache: cache,
        avatarUrl: 'https://cdn.example.test/a.png',
      );

      expect(find.byType(Image), findsOneWidget);
      expect(find.byType(ForgeInitialsAvatar), findsNothing);
    });

    testWidgets('the image is clipped to a circle at the requested size', (
      WidgetTester tester,
    ) async {
      final _FakeCache cache = _FakeCache(<String, Uint8List>{
        'https://cdn.example.test/a.png': _png,
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: ForgeTheme.light(),
          home: Scaffold(
            body: ForgeAccountAvatar(
              displayName: 'Obaid Khan',
              cache: cache,
              avatarUrl: 'https://cdn.example.test/a.png',
              diameter: ForgeInitialsAvatarTokens.regularDiameter,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ClipOval), findsOneWidget);
      expect(
        tester.getSize(find.byType(ClipOval)),
        const Size(
          ForgeInitialsAvatarTokens.regularDiameter,
          ForgeInitialsAvatarTokens.regularDiameter,
        ),
      );
    });
  });

  group('the URL changing', () {
    testWidgets('clearing the URL drops the photo immediately', (
      WidgetTester tester,
    ) async {
      final _FakeCache cache = _FakeCache(<String, Uint8List>{
        'https://cdn.example.test/a.png': _png,
      });
      Widget host(String? url) => MaterialApp(
        theme: ForgeTheme.light(),
        home: Scaffold(
          body: ForgeAccountAvatar(
            displayName: 'Obaid Khan',
            cache: cache,
            avatarUrl: url,
          ),
        ),
      );

      await tester.pumpWidget(host('https://cdn.example.test/a.png'));
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsOneWidget);

      // The sign-out path. Continuing to show the account's face would
      // misrepresent the device as still linked.
      await tester.pumpWidget(host(null));
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsNothing);
      expect(find.byType(ForgeInitialsAvatar), findsOneWidget);
    });

    testWidgets('switching accounts does not keep the previous photo', (
      WidgetTester tester,
    ) async {
      final _FakeCache cache = _FakeCache(<String, Uint8List>{
        'https://cdn.example.test/a.png': _png,
      });
      Widget host(String url, String name) => MaterialApp(
        theme: ForgeTheme.light(),
        home: Scaffold(
          body: ForgeAccountAvatar(
            displayName: name,
            cache: cache,
            avatarUrl: url,
          ),
        ),
      );

      await tester.pumpWidget(
        host('https://cdn.example.test/a.png', 'Obaid Khan'),
      );
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsOneWidget);

      // A second account whose avatar is not cached: initials, not the first
      // account's face.
      await tester.pumpWidget(
        host('https://cdn.example.test/b.png', 'Zaid Ansari'),
      );
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsNothing);
      expect(find.byType(ForgeInitialsAvatar), findsOneWidget);
      expect(cache.asked, contains('https://cdn.example.test/b.png'));
    });
  });
}
