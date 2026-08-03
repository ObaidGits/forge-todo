import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/features/redesign/application/pane_width_preferences_store.dart';
import 'package:forge/features/redesign/domain/pane_width_preferences.dart';

/// The pure, device-local pane width preferences model and its total,
/// fail-safe codec (`UXR-SHL-006`).
void main() {
  group('PaneWidthPreferences clamping', () {
    test('constructor clamps both widths into the pane-constant bounds', () {
      final PaneWidthPreferences low = PaneWidthPreferences(
        contextSidebar: -100,
        inspector: 0,
      );
      expect(low.contextSidebar, ForgePaneTokens.contextSidebarMin);
      expect(low.inspector, ForgePaneTokens.inspectorMin);

      final PaneWidthPreferences high = PaneWidthPreferences(
        contextSidebar: 5000,
        inspector: 5000,
      );
      expect(high.contextSidebar, ForgePaneTokens.contextSidebarMax);
      expect(high.inspector, ForgePaneTokens.inspectorMax);
    });

    test('defaults match the design defaults and report isDefault', () {
      expect(PaneWidthPreferences.defaults.contextSidebar, 240);
      expect(PaneWidthPreferences.defaults.inspector, 320);
      expect(PaneWidthPreferences.defaults.isDefault, isTrue);
    });

    test('withContextSidebar/withInspector clamp the new value', () {
      const PaneWidthPreferences base = PaneWidthPreferences.defaults;
      expect(base.withContextSidebar(1000).contextSidebar, 288);
      expect(base.withInspector(10).inspector, 288);
      expect(base.withContextSidebar(260).contextSidebar, 260);
    });

    test('reset restores the defaults', () {
      final PaneWidthPreferences custom = PaneWidthPreferences(
        contextSidebar: 280,
        inspector: 360,
      );
      expect(custom.isDefault, isFalse);
      expect(custom.reset(), PaneWidthPreferences.defaults);
    });
  });

  group('PaneWidthPreferencesCodec round-trip and fail-safety', () {
    test('encode/decode round-trips an in-range value', () {
      final PaneWidthPreferences original = PaneWidthPreferences(
        contextSidebar: 260,
        inspector: 360,
      );
      final PaneWidthPreferences decoded = PaneWidthPreferencesCodec.decode(
        PaneWidthPreferencesCodec.encode(original),
      );
      expect(decoded, original);
    });

    test('a null or empty payload decodes to the defaults', () {
      expect(
        PaneWidthPreferencesCodec.decode(null),
        PaneWidthPreferences.defaults,
      );
      expect(
        PaneWidthPreferencesCodec.decode(''),
        PaneWidthPreferences.defaults,
      );
    });

    test('a malformed payload decodes to the defaults without throwing', () {
      expect(
        PaneWidthPreferencesCodec.decode('\u0000{not=valid;;widths,,,'),
        PaneWidthPreferences.defaults,
      );
    });

    test('an out-of-range stored width is clamped on decode', () {
      final PaneWidthPreferences decoded = PaneWidthPreferencesCodec.decode(
        'context=9999;inspector=1',
      );
      expect(decoded.contextSidebar, ForgePaneTokens.contextSidebarMax);
      expect(decoded.inspector, ForgePaneTokens.inspectorMin);
    });

    test(
      'a partial payload keeps the present field and defaults the other',
      () {
        final PaneWidthPreferences decoded = PaneWidthPreferencesCodec.decode(
          'context=260',
        );
        expect(decoded.contextSidebar, 260);
        expect(decoded.inspector, PaneWidthPreferences.defaults.inspector);
      },
    );
  });

  group('InMemoryPaneWidthPreferencesStore', () {
    test(
      'missing preference resolves to the defaults; saved value round-trips',
      () async {
        final InMemoryPaneWidthPreferencesStore store =
            InMemoryPaneWidthPreferencesStore();
        final ProfileId profile = ProfileId('p1');
        expect(await store.load(profile), PaneWidthPreferences.defaults);

        final PaneWidthPreferences saved = PaneWidthPreferences(
          contextSidebar: 272,
          inspector: 344,
        );
        await store.save(profile, saved);
        expect(await store.load(profile), saved);
      },
    );
  });
}
