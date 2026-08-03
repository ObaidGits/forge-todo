/// Business-timing constants for the Tranche A save/sync/feedback hierarchy
/// (`UXR-FBK-001`, `UXR-A11Y-005`).
///
/// These are **domain** timing values (business rules about how editors
/// debounce autosave and how quickly repeated saves aggregate into a single
/// quiet status), not Forge Foundry *motion* tokens. The motion vocabulary
/// (`immediate`/`micro`/`content`/`spatial`/`milestone` in `ForgeDurations`)
/// governs animation timing and is the presentation layer's concern; the values
/// below are product/business rules that happen to be expressed as [Duration]s.
///
/// They live in the domain layer (mirroring
/// `capture_timing_constants.dart`) so the presentation-scoped token-discipline
/// guard (`UXR-TKN-001`) does not misread them as raw design literals, while the
/// presentation controllers reference them by name (keeping behavior identical).
library;

/// The debounce window before an idle edit flushes to its durable draft/journal
/// and the editor's quiet "Saving…"→"Saved" status settles. Editors reference
/// this so the save-status cadence is consistent across Tranche A surfaces
/// (`UXR-FBK-001`). Overridable via a provider so tests can pump
/// deterministically.
const Duration kAutosaveDebounce = Duration(milliseconds: 800);

/// The aggregation window from the save/sync feedback hierarchy: repeated
/// autosaves within this window collapse into a single quiet "Saved" status
/// update rather than a burst of announcements (`UXR-FBK-001`,
/// `UXR-A11Y-005`). Debouncing at [kAutosaveDebounce] keeps successive quiet
/// saves inside this window from emitting more than one status transition.
const Duration kSaveStatusAggregationWindow = Duration(seconds: 2);
