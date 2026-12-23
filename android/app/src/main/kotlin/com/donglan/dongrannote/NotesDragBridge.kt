package com.donglan.dongrannote

import android.app.Activity
import android.app.ActivityManager
import android.content.ClipData
import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.database.MatrixCursor
import android.graphics.Canvas
import android.graphics.BitmapFactory
import android.graphics.Paint
import android.graphics.Point
import android.graphics.RectF
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.provider.OpenableColumns
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.system.StructPollfd
import android.view.DragEvent
import android.view.View
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.FileNotFoundException
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.Semaphore
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/** Only system-granted content:// drops enter; an in-app drag never reimports its export. */
internal class NotesDragBridge(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "lightweight_notes/drop")
    private val main = Handler(Looper.getMainLooper())
    private val resolver = activity.contentResolver
    private val limit = IncomingFileRules.transferLimit(
        (activity.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager).memoryClass)
    private var view: View? = null
    private var receiver: Int? = null
    private var documents = false
    private var pdf = false
    private var armed: Map<*, *>? = null
    private var liftTimer: Runnable? = null
    private var session: Source? = null
    private var receiving = false
    @Volatile private var disposed = false

    private data class Source(val id: String, val fileTokens: List<String>, val local: Boolean)

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "enable" -> {
                    cancelArm()
                    receiver = call.argument<Int>("receiver")
                    documents = call.argument<Boolean>("documents") == true
                    pdf = call.argument<Boolean>("pdf") == true
                    receiving = false
                }
                "disable" -> {
                    cancelArm()
                    receiver = null
                    receiving = false
                }
                "armDrag" -> {
                    cancelArm()
                    val offer = call.arguments as? Map<*, *>
                    if (!disposed && receiver != null && session == null && offer != null) {
                        armed = offer
                        val delay = (offer["holdMs"] as? Number)?.toLong() ?: 0
                        if (delay > 0) {
                            liftTimer = Runnable { if (armed === offer) startDrag(offer) }
                                .also { main.postDelayed(it, delay) }
                        }
                    }
                }
                "beginArmDrag" -> {
                    val offer = armed
                    if (offer != null && offer["id"] == call.arguments) startDrag(offer)
                }
                "disarmDrag" -> {
                    if (armed?.get("id") == call.arguments) cancelArm()
                }
                else -> {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
            }
            result.success(null)
        }
    }

    fun attach(host: View) {
        view = host
        host.setOnDragListener { _, event -> handleDrag(event, host.resources.displayMetrics.density) }
    }

    private fun cancelArm() {
        liftTimer?.let { main.removeCallbacks(it) }
        liftTimer = null
        armed?.get("id")?.let { channel.invokeMethod("discardDrag", it) }
        armed = null
    }

    private fun startDrag(offer: Map<*, *>) {
        val host = view ?: return
        val id = offer["id"] as? String ?: return
        val text = (offer["text"] as? String)?.takeIf { it.isNotEmpty() }
        val name = (offer["name"] as? String)?.let(IncomingFileRules::safeName)
        val mime = (offer["mimeType"] as? String) ?: "application/octet-stream"
        val rawFiles = offer["files"] as? List<*>
        val files = if (rawFiles != null) {
            // Reject an invalid batch as a whole; never silently export a subset.
            rawFiles.map { raw ->
                val file = raw as? Map<*, *> ?: return
                val filename = file["name"] as? String ?: return
                IncomingFileRules.safeName(filename) to
                    ((file["mimeType"] as? String) ?: "application/octet-stream")
            }.takeIf { it.isNotEmpty() } ?: return
        } else if (text == null && name != null) listOf(name to mime) else emptyList()
        if (text == null && files.isEmpty()) return
        liftTimer?.let { main.removeCallbacks(it) }
        liftTimer = null
        armed = null
        channel.invokeMethod("retainDrag", id)
        val remaining = AtomicInteger(files.size)
        val tokens = files.mapIndexed { index, (filename, type) ->
            NotesDragProvider.offer(filename, type,
                { complete -> readSource(id, if (rawFiles == null) null else index, complete) },
                { if (remaining.decrementAndGet() == 0) channel.invokeMethod("releaseDrag", id) })
        }
        val clip = if (tokens.isEmpty()) ClipData.newPlainText("文字", text) else {
            fun item(token: String) = ClipData.Item(Uri.Builder().scheme("content")
                .authority("${activity.packageName}.drag").appendPath(token).build())
            ClipData(files.first().first, files.map { it.second }.distinct().toTypedArray(), item(tokens.first())).apply {
                tokens.drop(1).forEach { addItem(item(it)) }
            }
        }
        val source = Source(id, tokens, offer["local"] == true)
        session = source
        val flags = View.DRAG_FLAG_GLOBAL or if (tokens.isNotEmpty()) View.DRAG_FLAG_GLOBAL_URI_READ else 0
        val started = host.startDragAndDrop(clip, CompactDragShadow(host, offer), source, flags)
        if (started) channel.invokeMethod("dragStarted", id)
        else dismissSession(source, now = true)
    }

    private fun readSource(id: String, index: Int?, complete: (ByteArray?) -> Unit) {
        main.post {
            if (disposed) { complete(null); return@post }
            channel.invokeMethod("prepareDrag", if (index == null) id else mapOf("id" to id, "index" to index), object : MethodChannel.Result {
                override fun success(result: Any?) {
                    complete((result as? ByteArray)?.takeIf { it.isNotEmpty() && it.size <= limit })
                }
                override fun error(code: String, message: String?, details: Any?) = complete(null)
                override fun notImplemented() = complete(null)
            })
        }
    }

    private fun dismissSession(source: Source, now: Boolean = false) {
        if (session == source) session = null
        channel.invokeMethod("dragEnded", source.id)
        if (source.fileTokens.isEmpty()) channel.invokeMethod("releaseDrag", source.id)
        else source.fileTokens.forEach { NotesDragProvider.retire(it, now) }
    }

    private fun handleDrag(event: DragEvent, density: Float): Boolean {
        val local = event.localState as? Source
        if (event.action == DragEvent.ACTION_DRAG_ENDED) {
            if (local != null) dismissSession(local)
            return true
        }
        val route = receiver ?: return false
        if (local != null && !local.local) return false
        val point = mapOf("x" to event.x.toDouble() / density, "y" to event.y.toDouble() / density)
        if (local != null) {
            when (event.action) {
                DragEvent.ACTION_DRAG_LOCATION ->
                    channel.invokeMethod("localDrag", point + ("id" to local.id))
                DragEvent.ACTION_DRAG_EXITED ->
                    channel.invokeMethod("localDrag", mapOf("id" to local.id))
                DragEvent.ACTION_DROP ->
                    channel.invokeMethod("localDrag", point + mapOf("id" to local.id, "commit" to true))
            }
            return true
        }
        if (event.action == DragEvent.ACTION_DRAG_STARTED) return !receiving
        if (event.action != DragEvent.ACTION_DROP) return true
        val clip = event.clipData ?: return false
        if (receiving || clip.itemCount > 32) return false
        val permission = activity.requestDragAndDropPermissions(event)
        receiving = true
        val allowDocuments = documents
        val allowPdf = documents || pdf
        channel.invokeMethod("dropBegin", point + ("receiver" to route), object : MethodChannel.Result {
            override fun success(result: Any?) {
                if (result != true || receiver != route || disposed) {
                    permission?.release()
                    if (receiver == route) receiving = false
                    return
                }
                readDrop(clip, allowDocuments, allowPdf, point, route) { permission?.release() }
            }
            override fun error(code: String, message: String?, details: Any?) = success(false)
            override fun notImplemented() = success(false)
        })
        return true
    }

    private fun readDrop(clip: ClipData, allowDocuments: Boolean, allowPdf: Boolean,
                         point: Map<String, Double>, route: Int, release: () -> Unit) {
        dropReaders.execute {
            try {
                var remaining = limit
                var imageRemaining = 32L * 1024 * 1024
                val items = mutableListOf<Map<String, Any>>()
                for (i in 0 until clip.itemCount) {
                    val item = clip.getItemAt(i)
                    val uri = item.uri
                    if (uri == null) {
                        val text = item.text?.toString()?.takeIf { it.isNotBlank() && it.length <= 100000 }
                        if (text != null) items.add(point + ("text" to text))
                        continue
                    }
                    if (uri.scheme != "content") continue
                    val mime = resolver.getType(uri)
                    var name: String? = null
                    resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
                        if (it.moveToFirst()) name = it.getString(0)
                    }
                    val markdown = name?.substringAfterLast('.', "")?.lowercase() in setOf("md", "markdown")
                    val filename = when {
                        markdown -> IncomingFileRules.safeName(name)
                        mime == "text/markdown" || mime == "text/x-markdown" ->
                            IncomingFileRules.safeName(name) + ".md"
                        mime == "application/vnd.lightweightnotes.document" ->
                            IncomingFileRules.safeName(name).let { if (it.endsWith(".dlnote", true)) it else "$it.dlnote" }
                        mime == "text/plain" || name?.endsWith(".txt", true) == true ->
                            IncomingFileRules.safeName(name).let { if (it.endsWith(".txt", true)) it else "$it.txt" }
                        else -> runCatching { IncomingFileRules.importName(name, mime) }.getOrNull() ?: continue
                    }
                    val ext = filename.substringAfterLast('.').lowercase()
                    val paper = ext in setOf("pdf", "md", "markdown")
                    if (!((allowDocuments && ext == "dlnote") || (allowPdf && paper) ||
                            ext in setOf("png", "jpg", "jpeg", "webp", "bmp", "txt"))) continue
                    val doc = ext == "dlnote" || paper
                    val itemLimit = when {
                        doc -> remaining
                        ext == "txt" -> minOf(remaining, 400_000)
                        else -> minOf(remaining, imageRemaining, 16L * 1024 * 1024)
                    }
                    val bytes = resolver.openInputStream(uri)?.use { input ->
                        val buffer = ByteArrayOutputStream()
                        val size = IncomingFileRules.copyBounded(input, buffer, itemLimit)
                        remaining -= size
                        if (!doc && ext != "txt") imageRemaining -= size
                        buffer.toByteArray()
                    } ?: continue
                    items.add(if (ext == "txt") point + ("text" to bytes.toString(Charsets.UTF_8))
                    else point + mapOf("name" to filename, "bytes" to bytes, "document" to doc))
                }
                if (items.size > 8) throw IllegalArgumentException("每次最多拖入 8 项")
                main.post {
                    if (!disposed && receiver == route) {
                        receiving = false
                        channel.invokeMethod("dropBatch", mapOf("receiver" to route, "items" to items))
                    }
                }
            } catch (failure: Exception) {
                main.post {
                    if (!disposed && receiver == route) {
                        receiving = false
                        channel.invokeMethod("dropError", mapOf("receiver" to route,
                            "message" to (failure.message ?: "无法读取拖入内容")))
                    }
                }
            } finally { release() }
        }
    }

    fun dispose() {
        disposed = true
        cancelArm()
        session?.let { dismissSession(it, now = true) }
        view?.setOnDragListener(null)
        view = null
        channel.setMethodCallHandler(null)
    }

    private class CompactDragShadow(view: View, offer: Map<*, *>) : View.DragShadowBuilder(view) {
        private val density = view.resources.displayMetrics.density
        private val bitmap = (offer["preview"] as? ByteArray)?.let {
            BitmapFactory.decodeByteArray(it, 0, it.size)
        }
        private fun pixels(raw: Any?, fallback: Double) =
            (((raw as? Number)?.toDouble() ?: fallback) * density).toInt()
        private val width = if (bitmap == null) pixels(null, 44.0)
            else pixels(offer["previewWidth"], 64.0).coerceAtLeast(1)
        private val height = if (bitmap == null) pixels(null, 44.0)
            else pixels(offer["previewHeight"], 64.0).coerceAtLeast(1)
        private val grabX = if (bitmap == null) width / 2
            else pixels(offer["hotspotX"], 0.0).coerceIn(0, width)
        private val grabY = if (bitmap == null) height / 2
            else pixels(offer["hotspotY"], 0.0).coerceIn(0, height)
        private val count = (offer["count"] as? Number)?.toInt() ?: 1
        private val badgeRadius = pixels(null, 10.0).toFloat()
        private val badgeText = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = 0xffffffff.toInt()
            textSize = 12f * density
            textAlign = Paint.Align.CENTER
            typeface = android.graphics.Typeface.DEFAULT_BOLD
        }
        private val badgeWidth = maxOf(badgeRadius * 2, badgeText.measureText("$count") + 10 * density)
        override fun onProvideShadowMetrics(sizeOut: Point, hotspot: Point) {
            val extra = if (count > 1) badgeRadius.toInt() else 0
            sizeOut.set(width + if (count > 1) (badgeWidth / 2).toInt() else 0, height + extra)
            hotspot.set(grabX, grabY + extra)
        }
        override fun onDrawShadow(canvas: Canvas) {
            val saved = canvas.save()
            if (count > 1) canvas.translate(0f, badgeRadius)
            drawPreview(canvas)
            canvas.restoreToCount(saved)
            if (count > 1) {
                val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0xff3b82f6.toInt() }
                canvas.drawRoundRect(RectF(width - badgeWidth / 2, 0f, width + badgeWidth / 2, badgeRadius * 2), badgeRadius, badgeRadius, paint)
                canvas.drawText("$count", width.toFloat(), badgeRadius - (badgeText.ascent() + badgeText.descent()) / 2, badgeText)
            }
        }
        private fun drawPreview(canvas: Canvas) {
            if (bitmap != null) {
                canvas.drawBitmap(bitmap, null, RectF(0f, 0f, width.toFloat(), height.toFloat()),
                    Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG))
                return
            }
            val size = width
            val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0xff343e50.toInt() }
            canvas.drawRoundRect(RectF(0f, 0f, size.toFloat(), size.toFloat()), size / 5f, size / 5f, paint)
            paint.color = 0xffe4eaff.toInt()
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = size / 18f
            canvas.drawRoundRect(RectF(size * .3f, size * .22f, size * .7f, size * .78f), size / 16f, size / 16f, paint)
        }
    }
}

/** An opaque, time-bounded URI granted solely by Android's drag session. */
class NotesDragProvider : ContentProvider() {
    private data class Offer(val name: String, val mime: String,
                             val read: ((ByteArray?) -> Unit) -> Unit, val release: () -> Unit)

    override fun onCreate(): Boolean = true
    private fun offer(uri: Uri) = uri.pathSegments.singleOrNull()?.let(offers::get)
    override fun getType(uri: Uri): String? = offer(uri)?.mime
    override fun query(uri: Uri, projection: Array<out String>?, selection: String?,
                       selectionArgs: Array<out String>?, sortOrder: String?): Cursor? {
        val value = offer(uri) ?: return null
        val columns = projection ?: arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
        return MatrixCursor(columns).apply {
            addRow(columns.map { if (it == OpenableColumns.DISPLAY_NAME) value.name else null })
        }
    }
    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        val value = offer(uri)?.takeIf { mode == "r" } ?: throw FileNotFoundException()
        if (!outboundSlots.tryAcquire()) throw FileNotFoundException("拖出文件请求过多，请重试")
        val (reader, writer) = try {
            ParcelFileDescriptor.createReliablePipe()
        } catch (failure: Exception) {
            outboundSlots.release()
            throw failure
        }
        val finished = AtomicBoolean()
        lateinit var prepareTimeout: Runnable
        fun complete(bytes: ByteArray?) {
            if (!finished.compareAndSet(false, true)) return
            main.removeCallbacks(prepareTimeout)
            if (bytes == null) {
                closeFailedPipe(writer, "无法读取拖出文件")
                outboundSlots.release()
                return
            }
            dropWriters.execute {
                try {
                    sendThroughPipe(writer, bytes)
                    writer.close()
                } catch (failure: Exception) {
                    closeFailedPipe(writer, failure.message ?: "无法传送拖出文件")
                } finally {
                    outboundSlots.release()
                }
            }
        }
        prepareTimeout = Runnable { complete(null) }
        main.postDelayed(prepareTimeout, 45000)
        try {
            value.read(::complete)
        } catch (_: Exception) {
            complete(null)
        }
        return reader
    }

    private fun closeFailedPipe(writer: ParcelFileDescriptor, message: String) {
        if (runCatching { writer.closeWithError(message) }.isFailure) {
            runCatching { writer.close() }
        }
    }

    override fun insert(uri: Uri, values: ContentValues?): Uri? = throw UnsupportedOperationException()
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = throw UnsupportedOperationException()
    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int = throw UnsupportedOperationException()

    internal companion object {
        private val main = Handler(Looper.getMainLooper())
        private val offers = ConcurrentHashMap<String, Offer>()
        private val outboundSlots = Semaphore(4)
        private val dropWriters = Executors.newFixedThreadPool(2) { work ->
            Thread(work, "notes-drag-outbound").apply { isDaemon = true }
        }

        private fun sendThroughPipe(writer: ParcelFileDescriptor, bytes: ByteArray) {
            val fd = writer.fileDescriptor
            val flags = Os.fcntlInt(fd, OsConstants.F_GETFL, 0)
            Os.fcntlInt(fd, OsConstants.F_SETFL, flags or OsConstants.O_NONBLOCK)
            val poll = StructPollfd().apply {
                this.fd = fd
                events = OsConstants.POLLOUT.toShort()
            }
            val polls = arrayOf(poll)
            writeDragChunks(bytes, idleLimitMs = 15000, now = SystemClock::elapsedRealtime,
                write = { data, offset, size ->
                    try {
                        Os.write(fd, data, offset, size)
                    } catch (failure: ErrnoException) {
                        if (failure.errno == OsConstants.EAGAIN ||
                            failure.errno == OsConstants.EINTR) 0 else throw failure
                    }
                },
                waitWritable = { timeout ->
                    val badEvents = OsConstants.POLLERR or OsConstants.POLLHUP or OsConstants.POLLNVAL
                    val ready = Os.poll(polls, timeout)
                    if (poll.revents.toInt() and badEvents != 0) {
                        throw java.io.IOException("接收应用已关闭拖出文件")
                    }
                    ready > 0
                })
        }
        fun offer(name: String, mime: String, read: ((ByteArray?) -> Unit) -> Unit,
                  release: () -> Unit): String = UUID.randomUUID().toString().also { token ->
            offers[token] = Offer(name, mime, read, release)
            main.postDelayed({ retire(token, now = true) }, 5 * 60 * 1000)
        }

        fun retire(token: String, now: Boolean) {
            if (now) offers.remove(token)?.release?.invoke()
            else main.postDelayed({ retire(token, now = true) }, 60 * 1000)
        }
    }
}

private val dropReaders = Executors.newFixedThreadPool(2) { work ->
    Thread(work, "notes-drag-inbound").apply { isDaemon = true }
}
