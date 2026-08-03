import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/redesign/application/creation_area_context_store.dart';
import 'package:forge/features/redesign/domain/creation_area_context.dart';

/// Unit tests for the session-local creation-area context contract
/// (`UXR-CTX-001`, `UXR-CTX-003`, `UXR-CTX-004`, `UXR-CTX-006`, `UXR-CTX-007`).
///
/// **Validates: Requirements UXR-CTX-001, UXR-CTX-003, UXR-CTX-004, UXR-CTX-006,
/// UXR-CTX-007**
void main() {
  final LifeAreaId parentArea = LifeAreaId('area-parent');
  final LifeAreaId draftArea = LifeAreaId('area-draft');
  final LifeAreaId sessionArea = LifeAreaId('area-session');
  final LifeAreaId archivedArea = LifeAreaId('area-archived');
  final LifeAreaId deletedArea = LifeAreaId('area-deleted');

  // A validity predicate where the four "live" areas are valid and archived /
  // deleted ids are not (`UXR-CTX-004`).
  final Set<String> live = <String>{
    parentArea.value,
    draftArea.value,
    sessionArea.value,
  };
  bool isValid(LifeAreaId id) => live.contains(id.value);
  bool allValid(LifeAreaId id) => true;
  bool noneValid(LifeAreaId id) => false;

  group('CreationAreaContext.resolve precedence (UXR-CTX-003)', () {
    test('parent wins over draft, session, and Personal', () {
      final CreationAreaContext r = CreationAreaContext.resolve(
        isValidNonArchived: allValid,
        parentAreaId: parentArea,
        draftAreaId: draftArea,
        sessionExplicitAreaId: sessionArea,
      );
      expect(r.source, CreationAreaSource.parent);
      expect(r.areaId, parentArea);
      expect(r.hasResolvedArea, isTrue);
    });

    test('draft wins when there is no parent', () {
      final CreationAreaContext r = CreationAreaContext.resolve(
        isValidNonArchived: allValid,
        draftAreaId: draftArea,
        sessionExplicitAreaId: sessionArea,
      );
      expect(r.source, CreationAreaSource.draft);
      expect(r.areaId, draftArea);
    });

    test('session creationAreaId wins when there is no parent or draft', () {
      final CreationAreaContext r = CreationAreaContext.resolve(
        isValidNonArchived: allValid,
        sessionExplicitAreaId: sessionArea,
      );
      expect(r.source, CreationAreaSource.sessionExplicit);
      expect(r.areaId, sessionArea);
    });

    test('Personal fallback when nothing is supplied', () {
      final CreationAreaContext r = CreationAreaContext.resolve(
        isValidNonArchived: allValid,
      );
      expect(r, CreationAreaContext.personal);
      expect(r.isPersonalFallback, isTrue);
      expect(r.hasResolvedArea, isFalse);
      expect(r.areaId, isNull);
    });
  });

  group('archived / invalid candidates are skipped (UXR-CTX-004/006/007)', () {
    test('an archived parent falls through to a valid draft', () {
      final CreationAreaContext r = CreationAreaContext.resolve(
        isValidNonArchived: isValid,
        parentAreaId: archivedArea,
        draftAreaId: draftArea,
      );
      expect(r.source, CreationAreaSource.draft);
      expect(r.areaId, draftArea);
    });

    test(
      'a new record never inherits an archived area (falls to Personal)',
      () {
        final CreationAreaContext r = CreationAreaContext.resolve(
          isValidNonArchived: isValid,
          parentAreaId: archivedArea,
        );
        expect(r.isPersonalFallback, isTrue);
      },
    );

    test('all candidates invalid resolves to Personal', () {
      final CreationAreaContext r = CreationAreaContext.resolve(
        isValidNonArchived: noneValid,
        parentAreaId: parentArea,
        draftAreaId: draftArea,
        sessionExplicitAreaId: sessionArea,
      );
      expect(r.isPersonalFallback, isTrue);
      expect(r.areaId, isNull);
    });

    test('a deleted session id is skipped, valid parent still resolves', () {
      final CreationAreaContext r = CreationAreaContext.resolve(
        isValidNonArchived: isValid,
        parentAreaId: parentArea,
        sessionExplicitAreaId: deletedArea,
      );
      expect(r.source, CreationAreaSource.parent);
    });
  });

  group('CreationAreaContextStore session storage (UXR-CTX-004)', () {
    late CreationAreaContextStore store;

    setUp(() => store = CreationAreaContextStore());

    test('records a valid, non-archived explicit selection', () {
      store.recordExplicitSelection(sessionArea, isValidNonArchived: isValid);
      expect(store.sessionCreationAreaId, sessionArea);

      final CreationAreaContext r = store.resolve(isValidNonArchived: isValid);
      expect(r.source, CreationAreaSource.sessionExplicit);
      expect(r.areaId, sessionArea);
    });

    test('ignores an archived/invalid selection, keeping the prior value', () {
      store.recordExplicitSelection(sessionArea, isValidNonArchived: isValid);
      store.recordExplicitSelection(archivedArea, isValidNonArchived: isValid);
      expect(store.sessionCreationAreaId, sessionArea);
    });

    test(
      'resolve self-heals when the stored id becomes invalid mid-session',
      () {
        store.recordExplicitSelection(sessionArea, isValidNonArchived: isValid);
        expect(store.sessionCreationAreaId, sessionArea);

        // The area is deleted/archived: subsequent validity rejects it.
        final CreationAreaContext r = store.resolve(
          isValidNonArchived: noneValid,
        );
        expect(r.isPersonalFallback, isTrue);
        // The dead id was dropped from the session.
        expect(store.sessionCreationAreaId, isNull);
      },
    );

    test('clear() empties the session creationAreaId (session end)', () {
      store.recordExplicitSelection(sessionArea, isValidNonArchived: isValid);
      store.clear();
      expect(store.sessionCreationAreaId, isNull);
      expect(
        store.resolve(isValidNonArchived: isValid).isPersonalFallback,
        isTrue,
      );
    });

    test('a fresh store resolves to Personal before any selection', () {
      expect(
        store.resolve(isValidNonArchived: isValid).isPersonalFallback,
        isTrue,
      );
    });

    test(
      'parent/draft candidates still take precedence over the session id',
      () {
        store.recordExplicitSelection(sessionArea, isValidNonArchived: isValid);
        final CreationAreaContext r = store.resolve(
          isValidNonArchived: isValid,
          parentAreaId: parentArea,
          draftAreaId: draftArea,
        );
        expect(r.source, CreationAreaSource.parent);
      },
    );
  });

  group('list filters never mutate the creation context (UXR-CTX-003)', () {
    late CreationAreaContextStore store;

    setUp(() => store = CreationAreaContextStore());

    test('resolve (the read a capture surface performs) does not change the '
        'session id', () {
      store.recordExplicitSelection(sessionArea, isValidNonArchived: isValid);

      // A capture-side resolve for another surface must not mutate the stored
      // selection.
      store.resolve(isValidNonArchived: isValid, parentAreaId: parentArea);
      expect(store.sessionCreationAreaId, sessionArea);
    });

    test('the selection sink is the only mutator; the resolver interface '
        'exposes no write', () {
      // Structural guard: a list filter would only ever hold a
      // CreationAreaResolver (if anything), which has no mutation surface.
      final CreationAreaResolver resolver = store;
      resolver.resolve(isValidNonArchived: isValid);
      expect(store.sessionCreationAreaId, isNull);

      // Only the explicit creation-surface sink writes.
      final CreationAreaSelectionSink sink = store;
      sink.recordExplicitSelection(sessionArea, isValidNonArchived: isValid);
      expect(store.sessionCreationAreaId, sessionArea);
    });
  });
}
