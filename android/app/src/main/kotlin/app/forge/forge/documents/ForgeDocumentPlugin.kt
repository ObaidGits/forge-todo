package app.forge.forge.documents

import android.app.Activity
import android.content.Intent
import android.net.Uri
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry

/**
 * Storage Access Framework bridge for backup archives (R-BACKUP-001,
 * R-BACKUP-003).
 *
 * Why SAF and not app storage: everything the app writes under its own
 * directories — including the app-specific *external* files dir — is deleted by
 * the OS when the package is uninstalled. A backup that cannot outlive the app is
 * not a backup, and reinstall is exactly the moment a user reaches for one.
 *
 * Why SAF and not MediaStore: `ACTION_CREATE_DOCUMENT` / `ACTION_OPEN_DOCUMENT`
 * need **no** storage permission on any supported API level (this app's minSdk is
 * 24, below the API 29 scoped-storage rules that make MediaStore permission-free),
 * the user chooses the destination explicitly, and the resulting document survives
 * uninstall because it is not owned by the app.
 *
 * The channel deliberately transfers bytes rather than paths. A `content://` URI
 * is not a file path, and handing one to Dart would invite `File()` calls that
 * cannot work.
 */
class ForgeDocumentPlugin :
    FlutterPlugin,
    ActivityAware,
    MethodChannel.MethodCallHandler,
    PluginRegistry.ActivityResultListener {

    private companion object {
        const val CHANNEL = "app.forge.forge/documents"

        /** Distinct request codes so a create result is never read as an open. */
        const val REQUEST_CREATE = 0x51A1
        const val REQUEST_OPEN = 0x51A2
        const val REQUEST_TREE = 0x51A3

        /** Where the persisted tree URI is remembered across launches. */
        const val PREFS = "forge_documents"
        const val KEY_TREE = "backup_tree_uri"
    }

    private var channel: MethodChannel? = null
    private var binding: ActivityPluginBinding? = null

    /** The single in-flight result. SAF is modal, so at most one can be open. */
    private var pending: MethodChannel.Result? = null

    /** Bytes staged for a create, held only until the destination is chosen. */
    private var pendingBytes: ByteArray? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).apply {
            setMethodCallHandler(this@ForgeDocumentPlugin)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        this.binding = binding
        binding.addActivityResultListener(this)
    }

    override fun onDetachedFromActivity() {
        binding?.removeActivityResultListener(this)
        binding = null
        // A destination chooser cannot outlive its activity; fail the call rather
        // than leaving Dart awaiting a future that can never complete.
        failPending("activity_detached", "The chooser was closed.")
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) =
        onAttachedToActivity(binding)

    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isSupported" -> result.success(true)
            "createDocument" -> startCreate(call, result)
            "openDocument" -> startOpen(call, result)
            // Persisted folder grant (R-BACKUP-003). Without it every automatic
            // backup would need the user to tap through a chooser, which is not
            // automatic in any useful sense.
            // Opens this app's notification settings. Needed because Android
            // stops presenting the permission dialog after two denials, so an app
            // that can only call requestPermission leaves the user with no route
            // back — a dead "Allow" button and a feature that never works.
            "openNotificationSettings" -> openNotificationSettings(result)
            "requestFolder" -> startTreeRequest(result)
            "hasFolder" -> result.success(persistedTree() != null)
            "folderLabel" -> result.success(folderLabel())
            "forgetFolder" -> result.success(forgetFolder())
            "writeInFolder" -> writeInFolder(call, result)
            "listFolder" -> listFolder(result)
            "deleteInFolder" -> deleteInFolder(call, result)
            "readInFolder" -> readInFolder(call, result)
            else -> result.notImplemented()
        }
    }

    private fun startCreate(call: MethodCall, result: MethodChannel.Result) {
        val activity = binding?.activity
        if (activity == null) {
            result.error("no_activity", "No activity is attached.", null)
            return
        }
        if (pending != null) {
            result.error("busy", "Another chooser is already open.", null)
            return
        }
        val fileName = call.argument<String>("fileName")
        val mimeType = call.argument<String>("mimeType") ?: "application/octet-stream"
        val bytes = call.argument<ByteArray>("bytes")
        if (fileName == null || bytes == null) {
            result.error("bad_args", "fileName and bytes are required.", null)
            return
        }
        pending = result
        pendingBytes = bytes
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = mimeType
            putExtra(Intent.EXTRA_TITLE, fileName)
        }
        try {
            activity.startActivityForResult(intent, REQUEST_CREATE)
        } catch (error: android.content.ActivityNotFoundException) {
            failPending("unavailable", "No app can save files on this device.")
        }
    }

    private fun startOpen(call: MethodCall, result: MethodChannel.Result) {
        val activity = binding?.activity
        if (activity == null) {
            result.error("no_activity", "No activity is attached.", null)
            return
        }
        if (pending != null) {
            result.error("busy", "Another chooser is already open.", null)
            return
        }
        pending = result
        val types = call.argument<List<String>>("mimeTypes")?.toTypedArray()
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            // A backup archive has no registered MIME type, so the filter has to
            // stay broad or the file becomes unselectable in the picker.
            type = "*/*"
            if (types != null && types.isNotEmpty()) {
                putExtra(Intent.EXTRA_MIME_TYPES, types)
            }
        }
        try {
            activity.startActivityForResult(intent, REQUEST_OPEN)
        } catch (error: android.content.ActivityNotFoundException) {
            failPending("unavailable", "No app can open files on this device.")
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode == REQUEST_TREE) {
            return onTreeResult(resultCode, data)
        }
        if (requestCode != REQUEST_CREATE && requestCode != REQUEST_OPEN) {
            return false
        }
        val result = pending ?: return true
        val bytes = pendingBytes
        pending = null
        pendingBytes = null

        // Cancelling is a normal outcome, not an error: null means "no document".
        if (resultCode != Activity.RESULT_OK || data?.data == null) {
            result.success(null)
            return true
        }
        val uri: Uri = data.data!!
        val resolver = binding?.activity?.contentResolver
        if (resolver == null) {
            result.error("no_activity", "No activity is attached.", null)
            return true
        }
        try {
            if (requestCode == REQUEST_CREATE) {
                if (bytes == null) {
                    result.error("bad_state", "No bytes staged for writing.", null)
                    return true
                }
                resolver.openOutputStream(uri)?.use { it.write(bytes) }
                    ?: run {
                        result.error("write_failed", "The destination could not be opened.", null)
                        return true
                    }
                result.success(displayName(uri))
            } else {
                val read = resolver.openInputStream(uri)?.use { it.readBytes() }
                if (read == null) {
                    result.error("read_failed", "The file could not be opened.", null)
                } else {
                    result.success(read)
                }
            }
        } catch (error: java.io.IOException) {
            // Redaction-safe: the message names the operation, never the content.
            result.error(
                if (requestCode == REQUEST_CREATE) "write_failed" else "read_failed",
                "The file transfer did not complete.",
                null,
            )
        } catch (error: SecurityException) {
            result.error("denied", "Access to the chosen file was denied.", null)
        }
        return true
    }



    /**
     * Opens the OS notification settings for this package.
     *
     * Tries the app-specific notification screen first (API 26+), then falls back
     * to the generic app details page, which exists on every supported level. A
     * fallback matters: some OEM skins ship without the notification-specific
     * activity, and landing on app details is still a route the user can finish.
     */
    private fun openNotificationSettings(result: MethodChannel.Result) {
        val activity = binding?.activity
        if (activity == null) {
            result.error("no_activity", "No activity is attached.", null)
            return
        }
        val notificationIntent = Intent(
            android.provider.Settings.ACTION_APP_NOTIFICATION_SETTINGS,
        ).apply {
            putExtra(android.provider.Settings.EXTRA_APP_PACKAGE, activity.packageName)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        try {
            activity.startActivity(notificationIntent)
            result.success(true)
            return
        } catch (error: android.content.ActivityNotFoundException) {
            // Fall through to app details below.
        }
        val detailsIntent = Intent(
            android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
            Uri.fromParts("package", activity.packageName, null),
        ).apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
        try {
            activity.startActivity(detailsIntent)
            result.success(true)
        } catch (error: android.content.ActivityNotFoundException) {
            // Reported as "not opened" rather than an error: the caller shows
            // written instructions instead, which is better than a crash dialog.
            result.success(false)
        }
    }

    // -------------------------------------------------------------------------
    // Persisted folder grant (R-BACKUP-003).
    //
    // `ACTION_OPEN_DOCUMENT_TREE` plus `takePersistableUriPermission` is the only
    // way to keep write access to a user-chosen directory across launches without
    // a broad storage permission. The grant survives reboot and app update, but
    // NOT the user revoking it in Settings and not the folder being deleted — so
    // every call re-checks and reports the loss instead of assuming it still holds.
    //
    // Capability is reported honestly: `hasFolder` verifies the grant is still in
    // `persistedUriPermissions`, because claiming a capability the app no longer
    // has is how an automatic backup silently stops happening.
    // -------------------------------------------------------------------------

    private fun startTreeRequest(result: MethodChannel.Result) {
        val activity = binding?.activity
        if (activity == null) {
            result.error("no_activity", "No activity is attached.", null)
            return
        }
        if (pending != null) {
            result.error("busy", "Another chooser is already open.", null)
            return
        }
        pending = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
        try {
            activity.startActivityForResult(intent, REQUEST_TREE)
        } catch (error: android.content.ActivityNotFoundException) {
            failPending("unavailable", "No app can choose a folder on this device.")
        }
    }

    /** The persisted tree URI, or null when no usable grant remains. */
    private fun persistedTree(): Uri? {
        val activity = binding?.activity ?: return null
        val stored = activity
            .getSharedPreferences(PREFS, android.content.Context.MODE_PRIVATE)
            .getString(KEY_TREE, null)
            ?: return null
        val uri = Uri.parse(stored)
        // Verified against the live permission list, not trusted from storage: a
        // user can revoke the grant in Settings at any time, and a remembered URI
        // would then describe access the app does not have.
        val held = activity.contentResolver.persistedUriPermissions.any {
            it.uri == uri && it.isWritePermission
        }
        return if (held) uri else null
    }

    private fun folderLabel(): String? {
        val tree = persistedTree() ?: return null
        return try {
            android.provider.DocumentsContract.getTreeDocumentId(tree)
        } catch (error: IllegalArgumentException) {
            null
        }
    }

    private fun forgetFolder(): Boolean {
        val activity = binding?.activity ?: return false
        val prefs = activity.getSharedPreferences(
            PREFS,
            android.content.Context.MODE_PRIVATE,
        )
        val stored = prefs.getString(KEY_TREE, null)
        prefs.edit().remove(KEY_TREE).apply()
        if (stored != null) {
            try {
                activity.contentResolver.releasePersistableUriPermission(
                    Uri.parse(stored),
                    Intent.FLAG_GRANT_READ_URI_PERMISSION or
                        Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
                )
            } catch (error: SecurityException) {
                // Already released or never held. The stored URI is gone either
                // way, which is what the caller asked for.
            }
        }
        return true
    }

    /** Resolves the child document id for [name] inside the granted tree. */
    private fun childUri(tree: Uri, name: String): Uri? {
        val resolver = binding?.activity?.contentResolver ?: return null
        val treeDocId = android.provider.DocumentsContract.getTreeDocumentId(tree)
        val children = android.provider.DocumentsContract.buildChildDocumentsUriUsingTree(
            tree,
            treeDocId,
        )
        return try {
            resolver.query(
                children,
                arrayOf(
                    android.provider.DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                    android.provider.DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                ),
                null,
                null,
                null,
            )?.use { cursor ->
                while (cursor.moveToNext()) {
                    if (cursor.getString(1) == name) {
                        return android.provider.DocumentsContract.buildDocumentUriUsingTree(
                            tree,
                            cursor.getString(0),
                        )
                    }
                }
                null
            }
        } catch (error: SecurityException) {
            null
        } catch (error: IllegalArgumentException) {
            null
        }
    }

    private fun writeInFolder(call: MethodCall, result: MethodChannel.Result) {
        val tree = persistedTree()
        if (tree == null) {
            // Named distinctly so the caller can prompt for the folder again rather
            // than reporting a generic write failure the user cannot act on.
            result.error("no_folder", "No folder has been granted.", null)
            return
        }
        val name = call.argument<String>("name")
        val bytes = call.argument<ByteArray>("bytes")
        if (name == null || bytes == null) {
            result.error("bad_args", "A name and bytes are required.", null)
            return
        }
        val resolver = binding?.activity?.contentResolver
        if (resolver == null) {
            result.error("no_activity", "No activity is attached.", null)
            return
        }
        try {
            // Replaced rather than appended: an existing document of the same name
            // is deleted first, because SAF otherwise creates "name (1)" and the
            // caller would lose track of which file its key belongs to.
            childUri(tree, name)?.let {
                android.provider.DocumentsContract.deleteDocument(resolver, it)
            }
            val created = android.provider.DocumentsContract.createDocument(
                resolver,
                android.provider.DocumentsContract.buildDocumentUriUsingTree(
                    tree,
                    android.provider.DocumentsContract.getTreeDocumentId(tree),
                ),
                "application/octet-stream",
                name,
            )
            if (created == null) {
                result.error("write_failed", "The folder could not be written to.", null)
                return
            }
            resolver.openOutputStream(created)?.use { it.write(bytes) }
                ?: run {
                    result.error("write_failed", "The file could not be opened.", null)
                    return
                }
            result.success(true)
        } catch (error: java.io.IOException) {
            result.error("write_failed", "The file transfer did not complete.", null)
        } catch (error: SecurityException) {
            // The grant was revoked between the check and the write. Reported as a
            // lost folder so the caller can ask for it again.
            result.error("no_folder", "Access to the folder was withdrawn.", null)
        } catch (error: IllegalArgumentException) {
            result.error("write_failed", "The folder is no longer available.", null)
        }
    }

    private fun listFolder(result: MethodChannel.Result) {
        val tree = persistedTree()
        if (tree == null) {
            result.error("no_folder", "No folder has been granted.", null)
            return
        }
        val resolver = binding?.activity?.contentResolver
        if (resolver == null) {
            result.error("no_activity", "No activity is attached.", null)
            return
        }
        val names = mutableListOf<String>()
        try {
            val children = android.provider.DocumentsContract.buildChildDocumentsUriUsingTree(
                tree,
                android.provider.DocumentsContract.getTreeDocumentId(tree),
            )
            resolver.query(
                children,
                arrayOf(android.provider.DocumentsContract.Document.COLUMN_DISPLAY_NAME),
                null,
                null,
                null,
            )?.use { cursor ->
                while (cursor.moveToNext()) {
                    names.add(cursor.getString(0))
                }
            }
            result.success(names)
        } catch (error: SecurityException) {
            result.error("no_folder", "Access to the folder was withdrawn.", null)
        } catch (error: IllegalArgumentException) {
            result.error("no_folder", "The folder is no longer available.", null)
        }
    }

    private fun readInFolder(call: MethodCall, result: MethodChannel.Result) {
        val tree = persistedTree()
        val name = call.argument<String>("name")
        if (tree == null) {
            result.error("no_folder", "No folder has been granted.", null)
            return
        }
        if (name == null) {
            result.error("bad_args", "A name is required.", null)
            return
        }
        val resolver = binding?.activity?.contentResolver
        if (resolver == null) {
            result.error("no_activity", "No activity is attached.", null)
            return
        }
        try {
            val child = childUri(tree, name)
            if (child == null) {
                // Absent is null, not an error: the caller asks for files that may
                // legitimately not exist yet.
                result.success(null)
                return
            }
            result.success(resolver.openInputStream(child)?.use { it.readBytes() })
        } catch (error: java.io.IOException) {
            result.error("read_failed", "The file could not be read.", null)
        } catch (error: SecurityException) {
            result.error("no_folder", "Access to the folder was withdrawn.", null)
        }
    }

    private fun deleteInFolder(call: MethodCall, result: MethodChannel.Result) {
        val tree = persistedTree()
        val name = call.argument<String>("name")
        if (tree == null) {
            result.error("no_folder", "No folder has been granted.", null)
            return
        }
        if (name == null) {
            result.error("bad_args", "A name is required.", null)
            return
        }
        val resolver = binding?.activity?.contentResolver
        if (resolver == null) {
            result.error("no_activity", "No activity is attached.", null)
            return
        }
        try {
            val child = childUri(tree, name)
            // Absent counts as deleted so a replayed delete is a no-op.
            if (child == null) {
                result.success(true)
                return
            }
            result.success(
                android.provider.DocumentsContract.deleteDocument(resolver, child),
            )
        } catch (error: java.io.IOException) {
            result.error("delete_failed", "The file could not be deleted.", null)
        } catch (error: SecurityException) {
            result.error("no_folder", "Access to the folder was withdrawn.", null)
        }
    }

    /**
     * Persists the chosen folder, or reports cancellation.
     *
     * The persistable grant is taken BEFORE the URI is stored. If that order were
     * reversed and the take failed, the app would remember a folder it cannot write
     * to and report a capability it does not have.
     */
    private fun onTreeResult(resultCode: Int, data: Intent?): Boolean {
        val result = pending ?: return true
        pending = null
        pendingBytes = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            // Cancelling is a normal outcome: null means "no folder chosen".
            result.success(null)
            return true
        }
        val activity = binding?.activity
        if (activity == null) {
            result.error("no_activity", "No activity is attached.", null)
            return true
        }
        try {
            activity.contentResolver.takePersistableUriPermission(
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
            )
        } catch (error: SecurityException) {
            result.error(
                "denied",
                "Lasting access to that folder was not granted.",
                null,
            )
            return true
        }
        activity.getSharedPreferences(PREFS, android.content.Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_TREE, uri.toString())
            .apply()
        result.success(folderLabel())
        return true
    }

    /** The chooser's display name for [uri], or null when unavailable. */
    private fun displayName(uri: Uri): String? {
        val resolver = binding?.activity?.contentResolver ?: return null
        return try {
            resolver.query(uri, null, null, null, null)?.use { cursor ->
                val index = cursor.getColumnIndex(android.provider.OpenableColumns.DISPLAY_NAME)
                if (index >= 0 && cursor.moveToFirst()) cursor.getString(index) else null
            }
        } catch (error: SecurityException) {
            null
        }
    }

    private fun failPending(code: String, message: String) {
        val result = pending ?: return
        pending = null
        pendingBytes = null
        result.error(code, message, null)
    }
}
