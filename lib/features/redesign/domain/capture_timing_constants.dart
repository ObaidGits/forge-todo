/// Business-timing constants for the Quick Capture experience (`UXR-CAP-007`,
/// `UXR-CAP-010`, `UXR-FND-004`).
///
/// These are **domain** timing values (business rules about how long a capture
/// may take and how long the transient Undo notice stays actively visible), not
/// Forge Foundry *motion* tokens. The motion vocabulary
/// (`immediate`/`micro`/`content`/`spatial`/`milestone` in `ForgeDurations`)
/// governs animation timing and is the presentation layer's concern; the values
/// below are product/business rules that happen to be expressed as [Duration]s.
///
/// They live in the domain layer so the presentation-scoped token-discipline
/// guard (`UXR-TKN-001`) does not misread them as raw design literals, while the
/// presentation controllers reference them by name (keeping behavior identical).
library;

/// The warm title-only capture budget (`UXR-FND-004`): a warm title-only
/// capture should complete in under five seconds. `CaptureTiming` measures its
/// samples against this budget.
const Duration kWarmCaptureBudget = Duration(seconds: 5);

/// The active-visibility window of a transient capture Undo notice
/// (`UXR-CAP-007`): the notice stays actively visible for eight seconds, with
/// the countdown pausing while it (or an action) holds focus/hover/AT focus.
const Duration kCaptureUndoActiveVisibility = Duration(seconds: 8);

/// The countdown polling granularity for the transient Undo notice's
/// active-visibility timer. This is an implementation cadence for driving the
/// countdown, not a motion/animation token.
const Duration kCaptureUndoTickInterval = Duration(milliseconds: 200);
