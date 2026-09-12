/// Composition seams for the Widgets screen (R-WIDGET-001).
///
/// Kept beside the screen in `app/` rather than in the widgets feature because
/// they bind a feature port to the active profile, which is composition-root
/// knowledge.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/widgets/application/widget_preferences_store.dart';
import 'package:forge/features/widgets/domain/widget_preferences.dart';
import 'package:forge/features/widgets/domain/widget_snapshot.dart';
import 'package:forge/features/widgets/domain/widget_snapshot_repository.dart';
import 'package:forge/features/widgets/domain/widget_surface.dart';
import 'package:forge/features/widgets/presentation/widget_providers.dart';

/// The last-published snapshot store, so the screen can preview exactly what the
/// native widget reads. Null until wired on a platform that hosts widgets.
final Provider<WidgetSnapshotRepository?> widgetSnapshotStoreProvider =
    Provider<WidgetSnapshotRepository?>((Ref ref) => null);

/// Whether this build has a working widget host.
///
/// Derived from the publisher rather than from the platform, because "Android"
/// and "the bridge is wired" are different facts and the screen must not offer a
/// refresh that would silently do nothing. A single narrow bool so a test can
/// exercise both states without building a whole publisher.
final Provider<bool> widgetHostAvailableProvider = Provider<bool>(
  (Ref ref) => ref.watch(widgetPublisherProvider) != null,
);

/// The durable per-surface preferences store. Null until wired.
final Provider<WidgetPreferencesStore?> widgetPreferencesStoreProvider =
    Provider<WidgetPreferencesStore?>((Ref ref) => null);

/// The published snapshot for [surface], or null when nothing has been published.
///
/// A null result is the state that makes a native widget show its "open Forge"
/// placeholder, so the screen reports it as "not published yet" rather than as an
/// empty widget — they look identical on the home screen but mean different
/// things.
final widgetSnapshotPreviewProvider = FutureProvider.autoDispose
    .family<WidgetSnapshot?, WidgetSurface>((
      Ref ref,
      WidgetSurface surface,
    ) async {
      final WidgetSnapshotRepository? store = ref.watch(
        widgetSnapshotStoreProvider,
      );
      if (store == null) {
        return null;
      }
      return store.load(surface);
    });

/// The current per-surface preferences, defaults until loaded.
final Provider<WidgetPreferences> widgetPreferencesProvider =
    Provider<WidgetPreferences>(
      (Ref ref) => ref.watch(widgetPreferencesControllerProvider),
    );

/// Owns the per-surface preferences and persists every change.
final NotifierProvider<WidgetPreferencesController, WidgetPreferences>
widgetPreferencesControllerProvider =
    NotifierProvider<WidgetPreferencesController, WidgetPreferences>(
      WidgetPreferencesController.new,
    );

final class WidgetPreferencesController extends Notifier<WidgetPreferences> {
  @override
  WidgetPreferences build() {
    // Start from defaults so the screen renders on the first frame, then adopt
    // the stored value when it arrives. A spinner over a preference that is
    // almost always the default would be worse than a one-frame default.
    final WidgetPreferencesStore? store = ref.watch(
      widgetPreferencesStoreProvider,
    );
    final ProfileId? profile = ref.watch(widgetProfileProvider);
    if (store != null && profile != null) {
      unawaited(_hydrate(store, profile));
    }
    return WidgetPreferences.defaults;
  }

  /// Loads the stored preferences and adopts them if they differ.
  ///
  /// Its own async method so the future is awaited rather than discarded, and a
  /// read failure leaves the defaults in place instead of surfacing an error on a
  /// screen the user opened to look at previews.
  Future<void> _hydrate(WidgetPreferencesStore store, ProfileId profile) async {
    try {
      final WidgetPreferences loaded = await store.load(profile);
      if (loaded != state) {
        state = loaded;
      }
    } on Object {
      // Defaults stand.
    }
  }

  /// Sets [surface]'s row limit and republishes so the change is visible on the
  /// home screen immediately, not at the next launch.
  Future<void> setRowLimit(WidgetSurface surface, int rows) async {
    final WidgetPreferences next = state.withRowLimit(surface, rows);
    if (next == state) {
      return;
    }
    state = next;
    final WidgetPreferencesStore? store = ref.read(
      widgetPreferencesStoreProvider,
    );
    final ProfileId? profile = ref.read(widgetProfileProvider);
    if (store == null || profile == null) {
      return;
    }
    try {
      await store.save(profile, next);
    } on Object {
      // A preference that could not be stored still applies to this session.
    }
  }
}
