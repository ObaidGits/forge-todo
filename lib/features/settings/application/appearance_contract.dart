/// The settings feature's published appearance contract.
///
/// [ForgeThemeChoice] and [AppearancePreferences] are authored in
/// `settings/domain/`, but other features legitimately need to read and set the
/// theme choice — the Today header carries a light/dark toggle, for instance.
///
/// A cross-feature import may only target a feature's `application/` layer or its
/// typed domain events, and that rule is right: reaching straight into another
/// feature's `domain/` couples callers to its internals, so every internal change
/// becomes everyone's change. Re-exporting the two types that *are* part of the
/// contract states plainly which pieces are public, and leaves the rest of
/// `settings/domain/` private.
///
/// This is deliberately a re-export rather than a duplicate enum. A parallel copy
/// would drift, and a drifted theme enum means a toggle that silently sets a value
/// the store cannot persist.
library;

export 'package:forge/features/settings/domain/appearance_preferences.dart'
    show AppearancePreferences, ForgeThemeChoice;
