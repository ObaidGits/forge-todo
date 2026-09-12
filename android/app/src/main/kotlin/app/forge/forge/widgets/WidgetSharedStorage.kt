package app.forge.forge.widgets

import android.content.Context

/**
 * The local-only shared container the app writes and the widgets read
 * (R-WIDGET-002).
 *
 * Backed by a private [android.content.SharedPreferences] file. The app process
 * writes canonical snapshot JSON here through the method-channel host; the app
 * widget providers only ever read it. Nothing here touches the encrypted
 * database, and these values are never synced.
 */
object WidgetSharedStorage {
    /**
     * The `home_widget` plugin's private SharedPreferences file. The Dart
     * `HomeWidgetHostChannel` publishes snapshots/secret here via
     * `HomeWidget.saveWidgetData`, so the providers read it first.
     */
    private const val HOME_WIDGET_PREFERENCES = "HomeWidgetPreferences"

    /** The `home_widget` transport (production publish path). */
    private fun homeWidgetPrefs(context: Context) =
        context.applicationContext.getSharedPreferences(
            HOME_WIDGET_PREFERENCES,
            Context.MODE_PRIVATE,
        )

    /** The legacy custom method-channel container (still supported/fallback). */
    private fun legacyPrefs(context: Context) =
        context.applicationContext.getSharedPreferences(
            WidgetContract.PREFERENCES_NAME,
            Context.MODE_PRIVATE,
        )

    fun writeSnapshot(context: Context, surfaceWire: String, payload: String) {
        legacyPrefs(context)
            .edit()
            .putString(WidgetContract.snapshotStorageKey(surfaceWire), payload)
            .apply()
    }

    fun clearSnapshot(context: Context, surfaceWire: String) {
        legacyPrefs(context)
            .edit()
            .remove(WidgetContract.snapshotStorageKey(surfaceWire))
            .apply()
    }

    fun readSnapshot(context: Context, surfaceWire: String): WidgetSnapshot? {
        val key = WidgetContract.snapshotStorageKey(surfaceWire)
        // Prefer the home_widget transport; fall back to the legacy container.
        val raw = homeWidgetPrefs(context).getString(key, null)
            ?: legacyPrefs(context).getString(key, null)
        return WidgetSnapshot.decode(raw)
    }

    fun writeSecret(context: Context, secret: String) {
        legacyPrefs(context)
            .edit()
            .putString(WidgetContract.SECRET_STORAGE_KEY, secret)
            .apply()
    }

    fun readSecret(context: Context): String? =
        homeWidgetPrefs(context).getString(WidgetContract.SECRET_STORAGE_KEY, null)
            ?: legacyPrefs(context).getString(WidgetContract.SECRET_STORAGE_KEY, null)

    /**
     * Stages [text] for one capture intent.
     *
     * Written into the `home_widget` container because that is the one the Dart
     * side reads through `HomeWidget.getWidgetData`. Committed with `commit()`
     * rather than `apply()`: the signed intent that names this key is broadcast
     * immediately afterwards, and an `apply()` still in flight would let the
     * background worker read the key before the value landed.
     */
    fun stageCapture(context: Context, stagingKey: String, text: String) {
        homeWidgetPrefs(context)
            .edit()
            .putString(WidgetContract.stagedCaptureStorageKey(stagingKey), text)
            .commit()
    }

    /**
     * Reads and forgets the text staged under [stagingKey].
     *
     * One-shot by design: a re-delivered capture intent finds nothing the second
     * time, so a retried broadcast cannot append the same words twice even before
     * command idempotency is consulted.
     */
    fun takeStagedCapture(context: Context, stagingKey: String): String? {
        val key = WidgetContract.stagedCaptureStorageKey(stagingKey)
        val prefs = homeWidgetPrefs(context)
        val staged = prefs.getString(key, null) ?: return null
        prefs.edit().remove(key).commit()
        return staged
    }

    /** The row of [surfaceWire] with a tap in flight, or null. */
    fun readPendingAction(context: Context, surfaceWire: String): String? {        val key = WidgetContract.pendingActionStorageKey(surfaceWire)
        return homeWidgetPrefs(context).getString(key, null)
            ?: legacyPrefs(context).getString(key, null)
    }

    /**
     * Marks [targetEntityId] on [surfaceWire] as in flight, or clears it.
     *
     * `commit()` again, and for the same reason: the provider re-renders on the
     * very next statement, so the value has to be visible by then or the spinner
     * never appears.
     */
    fun writePendingAction(context: Context, surfaceWire: String, targetEntityId: String?) {
        val key = WidgetContract.pendingActionStorageKey(surfaceWire)
        val editor = homeWidgetPrefs(context).edit()
        if (targetEntityId == null) editor.remove(key) else editor.putString(key, targetEntityId)
        editor.commit()
    }
}
