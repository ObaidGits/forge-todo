import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/components/forge_initials_avatar.dart';

/// Unit coverage for the initials derivation behind the account avatar.
///
/// The avatar renders the account identity from the display name alone — no
/// remote image is fetched — so this derivation is the whole identity surface and
/// has to behave on names that are not "Firstname Lastname".
void main() {
  group('initials derivation', () {
    test('takes the first and last word of a multi-word name', () {
      expect(ForgeInitials.fromDisplayName('Obaid Khan').text, 'OK');
    });

    test('skips middle words rather than growing past two glyphs', () {
      expect(
        ForgeInitials.fromDisplayName('Mohammad Obaid Ur Rahman Khan').text,
        'MK',
      );
    });

    test('yields a single glyph for a single-word name', () {
      expect(ForgeInitials.fromDisplayName('Obaid').text, 'O');
    });

    test('matches the seeded default profile name', () {
      // Bootstrap seeds 'You' as the display name on a fresh store, so this is
      // what a user who never renamed themselves actually sees.
      expect(ForgeInitials.fromDisplayName('You').text, 'Y');
    });

    test('ignores leading, trailing, and repeated whitespace', () {
      expect(ForgeInitials.fromDisplayName('  Obaid   Khan  ').text, 'OK');
    });

    test('uppercases lowercase input', () {
      expect(ForgeInitials.fromDisplayName('obaid khan').text, 'OK');
    });

    test('accepts digits as meaningful glyphs', () {
      expect(ForgeInitials.fromDisplayName('7 Sharks').text, '7S');
    });

    test('skips leading punctuation to find the first letter', () {
      expect(ForgeInitials.fromDisplayName('"Obaid" (Khan)').text, 'OK');
    });

    test('handles a non-Latin script', () {
      expect(ForgeInitials.fromDisplayName('उबैद खान').text, 'उख');
    });

    test('falls back to a placeholder when the name has no letter or digit', () {
      // An empty avatar reads as a rendering fault, so a visible placeholder is
      // the honest output here.
      expect(
        ForgeInitials.fromDisplayName('!!!').text,
        ForgeInitials.fallbackGlyph,
      );
      expect(
        ForgeInitials.fromDisplayName('   ').text,
        ForgeInitials.fallbackGlyph,
      );
      expect(
        ForgeInitials.fromDisplayName('').text,
        ForgeInitials.fallbackGlyph,
      );
    });

    test('does not split a name whose first character is outside the BMP', () {
      // Iterating code units instead of runes would emit an unpaired surrogate
      // here, which renders as a replacement glyph.
      final ForgeInitials initials = ForgeInitials.fromDisplayName('😀 Khan');
      expect(initials.text, 'K');
    });
  });

  group('palette slot', () {
    test('is stable for the same name', () {
      expect(
        ForgeInitials.fromDisplayName('Obaid Khan').paletteSlot,
        ForgeInitials.fromDisplayName('Obaid Khan').paletteSlot,
      );
    });

    test('is unaffected by surrounding whitespace', () {
      expect(
        ForgeInitials.fromDisplayName('  Obaid Khan ').paletteSlot,
        ForgeInitials.fromDisplayName('Obaid Khan').paletteSlot,
      );
    });

    test('always lands inside the palette range', () {
      const List<String> names = <String>[
        'You',
        'Obaid Khan',
        'A',
        'Zaid Ansari',
        'उबैद खान',
        '7 Sharks',
        '',
        'Ravi Kumar Sharma',
      ];
      for (final String name in names) {
        final int slot = ForgeInitials.fromDisplayName(name).paletteSlot;
        expect(
          slot,
          allOf(greaterThanOrEqualTo(0), lessThan(ForgeInitials.paletteSlots)),
          reason: 'slot for "$name" is out of range',
        );
      }
    });

    test('derives from the whole name, not just the initials', () {
      // Two names sharing initials are not *guaranteed* different slots — with
      // six slots collisions are expected — but the slot must depend on more
      // than the two glyphs, or every "O.K." in the world would look identical.
      final Set<int> slots =
          <String>[
                'Obaid Khan',
                'Omar Khan',
                'Owais Khatri',
                'Ojas Kapoor',
                'Oviya Karthik',
                'Osman Kaya',
                'Olga Kuznetsova',
              ]
              .map(
                (String name) =>
                    ForgeInitials.fromDisplayName(name).paletteSlot,
              )
              .toSet();
      expect(slots.length, greaterThan(1));
    });
  });
}
