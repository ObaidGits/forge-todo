package app.forge.forge.widgets

import android.app.PendingIntent
import android.content.Context
import android.os.SystemClock
import android.view.View
import android.widget.RemoteViews
import app.forge.forge.R

/**
 * The five V1 mobile widget surfaces (R-WIDGET-001). Each is a distinct app
 * widget receiver so the launcher can offer them independently in
 * platform-appropriate sizes (declared per-provider in the res/xml widget
 * info resources).
 *
 * Every surface answers three questions for itself: what a row tap does, what to
 * say when it is empty, and what — if anything — the user can do from the widget
 * without opening the app. Before this, all five gave the same answer to all
 * three: launch Forge.
 */

/** Today's overdue/today tasks; a check tap completes a task in place. */
class TodayTasksWidgetProvider : ForgeAppWidgetProvider() {
    override val surfaceWire: String = WidgetContract.SURFACE_TODAY_TASKS
    override val rowActionWire: String = WidgetContract.ACTION_COMPLETE_TASK
    override fun titleRes(): Int = R.string.widget_today_tasks_title
    override fun emptyMessageRes(): Int = R.string.widget_empty_today_tasks
    override fun emptyActionRes(): Int = R.string.widget_empty_today_tasks_cta
}

/** Today's habit occurrences; a check tap records a check-in in place. */
class HabitChecklistWidgetProvider : ForgeAppWidgetProvider() {
    override val surfaceWire: String = WidgetContract.SURFACE_HABIT_CHECKLIST
    override val rowActionWire: String = WidgetContract.ACTION_CHECK_IN_HABIT
    override fun titleRes(): Int = R.string.widget_habit_checklist_title
    override fun emptyMessageRes(): Int = R.string.widget_empty_habit_checklist
    override fun emptyActionRes(): Int = R.string.widget_empty_habit_checklist_cta
}

/**
 * Quick Note: a capture bar plus the titles of recent notes.
 *
 * ## Why there is no text field
 *
 * `RemoteViews` has no editable view, so an Android widget cannot contain one —
 * on any launcher, at any API level. The three buttons are the substitute, and
 * two of them write with no visible window at all (see [QuickCaptureActivity]).
 *
 * ## Why titles are shown but bodies are not
 *
 * The surface used to render nothing whatsoever, on the reasoning that note
 * content is private. But a widget showing only its own name is not private, it
 * is useless — and the snapshot the app publishes for this surface is already
 * redacted when the session is locked or previews are off (R-WIDGET-004). So it
 * shows what the user chose to title their notes, and never the body.
 */
class QuickNoteWidgetProvider : ForgeAppWidgetProvider() {
    override val surfaceWire: String = WidgetContract.SURFACE_QUICK_NOTE
    override fun titleRes(): Int = R.string.widget_quick_note_title
    override fun emptyMessageRes(): Int = R.string.widget_empty_quick_note

    override fun renderItems(
        context: Context,
        views: RemoteViews,
        snapshot: WidgetSnapshot,
        maxRows: Int,
    ) {
        // Titles only: the row's own subtitle would be a body excerpt.
        for (item in snapshot.items.take(maxRows)) {
            val row = RemoteViews(context.packageName, R.layout.widget_row)
            row.setTextViewText(R.id.widget_row_title, item.title)
            row.setViewVisibility(R.id.widget_row_subtitle, View.GONE)
            row.setViewVisibility(R.id.widget_row_check, View.GONE)
            row.setViewVisibility(R.id.widget_row_pending, View.GONE)
            row.setOnClickPendingIntent(
                R.id.widget_row_body,
                openPendingIntent(
                    context,
                    WidgetDeepLinks.buildOpenUri(surfaceWire),
                    surfaceWire.hashCode() + item.id.hashCode(),
                ),
            )
            views.addView(R.id.widget_items, row)
        }
    }

    override fun renderActions(
        context: Context,
        views: RemoteViews,
        snapshot: WidgetSnapshot,
    ) {
        val bar = RemoteViews(context.packageName, R.layout.widget_capture_bar)
        bar.setOnClickPendingIntent(
            R.id.widget_capture_voice,
            capturePendingIntent(context, QuickCaptureActivity.MODE_VOICE, REQUEST_VOICE),
        )
        bar.setOnClickPendingIntent(
            R.id.widget_capture_write,
            capturePendingIntent(context, QuickCaptureActivity.MODE_WRITE, REQUEST_WRITE),
        )
        bar.setOnClickPendingIntent(
            R.id.widget_capture_paste,
            capturePendingIntent(context, QuickCaptureActivity.MODE_PASTE, REQUEST_PASTE),
        )
        views.addView(R.id.widget_actions, bar)
    }

    private companion object {
        const val REQUEST_VOICE = 91_001
        const val REQUEST_WRITE = 91_002
        const val REQUEST_PASTE = 91_003
    }
}

/**
 * Study/Focus: a live clock and working transport controls.
 *
 * The clock is a [android.widget.Chronometer] anchored to a base timestamp, so
 * the OS ticks it with no broadcasts and no battery cost. The old surface
 * rendered the remaining time as static text captured at publish time, which was
 * wrong a second later and stayed wrong until something else happened to
 * republish it.
 *
 * A paused session shows a frozen number instead of a stopped Chronometer,
 * because a Chronometer that has been told to stop still reads as if it might
 * resume on its own.
 */
class StudyFocusWidgetProvider : ForgeAppWidgetProvider() {
    override val surfaceWire: String = WidgetContract.SURFACE_STUDY_FOCUS
    override fun titleRes(): Int = R.string.widget_study_focus_title
    override fun emptyMessageRes(): Int = R.string.widget_empty_study_focus
    override fun emptyActionRes(): Int = R.string.widget_empty_study_focus_cta

    /**
     * Starting a session is a real one-tap action, so the empty-state button
     * commits instead of opening the app. This is the only empty state in Forge
     * that can honestly do that: the other surfaces need the user to author
     * something first.
     */
    override fun emptyActionPendingIntent(
        context: Context,
        snapshot: WidgetSnapshot,
    ): PendingIntent = actionPendingIntent(
        context = context,
        actionWire = WidgetContract.ACTION_START_FOCUS,
        profileId = snapshot.profileId,
        targetEntityId = FOCUS_TARGET,
        requestCode = REQUEST_START,
    )

    override fun renderItems(
        context: Context,
        views: RemoteViews,
        snapshot: WidgetSnapshot,
        maxRows: Int,
    ) {
        val session = snapshot.items.first()
        val body = RemoteViews(context.packageName, R.layout.widget_focus_body)
        body.setTextViewText(R.id.widget_focus_label, session.title)

        // A null subtitle means running; the publisher sets "Paused" otherwise.
        val running = session.subtitle == null
        val seconds = session.countdownRemainingSeconds ?: 0L
        if (running) {
            body.setViewVisibility(R.id.widget_focus_clock, View.VISIBLE)
            body.setViewVisibility(R.id.widget_focus_frozen, View.GONE)
            val base = if (session.countdownCountsDown) {
                SystemClock.elapsedRealtime() + seconds * 1000L
            } else {
                SystemClock.elapsedRealtime() - seconds * 1000L
            }
            body.setChronometerCountDown(
                R.id.widget_focus_clock,
                session.countdownCountsDown,
            )
            body.setChronometer(R.id.widget_focus_clock, base, null, true)
            body.setTextViewText(R.id.widget_focus_toggle, context.getString(R.string.widget_focus_pause))
        } else {
            body.setViewVisibility(R.id.widget_focus_clock, View.GONE)
            body.setViewVisibility(R.id.widget_focus_frozen, View.VISIBLE)
            body.setTextViewText(R.id.widget_focus_frozen, formatCountdown(seconds))
            body.setTextViewText(R.id.widget_focus_toggle, context.getString(R.string.widget_focus_resume))
        }

        body.setOnClickPendingIntent(
            R.id.widget_focus_toggle,
            actionPendingIntent(
                context = context,
                actionWire = WidgetContract.ACTION_TOGGLE_FOCUS,
                profileId = snapshot.profileId,
                targetEntityId = session.id,
                requestCode = REQUEST_TOGGLE,
            ),
        )
        body.setOnClickPendingIntent(
            R.id.widget_focus_stop,
            actionPendingIntent(
                context = context,
                actionWire = WidgetContract.ACTION_STOP_FOCUS,
                profileId = snapshot.profileId,
                targetEntityId = session.id,
                requestCode = REQUEST_STOP,
            ),
        )
        views.addView(R.id.widget_items, body)
    }

    private companion object {
        /** Stable target for an action with no session yet to name. */
        const val FOCUS_TARGET = "focus-session"
        const val REQUEST_START = 92_001
        const val REQUEST_TOGGLE = 92_002
        const val REQUEST_STOP = 92_003
    }
}

/** Roadmap progress for the active goals (read-only glance). */
class RoadmapProgressWidgetProvider : ForgeAppWidgetProvider() {
    override val surfaceWire: String = WidgetContract.SURFACE_ROADMAP_PROGRESS
    override fun titleRes(): Int = R.string.widget_roadmap_progress_title
    override fun emptyMessageRes(): Int = R.string.widget_empty_roadmap_progress
    override fun emptyActionRes(): Int = R.string.widget_empty_roadmap_progress_cta
}

/** Maps a surface wire name to the provider that renders it. */
object SurfaceWidgetProviders {
    fun providerFor(surfaceWire: String): Class<out ForgeAppWidgetProvider>? =
        when (surfaceWire) {
            WidgetContract.SURFACE_TODAY_TASKS -> TodayTasksWidgetProvider::class.java
            WidgetContract.SURFACE_HABIT_CHECKLIST -> HabitChecklistWidgetProvider::class.java
            WidgetContract.SURFACE_QUICK_NOTE -> QuickNoteWidgetProvider::class.java
            WidgetContract.SURFACE_STUDY_FOCUS -> StudyFocusWidgetProvider::class.java
            WidgetContract.SURFACE_ROADMAP_PROGRESS -> RoadmapProgressWidgetProvider::class.java
            else -> null
        }

    /** Every provider, for a refresh that spans all surfaces. */
    val all: List<Class<out ForgeAppWidgetProvider>> = listOf(
        TodayTasksWidgetProvider::class.java,
        HabitChecklistWidgetProvider::class.java,
        QuickNoteWidgetProvider::class.java,
        StudyFocusWidgetProvider::class.java,
        RoadmapProgressWidgetProvider::class.java,
    )
}
