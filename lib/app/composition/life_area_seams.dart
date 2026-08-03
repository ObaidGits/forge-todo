/// Composition seams for the Life Area stack, shared across features.
///
/// These four providers are **not** areas-presentation internals. They are
/// null-by-default seams that the composition root overrides once the encrypted
/// runtime is open, and more than one feature legitimately reads them — onboarding
/// has to confirm the default Life Areas were seeded before it can say the app is
/// ready (`R-GEN-002`, `UXR-SCR-010`).
///
/// ## Why they live here rather than in `features/areas/presentation/`
///
/// A cross-feature import may only target another feature's `application/` layer
/// or its typed domain events, and these are Riverpod providers — presentation
/// objects that cannot move into `application/`. Onboarding therefore had no
/// legal way to reach them, and reached anyway.
///
/// `lib/app/` is the correct home: it is the composition layer, it may depend on
/// any feature, and any feature may depend on it. Keeping the seams here says what
/// was already true — that they are wired by the app, not owned by one feature —
/// instead of leaving a boundary violation to express it.
///
/// The rest of `features/areas/presentation/` stays exactly where it is. Only the
/// seams that were already shared moved.
library;

import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/areas/application/life_area_command_service.dart';
import 'package:forge/features/areas/application/life_area_query_service.dart';

/// The active local profile, or null when no generation is open yet.
final Provider<ProfileId?> areasProfileProvider = Provider<ProfileId?>(
  (Ref ref) => null,
);

/// The areas feature's exported read contract. Null until wired.
final Provider<LifeAreaQueryService?> lifeAreaQueryServiceProvider =
    Provider<LifeAreaQueryService?>((Ref ref) => null);

/// The durable Life Area command contract. Null until wired.
final Provider<LifeAreaCommandService?> lifeAreaCommandServiceProvider =
    Provider<LifeAreaCommandService?>((Ref ref) => null);

/// Produces a fresh unique [CommandId] per durable command (R-GEN-005).
final Provider<CommandId Function()> areasCommandIdFactoryProvider =
    Provider<CommandId Function()>((Ref ref) => _defaultCommandId);

/// Whether the areas read stack is wired at all (used for the
/// empty/unavailable distinction in the UI).
final Provider<bool> areasConfiguredProvider = Provider<bool>((Ref ref) {
  return ref.watch(areasProfileProvider) != null &&
      ref.watch(lifeAreaQueryServiceProvider) != null;
});

final Random _random = Random();

/// Byte-for-byte the implementation this seam already had in
/// `features/areas/presentation/area_providers.dart`. Moving a seam must not
/// change the shape of a generated command id — receipts and replay detection key
/// off it (`R-GEN-005`).
CommandId _defaultCommandId() {
  final int micros = DateTime.now().toUtc().microsecondsSinceEpoch;
  final String salt = _random.nextInt(1 << 32).toRadixString(16);
  return CommandId('cmd-$micros-$salt');
}
