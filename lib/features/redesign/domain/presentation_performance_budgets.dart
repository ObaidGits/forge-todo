/// Presentation performance budgets for the Tranche A surfaces — Today, Tasks,
/// Search, and Notes (`UXR-PRF-001`, `UXR-PRF-002`; design.md "Frame and
/// latency budgets" / "No input delay").
///
/// These are **domain** timing values (product budgets the redesign must
/// *preserve, not regress*), not Forge Foundry *motion* tokens. The motion
/// vocabulary (`immediate`/`micro`/`content`/`spatial`/`milestone` in
/// `ForgeDurations`) governs animation timing and is the presentation layer's
/// concern; the values below are baseline product budgets that happen to be
/// expressed as [Duration]s.
///
/// They live in the domain layer (mirroring `capture_timing_constants.dart` and
/// `feedback_timing_constants.dart`) so the presentation-scoped token-discipline
/// guard (`UXR-TKN-001`) does not misread them as raw design literals, while the
/// presentation performance instrumentation references them by name. Per
/// `UXR-PRF-001` these budgets are owned by the Forge product baseline
/// (`NFR-PERF-003`, `NFR-PERF-006`); the redesign obligates itself to keep them,
/// never to redefine them.
library;

/// Today SHALL remain actionable within this budget on a **cold** start at the
/// reference profile with realistic data (`UXR-PRF-001`, `NFR-PERF-006`):
/// one and a half seconds from launch to an actionable Today surface.
const Duration kTodayColdActionableBudget = Duration(milliseconds: 1500);

/// Today SHALL remain actionable within this budget on a **warm** start
/// (already-resident process) at the reference profile with realistic data
/// (`UXR-PRF-001`, `NFR-PERF-006`): three hundred milliseconds.
const Duration kTodayWarmActionableBudget = Duration(milliseconds: 300);

/// The per-frame budget the redesign must preserve at the reference profile
/// (`UXR-PRF-001`, `NFR-PERF-003`): frame time SHALL meet **p99 ≤ 16.7 ms**
/// (one 60 Hz refresh interval), excluding OS stalls. Expressed in microseconds
/// so the 0.7 ms fraction is exact.
const Duration kFrameBudgetP99 = Duration(microseconds: 16700);

/// The percentile at which [kFrameBudgetP99] is evaluated (the 99th percentile
/// of measured frame durations, per `UXR-PRF-001`).
const double kFramePercentile = 0.99;

/// The percentile at which local common-query latency is evaluated
/// (`UXR-PRF-001`: "local common queries SHALL render within their existing p95
/// budget"). The absolute per-surface millisecond budgets are owned by the
/// Forge baseline and asserted by the per-surface query tripwires; this names
/// the percentile the presentation evidence uses consistently.
const double kCommonQueryPercentile = 0.95;
