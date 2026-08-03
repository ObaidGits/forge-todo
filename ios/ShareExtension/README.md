# Forge iOS Share Extension

Registers Forge as an iOS **share target for text and web URLs** (task 14.7,
`R-SEARCH-004`), mirroring the Android `ACTION_SEND` `text/plain` filter in
`android/app/src/main/AndroidManifest.xml`.

A shared text/URL is handed to the host app through
`package:receive_sharing_intent`, consumed by the existing
`ShareIntentCapturePort` → `InboundCaptureService`, tagged
`CaptureSource.shareIntent` with trimmed content, and committed idempotently
through the command bus. The capture surfaces in the app within 5 s.

## Honest degradation (R-SEC-003 / R-SEC-005)

- The `NSExtensionActivationRule` in `Info.plist` supports **only** text and one
  web URL. Media, photos, movies, and files are intentionally unsupported, so
  Forge does not appear in the iOS share sheet for them.
- Empty, malformed, or unsupported payloads produce **no** capture item, no
  crash, and no user-visible error — every path in `ShareIntentCapturePort` is
  defensive and drops rather than throws.
- The shared string becomes the capture **content** (task title), never a
  protocol argument, so the deny-by-default `UriPolicy` is not tripped and a
  share cannot deep-link into a locked surface.
- If the session is locked the capture is withheld and re-delivered after
  unlock using the same `deliveryId` (`R-SEC-003`).

## Idempotency (R-GEN-005)

`ShareIntentCapturePort` derives a stable, content-hashed `deliveryId`; the same
shared payload maps to the same `defaultCaptureCommandId`, so re-delivery of the
same share (initial media + relaunch, or repeated shares) folds into a single
durable capture item.

## Files

- `ShareViewController.swift` — thin subclass of the plugin's
  `RSIShareViewController`; auto-redirects into the host app, no custom UI.
- `Info.plist` — `com.apple.share-services` extension point; text + web-URL
  activation rule only; shared `AppGroupId`.
- `Base.lproj/MainInterface.storyboard` — minimal storyboard whose initial view
  controller is `ShareViewController` (satisfies `NSExtensionMainStoryboard`).
- `ShareExtension.entitlements` — App Group `group.app.forge.forge.share`.

## Dart wiring (already complete — no Xcode required)

The Dart side is platform-agnostic and already wired in `lib/main.dart`
(`_MobileIntegration`): `ShareIntentCapturePort` is exposed through
`inboundCapturePortProvider`, and `InboundCaptureService` validates and commits
captures on both Android and iOS. No Dart changes are needed to enable iOS.

## MANUAL-SHARE-IOS-TARGET / -APPGROUP / -EMBEDORDER — applied, structurally verified

These sources used to compile **nowhere**: `project.pbxproj` contained zero
references to `ShareExtension`, so no amount of correct Swift or Dart could have
put Forge in the iOS share sheet — and nothing failed loudly to say so.

`tool/ios/add_app_extension_targets.py` now performs the edit Xcode would, and
`tool/ios/verify_app_extension_targets.py` checks it on every `tool/quality.sh`
run. Applied and asserted:

- the `ShareExtension` app-extension target with Debug/Release/Profile
  configurations at `IPHONEOS_DEPLOYMENT_TARGET = 13.0`, matching the Runner;
- `ShareViewController.swift` in the Sources phase and
  `Base.lproj/MainInterface.storyboard` in the **Resources** phase — a storyboard
  that nothing copies would fail `NSExtensionMainStoryboard` at runtime;
- `CODE_SIGN_ENTITLEMENTS = ShareExtension/ShareExtension.entitlements`, which is
  what carries the App Group (**MANUAL-SHARE-IOS-APPGROUP**). Without it the
  extension reads an empty container and the share silently never arrives;
- `SKIP_INSTALL = YES`, without which submission is rejected;
- `Embed Foundation Extensions` on the Runner, into PlugIns, ordered **above**
  `Thin Binary` (**MANUAL-SHARE-IOS-EMBEDORDER**) — the verifier asserts that
  ordering, since getting it wrong produces the
  "No such module 'receive_sharing_intent'" build error.

## Still genuinely manual

- **MANUAL-SHARE-IOS-SPM** — deliberately not attempted. `ShareViewController`
  subclasses `RSIShareViewController`, so this target must link the
  `receive_sharing_intent` product from the generated Flutter Swift package. That
  package (`ios/Flutter/ephemeral/Packages/FlutterGeneratedPluginSwiftPackage`) is
  regenerated per build and, on a Linux host, contains **no plugin products at
  all** — it is an empty stub. Adding a dependency on a product that does not
  exist would convert a missing link into a hard build failure, so it is left to
  Xcode where the real package exists.
- **Open the project in Xcode once.** No iOS SDK exists on the build host, so
  "structurally sound" is not "builds".
- **MANUAL-SHARE-IOS-E2E** — on a simulator and a physical device, share text and
  a URL from Safari/Notes into Forge and confirm exactly one capture item appears
  within 5 s; confirm media/file shares do not offer Forge; confirm a repeated
  share does not double-create (task 14.15 reachability matrix).
