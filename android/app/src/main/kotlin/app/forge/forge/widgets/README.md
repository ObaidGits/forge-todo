# Android home-screen widgets

The Android app widgets for the five V1 surfaces (R-WIDGET-001): Today Tasks,
Habit Checklist, Quick Note, Study/Focus countdown, Roadmap Progress.

Each provider renders ONLY from the redacted, versioned snapshot the app writes
into the private shared preferences container (R-WIDGET-002); it never opens the
encrypted database. Taps build a signed `forge://widget/intent` deep link that is
verified before any command runs (R-WIDGET-003), and the layouts honour
redacted/stale/empty state honestly (R-WIDGET-003/004).

## Actions do not open the app

The single most important thing about this directory: a widget action is a
**broadcast**, not an activity launch.

```
tap  ->  PendingIntent.getBroadcast(ForgeWidgetActionReceiver)
     ->  mark the row in flight + re-render        (instant, native)
     ->  HomeWidgetBackgroundWorker               (WorkManager, APPEND)
     ->  headless Flutter engine
     ->  forgeWidgetBackgroundCallback (lib/main.dart)
     ->  WidgetLinkDispatcher.resolve -> ForgeWidgetBridge.execute
     ->  command bus -> commit -> publishAll -> widget re-renders
```

Every tap used to be `PendingIntent.getActivity`, so the only thing any widget
could do was cold-start Forge and change route. The habits widget's own launcher
description promised "tick today's habits off without opening Forge" while
nothing in the code delivered it.

Three declarations in `AndroidManifest.xml` make the path work, and each one is
silent when missing:

| Declaration | Missing means |
| --- | --- |
| `.widgets.ForgeWidgetActionReceiver` (`exported="false"`) | taps go nowhere |
| `es.antonborri.home_widget.HomeWidgetBackgroundReceiver` | engine never starts; the plugin ships an EMPTY manifest and contributes no receiver of its own |
| `HomeWidget.registerInteractivityCallback` on launch | the engine starts and finds no callback |

The in-flight marker is a **spinner, never a tick**. The write has not committed
when it is drawn, and the authoritative render is the snapshot published after
the command commits.

### When an action cannot run

The database is guarded by a file-based writer lock. If the app process is alive
and holding it, the headless isolate cannot open the store, the tap is dropped,
and the marker is cleared. That is the lock working, not a defect.

## Quick capture has no text field, and cannot

`RemoteViews` supports no editable view, so an Android widget cannot contain a
text box on any launcher at any API level. `QuickCaptureActivity` is the
substitute: a plain Android dialog (no Flutter engine, no route) in three modes.

- **write** — visible floating composer over the launcher.
- **voice** — `RecognizerIntent`; needs a window because recognition returns its
  result to an activity.
- **paste** — clipboard; needs a window because Android 10+ refuses
  `getPrimaryClip()` to a background process.

The last two run as `QuickCaptureSilentActivity`, the same class under a
transparent theme. Two manifest entries rather than one `setTheme` call because
window translucency is fixed when the window is constructed, before `onCreate`.

Captured text is staged in the app's private container under a random one-shot
key; the signed intent carries only that key. The user's words never travel
through a PendingIntent or the OS work queue, and a replayed intent finds the key
consumed.

## The focus clock is a Chronometer

`widget_focus_body.xml` uses `Chronometer` with `setChronometerCountDown`, so the
OS ticks it from a base timestamp: correct to the second with
`updatePeriodMillis="0"`, no broadcasts and no battery cost. The old surface
rendered remaining time as static text captured at publish time, which was wrong
a second later. A paused session shows a frozen `TextView` instead, because a
stopped Chronometer still reads as if it might resume by itself.

## Files

- `WidgetContract.kt` — mirror of the Dart `WidgetPlatformContract`.
- `WidgetSnapshot.kt` — snapshot model + version-safe JSON decode (v2).
- `WidgetSharedStorage.kt` — the local-only container: snapshots, secret, staged
  captures, in-flight markers.
- `WidgetIntentSigner.kt` — mirror of the keyed-hash intent signer.
- `WidgetDeepLinks.kt` — builds the `forge://widget/...` links.
- `ForgeAppWidgetProvider.kt` — shared rendering base: redaction, stale, empty
  state with a per-surface reason and action, size-derived row cap.
- `SurfaceWidgetProviders.kt` — the five per-surface providers + the wire→provider
  map.
- `ForgeWidgetActionReceiver.kt` — turns a tap into a headless commit.
- `QuickCaptureActivity.kt` — the three capture modes.
- `ForgeWidgetHostPlugin.kt` — the method-channel host that applies publishes.

Sizes are per provider in `res/xml/widget_*_info.xml`. Quick Note and Focus are
3x2, not the 2x1 they were: a 40dp widget cannot render a 48dp button or a 30sp
clock, so the launcher clipped both.

## Snapshot format v2

v2 added `countdown_counts_down` so the native side knows which way the clock
runs. `WidgetContract.SUPPORTED_SNAPSHOT_VERSION`, `WidgetSnapshot.currentVersion`
(Dart) and the decoders on both sides must agree; a payload with a higher version
decodes to null and the widget shows its neutral state rather than misreading
bytes.

## Device/CI follow-ups

- **MANUAL-WIDGET-ANDROID-RENDER** — run app-widget instrumentation on
  min/mid/latest emulators and a physical device for sizes, locked-privacy,
  stale snapshot, deep links, and check actions (task 11.4).
- **MANUAL-WIDGET-ANDROID-ACTIONS** — on a device, verify that a check tap, a
  focus start/pause/stop, and all three capture modes commit **without** Forge
  appearing, and that the in-flight spinner clears. Host tests cover the Dart
  handlers and the manifest wiring; they cannot prove the OS never brings the app
  forward.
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

The canonical payload deliberately did NOT change when the four new actions were
added, so the pinned vectors still apply: `action` is just a different string,
and capture text is staged out of band rather than added as a payload field.

iOS is transcription-checked rather than executed by the same script, since no
Swift toolchain is assumed on the build host.
