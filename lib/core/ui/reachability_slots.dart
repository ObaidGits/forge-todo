/// Composition seams for embedding another feature's reachability UI into a
/// detail surface without a cross-feature *presentation* import.
///
/// A feature detail screen (task/habit/workout/study/goal) declares an optional
/// slot of one of these builder shapes and renders it with the runtime entity
/// id it resolves. The single composition root that owns cross-feature wiring —
/// the app router (`lib/app/routing/app_router.dart`) — supplies the concrete
/// builder that constructs the owning feature's widget (reminders, backlinks).
/// When no builder is injected the slot collapses to nothing, so a screen built
/// in isolation (e.g. a unit test) stays honest and self-contained.
///
/// This keeps the dependency direction correct (app → features) and satisfies
/// the architecture-fitness rule that cross-feature imports target only
/// application contracts or domain events — a feature screen never imports
/// another feature's presentation (ARCHITECTURE.md, design.md §4/§17).
library;

import 'package:flutter/widgets.dart';

/// Builds the reminders entry affordance for the owner aggregate identified at
/// runtime by [ownerId] (R-NOTIFY-001). The owner *type* and allowed reminder
/// categories are fixed per surface and baked in by the composition root.
typedef ReminderEntrySlotBuilder = Widget Function(String ownerId);

/// Builds the note-backlinks panel for the entity identified at runtime by
/// [targetId] (R-NOTE-002). The canonical target *type* is fixed per surface
/// and baked in by the composition root.
typedef BacklinksSlotBuilder = Widget Function(String targetId);
