# Android home-screen widgets

The Android app widgets for the five V1 surfaces (R-WIDGET-001): Today Tasks,
Habit Checklist, Quick Note, Study/Focus countdown, Roadmap Progress.

Each provider renders ONLY from the redacted, versioned snapshot the app writes
into the private `forge_widgets` SharedPreferences container (R-WIDGET-002); it
never opens the encrypted database. Taps build a signed `forge://widget/intent`
deep link that the Dart bridge verifies before any command runs (R-WIDGET-003),
and the layouts honour redacted/stale state honestly (R-WIDGET-003/004).

## Files

- `WidgetContract.kt` — mirror of the Dart `WidgetPlatformContract`.
- `WidgetSnapshot.kt` — snapshot model + version-safe JSON decode.
- `WidgetSharedStorage.kt` — the local-only SharedPreferences container.
- `WidgetIntentSigner.kt` — mirror of the keyed-hash intent signer.
- `WidgetDeepLinks.kt` — builds the `forge://widget/...` links.
- `ForgeAppWidgetProvider.kt` — shared rendering base (redaction/stale/rows).
- `SurfaceWidgetProviders.kt` — the five per-surface providers.
- `ForgeWidgetHostPlugin.kt` — the method-channel host that applies publishes.

Sizes are declared per provider in `res/xml/widget_*_info.xml` (Quick Note and
Study/Focus small; Today Tasks and Habit Checklist medium; Roadmap large).

## Device/CI follow-ups

- **MANUAL-WIDGET-ANDROID-RENDER** — run app-widget instrumentation on
  min/mid/latest emulators and a physical device for sizes, locked-privacy,
  stale snapshot, deep links, and check actions (task 11.4).
- **MANUAL-WIDGET-SECRET** — harden the shared bridge secret behind the Android
  keystore instead of SharedPreferences.

## MANUAL-WIDGET-SIGNER-CROSSCHECK — closed for Android

Signer agreement is no longer a device follow-up. `WidgetIntentSigner.kt` has no
Android imports, so `tool/widgets/check_signer_vectors.py` compiles it standalone
and **runs** it against the known-answer vectors in
`test/fixtures/widgets/widget_intent_signer_vectors.json`, using the Kotlin
compiler already present in the local Gradle cache. It is part of
`tool/quality.sh`.

That check earned its place immediately: it found that the **Dart** signer
rendered negative 64-bit lanes in signed form (`-1616e623805a029e`, 17
characters) while this `ULong` implementation renders `e9e919dc7fa5fd62`. Lane
hashes land negative about half the time, so the two platforms disagreed on
roughly half of all tags and every affected widget tap was rejected as a forgery.
No existing test caught it, because they all signed _and_ verified through the
same Dart code path. This side was correct; Dart was fixed to match.

When editing the signer, keep the accumulator `ULong` and keep the rendering
`padStart(16, '0')` lowercase hex. Regenerate the vectors with
`dart run tool/widgets/generate_signer_vectors.dart` only when the construction
itself is intentionally changed — on both platforms, in the same commit.

iOS is transcription-checked rather than executed by the same script, since no
Swift toolchain is assumed on the build host.
