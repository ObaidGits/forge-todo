package app.forge.forge.widgets

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.view.View
import android.widget.RemoteViews
import app.forge.forge.R

/**
 * Base home-screen widget provider for every Forge surface (R-WIDGET-001).
 *
 * A provider renders ONLY from the redacted, versioned shared snapshot the app
 * published (R-WIDGET-002); it never opens the encrypted database.
 *
 * ## What changed, and why it mattered
 *
 * Every tap used to be `PendingIntent.getActivity`, so the only thing any widget
 * could do was launch Forge. Ticking a task cold-started the app, changed route,
 * and left the user looking at the screen the widget was supposed to save them
 * from — the habit widget's own launcher description even promised "without
 * opening Forge", which nothing in the code delivered.
 *
 * Actions are now `PendingIntent.getBroadcast` to [ForgeWidgetActionReceiver],
 * which marks the row in flight and commits through a headless engine. Opening
 * the app is reserved for the two cases where it is genuinely the right answer:
 * reading a full list, and creating the first thing a surface needs.
 *
 * ## Honest state, per surface
 *
 * The snapshot's state is reported as it is (R-WIDGET-003/004):
 *
 *   * missing/undecodable -> "open Forge to fill this in" (a first-run state);
 *   * redacted            -> a privacy placeholder, no titles and no counts;
 *   * stale               -> an "out of date" badge beside the last good content;
 *   * empty               -> the SURFACE'S OWN reason plus the one action that
 *                            would fill it, instead of one shared blank line.
 *
 * ## Size
 *
 * The launcher decides the widget's height; the app cannot. So the row cap is
 * derived from the height the host reports ([rowsForHeight]) and recomputed in
 * [onAppWidgetOptionsChanged], rather than publishing a fixed count and letting
 * the launcher clip whatever does not fit.
 */
abstract class ForgeAppWidgetProvider : AppWidgetProvider() {

    /** The stable surface wire name this provider renders. */
    abstract val surfaceWire: String

    /** The action wire name for a row check tap, or null for read-only rows. */
    open val rowActionWire: String? = null

    /** The empty-state sentence for this surface. */
    protected abstract fun emptyMessageRes(): Int

    /**
     * The label of the empty-state action, or null when the surface has nothing
     * useful to offer. A button that leads nowhere is worse than no button.
     */
    protected open fun emptyActionRes(): Int? = null

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        for (appWidgetId in appWidgetIds) {
            appWidgetManager.updateAppWidget(
                appWidgetId,
                buildViews(context, rowsFor(appWidgetManager, appWidgetId)),
            )
        }
    }

    override fun onAppWidgetOptionsChanged(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetId: Int,
        newOptions: Bundle?,
    ) {
        super.onAppWidgetOptionsChanged(context, appWidgetManager, appWidgetId, newOptions)
        appWidgetManager.updateAppWidget(
            appWidgetId,
            buildViews(context, rowsFor(appWidgetManager, appWidgetId)),
        )
    }

    /** Renders the current snapshot into a RemoteViews tree. */
    fun buildViews(context: Context, maxRows: Int = DEFAULT_MAX_ROWS): RemoteViews {
        val views = RemoteViews(context.packageName, R.layout.widget_forge)
        views.setTextViewText(R.id.widget_title, context.getString(titleRes()))
        views.removeAllViews(R.id.widget_items)
        views.removeAllViews(R.id.widget_actions)
        views.setViewVisibility(R.id.widget_placeholder, View.GONE)
        views.setViewVisibility(R.id.widget_empty, View.GONE)
        views.setViewVisibility(R.id.widget_count, View.GONE)
        views.setViewVisibility(R.id.widget_stale_badge, View.GONE)

        // The header opens the surface in the app. That is the right action for
        // "show me all of this" and nothing else on the widget claims it.
        views.setOnClickPendingIntent(
            R.id.widget_root,
            openPendingIntent(context, WidgetDeepLinks.buildOpenUri(surfaceWire)),
        )

        val snapshot = WidgetSharedStorage.readSnapshot(context, surfaceWire)
        if (snapshot == null) {
            showPlaceholder(views, context.getString(R.string.widget_placeholder_open))
            return views
        }

        if (snapshot.isStaleAt(System.currentTimeMillis() * 1000L)) {
            views.setViewVisibility(R.id.widget_stale_badge, View.VISIBLE)
        }

        if (snapshot.redacted) {
            showPlaceholder(views, context.getString(R.string.widget_placeholder_locked))
            return views
        }

        if (snapshot.items.isEmpty()) {
            showEmptyState(context, views, snapshot)
            renderActions(context, views, snapshot)
            return views
        }

        if (snapshot.items.size > maxRows) {
            // The count is the honest way to show what does not fit. Silently
            // truncating told the user their list was shorter than it is.
            views.setTextViewText(R.id.widget_count, "${maxRows}/${snapshot.items.size}")
            views.setViewVisibility(R.id.widget_count, View.VISIBLE)
        }
        renderItems(context, views, snapshot, maxRows)
        renderActions(context, views, snapshot)
        return views
    }

    /** Default item rendering; surfaces may override for bespoke layouts. */
    protected open fun renderItems(
        context: Context,
        views: RemoteViews,
        snapshot: WidgetSnapshot,
        maxRows: Int,
    ) {
        val pending = WidgetSharedStorage.readPendingAction(context, surfaceWire)
        var requestCode = surfaceWire.hashCode()
        for (item in snapshot.items.take(maxRows)) {
            val row = RemoteViews(context.packageName, R.layout.widget_row)
            row.setTextViewText(R.id.widget_row_title, item.title)
            val subtitle = item.subtitle
                ?: item.countdownRemainingSeconds?.let { formatCountdown(it) }
            if (subtitle != null) {
                row.setTextViewText(R.id.widget_row_subtitle, subtitle)
                row.setViewVisibility(R.id.widget_row_subtitle, View.VISIBLE)
            } else {
                row.setViewVisibility(R.id.widget_row_subtitle, View.GONE)
            }

            val inFlight = pending != null && pending == item.id
            row.setViewVisibility(
                R.id.widget_row_pending,
                if (inFlight) View.VISIBLE else View.GONE,
            )
            row.setViewVisibility(
                R.id.widget_row_check,
                if (inFlight) View.INVISIBLE else View.VISIBLE,
            )
            row.setImageViewResource(
                R.id.widget_row_check,
                if (item.isComplete) R.drawable.ic_widget_check_on
                else R.drawable.ic_widget_check_off,
            )

            val actionWire = rowActionWire
            if (actionWire != null && !item.isComplete && !inFlight) {
                row.setOnClickPendingIntent(
                    R.id.widget_row_check,
                    actionPendingIntent(
                        context = context,
                        actionWire = actionWire,
                        profileId = snapshot.profileId,
                        targetEntityId = item.id,
                        requestCode = requestCode++,
                    ),
                )
            }
            // The row body opens that one item; only the check commits a write.
            row.setOnClickPendingIntent(
                R.id.widget_row_body,
                openPendingIntent(
                    context,
                    WidgetDeepLinks.buildOpenUri(surfaceWire),
                    requestCode++,
                ),
            )
            views.addView(R.id.widget_items, row)
        }
    }

    /**
     * Per-surface controls below the body. Empty by default: a surface with no
     * safe one-tap action shows none rather than a decorative one.
     */
    protected open fun renderActions(
        context: Context,
        views: RemoteViews,
        snapshot: WidgetSnapshot,
    ) = Unit

    protected fun showPlaceholder(views: RemoteViews, text: String) {
        views.setViewVisibility(R.id.widget_placeholder, View.VISIBLE)
        views.setTextViewText(R.id.widget_placeholder, text)
    }

    /** The surface's own reason for being empty, plus its one useful action. */
    protected open fun showEmptyState(
        context: Context,
        views: RemoteViews,
        snapshot: WidgetSnapshot,
    ) {
        views.setViewVisibility(R.id.widget_empty, View.VISIBLE)
        views.setTextViewText(
            R.id.widget_empty_message,
            context.getString(emptyMessageRes()),
        )
        val actionRes = emptyActionRes()
        if (actionRes == null) {
            views.setViewVisibility(R.id.widget_empty_action, View.GONE)
            return
        }
        views.setViewVisibility(R.id.widget_empty_action, View.VISIBLE)
        views.setTextViewText(R.id.widget_empty_action, context.getString(actionRes))
        views.setOnClickPendingIntent(
            R.id.widget_empty_action,
            emptyActionPendingIntent(context, snapshot),
        )
    }

    /**
     * What the empty-state button does. Opening the app is the default because
     * the usual empty state is "you have not created one of these yet", and
     * creating a goal is not a one-tap action a widget should fake.
     */
    protected open fun emptyActionPendingIntent(
        context: Context,
        snapshot: WidgetSnapshot,
    ): PendingIntent = openPendingIntent(
        context,
        WidgetDeepLinks.buildOpenUri(surfaceWire),
        surfaceWire.hashCode() + EMPTY_ACTION_REQUEST_OFFSET,
    )

    protected fun openPendingIntent(
        context: Context,
        uri: Uri,
        requestCode: Int = surfaceWire.hashCode(),
    ): PendingIntent {
        val intent = Intent(Intent.ACTION_VIEW, uri).apply {
            setPackage(context.packageName)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        return PendingIntent.getActivity(
            context,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    /**
     * A signed action delivered as a BROADCAST, so the tap commits without ever
     * starting an activity. This is the single change that turns the widgets from
     * shortcuts into controls.
     */
    protected fun actionPendingIntent(
        context: Context,
        actionWire: String,
        profileId: String,
        targetEntityId: String,
        requestCode: Int,
    ): PendingIntent {
        val uri = WidgetDeepLinks.buildActionUri(
            signer = requireSigner(context),
            actionWire = actionWire,
            surfaceWire = surfaceWire,
            profileId = profileId,
            targetEntityId = targetEntityId,
            issuedAtUtcMicros = System.currentTimeMillis() * 1000L,
        )
        val intent = Intent(context, ForgeWidgetActionReceiver::class.java).apply {
            data = uri
        }
        return PendingIntent.getBroadcast(
            context,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    /** A PendingIntent that starts one of the native capture surfaces. */
    protected fun capturePendingIntent(
        context: Context,
        mode: String,
        requestCode: Int,
    ): PendingIntent {
        val target = if (mode == QuickCaptureActivity.MODE_WRITE) {
            QuickCaptureActivity::class.java
        } else {
            QuickCaptureSilentActivity::class.java
        }
        val intent = Intent(context, target).apply {
            putExtra(QuickCaptureActivity.EXTRA_MODE, mode)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }
        return PendingIntent.getActivity(
            context,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    /**
     * The signer used to authenticate a tap. If no secret has been published
     * yet (app never unlocked since install), a benign placeholder secret is
     * used so the produced token simply fails verification and the app opens
     * to a locked/pending state instead of committing.
     */
    protected fun requireSigner(context: Context): WidgetIntentSigner {
        val secret = WidgetSharedStorage.readSecret(context)
            ?: "unavailable-widget-secret" // >=16 chars; will fail verification
        return WidgetIntentSigner(secret)
    }

    protected fun formatCountdown(remainingSeconds: Long): String {
        val clamped = if (remainingSeconds < 0) 0 else remainingSeconds
        val hours = clamped / 3600
        val minutes = (clamped % 3600) / 60
        val seconds = clamped % 60
        return if (hours > 0) {
            String.format("%d:%02d:%02d", hours, minutes, seconds)
        } else {
            String.format("%02d:%02d", minutes, seconds)
        }
    }

    protected abstract fun titleRes(): Int

    private fun rowsFor(manager: AppWidgetManager, appWidgetId: Int): Int {
        val options = manager.getAppWidgetOptions(appWidgetId)
        val minHeight = options?.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 0) ?: 0
        return rowsForHeight(minHeight)
    }

    companion object {
        /** Used when the host reports no usable height (some launchers do not). */
        const val DEFAULT_MAX_ROWS = 4

        private const val EMPTY_ACTION_REQUEST_OFFSET = 7331

        /** Height of one rendered row plus the header, in dp. */
        private const val HEADER_DP = 34
        private const val ROW_DP = 52

        /**
         * Rows that fit in a widget [minHeightDp] tall.
         *
         * Pure and integer-only so it is unit-testable without a host. Clamped to
         * the snapshot's own item cap at the call site.
         */
        fun rowsForHeight(minHeightDp: Int): Int {
            if (minHeightDp <= 0) return DEFAULT_MAX_ROWS
            val usable = minHeightDp - HEADER_DP
            if (usable < ROW_DP) return 1
            return (usable / ROW_DP).coerceIn(1, 8)
        }

        /** Requests a refresh of all instances of [provider]. */
        fun requestUpdate(context: Context, provider: Class<out ForgeAppWidgetProvider>) {
            val manager = AppWidgetManager.getInstance(context)
            val ids = manager.getAppWidgetIds(ComponentName(context, provider))
            if (ids.isEmpty()) return
            val intent = Intent(context, provider).apply {
                action = AppWidgetManager.ACTION_APPWIDGET_UPDATE
                putExtra(AppWidgetManager.EXTRA_APPWIDGET_IDS, ids)
            }
            context.sendBroadcast(intent)
        }
    }
}
