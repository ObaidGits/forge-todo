import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/security/presentation/pin_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// The optional app-lock (PIN) Settings tile (R-SEC-006).
///
/// It routes to the set or change surface depending on whether a PIN is already
/// configured. When no machine-backed vault is wired in this build the tile is
/// hidden so the local-first default is unchanged.
///
/// This widget is owned by the security feature so the Settings hub embeds the
/// PIN affordance without importing another feature's presentation — the app
/// router injects it into [SettingsScreen] as a composition slot (design.md
/// §4/§17).
final class AppLockSettingsTile extends ConsumerWidget {
  const AppLockSettingsTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final PinLockState lock = ref.watch(pinLockControllerProvider);
    if (lock.phase == PinLockPhase.unavailable) {
      return const SizedBox.shrink();
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: ForgeSizes.minimumInteractiveDimension,
      ),
      child: ListTile(
        leading: const Icon(Icons.lock_outline),
        title: Text(l10n.settingsAppLock),
        subtitle: Text(
          lock.isConfigured
              ? l10n.settingsAppLockSubtitleChange
              : l10n.settingsAppLockSubtitleSet,
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => context.push('/settings/app-lock'),
      ),
    );
  }
}
