import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/home/application/home_layout_store.dart';
import 'package:forge/features/home/domain/home_layout.dart';
import 'package:forge/features/home/domain/home_section.dart';

/// In-memory Today-layout store tests (R-HOME-002, R-GEN-001).
///
/// **Validates: Requirements R-HOME-002**
void main() {
  group('InMemoryHomeLayoutStore', () {
    test('load returns the default layout for an unknown profile', () async {
      final InMemoryHomeLayoutStore store = InMemoryHomeLayoutStore();
      final HomeLayout layout = await store.load(ProfileId('p1'));
      expect(layout.isDefault, isTrue);
    });

    test('save then load round-trips the stored layout', () async {
      final InMemoryHomeLayoutStore store = InMemoryHomeLayoutStore();
      final ProfileId profile = ProfileId('p1');
      final HomeLayout custom = HomeLayout.defaultLayout
          .moveUp(HomeSectionKind.progress)
          .hide(HomeSectionKind.focus);

      await store.save(profile, custom);
      final HomeLayout loaded = await store.load(profile);

      expect(loaded.order, custom.order);
      expect(loaded.hidden, custom.hidden);
      expect(loaded.isDefault, isFalse);
    });

    test('layouts are isolated per profile', () async {
      final InMemoryHomeLayoutStore store = InMemoryHomeLayoutStore();
      final ProfileId a = ProfileId('a');
      final ProfileId b = ProfileId('b');

      await store.save(a, HomeLayout.defaultLayout.hide(HomeSectionKind.focus));

      expect((await store.load(a)).isHidden(HomeSectionKind.focus), isTrue);
      expect((await store.load(b)).isDefault, isTrue);
    });
  });
}
