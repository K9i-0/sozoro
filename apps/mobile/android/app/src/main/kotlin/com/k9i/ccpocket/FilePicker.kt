package com.k9i.ccpocket

import android.app.Activity
import android.content.ContentResolver
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.util.UUID
import java.util.concurrent.Executors

/**
 * Lets the user pick files of any type and size.
 *
 * file_selector reads every picked file into memory and names it after its
 * type, so that a log becomes a .bin.
 */
class FilePicker(private val activity: Activity) : MethodChannel.MethodCallHandler {
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "pick") return result.notImplemented()
        // An earlier call whose picker never came back.
        pending?.success(emptyList<String>())
        pending = result
        maxBytes = call.argument<Number>("maxBytes")?.toLong() ?: Long.MAX_VALUE
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType("*/*")
            .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
        call.argument<List<String>>("mimeTypes")?.let {
            intent.putExtra(Intent.EXTRA_MIME_TYPES, it.toTypedArray())
        }
        try {
            activity.startActivityForResult(intent, REQUEST_CODE)
        } catch (error: Exception) {
            pending = null
            result.error("unavailable", error.message, null)
        }
    }

    /** Whether the result was for this picker. */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_CODE) return false
        val result = pending ?: return true
        pending = null
        val clip = data?.clipData
        val uris = when {
            resultCode != Activity.RESULT_OK -> emptyList()
            clip != null -> List(clip.itemCount) { clip.getItemAt(it).uri }
            else -> listOfNotNull(data?.data)
        }
        val context = activity.applicationContext
        val limit = maxBytes
        executor.execute {
            val directory = File(context.cacheDir, "picked_files")
            if (!cleaned) {
                // Copies from before the app was restarted.
                cleaned = true
                directory.deleteRecursively()
            }
            val copies = File(directory, UUID.randomUUID().toString())
            try {
                // Null for a file that is too large.
                val paths = uris.mapIndexed { index, uri ->
                    copy(context.contentResolver, uri, File(copies, "$index"), limit)
                }
                main.post { result.success(paths) }
            } catch (error: Exception) {
                copies.deleteRecursively()
                main.post { result.error("read_failed", error.message, null) }
            }
        }
        return true
    }

    private fun copy(resolver: ContentResolver, uri: Uri, folder: File, limit: Long): String? {
        // Another app may answer the request. A file: address could name a private
        // file of this app.
        if (uri.scheme != ContentResolver.SCHEME_CONTENT) throw IOException("Not a shared file")
        var name: String? = null
        var size = 0L
        resolver.query(uri, null, null, null, null)?.use { cursor ->
            if (!cursor.moveToFirst()) return@use
            val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
            if (nameIndex >= 0) name = cursor.getString(nameIndex)
            val sizeIndex = cursor.getColumnIndex(OpenableColumns.SIZE)
            if (sizeIndex >= 0) size = cursor.getLong(sizeIndex)
        }
        if (size > limit) return null

        // The name comes from another app. It must stay inside the folder, and
        // the Bridge takes only names that every system allows.
        val safeName = name?.replace(Regex("[/\\\\:*?\"<>|\\p{Cntrl}]"), "_")
            ?.trimEnd('.', ' ')?.ifBlank { null } ?: "file"
        if (!folder.mkdirs()) throw IOException("No room for the picked file")
        val type = Intent.normalizeMimeType(resolver.getType(uri))
        val target = File(folder, withMediaExtension(safeName, type))
        val input = resolver.openInputStream(uri) ?: throw IOException("The file cannot be read")
        input.use { source ->
            target.outputStream().use { sink ->
                val buffer = ByteArray(64 * 1024)
                var total = 0L
                while (true) {
                    val read = source.read(buffer)
                    if (read == -1) return target.path
                    // A provider may not know the size, or give a wrong one.
                    total += read
                    if (total > limit) break
                    sink.write(buffer, 0, read)
                }
            }
        }
        folder.deleteRecursively()
        return null
    }

    /** The app tells PDF, audio and video by the extension, which can be missing. */
    private fun withMediaExtension(name: String, type: String?): String {
        if (type == null || !MEDIA_TYPE.matches(type)) return name
        val types = MimeTypeMap.getSingleton()
        if (types.hasExtension(name.substringAfterLast('.', "").lowercase())) return name
        val extension = types.getExtensionFromMimeType(type) ?: return name
        return "$name.$extension"
    }

    // Shared, because the Flutter engine can outlive the activity. A recreated
    // activity then gets the result for the call the first one received.
    companion object {
        const val CHANNEL = "ccpocket/file_picker"
        private const val REQUEST_CODE = 0x5F11
        private val MEDIA_TYPE = Regex("application/pdf|(audio|video)/.+")
        private val executor = Executors.newSingleThreadExecutor()
        private val main = Handler(Looper.getMainLooper())
        private var pending: MethodChannel.Result? = null
        private var maxBytes = Long.MAX_VALUE
        private var cleaned = false
    }
}
