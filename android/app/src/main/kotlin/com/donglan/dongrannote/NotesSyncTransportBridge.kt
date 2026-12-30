package com.donglan.dongrannote

import android.content.Context
import android.os.Handler
import android.os.Looper
import dev.globalsend.sdk.AndroidAttachmentSource
import dev.globalsend.sdk.AndroidBatchDispatcher
import dev.globalsend.sdk.AndroidKeyStoreIdentity
import dev.globalsend.sdk.AndroidProviderWork
import dev.globalsend.sdk.BatchDispatcher
import dev.globalsend.sdk.CenterClient
import dev.globalsend.sdk.ProviderBatchStore
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.net.SocketTimeoutException
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors
import javax.net.ssl.SSLException

/** Bounded Android TLS operations only. Dart owns the SDK state and business executor. */
internal class NotesSyncTransportBridge(
    @Suppress("UNUSED_PARAMETER") context: Context,
    messenger: BinaryMessenger,
    private val identity: () -> AndroidKeyStoreIdentity,
) : MethodChannel.MethodCallHandler {
    private val channel = MethodChannel(messenger, "lightweight_notes/sync_transport")
    private val main = Handler(Looper.getMainLooper())
    private val gate = Any()
    private val workers = Executors.newCachedThreadPool { task ->
        Thread(task, "notes-sync-transport").apply { isDaemon = true }
    }
    private val cleaner = Executors.newSingleThreadExecutor { task ->
        Thread(task, "notes-sync-drain").apply { isDaemon = true }
    }
    private val bindings = mutableMapOf<Long, Binding>()
    private val active = mutableSetOf<CompletableFuture<Void>>()
    private val objects = NotesSyncObjectTransport(identity)
    private var nextBinding = 1L
    private var pumping = false
    private var pumpingFile = false
    private var draining = false
    private var drainFuture: CompletableFuture<Void>? = null
    private var drainFailed = false
    private var disposalFuture: CompletableFuture<Void>? = null
    private var disposalFailed = false

    private class Binding(
        val id: Long, val group: String, val work: AndroidProviderWork,
        val source: AndroidAttachmentSource,
    ) {
        var servingAttachment = false
        var closing = false
        var sourceClosed = false
        var scopes: NotesSyncAttachmentScopes? = null
    }

    init { channel.setMethodCallHandler(this) }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "drain") {
            beginDrain().whenComplete { _, error ->
                main.post {
                    if (error == null) result.success(null)
                    else result.error("transport_drain", "文件传输资源尚未全部释放，请重试关闭", null)
                }
            }
            return
        }
        synchronized(gate) {
            if (draining) {
                main.post { result.error("closed", "文件传输接口正在关闭", null) }
                return
            }
            if (call.method !in METHODS) { main.post { result.notImplemented() }; return }
            val done = CompletableFuture<Void>()
            active.add(done)
            workers.execute {
                val reply: () -> Unit = try {
                    val value = execute(call.method, NotesSyncTransportValues(call.arguments))
                    val success: () -> Unit = { result.success(value) }
                    success
                } catch (error: Exception) {
                    val details = notesSyncTransportFailure(error)
                    val failed: () -> Unit = { result.error(errorCode(error), details["message"] as String, details) }
                    failed
                } catch (_: LinkageError) {
                    { result.error("sdk_unavailable", "文件发送 SDK 不可用", null) }
                }
                main.post {
                    try { reply() }
                    finally {
                        synchronized(gate) { active.remove(done) }
                        done.complete(null)
                    }
                }
            }
        }
    }

    private fun execute(method: String, args: NotesSyncTransportValues): Any? = when (method) {
        "openBinding" -> openBinding(args)
        "pump" -> pump(args)
        "pumpFile" -> pumpFile(args)
        "serveAttachment" -> serveAttachment(args)
        "updateAttachmentScopes" -> { updateAttachmentScopes(args); null }
        "closeBinding" -> { closeBinding(args.long("bindingId")); null }
        "openObjects" -> objects.open(args)
        "serveObject" -> { objects.serve(); null }
        "sendObject" -> { objects.send(args); null }
        "closeObjects" -> { objects.close(); null }
        else -> throw IllegalArgumentException()
    }

    private fun openBinding(args: NotesSyncTransportValues): Map<String, Any> {
        val center = args.long("centerId")
        val store = args.long("storeId")
        val group = args.string("groupId")
        val address = args.string("address")
        NotesSyncTransportValues.requireIpv4(address)
        val port = args.port("attachmentPort")
        val work = AndroidProviderWork.fromDart(center, store)
        val source = AndroidAttachmentSource(address, port, IDLE_SOURCE_MS)
        val binding = synchronized(gate) {
            Binding(nextBinding++, group, work, source).also { bindings[it.id] = it }
        }
        try {
            synchronized(gate) { check(!draining) }
            return mapOf("bindingId" to binding.id, "attachmentPort" to source.localPort())
        } catch (error: Throwable) {
            try { releaseBinding(binding) } catch (_: Exception) { /* drain retains ownership */ }
            throw error
        }
    }

    private fun pump(args: NotesSyncTransportValues): Map<String, Any> {
        synchronized(gate) { check(!pumping); pumping = true }
        try {
            val work = AndroidProviderWork.fromDart(args.long("centerId"), args.long("storeId"))
            val report = AndroidBatchDispatcher.pumpWorkWithRestrictedFileRelay(identity(), work,
                BatchDispatcher.Options(5000, 5000, args.port("attachmentPort"), 64),
                revoked(work, args.string("groupId")))
            return mapOf("attempted" to report.attempted(), "transportStatus" to report.transportStatus(),
                "peerStatus" to report.peerStatus(), "directoryCacheStatus" to report.directoryCacheStatus(),
                "retryAfterMs" to report.retryAfterMs(), "waitingAuthorization" to report.waitingAuthorization(),
                "waitingRecovery" to report.waitingRecovery(), "unplanned" to report.unplanned(),
                "moreToScan" to report.moreToScan())
        } finally { synchronized(gate) { pumping = false } }
    }

    private fun pumpFile(args: NotesSyncTransportValues): Map<String, Any> {
        val requestId = args.string("requestId")
        require(requestId.isNotEmpty())
        // A separate lease allows one ordinary-file step alongside sync, never
        // two file exchanges. Both calls remain in active until their replies settle.
        synchronized(gate) { check(!pumpingFile); pumpingFile = true }
        try {
            val work = AndroidProviderWork.fromDart(args.long("centerId"), args.long("storeId"))
            val report = AndroidBatchDispatcher.pumpFileWork(identity(), work, requestId,
                BatchDispatcher.Options(5000, 5000, args.port("attachmentPort"), 64),
                revoked(work, args.string("groupId")), false)
            return mapOf("attempted" to report.attempted(), "transportStatus" to report.transportStatus(),
                "peerStatus" to report.peerStatus(), "directoryCacheStatus" to report.directoryCacheStatus(),
                "retryAfterMs" to report.retryAfterMs(), "waitingAuthorization" to report.waitingAuthorization(),
                "waitingRecovery" to report.waitingRecovery(), "unplanned" to report.unplanned(),
                "moreToScan" to report.moreToScan())
        } finally { synchronized(gate) { pumpingFile = false } }
    }

    private fun updateAttachmentScopes(args: NotesSyncTransportValues) {
        val next = NotesSyncAttachmentScopes(args)
        synchronized(gate) {
            val binding = bindings[args.long("bindingId")] ?: throw IllegalArgumentException()
            check(!draining && !binding.closing)
            if (next.newerThan(binding.scopes)) binding.scopes = next
        }
    }

    private fun serveAttachment(args: NotesSyncTransportValues): Any? {
        val binding = synchronized(gate) {
            val found = bindings[args.long("bindingId")] ?: throw IllegalArgumentException()
            check(!draining && !found.closing && !found.servingAttachment)
            found.servingAttachment = true
            found
        }
        try {
            binding.source.serveWorkOnce(binding.work, binding.group, identity(), 5000, 5000,
                revoked(binding.work, binding.group)) { source, recipient, destination, batchId ->
                val scopes = synchronized(gate) { binding.scopes }
                source.applicationId() == APPLICATION_ID && source.spaceId() == SPACE_ID &&
                    destination.applicationId() == recipient.applicationId() &&
                    scopes != null && scopes.permits(batchId, recipient.deviceId(),
                        recipient.applicationId(), recipient.installationId(), destination.spaceId()) &&
                    synchronized(gate) { !draining && !binding.closing && binding.scopes === scopes }
            }
            return null
        } finally { synchronized(gate) { binding.servingAttachment = false } }
    }

    private fun closeBinding(id: Long) {
        val binding = synchronized(gate) {
            val found = bindings[id] ?: throw IllegalArgumentException()
            check(!found.servingAttachment)
            found.closing = true
            found
        }
        releaseBinding(binding)
    }

    private fun releaseBinding(binding: Binding) {
        synchronized(binding) {
            synchronized(gate) {
                binding.closing = true
                binding.scopes = null
            }
            if (!binding.sourceClosed) {
                binding.source.close()
                binding.sourceClosed = true
            }
            synchronized(gate) {
                if (!binding.servingAttachment) bindings.remove(binding.id)
            }
        }
    }

    private fun revoked(work: AndroidProviderWork, group: String) = CenterClient.KnownRevoked { device, app, install ->
        try { work.peerDenied(group, device, app, install) }
        catch (_: Exception) { true }
        catch (_: LinkageError) { true }
    }

    private fun beginDrain(): CompletableFuture<Void> = synchronized(gate) {
        drainFuture?.let { if (!drainFailed) return@synchronized it }
        draining = true
        drainFailed = false
        val future = CompletableFuture<Void>()
        drainFuture = future
        val accepted = active.toTypedArray()
        cleaner.execute {
            try {
                // Stop accepting new attachments and retain owners until in-flight calls return.
                objects.close()
                synchronized(gate) { bindings.values.toList() }.forEach {
                    try { releaseBinding(it) } catch (_: Exception) { /* final pass retries */ }
                }
                CompletableFuture.allOf(*accepted).join()
                objects.close()
                var failed = false
                synchronized(gate) { bindings.values.toList() }.forEach {
                    try { releaseBinding(it) } catch (_: Exception) { failed = true }
                }
                check(!failed)
                synchronized(gate) {
                    // Dart drains an installation before retrying or switching
                    // accounts. The engine still owns this method channel.
                    if (disposalFuture == null) {
                        drainFuture = null
                        draining = false
                    } else {
                        workers.shutdown()
                        cleaner.shutdown()
                    }
                }
                future.complete(null)
            } catch (_: Exception) {
                synchronized(gate) {
                    drainFailed = true
                    future.completeExceptionally(IllegalStateException("文件传输资源尚未全部释放"))
                }
            } catch (_: LinkageError) {
                synchronized(gate) {
                    drainFailed = true
                    future.completeExceptionally(IllegalStateException("文件发送 SDK 关闭操作失败"))
                }
            }
        }
        future
    }

    /** Await before closing Dart center/store or releasing the borrowed installation key. */
    fun dispose(): CompletableFuture<Void> = synchronized(gate) {
        disposalFuture?.let { if (!disposalFailed) return@synchronized it }
        val future = CompletableFuture<Void>()
        disposalFuture = future
        disposalFailed = false
        draining = true
        val detachAndDrain = {
            channel.setMethodCallHandler(null)
            beginDrain().whenComplete { _, error ->
                if (error == null) future.complete(null)
                else synchronized(gate) {
                    disposalFailed = true
                    future.completeExceptionally(error)
                }
            }
            Unit
        }
        if (Looper.myLooper() == main.looper) detachAndDrain()
        else main.post { detachAndDrain() }
        future
    }

    private fun errorCode(error: Exception) = when (error) {
        is IllegalArgumentException -> "invalid_arguments"
        is IllegalStateException -> "transport_busy"
        else -> "transport_failed"
    }

    companion object {
        private const val IDLE_SOURCE_MS = 600
        private const val APPLICATION_ID = "com.donglan.dongrannote"
        private const val SPACE_ID = "library"
        private val METHODS = setOf("openBinding", "pump", "pumpFile", "serveAttachment",
            "updateAttachmentScopes", "closeBinding", "openObjects", "serveObject", "sendObject", "closeObjects")
    }
}

/** Preserve Java platform transport failure categories without exposing exception messages. */
internal fun notesSyncTransportFailure(error: Exception): Map<String, Any> = buildMap {
    put("exceptionType", error.javaClass.name)
    put("message", when (error) {
        is IllegalArgumentException -> "文件传输参数无效"
        is IllegalStateException -> "文件传输资源忙或已关闭"
        else -> "文件传输操作失败"
    })
    when (error) {
        is ProviderBatchStore.BatchException -> put("status", error.status())
        is CenterClient.CenterException -> {
            put("status", error.status()); put("httpStatus", error.httpStatus())
            put("transportKind", error.transportKind())
        }
        is SocketTimeoutException -> put("status", 12)
        is SSLException -> put("status", 17)
        is IOException -> put("status", 16)
    }
}

internal class NotesSyncTransportValues(value: Any?) {
    private val map = value as? Map<*, *> ?: throw IllegalArgumentException()
    fun string(name: String) = map[name] as? String ?: throw IllegalArgumentException()
    fun long(name: String): Long = when (val value = map[name]) {
        is Long -> value
        is Int -> value.toLong()
        else -> throw IllegalArgumentException()
    }
    fun port(name: String): Int = long(name).also { require(it in 0..65535) }.toInt()
    fun list(name: String) = map[name] as? List<*> ?: throw IllegalArgumentException()
    fun bytes(name: String) = map[name] as? ByteArray ?: throw IllegalArgumentException()
    companion object {
        fun requireIpv4(address: String) {
            val parts = address.split('.')
            require(parts.size == 4 && parts.all {
                it.isNotEmpty() && it.length <= 3 && it.all { char -> char in '0'..'9' } &&
                    (it.length == 1 || it[0] != '0') && it.toInt() in 0..255
            })
            require(address != "0.0.0.0")
        }
    }
}

/** Only ordinary-file destination grants may authorize the single source. */
internal class NotesSyncAttachmentScopes(args: NotesSyncTransportValues) {
    private val revision = args.long("revision").also { require(it > 0) }
    private val allowed = args.list("allowed").map { NotesSyncTransportAllowed(NotesSyncTransportValues(it)) }

    fun newerThan(previous: NotesSyncAttachmentScopes?) = previous == null || revision > previous.revision

    fun permits(batch: String, device: String, app: String, install: String, space: String): Boolean =
        space == "globalsend.files" && allowed.any { it.matches(batch, device, app, install, space) }
}

internal class NotesSyncTransportAllowed(args: NotesSyncTransportValues) {
    private val batch = args.string("batchId").also { require(it.isNotEmpty()) }
    private val device = args.string("deviceId").also { require(it.isNotEmpty()) }
    private val application = args.string("applicationId").also { require(it.isNotEmpty()) }
    private val installation = args.string("installationId").also { require(it.isNotEmpty()) }
    private val space = args.string("spaceId").also { require(it == "globalsend.files") }
    fun matches(batch: String, device: String, app: String, install: String, space: String) =
        this.batch == batch && this.device == device && application == app && installation == install && this.space == space
}
