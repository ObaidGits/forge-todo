package app.forge.forge.widgets

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import es.antonborri.home_widget.HomeWidgetBackgroundWorker
import io.flutter.FlutterInjector

/**
 * Applies a widget tap **without opening the app** (R-WIDGET-003).
 *
 * ## What this replaces
 *
 * Every widget tap used to be a `PendingIntent.getActivity`, so ticking a task
 * cold-started Forge, animated a route change, and left the user looking at the
 * app they were trying to avoid opening. The habit widget's own description in
 * the launcher promised "tick today's habits off without opening Forge" — a
 * promise nothing in the code kept.
 *
 * A tap now broadcasts here instead. This receiver:
 *
 *  1. records the tapped row as **in flight** and re-renders the widget, so the
 *     user sees their tap land within a frame; and
 *  2. hands the signed link to a headless Flutter engine, which verifies it and
 *     commits through the normal command bus.
 *
 * ## What it deliberately does NOT do
 *
 * It does not decide anything. It does not open the database, check the
 * signature, or mutate a snapshot. The in-flight marker is not an optimistic
 * result — it renders as "working", never as "done" — because the write has not
 * committed yet and claiming otherwise is exactly the dishonesty the snapshot
 * contract exists to prevent. The authoritative render is the fresh snapshot the
 * app publishes after the command commits.
 *
 * Not exported: the only intents that reach it are the PendingIntents this app
 * created for its own widgets.
 */
class ForgeWidgetActionReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        val uri = intent.data ?: return
        if (uri.scheme != WidgetContract.DEEP_LINK_SCHEME ||
            uri.host != WidgetContract.DEEP_LINK_HOST
        ) {
            return
        }

        val surfaceWire = uri.getQueryParameter(WidgetContract.PARAM_SURFACE)
        val target = uri.getQueryParameter(WidgetContract.PARAM_TARGET)
        if (surfaceWire != null && target != null) {
            WidgetSharedStorage.writePendingAction(context, surfaceWire, target)
            SurfaceWidgetProviders.providerFor(surfaceWire)?.let { provider ->
                ForgeAppWidgetProvider.requestUpdate(context, provider)
            }
        }

        // Start the engine the same way the plugin's own receiver does, then
        // queue the tap. WorkManager runs the queue serially (APPEND), so two
        // fast taps commit in the order they were made.
        try {
            val loader = FlutterInjector.instance().flutterLoader()
            loader.startInitialization(context)
            loader.ensureInitializationComplete(context, null)
            HomeWidgetBackgroundWorker.enqueueWork(context, intent)
        } catch (error: Exception) {
            // A tap that cannot reach Dart must not crash the launcher's
            // process. Clear the in-flight marker so the row stops claiming to
            // be working on something that will never complete.
            if (surfaceWire != null) {
                WidgetSharedStorage.writePendingAction(context, surfaceWire, null)
                SurfaceWidgetProviders.providerFor(surfaceWire)?.let { provider ->
                    ForgeAppWidgetProvider.requestUpdate(context, provider)
                }
            }
        }
    }
}
