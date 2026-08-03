import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/features/sync/presentation/sync_providers.dart';
import 'package:go_router/go_router.dart';

/// The optional Account & sync Settings tile (R-SYNC-001/005/007).
///
/// Renders only when sync is enabled in this build (a backend is configured),
/// so the default local-first build shows nothing and is unchanged.
///
/// This widget is owned by the sync feature so the Settings hub embeds the
/// account-sync affordance without importing another feature's presentation —
/// the app router injects it into [SettingsScreen] as a composition slot
/// (design.md §4/§17).
final class AccountSyncSettingsTile extends ConsumerWidget {
  const AccountSyncSettingsTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bool enabled = ref.watch(syncEnabledProvider);
    if (!enabled) {
      return const SizedBox.shrink();
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: ForgeSizes.minimumInteractiveDimension,
      ),
      child: ListTile(
        leading: const Icon(Icons.cloud_sync_outlined),
        title: const Text('Account & sync'),
        subtitle: const Text(
          'Sign in to sync across devices (TLS, not end-to-end encrypted)',
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => context.push('/account-sync'),
      ),
    );
  }
}
