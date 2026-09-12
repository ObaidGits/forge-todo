/// The durable store port for per-surface widget preferences (R-WIDGET-001).
library;

import 'package:forge/core/domain/id.dart';
import 'package:forge/features/widgets/domain/widget_preferences.dart';

abstract interface class WidgetPreferencesStore {
  /// Loads the stored preferences, or [WidgetPreferences.defaults] when the
  /// profile has never set any.
  Future<WidgetPreferences> load(ProfileId profileId);

  Future<void> save(ProfileId profileId, WidgetPreferences prefs);
}

/// An in-memory store for tests and for a build with no database attached.
final class InMemoryWidgetPreferencesStore implements WidgetPreferencesStore {
  InMemoryWidgetPreferencesStore([this._current = WidgetPreferences.defaults]);

  WidgetPreferences _current;

  @override
  Future<WidgetPreferences> load(ProfileId profileId) async => _current;

  @override
  Future<void> save(ProfileId profileId, WidgetPreferences prefs) async {
    _current = prefs;
  }
}
