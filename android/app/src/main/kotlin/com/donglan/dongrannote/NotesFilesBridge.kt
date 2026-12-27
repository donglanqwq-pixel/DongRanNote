package com.donglan.dongrannote

import android.app.Activity
import android.app.ActivityManager
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.lang.ref.WeakReference
import java.security.DigestOutputStream
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicLong

// Unlike a drag offer, a clipboard URI must still open after the editor closes.
class NotesClipboardProvider : FileProvider()

/** Android Files/Open In, ACTION_SEND(S), and user-requested image clipboard. */
internal class NotesFilesBridge(activity: Activity, messenger: BinaryMessenger) : MethodChannel.MethodCallHandler {
    private val hostActivity = WeakReference(activity)
    private val context = activity.applicationContext
    private val transferLimit = IncomingFileRules.transferLimit(
        (context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager).memoryClass)
    private val channel = MethodChannel(messenger, "lightweight_notes/files")
    @Volatile private var disposed = false
    private var dartReady = false
    private val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
    private val clipboardChanges = AtomicLong()
    private val clipboardListener = ClipboardManager.OnPrimaryClipChangedListener {
        clipboardChanges.incrementAndGet()
    }

    init {
        clipboard.addPrimaryClipChangedListener(clipboardListener)
        channel.setMethodCallHandler(this)
        current = WeakReference(this)
        worker.execute { cleanIncompleteCopies(context) }
    }

    fun receiveIntent(intent: Intent?) {
        if (intent == null || intent.action !in setOf(Intent.ACTION_VIEW, Intent.ACTION_SEND, Intent.ACTION_SEND_MULTIPLE)) return
        val uris = linkedSetOf<Uri>()
        if (intent.action == Intent.ACTION_VIEW) intent.data?.let(uris::add)
        if (intent.action == Intent.ACTION_SEND) {
            val uri = if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                else @Suppress("DEPRECATION") intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
            uri?.let(uris::add)
        }
        if (intent.action == Intent.ACTION_SEND_MULTIPLE) {
            val streams = if (Build.VERSION.SDK_INT >= 33) intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
                else @Suppress("DEPRECATION") intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)
            streams?.let(uris::addAll)
        }
        intent.clipData?.let { clip ->
            for (index in 0 until clip.itemCount.coerceAtMost(IncomingFileRules.MAX_FILES + 1)) {
                clip.getItemAt(index).uri?.let(uris::add)
            }
        }
        if (uris.size > IncomingFileRules.MAX_FILES) {
            emitError("单次最多接收 32 个文件，请分批导入")
            return
        }
        for (uri in uris) worker.execute {
            try {
                enqueue(uri, intent.type)
                notifyPending()
            } catch (error: Exception) { emitError(error.message ?: "无法读取系统传入文件") }
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (disposed && call.method in setOf("clipboardRevision", "clipboardContent", "clipboardImage", "writeClipboard")) {
            result.error("clipboard_cancelled", "文件接口已关闭", null)
            return
        }
        if (call.method == "getPendingFiles") dartReady = true
        when (call.method) {
            "getPendingFiles" -> worker.execute {
                try {
                    val ready = readyFiles(context)
                    if (ready.isEmpty()) {
                        main.post { flushErrors(); result.success(emptyList<Any>()) }
                        return@execute
                    }
                    val metadata = ready.first()
                    val id = metadata.nameWithoutExtension
                    val dataFile = File(inbox(context), "$id.bin")
                    try {
                        if (metadata.length() > 4096) throw IOException("待导入文件描述无效")
                        val description = JSONObject(metadata.readText(Charsets.UTF_8))
                        val length = dataFile.length()
                        if (length <= 0 || length > transferLimit) throw IOException("待导入文件已丢失或超过设备传输上限")
                        if (description.optLong("bytes", -1) != length) throw IOException("待导入文件长度与记录不一致")
                        val bytes = dataFile.readBytes()
                        if (bytes.size.toLong() != length) throw IOException("待导入文件长度发生变化")
                        if (hex(MessageDigest.getInstance("SHA-256").digest(bytes)) != description.optString("sha256")) {
                            throw IOException("待导入文件摘要不一致，请重新分享原件")
                        }
                        val name = IncomingFileRules.safeName(description.optString("name"))
                        // One file per platform message bounds transient bridge memory.
                        // More queued files trigger another drain after this response.
                        main.post {
                            flushErrors()
                            try {
                                result.success(listOf(mapOf("name" to name, "data" to bytes)))
                            } catch (_: OutOfMemoryError) {
                                emitError("当前设备内存不足，请分批或缩小文件后导入")
                                result.success(emptyList<Any>())
                            }
                            worker.execute {
                                metadata.delete()
                                dataFile.delete()
                                if (readyFiles(context).isNotEmpty()) notifyPending()
                            }
                        }
                    } catch (error: Exception) {
                        metadata.delete()
                        dataFile.delete()
                        // Report a single corrupt entry separately so the Dart
                        // drain can continue to the remaining valid files.
                        emitError(error.message ?: "导入缓存损坏")
                        main.post { result.success(emptyList<Any>()) }
                        if (readyFiles(context).isNotEmpty()) notifyPending()
                    }
                } catch (error: Exception) {
                    main.post { result.error("incoming_files", error.message ?: "无法读取待导入文件", null) }
                } catch (_: OutOfMemoryError) {
                    main.post { result.error("incoming_memory", "当前设备内存不足，请关闭其他应用后重试", null) }
                }
            }
            "writeClipboard" -> writeClipboard(call, result)
            "clipboardRevision" -> result.success(clipboardRevision())
            "clipboardContent" -> clipboardContent(result)
            "clipboardImage" -> clipboardContent(result, imageOnly = true)
            "capabilities" -> result.success(mapOf("composePdf" to false, "clipboardImage" to true, "openIn" to true))
            else -> result.notImplemented()
        }
    }

    private fun writeClipboard(call: MethodCall, result: MethodChannel.Result) {
        val png = call.argument<ByteArray>("png")
        val text = call.argument<String>("text")
        if (png == null && text.isNullOrEmpty()) {
            result.error("clipboard_empty", "没有可复制的内容", null)
            return
        }
        // Serialize copies, keep PNG I/O off the platform thread and leave the
        // previous clipboard intact until the new file is completely written.
        worker.execute {
            val directory = File(context.cacheDir, "notes-clipboard")
            val file = png?.let { File(directory, "${UUID.randomUUID()}.png") }
            val clip = try {
                if (file != null && png != null) {
                    directory.mkdirs()
                    file.writeBytes(png)
                    val uri = FileProvider.getUriForFile(context, "${context.packageName}.clipboard", file)
                    ClipData.newUri(context.contentResolver, "冬冉 Note", uri)
                } else {
                    ClipData.newPlainText("冬冉 Note", text)
                }
            } catch (_: Exception) {
                file?.delete()
                replyClipboard(result) { result.error("clipboard_image", "无法准备剪贴板图片", null) }
                return@execute
            }
            main.post {
                if (disposed) {
                    worker.execute { file?.delete() }
                    result.error("clipboard_cancelled", "文件接口已关闭", null)
                    return@post
                }
                try {
                    clipboard.setPrimaryClip(clip)
                } catch (_: RuntimeException) {
                    worker.execute { file?.delete() }
                    result.error("clipboard_write", "系统未能写入剪贴板", null)
                    return@post
                }
                result.success(clipboardRevision())
                // An app may open a URI after its paste event. Keep recent
                // copies available and only retire stale files in our cache.
                worker.execute {
                    val cutoff = System.currentTimeMillis() - 24 * 60 * 60 * 1000L
                    directory.listFiles()?.forEach {
                        if (it != file && it.extension == "png" && it.lastModified() < cutoff) it.delete()
                    }
                }
            }
        }
    }

    // Description and listener metadata only: never read clipboard contents here.
    private fun clipboardRevision(): String? {
        return try {
            val description = clipboard.primaryClipDescription ?: return null
            val generation = clipboardChanges.get()
            if (Build.VERSION.SDK_INT >= 26) "android:${description.timestamp}:$generation"
            else "android:$generation"
        } catch (_: SecurityException) { null }
    }

    private fun clipboardContent(result: MethodChannel.Result, imageOnly: Boolean = false) {
        if (disposed) {
            result.error("clipboard_cancelled", "文件接口已关闭", null)
            return
        }
        if (hostActivity.get()?.hasWindowFocus() != true) {
            result.error("clipboard_permission", "请在应用前台点按粘贴", null)
            return
        }
        // Platform calls arrive on main. Capture one ClipData; never read its
        // replacement while the worker resolves its granted image URI.
        val generation = clipboardChanges.get()
        val revision = clipboardRevision()
        val clip = try { clipboard.primaryClip } catch (_: SecurityException) {
            result.error("clipboard_permission", "系统拒绝读取剪贴板，请在应用前台点按粘贴", null)
            return
        }
        if (generation != clipboardChanges.get() || revision != clipboardRevision()) {
            result.error("clipboard_changed", "剪贴板已变化，请重新粘贴", null)
            return
        }
        if (clip == null && revision != null) {
            result.error("clipboard_permission", "系统未返回剪贴板内容，请检查粘贴权限或重新复制", null)
            return
        }
        val item = clip?.takeIf { it.itemCount > 0 }?.getItemAt(0)
        val text = if (imageOnly) null else item?.text?.toString()
        if (text != null && text.length > 100_000) {
            result.error("clipboard_text", "剪贴板文字超过长度限制", null)
            return
        }
        val uri = item?.uri
        worker.execute {
            if (disposed) {
                replyClipboard(result) { }
                return@execute
            }
            try {
                val image = uri?.let { readClipboardImage(it) }
                replyClipboard(result) {
                    if (generation != clipboardChanges.get() || revision != clipboardRevision()) {
                        result.error("clipboard_changed", "剪贴板已变化，请重新粘贴", null)
                    } else {
                        try {
                            if (imageOnly) result.success(image)
                            else result.success(buildMap<String, Any> {
                                if (image != null) put("image", image)
                                if (text != null) put("text", text)
                                if (revision != null) put("revision", revision)
                            })
                        } catch (_: OutOfMemoryError) {
                            result.error("clipboard_memory", "当前设备内存不足，请通过文件导入较小图片", null)
                        }
                    }
                }
            } catch (error: Exception) {
                replyClipboard(result) { result.error("clipboard_image", error.message ?: "无法读取剪贴板图片", null) }
            } catch (_: OutOfMemoryError) {
                replyClipboard(result) { result.error("clipboard_memory", "当前设备内存不足，请通过文件导入较小图片", null) }
            }
        }
    }

    private fun replyClipboard(result: MethodChannel.Result, reply: () -> Unit) {
        main.post {
            if (disposed) result.error("clipboard_cancelled", "文件接口已关闭", null)
            else reply()
        }
    }

    private fun readClipboardImage(uri: Uri): Map<String, Any>? {
        requireContentUri(uri)
        val mime = context.contentResolver.getType(uri)
        if (mime?.startsWith("image/") != true) return null
        val details = describe(uri)
        val clipboardLimit = minOf(IncomingFileRules.MAX_CLIPBOARD_BYTES, transferLimit)
        if (details.second != null && details.second!! > clipboardLimit) {
            throw IOException("剪贴板图片超过当前设备 ${clipboardLimit / 1024 / 1024} MiB 传输上限，请通过文件导入")
        }
        val bytes = context.contentResolver.openInputStream(uri)?.use { input ->
            ByteArrayOutputStream().use { output ->
                IncomingFileRules.copyBounded(input, output, clipboardLimit)
                output.toByteArray()
            }
        } ?: throw IOException("剪贴板图片已失效，请重新复制")
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        IncomingFileRules.requireImageDimensions(bounds.outWidth, bounds.outHeight)
        // Original bytes retain EXIF orientation, just as file imports do.
        val name = IncomingFileRules.importName(details.first ?: "粘贴图片", mime)
        return mapOf("name" to name, "data" to bytes)
    }

    private fun enqueue(uri: Uri, fallbackMime: String?) {
        requireContentUri(uri)
        val folder = inbox(context)
        val ready = readyFiles(context)
        if (ready.size >= IncomingFileRules.MAX_FILES) throw IOException("等待导入的文件过多，请分批导入")
        val occupied = ready.sumOf { File(folder, "${it.nameWithoutExtension}.bin").length() }
        val details = describe(uri)
        val declaredSize = details.second
        if (declaredSize != null && (declaredSize <= 0 || declaredSize > transferLimit)) {
            throw IOException("导入文件为空或超过当前设备 ${transferLimit / 1024 / 1024} MiB 传输上限")
        }
        val name = IncomingFileRules.importName(details.first, context.contentResolver.getType(uri) ?: fallbackMime)
        val id = UUID.randomUUID().toString()
        val temporary = File(folder, "$id.pending")
        val binary = File(folder, "$id.bin")
        val metadata = File(folder, "$id.json")
        try {
            val digest = MessageDigest.getInstance("SHA-256")
            val length = context.contentResolver.openInputStream(uri)?.use { input ->
                FileOutputStream(temporary).use { output ->
                    val count = IncomingFileRules.copyBounded(input, DigestOutputStream(output, digest),
                        minOf(transferLimit, IncomingFileRules.MAX_QUEUE_BYTES - occupied))
                    output.fd.sync()
                    count
                }
            } ?: throw IOException("系统未授予文件读取权限，请从“文件”重新分享")
            if (!temporary.renameTo(binary)) throw IOException("无法提交待导入文件")
            metadata.writeText(JSONObject().put("name", name).put("bytes", length)
                .put("sha256", hex(digest.digest())).toString(), Charsets.UTF_8)
        } catch (error: Exception) {
            binary.delete()
            metadata.delete()
            throw error
        } finally { temporary.delete() }
    }

    private fun describe(uri: Uri): Pair<String?, Long?> {
        var name: String? = null
        var length: Long? = null
        context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) {
                val nameColumn = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                val sizeColumn = cursor.getColumnIndex(OpenableColumns.SIZE)
                if (nameColumn >= 0 && !cursor.isNull(nameColumn)) name = cursor.getString(nameColumn)
                if (sizeColumn >= 0 && !cursor.isNull(sizeColumn)) length = cursor.getLong(sizeColumn).takeIf { it >= 0 }
            }
        }
        return name to length
    }

    private fun flushErrors() {
        while (pendingErrors.isNotEmpty()) channel.invokeMethod("incomingFileError", pendingErrors.removeAt(0))
    }

    fun dispose() {
        disposed = true
        clipboard.removePrimaryClipChangedListener(clipboardListener)
        channel.setMethodCallHandler(null)
        if (current?.get() === this) current = null
    }

    companion object {
        private val main = Handler(Looper.getMainLooper())
        private val worker = Executors.newSingleThreadExecutor { runnable -> Thread(runnable, "notes-file-io").apply { isDaemon = true } }
        private var current: WeakReference<NotesFilesBridge>? = null
        private val pendingErrors = mutableListOf<String>()
        private val idPattern = Regex("[a-f0-9-]{36}")
        private fun hex(bytes: ByteArray) = bytes.joinToString("") { "%02x".format(it) }
        private fun inbox(context: Context) = File(context.cacheDir, "notes-incoming-v1").apply { mkdirs() }
        private fun readyFiles(context: Context) = inbox(context).listFiles().orEmpty()
            .filter { it.isFile && it.extension == "json" && idPattern.matches(it.nameWithoutExtension) }
            .sortedBy { it.lastModified() }
        private fun cleanIncompleteCopies(context: Context) {
            val directory = inbox(context)
            directory.listFiles().orEmpty().forEach {
                if (it.extension == "pending" || (it.extension == "bin" && !File(directory, "${it.nameWithoutExtension}.json").exists())) it.delete()
            }
        }
        private fun requireContentUri(uri: Uri) {
            if (uri.scheme != "content") throw IOException("只接受系统授权的本地文件，请使用“文件”应用打开或分享")
        }
        private fun notifyPending() = main.post {
            current?.get()?.takeIf { !it.disposed && it.dartReady }?.channel?.invokeMethod("incomingFiles", null)
        }
        private fun emitError(message: String) = main.post {
            val bridge = current?.get()?.takeIf { !it.disposed && it.dartReady }
            if (bridge != null) bridge.channel.invokeMethod("incomingFileError", message)
            else if (pendingErrors.size < 32) pendingErrors.add(message)
        }
    }
}
