import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/settings/portable_settings_writers.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/search/application/saved_filters_store.dart';
import 'package:forge/features/search/domain/saved_search_filter.dart';
import 'package:forge/features/search/domain/search_date_range.dart';

/// Durable [SavedFiltersStore] backed by the profile-owned `settings` table
/// (R-SEARCH-002, R-GEN-001).
///
/// Saved filters are a single area-free setting row keyed by [_settingKey],
/// serialized as a JSON array. They are local, non-sync preference data, so
/// they are written with a plain idempotent upsert in one transactional
/// statement rather than through the sync-eligible command bus; the active
/// local generation stays the source of truth and the value is fully
/// reconstructible on startup (mirrors the Today layout store).
final class SettingsSavedFiltersStore implements SavedFiltersStore {
  SettingsSavedFiltersStore(this._db, this._clock, {this.writer});

  final ForgeSchemaDatabase _db;
  final Clock _clock;

  /// How the row is persisted. Null keeps the original device-local upsert, so a
  /// build with no sync configured — and every test that constructs this store
  /// with two arguments — behaves exactly as before. The composition root supplies
  /// the replicating writer, which commits the row and its outbox entry in one
  /// transaction (R-SYNC-002).
  final PortableSettingsWriter? writer;

  static const String _settingKey = 'search.saved_filters.v1';

  /// The JSON payload schema version. v2 adds the R-SEARCH-006 dimensions
  /// (`tagIds`, `goalId`, `courseId`, `dateRange`) alongside the existing
  /// `query`/`types`. A v1 record (without those keys) decodes with the new
  /// dimensions defaulting to empty/null, preserving non-regression for filters
  /// saved before Wave 13. The value lives in the local `settings` row
  /// (`is_encrypted = 0`, non-sync), so this is not a replicated schema change.
  static const int _schemaVersion = 2;

  @override
  Future<List<SavedSearchFilter>> load(ProfileId profileId) async {
    final List<QueryRow> rows = await _db
        .customSelect(
          'SELECT value FROM settings WHERE profile_id = ? AND setting_key = ?',
          variables: <Variable<Object>>[
            Variable<String>(profileId.value),
            const Variable<String>(_settingKey),
          ],
        )
        .get();
    if (rows.isEmpty) {
      return const <SavedSearchFilter>[];
    }
    return _decode(rows.single.data['value'] as String?);
  }

  @override
  Future<void> save(
    ProfileId profileId,
    List<SavedSearchFilter> filters,
  ) async {
    await (writer ?? DirectPortableSettingsWriter(_db, _clock)).write(
      profileId: profileId,
      settingKey: _settingKey,
      schemaVersion: _schemaVersion,
      value: _encode(filters),
    );
  }

  static String _encode(List<SavedSearchFilter> filters) => jsonEncode(
    filters
        .map(
          (SavedSearchFilter f) => <String, Object?>{
            'id': f.id,
            'name': f.name,
            'query': f.query,
            'types': f.types.toList(growable: false),
            // R-SEARCH-006 dimensions. Emitted always; a v1 decoder simply
            // ignores unknown keys and this decoder tolerates their absence.
            'tagIds': f.tagIds.toList(growable: false),
            if (f.goalId != null) 'goalId': f.goalId,
            if (f.courseId != null) 'courseId': f.courseId,
            if (f.dateRange != null)
              'dateRange': <String, Object?>{
                'start': _encodeDate(f.dateRange!.start),
                'end': _encodeDate(f.dateRange!.end),
              },
          },
        )
        .toList(growable: false),
  );

  static List<SavedSearchFilter> _decode(String? value) {
    if (value == null || value.isEmpty) {
      return const <SavedSearchFilter>[];
    }
    final Object? decoded = jsonDecode(value);
    if (decoded is! List) {
      return const <SavedSearchFilter>[];
    }
    final List<SavedSearchFilter> filters = <SavedSearchFilter>[];
    for (final Object? entry in decoded) {
      if (entry is! Map) {
        continue;
      }
      final Object? id = entry['id'];
      final Object? name = entry['name'];
      final Object? query = entry['query'];
      if (id is! String || name is! String || query is! String) {
        continue;
      }
      final Object? rawTypes = entry['types'];
      final Set<String> types = rawTypes is List
          ? rawTypes.whereType<String>().toSet()
          : <String>{};
      // R-SEARCH-006 dimensions default to empty/null for a v1 record.
      final Object? rawTagIds = entry['tagIds'];
      final Set<String> tagIds = rawTagIds is List
          ? rawTagIds.whereType<String>().toSet()
          : <String>{};
      final Object? goalId = entry['goalId'];
      final Object? courseId = entry['courseId'];
      filters.add(
        SavedSearchFilter(
          id: id,
          name: name,
          query: query,
          types: types,
          tagIds: tagIds,
          goalId: goalId is String ? goalId : null,
          courseId: courseId is String ? courseId : null,
          dateRange: _decodeDateRange(entry['dateRange']),
        ),
      );
    }
    return filters;
  }

  /// Encodes a date range bound as a `yyyy-MM-dd` day string; only the calendar
  /// day is significant to the R-SEARCH-006 inclusive date filter.
  static String _encodeDate(DateTime d) {
    final DateTime u = d.toUtc();
    final String mm = u.month.toString().padLeft(2, '0');
    final String dd = u.day.toString().padLeft(2, '0');
    return '${u.year.toString().padLeft(4, '0')}-$mm-$dd';
  }

  static SearchDateRange? _decodeDateRange(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final DateTime? start = _decodeDate(raw['start']);
    final DateTime? end = _decodeDate(raw['end']);
    if (start == null || end == null) {
      return null;
    }
    return SearchDateRange(start: start, end: end);
  }

  static DateTime? _decodeDate(Object? raw) {
    if (raw is! String) {
      return null;
    }
    final DateTime? parsed = DateTime.tryParse(raw);
    if (parsed == null) {
      return null;
    }
    return DateTime.utc(parsed.year, parsed.month, parsed.day);
  }
}
