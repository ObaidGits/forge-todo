/// Business-timing constants for the Today surface (R-HOME-001, R-FOCUS-002).
///
/// These are **domain** timing values — product cadences that happen to be
/// expressed as [Duration]s — not Forge Foundry *motion* tokens. The motion
/// vocabulary (`immediate`/`micro`/`content`/`spatial`/`milestone` in
/// `ForgeDurations`) governs animation timing and is the presentation layer's
/// concern.
///
/// They live in the domain layer, mirroring `capture_timing_constants.dart` and
/// `feedback_timing_constants.dart`, so the presentation-scoped token-discipline
/// guard (`UXR-TKN-001`) does not misread them as raw design literals while the
/// presentation providers reference them by name.
library;

/// How often the Today focus slot recomputes its displayed elapsed time from the
/// running session's durable wall anchor (R-FOCUS-002).
///
/// One second is the granularity the value is *displayed* at (`mm:ss`), so a
/// faster tick would repaint without changing anything a user can see. It drives
/// a purely cosmetic recomputation: nothing is persisted, and no read is
/// re-issued against the database.
const Duration kFocusSlotTickInterval = Duration(seconds: 1);
