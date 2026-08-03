import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/navigation/forge_destination.dart';
import 'package:forge/core/ui/icons/forge_icon_token.dart';

/// Semantic icon-token invariants (`UXR-TKN-010`).
///
/// Feature code requests meanings, not glyph classes, and every navigation
/// destination / toggleable control exposes a *distinct* outlined-unselected /
/// filled-selected pair — no token reuses one glyph for both states.
void main() {
  group('state-pair tokens expose a distinct outlined/filled pair', () {
    for (final ForgeIconToken token in ForgeIconToken.values.where(
      (ForgeIconToken t) => t.isStatePair,
    )) {
      test('${token.name} outlined != filled', () {
        expect(
          token.outlined,
          isNot(equals(token.filled)),
          reason:
              '${token.name} is a navigation/toggle token and must not reuse '
              'one glyph for both states (UXR-TKN-010)',
        );
        expect(token.fallback(selected: false), token.outlined);
        expect(token.fallback(selected: true), token.filled);
      });
    }
  });

  test('the More destination gained a distinct filled selected variant', () {
    // Regression for BASE-011 / UXR-TKN-010: previously reused more_horiz.
    const ForgeIconToken more = ForgeIconToken.more;
    expect(more.isStatePair, isTrue);
    expect(more.outlined, isNot(equals(more.filled)));
  });

  test('every navigation destination binds a state-pair icon token', () {
    for (final ForgeDestination destination in ForgeDestination.values) {
      expect(
        destination.iconToken.isStatePair,
        isTrue,
        reason:
            '${destination.name} must expose a distinct outlined/filled pair',
      );
    }
  });

  test('semantic tokens use unique meanings (no duplicate symbols)', () {
    final Set<String> symbols = <String>{};
    for (final ForgeIconToken token in ForgeIconToken.values) {
      expect(token.symbol, isNotEmpty);
      symbols.add(token.symbol);
    }
    expect(symbols.length, ForgeIconToken.values.length);
  });

  test(
    'property: fallback selection is deterministic and total over tokens/states',
    () {
      final List<ForgeIconToken> tokens = ForgeIconToken.values;
      for (int seed = 0; seed < 300; seed += 1) {
        final Random rng = Random(seed);
        final ForgeIconToken token = tokens[rng.nextInt(tokens.length)];
        final bool selected = rng.nextBool();
        final Object glyphA = token.fallback(selected: selected);
        final Object glyphB = token.fallback(selected: selected);
        // Deterministic: same input → same fallback glyph.
        expect(glyphA, glyphB);
        // Total: every token/state resolves to the expected variant.
        expect(glyphA, selected ? token.filled : token.outlined);
      }
    },
  );
}
