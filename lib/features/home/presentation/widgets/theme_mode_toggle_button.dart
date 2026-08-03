/// The home header's one-tap light/dark switch (`G1`).
///
/// Settings keeps the full three-option control (Light / Dark / **System**);
/// this button is the shortcut for the move people actually make from the home
/// surface — flipping between light and dark without leaving Today.
///
/// It is a small dedicated [ConsumerWidget] rather than a conversion of the
/// header itself, so the header stays a plain `StatelessWidget` and only this
/// leaf rebuilds when the preference changes.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/appearance/appearance_providers.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/settings/application/appearance_contract.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// A single-tap light/dark toggle for the home surface header (`G1`).
///
/// The tap flips whatever is *currently on screen*: with a stored
/// [ForgeThemeChoice.system] the effective brightness is resolved from the
/// platform, so tapping while following the OS moves the user to the explicit
/// opposite of what they can see — predictable rather than a no-op. **System**
/// itself is never removed; it stays reachable from the Settings control.
///
/// The icon and its tooltip both name the *action*, never the current state, and
/// the tooltip doubles as the accessible label. The icon carries no independent
/// semantics, and the button keeps the minimum interactive dimension
/// (`NFR-A11Y-001`, `UXR-TKN-006`).
final class ThemeModeToggleButton extends ConsumerWidget {
  const ThemeModeToggleButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final ForgeThemeChoice choice = ref
        .watch(appearancePreferencesProvider)
        .themeChoice;
    // What the user is actually looking at right now: the stored choice, or the
    // platform's setting when the choice defers to the OS.
    final bool isDark = switch (choice) {
      ForgeThemeChoice.dark => true,
      ForgeThemeChoice.light => false,
      ForgeThemeChoice.system =>
        MediaQuery.platformBrightnessOf(context) == Brightness.dark,
    };
    // The explicit opposite of what is on screen.
    final ForgeThemeChoice next = isDark
        ? ForgeThemeChoice.light
        : ForgeThemeChoice.dark;
    final String label = isDark
        ? l10n.homeThemeSwitchToLight
        : l10n.homeThemeSwitchToDark;

    return IconButton(
      tooltip: label,
      constraints: const BoxConstraints(
        minWidth: ForgeSizes.minimumInteractiveDimension,
        minHeight: ForgeSizes.minimumInteractiveDimension,
      ),
      icon: ExcludeSemantics(
        child: Icon(
          isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
        ),
      ),
      onPressed: () => unawaited(
        ref
            .read(appearancePreferencesProvider.notifier)
            .selectThemeChoice(next),
      ),
    );
  }
}
