/// Presentation-layer providers for the optional Supabase sync feature.
///
/// The default local-first build leaves [supabaseSyncServiceProvider] at its
/// safe `null` default, so the "Account & sync" surface renders an honest
/// "sync not configured" state and nothing else changes. When a backend is
/// configured (two dart-defines present) the composition root overrides the
/// provider with the constructed `SupabaseSyncService`, which implements the
/// application-layer [AccountSyncFacade] contract these providers expose — so
/// presentation never imports the Supabase infrastructure adapter directly.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/features/sync/application/account_sync_facade.dart';

/// The account/sync facade, or null when sync is disabled in this build.
final Provider<AccountSyncFacade?> supabaseSyncServiceProvider =
    Provider<AccountSyncFacade?>((Ref ref) => null);

/// Whether the optional sync feature is enabled (a facade is wired).
final Provider<bool> syncEnabledProvider = Provider<bool>(
  (Ref ref) => ref.watch(supabaseSyncServiceProvider) != null,
);
