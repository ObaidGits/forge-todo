/// Riverpod wiring for the session-local creation-area context (`UXR-CTX-002`,
/// `UXR-CTX-003`, `UXR-CTX-004`, `UXR-CTX-007`).
///
/// These providers expose the [CreationAreaContextStore] and the resolution it
/// performs to the capture/creation surfaces. Two deliberate design choices
/// keep the Life Area context contract honest:
///
///  * The store is exposed to creation surfaces as its two narrow capability
///    interfaces ([creationAreaSelectionSinkProvider],
///    [creationAreaResolverProvider]). No list-filter provider depends on
///    either — filters therefore cannot read or mutate the creation context
///    (`UXR-CTX-003`).
///  * [lifeAreaValidityProvider] derives "valid, non-archived" from the live
///    Life Area list. It fails closed: while the list is loading, empty, or
///    errored, *no* id is valid, so resolution falls back to Personal
///    (`UXR-CTX-007`).
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/areas/application/life_area_query_service.dart';
import 'package:forge/features/areas/presentation/area_providers.dart';
import 'package:forge/features/redesign/application/creation_area_context_store.dart';
import 'package:forge/features/redesign/domain/creation_area_context.dart';

/// The app-session creation-area context store. One instance per container,
/// alive for the app session; overridable in tests and the composition root.
final Provider<CreationAreaContextStore> creationAreaContextStoreProvider =
    Provider<CreationAreaContextStore>((Ref ref) => creationAreaContextSession);

/// The creation-surface write capability (`UXR-CTX-003`).
///
/// Only creation surfaces read this to record an explicit selection or clear
/// the session; list filters never depend on it.
final Provider<CreationAreaSelectionSink> creationAreaSelectionSinkProvider =
    Provider<CreationAreaSelectionSink>(
      (Ref ref) => ref.watch(creationAreaContextStoreProvider),
    );

/// The capture-surface read capability (`UXR-CTX-003`).
final Provider<CreationAreaResolver> creationAreaResolverProvider =
    Provider<CreationAreaResolver>(
      (Ref ref) => ref.watch(creationAreaContextStoreProvider),
    );

/// Whether a Life Area id currently refers to a valid, non-archived area
/// (`UXR-CTX-004`).
///
/// Derived from the live [lifeAreaListProvider]. It fails closed: any state
/// other than a loaded list (loading, error, or the areas stack being unwired)
/// treats every id as invalid, so creation resolves to Personal and views fall
/// back to All Areas (`UXR-CTX-007`).
final Provider<LifeAreaValidity> lifeAreaValidityProvider =
    Provider<LifeAreaValidity>((Ref ref) {
      final List<LifeAreaSummary> areas =
          ref.watch(lifeAreaListProvider).asData?.value ??
          const <LifeAreaSummary>[];
      final Set<String> validIds = <String>{
        for (final LifeAreaSummary area in areas)
          if (!area.isArchived) area.id.value,
      };
      return (LifeAreaId areaId) => validIds.contains(areaId.value);
    });

/// The creation area resolved for a context-free creation surface such as the
/// global Quick Capture — i.e. with no parent-owned area and no in-draft
/// selection, so precedence reduces to session `creationAreaId` → Personal
/// (`UXR-CTX-003`).
///
/// Surfaces that carry a parent or in-draft area call
/// [CreationAreaResolver.resolve] directly with those candidates.
final Provider<CreationAreaContext> resolvedCreationAreaProvider =
    Provider<CreationAreaContext>((Ref ref) {
      final CreationAreaResolver resolver = ref.watch(
        creationAreaResolverProvider,
      );
      final LifeAreaValidity isValid = ref.watch(lifeAreaValidityProvider);
      return resolver.resolve(isValidNonArchived: isValid);
    });
