import receive_sharing_intent

/// The iOS Share Extension entry point for Forge quick capture
/// (task 14.7, R-SEARCH-004).
///
/// This target registers Forge as a share target for `public.text` and
/// `public.url` only (see `Info.plist` `NSExtensionActivationRule`), mirroring
/// the Android `ACTION_SEND` `text/plain` path. It carries NO custom UI and NO
/// domain logic: it defers entirely to `RSIShareViewController` from
/// `package:receive_sharing_intent`, which serializes the shared text/URL into
/// the shared App Group container and redirects into the host app.
///
/// The host app's `ShareIntentCapturePort` then turns that payload into an
/// idempotent `InboundCaptureRequest` (tagged `CaptureSource.shareIntent`,
/// trimmed content, stable content-derived `deliveryId`) which the plugin-free
/// `InboundCaptureService` validates and commits through the command bus. Empty,
/// malformed, or unsupported payloads produce no capture item, and a re-shared
/// payload folds into the same durable command id (R-GEN-005).
///
/// If you hit "No such module 'receive_sharing_intent'": in Xcode, move the
/// Runner target's `Embed Foundation Extension` build phase above `Thin Binary`.
final class ShareViewController: RSIShareViewController {
    /// Auto-redirect into the host app so the capture surfaces within 5 s.
    /// Returning the default keeps this extension a thin, UI-less relay.
    override func shouldAutoRedirect() -> Bool {
        return true
    }
}
