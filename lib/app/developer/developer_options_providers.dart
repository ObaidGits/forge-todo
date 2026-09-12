/// App-level Riverpod wiring for the device-local **developer options**
/// preference.
///
/// This is composition wiring, so it lives in the app layer: it binds the
/// settings feature's durable port ([DeveloperOptionsStore]) to any surface that
/// needs to know whether it may show technical detail. Keeping it here means the
/// sync, notification, and security screens can all read one flag without
/// importing another feature's presentation.
///
/// Seams and defaults, matching `appearance_providers.dart`:
///
///  * [developerOptionsStoreProvider] defaults to a volatile in-memory store, so
///    the app and every isolated widget test work before persistence is wired;
///    the composition root overrides it with the settings-table backed store.
///  * [developerOptionsProfileProvider] defaults to null. With no profile there
///    is nothing to load or save, so the controller holds
///    [DeveloperOptions.defaults] for the session.
///  * State is *synchronous* and starts OFF, then hydrates from disk on the next
///    microtask. Starting OFF is the safe direction: at worst a developer sees
///    one frame without codes, whereas starting ON would flash technical detail
///    at someone who never enabled it.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/settings/application/developer_options_store.dart';
import 'package:forge/features/settings/domain/developer_options.dart';

/// The profile the developer-options row belongs to, or null when no generation
/// is open yet. Overridden by the composition root.
final Provider<ProfileId?> developerOptionsProfileProvider =
    Provider<ProfileId?>((Ref ref) => null);

/// Durable developer-options store. Defaults to a volatile in-memory store; the
/// composition root overrides it with `SettingsDeveloperOptionsStore`.
final Provider<DeveloperOptionsStore> developerOptionsStoreProvider =
    Provider<DeveloperOptionsStore>(
      (Ref ref) => InMemoryDeveloperOptionsStore(),
    );

/// The live developer options. Read [developerOptionsEnabledProvider] for the
/// plain boolean; read this provider's notifier to change it.
final NotifierProvider<DeveloperOptionsController, DeveloperOptions>
developerOptionsProvider =
    NotifierProvider<DeveloperOptionsController, DeveloperOptions>(
      DeveloperOptionsController.new,
    );

/// Whether surfaces may show stable diagnostics codes and technical detail.
///
/// Every technical affordance reads THIS provider rather than checking a build
/// mode or a debug flag, so the answer is one user-owned setting instead of a
/// property of how the binary was compiled.
final Provider<bool> developerOptionsEnabledProvider = Provider<bool>(
  (Ref ref) => ref.watch(developerOptionsProvider).enabled,
);

/// Owns the device-local developer options: hydrates from the durable store on
/// build and writes every change straight back.
///
/// Holds no business rules. Persistence failures are swallowed: a preference
/// that cannot be written must never break the app, and the in-memory value
/// still applies for the session.
final class DeveloperOptionsController extends Notifier<DeveloperOptions> {
  bool _disposed = false;

  /// True once the user has explicitly chosen in this build, so a slower disk
  /// hydration can never clobber a fresh choice.
  bool _userChose = false;

  @override
  DeveloperOptions build() {
    _disposed = false;
    _userChose = false;
    ref.onDispose(() => _disposed = true);

    final DeveloperOptionsStore store = ref.watch(
      developerOptionsStoreProvider,
    );
    final ProfileId? profile = ref.watch(developerOptionsProfileProvider);
    if (profile != null) {
      unawaited(_hydrate(store, profile));
    }
    return DeveloperOptions.defaults;
  }

  Future<void> _hydrate(DeveloperOptionsStore store, ProfileId profile) async {
    DeveloperOptions loaded;
    try {
      loaded = await store.load(profile);
    } on Object {
      // An unreadable row keeps developer options OFF; the codec already decodes
      // a corrupt value to defaults, so this only covers I/O failure.
      return;
    }
    if (_disposed || _userChose || loaded == state) {
      return;
    }
    state = loaded;
  }

  /// Turns developer options on or off and persists the choice.
  Future<void> setEnabled(bool enabled) async {
    _userChose = true;
    final DeveloperOptions next = state.copyWith(enabled: enabled);
    if (next == state) {
      return;
    }
    state = next;
    final ProfileId? profile = ref.read(developerOptionsProfileProvider);
    if (profile == null) {
      return;
    }
    try {
      await ref.read(developerOptionsStoreProvider).save(profile, next);
    } on Object {
      // A preference that cannot be written must never break the app; the
      // in-memory value still applies for this session.
    }
  }
}
