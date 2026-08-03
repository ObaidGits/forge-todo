/// The two Settings rows that control Forge's appearance: **Theme**
/// (Light / Dark / System, `G1`) and **Visual intensity** (Calm / Forge, `G2`).
///
/// Both rows live in the Settings hub's **Experience** category and follow the
/// hub's row anatomy: a leading icon, a title, an explanatory subtitle, and the
/// control itself. Each is a segmented button rather than a detail route because
/// the choice is a small closed set whose effect is immediately visible — the
/// whole app re-themes as you tap.
///
/// Every dimension comes from the typed Foundry tokens (`UXR-TKN-001`) and each
/// row honors the minimum interactive dimension (`NFR-A11Y-001`). The rows read
/// and write the app-level appearance providers; they own no storage.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/appearance/appearance_providers.dart';
import 'package:forge/core/ui/forge_intensity.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/settings/domain/appearance_preferences.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Theme control: Light / Dark / System (`G1`).
///
/// Dark is the Forge default. **System** hands the choice to the OS, so the app
/// follows the platform light/dark setting (including its high-contrast
/// variants) without further configuration.
final class ThemeModeSettingTile extends ConsumerWidget {
  const ThemeModeSettingTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final ForgeThemeChoice choice = ref
        .watch(appearancePreferencesProvider)
        .themeChoice;
    return _AppearanceRow(
      icon: Icons.brightness_6_outlined,
      title: l10n.settingsTheme,
      subtitle: l10n.settingsThemeSubtitle,
      control: SegmentedButton<ForgeThemeChoice>(
        showSelectedIcon: false,
        segments: <ButtonSegment<ForgeThemeChoice>>[
          ButtonSegment<ForgeThemeChoice>(
            value: ForgeThemeChoice.system,
            label: Text(l10n.settingsThemeSystem),
          ),
          ButtonSegment<ForgeThemeChoice>(
            value: ForgeThemeChoice.light,
            label: Text(l10n.settingsThemeLight),
          ),
          ButtonSegment<ForgeThemeChoice>(
            value: ForgeThemeChoice.dark,
            label: Text(l10n.settingsThemeDark),
          ),
        ],
        selected: <ForgeThemeChoice>{choice},
        onSelectionChanged: (Set<ForgeThemeChoice> selection) => unawaited(
          ref
              .read(appearancePreferencesProvider.notifier)
              .selectThemeChoice(selection.single),
        ),
      ),
    );
  }
}

/// Visual intensity control: Calm / Forge (`G2`).
///
/// **Forge** (the default) keeps the ember glow and the motion/flare that give
/// the app its identity. **Calm** turns the decorative half off — no glow, no
/// decorative motion — while keeping the essential transitions that make the
/// interface legible.
///
/// The row also states, honestly, that the device's own reduced-motion setting
/// is always respected: Calm is an additional choice on top of that
/// accessibility signal, never a substitute for it.
final class VisualIntensitySettingTile extends ConsumerWidget {
  const VisualIntensitySettingTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final ForgeIntensity intensity = ref
        .watch(appearancePreferencesProvider)
        .intensity;
    return _AppearanceRow(
      icon: Icons.local_fire_department_outlined,
      title: l10n.settingsIntensity,
      subtitle: l10n.settingsIntensitySubtitle,
      footnote: l10n.settingsIntensityReducedMotionNote,
      control: SegmentedButton<ForgeIntensity>(
        showSelectedIcon: false,
        segments: <ButtonSegment<ForgeIntensity>>[
          ButtonSegment<ForgeIntensity>(
            value: ForgeIntensity.calm,
            label: Text(l10n.settingsIntensityCalm),
          ),
          ButtonSegment<ForgeIntensity>(
            value: ForgeIntensity.forge,
            label: Text(l10n.settingsIntensityForge),
          ),
        ],
        selected: <ForgeIntensity>{intensity},
        onSelectionChanged: (Set<ForgeIntensity> selection) => unawaited(
          ref
              .read(appearancePreferencesProvider.notifier)
              .selectIntensity(selection.single),
        ),
      ),
    );
  }
}

/// Shared anatomy for an appearance row: icon + title + explanation, then the
/// control on its own line so a three-segment button never crowds the label on
/// compact widths.
final class _AppearanceRow extends StatelessWidget {
  const _AppearanceRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.control,
    this.footnote,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String? footnote;
  final Widget control;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final String? footnote = this.footnote;
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: ForgeSizes.minimumInteractiveDimension,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: ForgeSpacing.md,
          vertical: ForgeSpacing.sm,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                ExcludeSemantics(
                  child: Icon(icon, color: colors.onSurfaceVariant),
                ),
                const SizedBox(width: ForgeSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(title, style: theme.textTheme.titleMedium),
                      Text(
                        subtitle,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                      if (footnote != null)
                        Text(
                          footnote,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: ForgeSpacing.sm),
            Align(alignment: AlignmentDirectional.centerStart, child: control),
          ],
        ),
      ),
    );
  }
}
