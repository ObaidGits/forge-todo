import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/forge_intensity.dart';
import 'package:forge/features/settings/application/appearance_preferences_store.dart';
import 'package:forge/features/settings/domain/appearance_preferences.dart';

/// Unit tests for the device-local appearance preference value and its
/// serialization (`G1`, `G2`).
///
/// The invariants that matter: the defaults are Forge's dark-first identity, the
/// codec round-trips every representable pair, and decoding is *total* — an
/// absent, truncated, or garbage payload can only ever return the defaults, and
/// one corrupt field never poisons the other.
void main() {
  group('AppearancePreferences', () {
    test('defaults are dark theme at Forge intensity', () {
      expect(AppearancePreferences.defaults.themeChoice, ForgeThemeChoice.dark);
      expect(AppearancePreferences.defaults.intensity, ForgeIntensity.forge);
      expect(AppearancePreferences.defaults.isDefault, isTrue);
    });

    test('withThemeChoice/withIntensity change one field only', () {
      const AppearancePreferences base = AppearancePreferences.defaults;
      final AppearancePreferences light = base.withThemeChoice(
        ForgeThemeChoice.light,
      );
      expect(light.themeChoice, ForgeThemeChoice.light);
      expect(light.intensity, base.intensity);

      final AppearancePreferences calm = base.withIntensity(
        ForgeIntensity.calm,
      );
      expect(calm.intensity, ForgeIntensity.calm);
      expect(calm.themeChoice, base.themeChoice);
    });

    test('value equality covers both fields', () {
      expect(
        const AppearancePreferences(
          themeChoice: ForgeThemeChoice.system,
          intensity: ForgeIntensity.calm,
        ),
        const AppearancePreferences(
          themeChoice: ForgeThemeChoice.system,
          intensity: ForgeIntensity.calm,
        ),
      );
      expect(
        AppearancePreferences.defaults.withIntensity(ForgeIntensity.calm),
        isNot(AppearancePreferences.defaults),
      );
    });
  });

  group('ForgeThemeChoice', () {
    test('the fallback is dark (Forge is dark-first)', () {
      expect(ForgeThemeChoice.fallback, ForgeThemeChoice.dark);
    });

    test('wire tokens round-trip and unknown tokens parse to null', () {
      for (final ForgeThemeChoice value in ForgeThemeChoice.values) {
        expect(ForgeThemeChoice.tryParse(value.wire), value);
      }
      expect(ForgeThemeChoice.tryParse(null), isNull);
      expect(ForgeThemeChoice.tryParse(''), isNull);
      expect(ForgeThemeChoice.tryParse('sepia'), isNull);
    });
  });

  group('AppearancePreferencesCodec', () {
    test('every representable pair round-trips', () {
      for (final ForgeThemeChoice theme in ForgeThemeChoice.values) {
        for (final ForgeIntensity intensity in ForgeIntensity.values) {
          final AppearancePreferences value = AppearancePreferences(
            themeChoice: theme,
            intensity: intensity,
          );
          expect(
            AppearancePreferencesCodec.decode(
              AppearancePreferencesCodec.encode(value),
            ),
            value,
            reason: 'round-trip failed for $value',
          );
        }
      }
    });

    test('absent or empty payloads decode to the defaults', () {
      expect(
        AppearancePreferencesCodec.decode(null),
        AppearancePreferences.defaults,
      );
      expect(
        AppearancePreferencesCodec.decode(''),
        AppearancePreferences.defaults,
      );
    });

    test('garbage payloads decode to the defaults instead of throwing', () {
      for (final String raw in <String>[
        'nonsense',
        ';;;;',
        'theme',
        '=',
        'theme=;intensity=',
        'theme=neon;intensity=blazing',
        '{"theme":"light"}',
      ]) {
        expect(
          AppearancePreferencesCodec.decode(raw),
          AppearancePreferences.defaults,
          reason: 'payload "$raw" must fail closed to the defaults',
        );
      }
    });

    test('one corrupt field does not poison the other', () {
      expect(
        AppearancePreferencesCodec.decode('theme=light;intensity=blazing'),
        const AppearancePreferences(
          themeChoice: ForgeThemeChoice.light,
          intensity: ForgeIntensity.forge,
        ),
      );
      expect(
        AppearancePreferencesCodec.decode('theme=neon;intensity=calm'),
        const AppearancePreferences(
          themeChoice: ForgeThemeChoice.dark,
          intensity: ForgeIntensity.calm,
        ),
      );
    });

    test('unknown extra fields are ignored (forward compatible)', () {
      expect(
        AppearancePreferencesCodec.decode(
          'theme=system;intensity=calm;futureField=42',
        ),
        const AppearancePreferences(
          themeChoice: ForgeThemeChoice.system,
          intensity: ForgeIntensity.calm,
        ),
      );
    });
  });

  group('InMemoryAppearancePreferencesStore', () {
    test(
      'a missing row loads the defaults, and saves are per profile',
      () async {
        final InMemoryAppearancePreferencesStore store =
            InMemoryAppearancePreferencesStore();
        final ProfileId a = ProfileId('profile-a');
        final ProfileId b = ProfileId('profile-b');

        expect(await store.load(a), AppearancePreferences.defaults);

        const AppearancePreferences calmLight = AppearancePreferences(
          themeChoice: ForgeThemeChoice.light,
          intensity: ForgeIntensity.calm,
        );
        await store.save(a, calmLight);

        expect(await store.load(a), calmLight);
        expect(await store.load(b), AppearancePreferences.defaults);
      },
    );
  });
}
