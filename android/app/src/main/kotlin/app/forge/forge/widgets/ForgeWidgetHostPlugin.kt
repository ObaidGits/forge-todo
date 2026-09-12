package app.forge.forge.widgets

import android.content.Context
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodChannel

/**
 * The Android side of the widget host method channel (task 11.2).
 *
 * Listens on [WidgetContract.HOST_CHANNEL] and applies the app's local-only
 * publishes to the shared container, then nudges the affected app widgets to
 * re-render. It only ever WRITES the redacted snapshot the app already built;
 * it performs no domain logic and never opens the encrypted database.
 */
class ForgeWidgetHostPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private var channel: MethodChannel? = null
    private var appContext: Context? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, WidgetContract.HOST_CHANNEL).also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        appContext = null
    }

    override fun onMethodCall(
        call: io.flutter.plugin.common.MethodCall,
        result: MethodChannel.Result,
    ) {
        val context = appContext
        if (context == null) {
            result.error("no_context", "Widget host is not attached", null)
            return
        }
        when (call.method) {
            WidgetContract.METHOD_PUBLISH -> {
                val surface = call.argument<String>(WidgetContract.PARAM_SURFACE)
                val payload = call.argument<String>("payload")
                if (surface == null || payload == null) {
                    result.error("bad_args", "surface and payload are required", null)
                    return
                }
                WidgetSharedStorage.writeSnapshot(context, surface, payload)
                refresh(context, surface)
                result.success(null)
            }

            WidgetContract.METHOD_CLEAR -> {
                val surface = call.argument<String>(WidgetContract.PARAM_SURFACE)
                if (surface == null) {
                    result.error("bad_args", "surface is required", null)
                    return
                }
                WidgetSharedStorage.clearSnapshot(context, surface)
                refresh(context, surface)
                result.success(null)
            }

            WidgetContract.METHOD_PUBLISH_SECRET -> {
                val secret = call.argument<String>("secret")
                if (secret == null) {
                    result.error("bad_args", "secret is required", null)
                    return
                }
                WidgetSharedStorage.writeSecret(context, secret)
                result.success(null)
            }

            WidgetContract.METHOD_TAKE_STAGED_CAPTURE -> {
                val key = call.argument<String>("key")
                if (key == null) {
                    result.error("bad_args", "key is required", null)
                    return
                }
                result.success(WidgetSharedStorage.takeStagedCapture(context, key))
            }

            WidgetContract.METHOD_SET_PENDING_ACTION -> {
                val surface = call.argument<String>(WidgetContract.PARAM_SURFACE)
                if (surface == null) {
                    result.error("bad_args", "surface is required", null)
                    return
                }
                WidgetSharedStorage.writePendingAction(
                    context,
                    surface,
                    call.argument<String>(WidgetContract.PARAM_TARGET),
                )
                refresh(context, surface)
                result.success(null)
            }

            else -> result.notImplemented()
        }
    }

    private fun refresh(context: Context, surfaceWire: String) {
        val provider = SurfaceWidgetProviders.providerFor(surfaceWire) ?: return
        ForgeAppWidgetProvider.requestUpdate(context, provider)
    }
}
