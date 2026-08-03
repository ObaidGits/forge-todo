# Settings

Feature boundary. Add code under `domain`, `application`, `infrastructure`, or `presentation` following `lib/features/README.md`.

## Appearance preferences (`G1`, `G2`)

Two device-local presentation preferences live here — **theme mode**
(Light / Dark / System) and **visual intensity** (Calm / Forge):

- `domain/appearance_preferences.dart` — the `AppearancePreferences` value and
  the `ForgeThemeChoice` enum. Defaults are dark theme at Forge intensity.
- `application/appearance_preferences_store.dart` — the persistence port, the
  total (never-throwing) codec, and an in-memory store used as the safe default.
- `infrastructure/settings_appearance_preferences_store.dart` — the durable store
  over one atomic whole-row upsert in the profile-owned `settings` table. Never
  synced, never networked; the two fields travel in the same row so a reader can
  never observe a half-written pair.
- `presentation/appearance_settings_tiles.dart` — the two rows shown in the
  Settings hub's **Experience** category.

The Riverpod wiring is app-level composition and lives in
`lib/app/appearance/appearance_providers.dart`, so the routed shell, the
full-screen PIN/Recovery shell, and the compact desktop widget can all bind
`themeMode` without importing another feature's presentation. The intensity enum
and its resolution against the OS reduced-motion setting live in
`lib/core/ui/forge_intensity.dart`.
