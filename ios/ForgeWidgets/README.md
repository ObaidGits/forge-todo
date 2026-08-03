# Forge WidgetKit extension

The iOS home-screen widgets for the five V1 surfaces (R-WIDGET-001): Today
Tasks, Habit Checklist, Quick Note, Study/Focus countdown, Roadmap Progress.

These sources render ONLY from the redacted, versioned snapshot the app writes
into the shared App Group container (R-WIDGET-002); they never open the
encrypted database. Taps build a signed `forge://widget/intent` deep link that
the Dart bridge verifies before any command runs (R-WIDGET-003), and the views
honour redacted/stale state honestly (R-WIDGET-003/004).

## Files

- `ForgeWidgetsContract.swift` — mirror of the Dart `WidgetPlatformContract`.
- `WidgetSnapshot.swift` — Codable snapshot model + version-safe App Group load.
- `WidgetIntentSigner.swift` — mirror of the keyed-hash intent signer.
- `WidgetDeepLinks.swift` — builds the `forge://widget/...` links.
- `ForgeWidgetProvider.swift` — `TimelineProvider` reading the snapshot.
- `ForgeWidgetViews.swift` — shared SwiftUI rendering (sizes/families).
- `ForgeWidgetBundle.swift` — `@main` bundle with the five widgets.
- `Info.plist`, `ForgeWidgets.entitlements` — extension config + App Group.

## MANUAL-WIDGET-IOS-TARGET — applied, structurally verified

These sources used to compile **nowhere**: `project.pbxproj` contained zero
references to `ForgeWidgets`, so no amount of correct Swift or Dart could have made
the iOS widgets exist.

`tool/ios/add_app_extension_targets.py` now performs the edit Xcode would — the
extension target, its three build phases, Debug/Release/Profile configurations, the
`wrapper.app-extension` product, and on the Runner side an `Embed App Extensions`
copy phase into PlugIns plus a target dependency. It is idempotent and reversible
(`git checkout ios/Runner.xcodeproj/project.pbxproj`).

`tool/ios/verify_app_extension_targets.py` checks the result and runs in
`tool/quality.sh`. It asserts what is checkable without Xcode, which is where an
edit like this actually goes wrong:

- braces/parens balance and **every** object id resolves (a dangling id makes Xcode
  silently drop the target, or refuse to open the project);
- the app-extension object graph is complete and correctly linked, including
  `dstSubfolderSpec = 13` on the embed phase;
- every `.swift` file in this folder is in the Sources phase — a file on disk that
  nothing compiles is exactly the state this whole folder was in;
- `SKIP_INSTALL = YES` (absent, submission is rejected) and
  `CODE_SIGN_ENTITLEMENTS` (absent, the App Group is missing and the extension
  reads an empty container, rendering an empty widget with no error).

**Still required:** open the project in Xcode once. No iOS SDK exists on the build
host, so "structurally sound" is not "builds". Until that happens the iOS widgets
stay `unverified` in the platform matrix.

## Remaining device follow-ups

- **MANUAL-WIDGET-IOS-APPGROUP** — the App Group `group.app.forge.forge.widgets` is
  declared in both `Runner.entitlements` and `ForgeWidgets.entitlements`, and the
  extension's `CODE_SIGN_ENTITLEMENTS` now points at the latter. Confirming the
  capability is enabled on the signing profile is still a Developer-account step.
- **MANUAL-WIDGET-IOS-RENDER** — run WidgetKit snapshot/UI tests on a simulator and
  a physical device for each family, locked-privacy, stale, and deep-link cases
  (task 11.4).
