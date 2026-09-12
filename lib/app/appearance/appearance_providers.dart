/// App-level Riverpod wiring for the two device-local appearance preferences:
/// **theme mode** (`G1`) and **visual intensity** (`G2`).
///
/// This is composition wiring, so it lives in the app layer: it binds the
/// settings feature's durable preference port
/// ([AppearancePreferencesStore]) to the widgets that need the resolved values —
/// every `MaterialApp` (for `themeMode`) and every widget that reads
/// [ForgeIntensity]. Keeping it here means the security and desktop shells can
/// theme themselves without importing another feature's presentation.
///
/// Seams and defaults:
///
///  * [appearancePreferencesStoreProvider] defaults to a volatile in-memory
///    store, so the app (and every isolated widget test) is fully usable before
///    persistence is wired. The composition root overrides it with the
///    settings-table backed store.
///  * [appearanceProfileProvider] defaults to null. With no profile there is
///    nothing to load or save, so the controller simply holds
///    [AppearancePreferences.defaults] in memory for the session.
///  * The state itself is *synchronous* and starts at the dark-first defaults,
///    then hydrates from disk on the next microtask. That keeps `themeMode` a
///    plain [ThemeMode] at every call site — no `AsyncValue` in the app shell —
///    at the cost of at most one frame at the default before a stored non-default
///    choice is applied.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/forge_intensity.dart';
import 'package:forge/features/settings/application/appearance_preferences_store.dart';
import 'package:forge/features/settings/domain/appearance_preferences.dart';

/// The profile the appearance preference row belongs to, or null when no
/// generation is open yet (in which case nothing is persisted). Overridden by
/// the composition root alongside the other per-feature profile seams.
final Provider<ProfileId?> appearanceProfileProvider = Provider<ProfileId?>(
  (Ref ref) => null,
);

/// Durable appearance preference store. Defaults to a volatile in-memory store
/// so the app is usable before persistence is wired; the composition root
/// overrides it with `SettingsAppearancePreferencesStore`.
final Provider<AppearancePreferencesStore> appearancePreferencesStoreProvider =
    Provider<AppearancePreferencesStore>(
      (Ref ref) => InMemoryAppearancePreferencesStore(),
    );

/// The live appearance preferences (`G1`, `G2`). Read
/// [forgeThemeModeProvider] / [forgeIntensityProvider] for the resolved values;
/// read this provider's notifier to change them.
final NotifierProvider<AppearanceController, AppearancePreferences>
appearancePreferencesProvider =
    NotifierProvider<AppearanceController, AppearancePreferences>(
      AppearanceController.new,
    );

/// The [ThemeMode] every `MaterialApp` binds its `themeMode` to (`G1`).
///
/// Default is [ThemeMode.dark] because Forge's identity is dark-first;
/// [ForgeThemeChoice.system] hands the decision to the OS, in which case
/// Flutter picks between the app's `theme` and `darkTheme` (and their
/// high-contrast variants) as usual.
final Provider<ThemeMode> forgeThemeModeProvider = Provider<ThemeMode>((
  Ref ref,
) {
  final ForgeThemeChoice choice = ref
      .watch(appearancePreferencesProvider)
      .themeChoice;
  return switch (choice) {
    ForgeThemeChoice.system => ThemeMode.system,
    ForgeThemeChoice.light => ThemeMode.light,
    ForgeThemeChoice.dark => ThemeMode.dark,
  };
});

/// The chosen visual intensity (`G2`). Widgets normally read the resolved
/// [ForgeIntensityResolution] from [ForgeIntensityScope] instead, so the OS
/// reduce-motion setting is folded in; this provider is the source that
/// [ForgeIntensityHost] publishes into the widget tree.
final Provider<ForgeIntensity> forgeIntensityProvider =
    Provider<ForgeIntensity>(
      (Ref ref) => ref.watch(appearancePreferencesProvider).intensity,
    );

/// Owns the device-local appearance preferences: hydrates them from the durable
/// store on build and writes every user change straight back (`G1`, `G2`).
///
/// It holds no business rules. Persistence failures are swallowed: a preference
/// that cannot be written must never break the app, and the in-memory value
/// still applies for the session.
final class AppearanceController extends Notifier<AppearancePreferences> {
  bool _disposed = false;

  /// True once the user has explicitly chosen something in this build, so a
  /// slower disk hydration can never clobber a fresh choice.
  bool _userChose = false;

  @override
  AppearancePreferences build() {
    _disposed = false;
    _userChose = false;
    ref.onDispose(() => _disposed = true);

    final AppearancePreferencesStore store = ref.watch(
      appearancePreferencesStoreProvider,
    );
    final ProfileId? profile = ref.watch(appearanceProfileProvider);
    if (profile != null) {
      unawaited(_hydrate(store, profile));
    }
    return AppearancePreferences.defaults;
  }

  Future<void> _hydrate(
    AppearancePreferencesStore store,
    ProfileId profile,
  ) async {
    AppearancePreferences loaded;
    try {
      loaded = await store.load(profile);
    } on Object {
      // An unreadable row keeps the dark-first defaults; the codec already
      // decodes a corrupt value to defaults, so this only covers I/O failure.
      return;
    }
    if (_disposed || _userChose || loaded == state) {
      return;
    }
    state = loaded;
  }

  /// Applies and persists a new theme choice (`G1`).
  Future<void> selectThemeChoice(ForgeThemeChoice choice) =>
      _apply(state.withThemeChoice(choice));

  /// Applies and persists a new visual intensity (`G2`).
  /// Shows or hides the note editor's formatting toolbar.
  ///
  /// Rides on appearance preferences so the choice follows the user to their other
  /// devices; it is a UI-density preference, not a device capability.
  Future<void> setAdvancedNoteFormatting(bool enabled) =>
      _apply(state.copyWithAdvancedNoteFormatting(enabled));

  Future<void> selectIntensity(ForgeIntensity intensity) =>
      _apply(state.withIntensity(intensity));

  Future<void> _apply(AppearancePreferences next) async {
    _userChose = true;
    if (next == state) {
      return;
    }
    state = next;
    final ProfileId? profile = ref.read(appearanceProfileProvider);
    if (profile == null) {
      return;
    }
    try {
      await ref.read(appearancePreferencesStoreProvider).save(profile, next);
    } on Object {
      // Device-local preference: a failed write is not worth surfacing, and the
      // chosen value still applies for this session.
    }
  }
}

/// Publishes the chosen [ForgeIntensity] into the widget tree so any widget can
/// read the resolved intensity with [ForgeIntensityScope.resolve] (`G2`).
///
/// Install it above the `MaterialApp` that hosts a surface. Widgets below get
/// the user's Calm/Forge choice combined with the OS reduce-motion setting,
/// which is always respected independently.
final class ForgeIntensityHost extends ConsumerWidget {
  const ForgeIntensityHost({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) => ForgeIntensityScope(
    intensity: ref.watch(forgeIntensityProvider),
    child: child,
  );
}

/// Whether the note editor shows its formatting toolbar.
///
/// A narrow read so the editor rebuilds when this flips without also rebuilding
/// for a theme or intensity change.
final Provider<bool> advancedNoteFormattingProvider = Provider<bool>(
  (Ref ref) => ref.watch(
    appearancePreferencesProvider.select(
      (AppearancePreferences p) => p.advancedNoteFormatting,
    ),
  ),
);
