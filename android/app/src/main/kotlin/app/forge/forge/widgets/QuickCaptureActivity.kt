package app.forge.forge.widgets

import android.app.Activity
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.speech.RecognizerIntent
import android.widget.Button
import android.widget.EditText
import android.widget.ImageButton
import android.widget.Toast
import app.forge.forge.R
import java.util.UUID

/**
 * Captures a note from the home screen **without starting the app**
 * (R-WIDGET-001, R-NOTE-001).
 *
 * ## Why this exists at all
 *
 * An Android app widget cannot contain a text field. `RemoteViews` supports no
 * editable view, on any launcher, in any API level — so "type your note in the
 * widget" is not a design choice Forge declined to make, it is not expressible.
 *
 * This is the closest honest substitute: a plain Android dialog over the
 * launcher. It carries no Flutter engine, opens no route, and finishes itself, so
 * the user never leaves their home screen. Two of its three modes show no
 * interface at all — those run as [QuickCaptureSilentActivity], which is this
 * same class under a fully transparent theme, because window translucency is
 * fixed when the window is created and cannot be switched on later.
 *
 * ## Why the silent modes still need a window
 *
 * [MODE_PASTE] — Android 10+ refuses `getPrimaryClip()` to a process that is not
 * in the foreground, so a BroadcastReceiver reading the clipboard gets null.
 * [MODE_VOICE] — speech recognition delivers its result to an activity.
 *
 * ## How the text reaches the database
 *
 * It is staged in Forge's own private container under a random one-shot key, and
 * a signed `forge://widget/intent` naming that key is broadcast to
 * [ForgeWidgetActionReceiver]. The words never travel through a PendingIntent,
 * and the append is verified and committed by the headless Dart engine like any
 * other widget action. This activity holds no database access and cannot write.
 */
open class QuickCaptureActivity : Activity() {

    private var field: EditText? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        when (intent.getStringExtra(EXTRA_MODE)) {
            MODE_PASTE -> {
                captureClipboard()
                finish()
            }

            MODE_VOICE -> launchVoice()
            else -> showComposer()
        }
    }

    private fun showComposer() {
        setContentView(R.layout.widget_quick_capture)
        val text = findViewById<EditText>(R.id.capture_text)
        field = text
        findViewById<Button>(R.id.capture_save).setOnClickListener {
            submit(text.text?.toString())
        }
        findViewById<Button>(R.id.capture_cancel).setOnClickListener { finish() }
        findViewById<ImageButton>(R.id.capture_voice).setOnClickListener { launchVoice() }
        text.requestFocus()
    }

    private fun launchVoice() {
        val request = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(
                RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                RecognizerIntent.LANGUAGE_MODEL_FREE_FORM,
            )
            putExtra(RecognizerIntent.EXTRA_PROMPT, getString(R.string.widget_capture_voice))
        }
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(request, REQUEST_VOICE)
        } catch (error: Exception) {
            // No recognizer installed. Say so on the button the user just
            // pressed rather than appearing to do nothing.
            toast(R.string.widget_capture_no_voice)
            finish()
        }
    }

    @Deprecated("startActivityForResult is the only speech-result path on a plain Activity")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQUEST_VOICE) return
        val spoken = data
            ?.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)
            ?.firstOrNull()
        if (resultCode != RESULT_OK || spoken.isNullOrBlank()) {
            // Cancelled, or heard nothing. If the composer is on screen leave it
            // alone; otherwise there is nothing left to keep open.
            if (field == null) finish()
            return
        }
        val existing = field
        if (existing == null) {
            submit(spoken)
            return
        }
        // Voice pressed from inside the composer appends rather than replaces, so
        // dictation adds to what was typed instead of destroying it.
        val current = existing.text?.toString()?.trimEnd().orEmpty()
        existing.setText(if (current.isEmpty()) spoken else "$current $spoken")
        existing.setSelection(existing.text?.length ?: 0)
    }

    private fun captureClipboard() {
        val clipboard = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
        val clipped = clipboard?.primaryClip
            ?.takeIf { it.itemCount > 0 }
            ?.getItemAt(0)
            ?.coerceToText(this)
            ?.toString()
        if (clipped.isNullOrBlank()) {
            toast(R.string.widget_capture_clipboard_empty)
            return
        }
        submit(clipped, closeAfter = false)
    }

    /** Stages [captured] and broadcasts the signed append intent. */
    private fun submit(captured: String?, closeAfter: Boolean = true) {
        val text = captured?.trim()
        if (text.isNullOrEmpty()) {
            if (closeAfter) finish()
            return
        }

        // The signing secret and the owning profile both come from the shared
        // container the app publishes on unlock. Without them an append could not
        // be authenticated, so refuse rather than broadcast a token that will be
        // rejected as a forgery and leave the user wondering where the note went.
        val secret = WidgetSharedStorage.readSecret(this)
        val profileId = WidgetSharedStorage
            .readSnapshot(this, WidgetContract.SURFACE_QUICK_NOTE)
            ?.profileId
        if (secret == null || profileId.isNullOrEmpty()) {
            toast(R.string.widget_action_needs_unlock)
            if (closeAfter) finish()
            return
        }

        val stagingKey = UUID.randomUUID().toString()
        WidgetSharedStorage.stageCapture(this, stagingKey, text)
        val uri = WidgetDeepLinks.buildActionUri(
            signer = WidgetIntentSigner(secret),
            actionWire = WidgetContract.ACTION_APPEND_QUICK_NOTE,
            surfaceWire = WidgetContract.SURFACE_QUICK_NOTE,
            profileId = profileId,
            targetEntityId = stagingKey,
            issuedAtUtcMicros = System.currentTimeMillis() * 1000L,
        )
        sendBroadcast(
            Intent(this, ForgeWidgetActionReceiver::class.java).apply { data = uri },
        )
        toast(R.string.widget_capture_saved)
        if (closeAfter) finish()
    }

    private fun toast(resId: Int) {
        Toast.makeText(this, resId, Toast.LENGTH_SHORT).show()
    }

    companion object {
        /** Which capture path to run. Absent means the visible composer. */
        const val EXTRA_MODE = "app.forge.forge.widgets.CAPTURE_MODE"
        const val MODE_WRITE = "write"
        const val MODE_VOICE = "voice"
        const val MODE_PASTE = "paste"

        private const val REQUEST_VOICE = 4201
    }
}

/**
 * [QuickCaptureActivity] under a fully transparent theme, for the two modes that
 * need a window but no interface (clipboard paste, speech recognition).
 *
 * A separate class rather than a runtime `setTheme` call: `windowIsTranslucent`
 * and `windowBackground` are read when the window is constructed, which happens
 * before `onCreate` runs, so a mode-dependent theme has to be a mode-dependent
 * manifest entry.
 */
class QuickCaptureSilentActivity : QuickCaptureActivity()
