/// A deterministic initials avatar for the account surface.
///
/// The account identity is rendered from the profile display name alone — no
/// remote image is fetched. That is a deliberate choice, not a limitation:
///
///  * Fetching a provider-hosted avatar (e.g. a Google `lh3` URL) would make the
///    app contact a third party on every paint of the header, turning an app
///    that boots with zero network egress into one that reports app-open times
///    to that provider.
///  * Provider avatar URLs rotate and expire, so a stored URL degrades into a
///    broken image over time.
///  * The display name is already the one identity field that travels between
///    devices (it is the mapped profile-metadata projection), so initials render
///    identically on every device with nothing extra to replicate.
///
/// The derived initials and the container hue are pure functions of the name, so
/// the same account always renders the same avatar without persisting anything.
library;

import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_tokens.dart';

/// Sizing and typography for [ForgeInitialsAvatar].
///
/// The diameters are component-specific dimensions with no spacing primitive,
/// matching the carve-out the other component token classes document.
abstract final class ForgeInitialsAvatarTokens {
  /// Diameter used inside an app-bar action, where the surrounding hit region
  /// already supplies the 48 dp target.
  static const double compactDiameter = 32;

  /// Diameter used where the avatar is the subject of its own block.
  static const double regularDiameter = 40;

  /// Ratio of glyph height to container diameter. Keeps the initials optically
  /// centred at both diameters without a second type token.
  static const double glyphRatio = 0.4;

  /// Border width drawn around the container so the avatar remains a discernible
  /// shape against a same-tone chrome plane, including in high contrast.
  static const double borderWidth = ForgeBorders.normal;
}

/// The initials derived from a display name, plus the palette slot they render
/// in. Pure value type so the derivation is unit-testable without a widget tree.
@immutable
final class ForgeInitials {
  const ForgeInitials({required this.text, required this.paletteSlot});

  /// Derives initials from [displayName].
  ///
  /// Takes the first letter of the first word and the first letter of the last
  /// word, giving two letters for a multi-word name and one for a single word.
  /// Word separators are any whitespace; leading/trailing whitespace and
  /// repeated separators are ignored. When [displayName] contains no letters or
  /// digits at all the result is [fallbackGlyph], because an empty avatar reads
  /// as a rendering fault rather than as "no name".
  factory ForgeInitials.fromDisplayName(String displayName) {
    final List<String> words = displayName
        .split(RegExp(r'\s+'))
        .where((String word) => word.isNotEmpty)
        .toList(growable: false);
    final StringBuffer buffer = StringBuffer();
    for (final String word in <String>[
      if (words.isNotEmpty) words.first,
      if (words.length > 1) words.last,
    ]) {
      final String? glyph = _firstMeaningfulGlyph(word);
      if (glyph != null) {
        buffer.write(glyph);
      }
    }
    final String text = buffer.isEmpty ? fallbackGlyph : buffer.toString();
    return ForgeInitials(
      text: text,
      paletteSlot: _paletteSlotFor(displayName.trim()),
    );
  }

  /// Rendered when a display name yields no usable glyph.
  static const String fallbackGlyph = '?';

  /// Number of distinct container hues the avatar rotates through.
  static const int paletteSlots = 6;

  /// One or two uppercase glyphs.
  final String text;

  /// A stable index in `[0, paletteSlots)` derived from the whole name, so two
  /// people with the same initials usually get different containers.
  final int paletteSlot;

  /// The first letter or digit of [word], uppercased, or null when it has none.
  ///
  /// Iterates runes rather than code units so a name whose first character is
  /// outside the BMP (e.g. an emoji) is not split into an unpaired surrogate.
  static String? _firstMeaningfulGlyph(String word) {
    for (final int rune in word.runes) {
      final String character = String.fromCharCode(rune);
      if (RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(character)) {
        return character.toUpperCase();
      }
    }
    return null;
  }

  static int _paletteSlotFor(String name) {
    if (name.isEmpty) {
      return 0;
    }
    // FNV-1a over the runes: stable across platforms and runs (unlike
    // `Object.hashCode`, which Dart does not guarantee between VM instances, so
    // a user's avatar colour would change between launches).
    int hash = 0x811c9dc5;
    for (final int rune in name.runes) {
      hash = (hash ^ rune) & 0xffffffff;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash % paletteSlots;
  }

  @override
  bool operator ==(Object other) =>
      other is ForgeInitials &&
      other.text == text &&
      other.paletteSlot == paletteSlot;

  @override
  int get hashCode => Object.hash(text, paletteSlot);
}

/// A circular avatar showing the initials derived from [displayName].
///
/// Never renders a network image. The initials are decorative in the
/// accessibility tree — the surrounding control supplies the real label — so a
/// screen reader announces the account, not two stray letters.
///
/// To show an account photo instead, wrap this in [ForgeAccountAvatar], which
/// resolves cached bytes and falls back to this widget.
final class ForgeInitialsAvatar extends StatelessWidget {
  const ForgeInitialsAvatar({
    required this.displayName,
    this.diameter = ForgeInitialsAvatarTokens.compactDiameter,
    super.key,
  });

  /// The profile display name the initials are derived from.
  final String displayName;

  /// Container diameter. Defaults to the app-bar (compact) size.
  final double diameter;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final bool highContrast = MediaQuery.highContrastOf(context);
    final ForgeInitials initials = ForgeInitials.fromDisplayName(displayName);
    // High contrast collapses the decorative palette to the deterministic
    // surface pair with a mandatory outline, matching `UXR-TKN-009`. Colour is
    // never a carrier of meaning here — it only distinguishes one account from
    // another — so removing it loses nothing.
    final (Color container, Color foreground) = highContrast
        ? (colors.surface, colors.onSurface)
        : _palette(colors, initials.paletteSlot);
    return SizedBox.square(
      dimension: diameter,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: container,
          shape: BoxShape.circle,
          border: Border.all(
            color: highContrast ? colors.onSurface : colors.outlineVariant,
            width: ForgeInitialsAvatarTokens.borderWidth,
          ),
        ),
        child: Center(
          child: ExcludeSemantics(
            child: Text(
              initials.text,
              // The glyph size is bound to the container, which does not scale
              // with text settings; scaling the glyph alone would overflow the
              // circle. The account name itself is rendered as real, scalable
              // text next to the avatar wherever space allows, so no
              // information is only available at a fixed size.
              textScaler: TextScaler.noScaling,
              style: theme.textTheme.labelLarge?.copyWith(
                color: foreground,
                fontWeight: FontWeight.w600,
                fontSize: diameter * ForgeInitialsAvatarTokens.glyphRatio,
                height: 1,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Maps a palette slot onto a theme container/foreground pair. Every pair is
  /// a generated [ColorScheme] role, so contrast is whatever the theme
  /// guarantees and no raw design value appears here.
  (Color, Color) _palette(ColorScheme colors, int slot) => switch (slot) {
    0 => (colors.primaryContainer, colors.onPrimaryContainer),
    1 => (colors.secondaryContainer, colors.onSecondaryContainer),
    2 => (colors.tertiaryContainer, colors.onTertiaryContainer),
    3 => (colors.surfaceContainerHighest, colors.onSurface),
    4 => (colors.primaryFixedDim, colors.onPrimaryFixedVariant),
    _ => (colors.secondaryFixedDim, colors.onSecondaryFixedVariant),
  };
}
