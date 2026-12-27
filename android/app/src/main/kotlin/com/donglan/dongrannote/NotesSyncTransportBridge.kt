package com.donglan.dongrannote

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Handler
import android.os.Looper
import dev.globalsend.sdk.AndroidAttachmentSource
import dev.globalsend.sdk.AndroidBatchDispatcher
import dev.globalsend.sdk.AndroidBatchListener
import dev.globalsend.sdk.AndroidCenterWork
import dev.globalsend.sdk.AndroidDiscoveryUdp
import dev.globalsend.sdk.AndroidKeyStoreIdentity
import dev.globalsend.sdk.AndroidProviderWork
import dev.globalsend.sdk.BatchDispatcher
import dev.globalsend.sdk.BatchDownloadJob
import dev.globalsend.sdk.CenterClient
import dev.globalsend.sdk.DiscoveryUdp
import dev.globalsend.sdk.ProviderBatchAccess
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
    context: Context,
    messenger: BinaryMessenger,
    private val identity: () -> AndroidKeyStoreIdentity,
) : MethodChannel.MethodCallHandler {
    private val channel = MethodChannel(messenger, "lightweight_notes/sync_transport")
    private val context = context.applicationContext
    private val main = Handler(Looper.getMainLooper())
    private val gate = Any()
    private val workers = Executors.newCachedThreadPool { task ->
        Thread(task, "notes-sync-transport").apply { isDaemon = true }
    }
    private val cleaner = Executors.newSingleThreadExecutor { task ->
        Thread(task, "notes-sync-drain").apply { isDaemon = true }
    }
    private val bindings = mutableMapOf<Long, Binding>()
    private val jobs = mutableMapOf<Long, Download>()
    private val discoveries = mutableMapOf<Long, Discovery>()
    private val active = mutableSetOf<CompletableFuture<Void>>()
    private var nextBinding = 1L
    private var nextDiscovery = 1L
    private var pumping = false
    private var pumpingFile = false
    private var relayWork: AndroidProviderWork? = null
    private var draining = false
    private var drainFuture: CompletableFuture<Void>? = null
    private var drainFailed = false
    private var disposalFuture: CompletableFuture<Void>? = null
    private var disposalFailed = false

    private class Binding(
        val id: Long, val centerId: Long, val storeId: Long, val group: String,
        val work: AndroidProviderWork, val listener: AndroidBatchListener,
        val source: AndroidAttachmentSource?,
    ) {
        var serving = false
        var servingAttachment = false
        var closing = false
        var listenerClosed = false
        var sourceClosed = source == null
        var fileScopeRevision = 0L
        var fileScopes = emptyList<NotesSyncTransportAllowed>()
    }
    private class Download(val job: BatchDownloadJob, val binding: Binding) {
        var ready = false
        var running = false
        var closing = false
    }
    private class Discovery(val owner: AndroidDiscoveryUdp) {
        var closing = false
        var closed = false
        var operation: CompletableFuture<Void>? = null
    }

    init { channel.setMethodCallHandler(this) }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "drain") {
            beginDrain().whenComplete { _, error ->
                main.post {
                    if (error == null) result.success(null)
                    else result.error("transport_drain", "同步传输资源尚未全部释放，请重试关闭", null)
                }
            }
            return
        }
        synchronized(gate) {
            if (draining) {
                main.post { result.error("closed", "同步传输接口正在关闭", null) }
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
                    { result.error("sdk_unavailable", "同步 SDK 不可用", null) }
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

    // Metered Wi-Fi is still Wi-Fi. On Android 8 a VPN may only expose
    // its underlying transport through activeNetworkInfo.
    @Suppress("DEPRECATION")
    private fun mobileNetwork(): Long {
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val network = cm.activeNetwork ?: return 0L
        val caps = cm.getNetworkCapabilities(network) ?: return 0L
        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) return 0L
        val cellular = caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) ||
            (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) &&
                cm.activeNetworkInfo?.type == ConnectivityManager.TYPE_MOBILE)
        return if (cellular) network.networkHandle else 0L
    }

    private fun permitsSync(args: NotesSyncTransportValues): Boolean {
        val permitted = args.long("permittedNetwork")
        return permitted == -1L || permitted == mobileNetwork()
    }

    private fun execute(method: String, args: NotesSyncTransportValues): Any? = when (method) {
        "mobileNetwork" -> mobileNetwork()
        "receiveWindow" -> {
            val mode = when (args.string("mode")) {
                "open" -> BatchDispatcher.RECEIVE_OPEN
                "current" -> BatchDispatcher.RECEIVE_CURRENT
                "finish" -> BatchDispatcher.RECEIVE_FINISH
                "receipts" -> BatchDispatcher.RECEIVE_RECEIPTS
                else -> throw IllegalArgumentException()
            }
            AndroidProviderWork.fromDart(args.long("centerId"), args.long("storeId"))
                .setSyncReceiveWindow(mode)
            null
        }
        "openBinding" -> openBinding(args)
        "pump" -> pump(args)
        "pumpFile" -> pumpFile(args)
        "pollRelay" -> pollRelay(args)
        "stopRelay" -> {
            AndroidProviderWork.fromDart(args.long("centerId"), args.long("storeId")).stopRestrictedFileRelay()
            null
        }
        "serve" -> if (permitsSync(args)) serve(args) else null
        "serveAttachment" -> serveAttachment(args)
        "updateFileScopes" -> { updateFileScopes(args); null }
        "runDownload" -> runDownload(args)
        "closeDownload" -> { closeDownload(args.long("jobId")); null }
        "closeBinding" -> { closeBinding(args.long("bindingId")); null }
        "openDiscovery" -> openDiscovery(args)
        "receiveDiscovery" -> discoveryOperation(args.long("discoveryId")) { owner ->
            owner.receive(1000)?.let { mapOf("actualSourceIp" to it.actualSourceIp(), "bytes" to it.bytes()) }
        }
        "sendDiscovery" -> discoveryOperation(args.long("discoveryId")) { owner ->
            val address = args.string("address")
            NotesSyncTransportValues.requireIpv4(address)
            owner.send(address, args.bytes("bytes")); null
        }
        "closeDiscovery" -> { closeDiscovery(args.long("discoveryId")); null }
        "announcement" -> {
            val work = AndroidProviderWork.fromDart(args.long("centerId"), args.long("storeId"))
            mapOf("bytes" to AndroidCenterWork.fromDart(args.long("centerId")).createDiscoveryAnnouncement(
                args.string("groupId"), "syncBatch", arrayOf("syncBatch"), args.port("port"), identity(),
                revoked(work, args.string("groupId"))))
        }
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
        val listener = AndroidBatchListener(address, args.optionalPort("controlPort"), IDLE_ACCEPT_MS)
        var source: AndroidAttachmentSource? = null
        var binding: Binding? = null
        try {
            source = AndroidAttachmentSource(address, port, IDLE_ACCEPT_MS)
            synchronized(gate) {
                val opened = Binding(nextBinding++, center, store, group, work, listener, source)
                binding = opened
                bindings[opened.id] = opened
                check(!draining)
            }
            return mapOf("bindingId" to binding!!.id, "controlPort" to listener.localPort(),
                "attachmentPort" to source.localPort())
        } catch (error: Throwable) {
            // Retain partial owners if even their cleanup fails; drain can retry them.
            val retained = synchronized(gate) {
                binding ?: Binding(nextBinding++, center, store, group, work, listener, source)
                    .also { bindings[it.id] = it }
            }
            try { releaseBinding(retained) } catch (_: Exception) { /* registry retains ownership */ }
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

    private fun acquireBinding(id: Long, attachment: Boolean): Binding = synchronized(gate) {
        val binding = bindings[id] ?: throw IllegalArgumentException()
        check(!binding.closing)
        if (attachment) { check(!binding.servingAttachment); binding.servingAttachment = true }
        else { check(!binding.serving); binding.serving = true }
        binding
    }

    private fun callbacks(proofs: NotesSyncTransportProofs, epoch: String) =
        object : ProviderBatchAccess.Callbacks {
            override fun received(sourceReplica: String, batchId: String) {
                proofs.received(sourceReplica, batchId)
            }
            override fun lookup(key: ProviderBatchStore.ApplicationKey): ProviderBatchAccess.Committed? {
                return proofs.lookup(NotesSyncTransportKey.wantedFromSdk(key, epoch))
            }
        }

    private fun pollRelay(args: NotesSyncTransportValues): Map<String, Any> {
        val epoch = args.string("epoch")
        val group = args.string("groupId")
        val proofs = NotesSyncTransportProofs(epoch, args.list("proofs"))
        val work = AndroidProviderWork.fromDart(args.long("centerId"), args.long("storeId"))
        synchronized(gate) {
            check(!draining && relayWork == null)
            relayWork = work
        }
        try {
            val page = work.pollRestrictedFileRelay(group, args.string("after"), identity(),
                revoked(work, group), callbacks(proofs, epoch))
            return mapOf("nextAfter" to page.nextAfter(), "retryAfterMs" to page.retryAfterMs(),
                "transferStatus" to page.transferStatus(), "received" to proofs.receivedWire(),
                "lookups" to proofs.lookupWire(), "used" to proofs.usedWire())
        } finally { synchronized(gate) { relayWork = null } }
    }

    private fun serve(args: NotesSyncTransportValues): Map<String, Any> {
        val epoch = args.string("epoch")
        require(epoch.isNotEmpty())
        val proofs = NotesSyncTransportProofs(epoch, args.list("proofs"))
        val binding = acquireBinding(args.long("bindingId"), false)
        val offered = linkedSetOf<Long>()
        val directPeer = NotesSyncTransportDirectPeer(revoked(binding.work, binding.group))
        var error: Map<String, Any>? = null
        try {
            binding.listener.serveWorkOnceWithDownloads(binding.work, binding.group, identity(),
                5000, 5000, directPeer.revoked, callbacks(proofs, epoch), BatchDownloadJob.Options(5000, 5000, 5000)) { job ->
                    val id = job.id()
                    synchronized(gate) {
                        if (!jobs.containsKey(id)) jobs[id] = Download(job, binding)
                        offered.add(id)
                    }
                }
        } catch (exception: Exception) { error = notesSyncTransportFailure(exception) }
        catch (_: LinkageError) { error = mapOf("message" to "同步 SDK 不可用") }
        finally {
            synchronized(gate) {
                offered.forEach { jobs[it]?.ready = true }
                binding.serving = false
            }
        }
        return buildMap {
            put("received", proofs.receivedWire())
            put("lookups", proofs.lookupWire())
            put("jobs", offered.toList())
            if (proofs.receivedOnListener) {
                directPeer.wire(completed = error == null)?.let { put("checkedMembers", it) }
            }
            if (error != null) put("error", error)
        }
    }

    private fun updateFileScopes(args: NotesSyncTransportValues) {
        val revision = args.long("revision")
        require(revision > 0)
        val allowed = args.list("allowed").map { NotesSyncTransportAllowed(NotesSyncTransportValues(it)) }
            .filter { it.isFileScope() }
        synchronized(gate) {
            val binding = bindings[args.long("bindingId")] ?: throw IllegalArgumentException()
            check(!draining && !binding.closing)
            if (revision > binding.fileScopeRevision) {
                binding.fileScopes = allowed
                binding.fileScopeRevision = revision
            }
        }
    }

    private fun serveAttachment(args: NotesSyncTransportValues): Any? {
        val allowed = args.list("allowed").map { NotesSyncTransportAllowed(NotesSyncTransportValues(it)) }
            .filterNot { it.isFileScope() }
        val binding = acquireBinding(args.long("bindingId"), true)
        try {
            checkNotNull(binding.source).serveWorkOnce(binding.work, binding.group, identity(), 5000, 5000,
                revoked(binding.work, binding.group)) { source, recipient, destination, batchId ->
                source.applicationId() == APPLICATION_ID && source.spaceId() == SPACE_ID &&
                    destination.applicationId() == recipient.applicationId() &&
                    (destination.spaceId() != SPACE_ID || permitsSync(args)) &&
                    synchronized(gate) {
                        !draining && !binding.closing &&
                            (if (destination.spaceId() == "globalsend.files") binding.fileScopes else allowed)
                                .any { it.matches(batchId, recipient.deviceId(), recipient.applicationId(),
                                    recipient.installationId(), destination.spaceId()) }
                    }
            }
            return null
        } finally { synchronized(gate) { binding.servingAttachment = false } }
    }

    private fun runDownload(args: NotesSyncTransportValues): Any? {
        val download = synchronized(gate) {
            val found = jobs[args.long("jobId")] ?: throw IllegalArgumentException()
            require(found.binding.centerId == args.long("centerId") &&
                found.binding.storeId == args.long("storeId") && found.binding.group == args.string("groupId"))
            check(found.ready && !found.running && !found.closing)
            found.running = true
            found
        }
        try { download.job.run(revoked(download.binding.work, download.binding.group)); return null }
        finally { synchronized(gate) { download.running = false } }
    }

    private fun closeDownload(id: Long) {
        synchronized(gate) {
            val download = jobs[id] ?: throw IllegalArgumentException()
            check(download.ready && !download.running)
            download.closing = true
            download.job.close() // BUSY/other errors leave the actual object in jobs.
            jobs.remove(id)
        }
    }

    private fun closeBinding(id: Long) {
        val binding = synchronized(gate) {
            val found = bindings[id] ?: throw IllegalArgumentException()
            check(!found.serving && !found.servingAttachment)
            found.closing = true
            found
        }
        releaseBinding(binding)
    }

    private fun releaseBinding(binding: Binding) {
        // Serialize competing close attempts without blocking the global admission gate.
        synchronized(binding) {
            synchronized(gate) {
                binding.closing = true
                binding.fileScopes = emptyList()
            }
            var failed = false
            if (!binding.listenerClosed) {
                try { binding.listener.close(); binding.listenerClosed = true }
                catch (_: Exception) { failed = true }
            }
            if (!binding.sourceClosed) {
                try { binding.source?.close(); binding.sourceClosed = true }
                catch (_: Exception) { failed = true }
            }
            if (failed) throw IllegalStateException("同步监听资源尚未释放")
            synchronized(gate) {
                if (!binding.serving && !binding.servingAttachment) bindings.remove(binding.id)
            }
        }
    }

    private fun revoked(work: AndroidProviderWork, group: String) = CenterClient.KnownRevoked { device, app, install ->
        try { work.peerDenied(group, device, app, install) }
        catch (_: Exception) { true }
        catch (_: LinkageError) { true }
    }

    private fun openDiscovery(args: NotesSyncTransportValues): Map<String, Long> {
        val interfaces = args.list("interfaceIpv4").map {
            (it as? String ?: throw IllegalArgumentException()).also(NotesSyncTransportValues::requireIpv4)
        }
        val owner = AndroidDiscoveryUdp(context, interfaces.toTypedArray())
        val id = synchronized(gate) {
            val id = nextDiscovery++
            discoveries[id] = Discovery(owner)
            id
        }
        if (synchronized(gate) { draining }) {
            closeDiscovery(id)
            throw IllegalStateException()
        }
        return mapOf("discoveryId" to id)
    }

    private fun discoveryOperation(id: Long, operation: (AndroidDiscoveryUdp) -> Any?): Any? {
        val completion = CompletableFuture<Void>()
        val discovery = synchronized(gate) {
            val found = discoveries[id] ?: throw IllegalArgumentException()
            check(!found.closing && found.operation == null)
            found.operation = completion
            found
        }
        try { return operation(discovery.owner) }
        finally {
            synchronized(gate) { discovery.operation = null }
            completion.complete(null)
        }
    }

    private fun closeDiscovery(id: Long) {
        val discovery = synchronized(gate) {
            (discoveries[id] ?: throw IllegalArgumentException()).also { it.closing = true }
        }
        synchronized(discovery) {
            if (discovery.closed) return
            val operation = synchronized(gate) { discovery.operation }
            discovery.owner.cancel()
            operation?.join()
            discovery.owner.close()
            discovery.closed = true
            synchronized(gate) { discoveries.remove(id) }
        }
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
                synchronized(gate) { relayWork }?.stopRestrictedFileRelay()
                // Interrupt accept and downloads, but retain every owner until actual calls return.
                synchronized(gate) { bindings.values.toList() }.forEach {
                    try { releaseBinding(it) } catch (_: Exception) { /* final pass retries */ }
                }
                synchronized(gate) { jobs.values.toList() }.forEach {
                    try { it.job.cancel() } catch (_: Exception) { /* close still required */ }
                }
                synchronized(gate) { discoveries.values.toList() }.forEach {
                    try { it.owner.cancel() } catch (_: Exception) { /* close still required */ }
                }
                CompletableFuture.allOf(*accepted).join()
                var failed = false
                synchronized(gate) { bindings.values.toList() }.forEach {
                    try { releaseBinding(it) } catch (_: Exception) { failed = true }
                }
                synchronized(gate) { jobs.keys.toList() }.forEach {
                    try { closeDownload(it) } catch (_: Exception) { failed = true }
                }
                synchronized(gate) { discoveries.keys.toList() }.forEach {
                    try { closeDiscovery(it) } catch (_: Exception) { failed = true }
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
                    future.completeExceptionally(IllegalStateException("同步传输资源尚未全部释放"))
                }
            } catch (_: LinkageError) {
                synchronized(gate) {
                    drainFailed = true
                    future.completeExceptionally(IllegalStateException("同步 SDK 关闭操作失败"))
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
        // A new connection wakes accept immediately. Only an idle listener
        // needs to return to Dart periodically to hand off its binding.
        private const val IDLE_ACCEPT_MS = 200
        private const val APPLICATION_ID = "com.donglan.dongrannote"
        private const val SPACE_ID = "library"
        private val METHODS = setOf("mobileNetwork", "receiveWindow", "openBinding", "pump", "pumpFile", "pollRelay", "stopRelay", "serve", "serveAttachment", "updateFileScopes", "runDownload",
            "closeDownload", "closeBinding", "openDiscovery", "receiveDiscovery", "sendDiscovery",
            "closeDiscovery", "announcement")
    }
}

/** Preserve Java platform transport failure categories without exposing exception messages. */
internal fun notesSyncTransportFailure(error: Exception): Map<String, Any> = buildMap {
    put("exceptionType", error.javaClass.name)
    put("message", when (error) {
        is IllegalArgumentException -> "同步传输参数无效"
        is IllegalStateException -> "同步传输资源忙或已关闭"
        else -> "同步传输操作失败"
    })
    when (error) {
        is DiscoveryUdp.UdpException -> put("status", error.status)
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
    fun optionalPort(name: String): Int = if (map.containsKey(name)) port(name) else 0
    fun list(name: String) = map[name] as? List<*> ?: throw IllegalArgumentException()
    fun nested(name: String) = NotesSyncTransportValues(map[name])
    fun bytes(name: String): ByteArray = (map[name] as? ByteArray)?.clone() ?: throw IllegalArgumentException()
    fun optionalBytes(name: String): ByteArray? = map[name]?.let { (it as? ByteArray)?.clone() ?: throw IllegalArgumentException() }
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

internal data class NotesSyncTransportKey(
    val applicationId: String, val spaceId: String, val replicaId: String, val businessEpoch: String,
    val sourceReplicaId: String, val batchId: String, private val digest: List<Byte>,
) {
    init { require(digest.size == 32) }
    data class LookupAddress(val applicationId: String, val spaceId: String, val replicaId: String,
        val sourceReplicaId: String, val batchId: String)
    fun lookupAddress() = LookupAddress(applicationId, spaceId, replicaId, sourceReplicaId, batchId)
    fun toSdk() = ProviderBatchStore.ApplicationKey(applicationId, spaceId, replicaId, businessEpoch,
        sourceReplicaId, batchId, digest.toByteArray())
    fun wire(): Map<String, Any> = mapOf("applicationId" to applicationId, "spaceId" to spaceId,
        "replicaId" to replicaId, "businessEpoch" to businessEpoch, "sourceReplicaId" to sourceReplicaId,
        "batchId" to batchId, "contentDigest" to digest.toByteArray())
    companion object {
        fun parse(args: NotesSyncTransportValues) = NotesSyncTransportKey(args.string("applicationId"),
            args.string("spaceId"), args.string("replicaId"), args.string("businessEpoch"),
            args.string("sourceReplicaId"), args.string("batchId"), args.bytes("contentDigest").toList())
        // Only the SDK's requested key is normalized. Stored business keys keep their actual epoch.
        fun wantedFromSdk(key: ProviderBatchStore.ApplicationKey, epoch: String) = NotesSyncTransportKey(
            key.applicationId(), key.spaceId(), key.replicaId(), epoch, key.sourceReplicaId(), key.batchId(),
            key.contentDigest().toList())
    }
}

internal class NotesSyncTransportProofs(private val epoch: String, rows: List<*>) {
    private class OwnedProof(val key: NotesSyncTransportKey, val receipt: ByteArray?)
    private val proofs = linkedMapOf<NotesSyncTransportKey.LookupAddress, OwnedProof>()
    private val received = linkedSetOf<Pair<String, String>>()
    private val used = linkedSetOf<Pair<String, String>>()
    private val missing = linkedSetOf<NotesSyncTransportKey>()
    init {
        rows.forEach {
            val row = NotesSyncTransportValues(it)
            val key = NotesSyncTransportKey.parse(row.nested("key"))
            val address = key.lookupAddress()
            require(!proofs.containsKey(address))
            val receipt = row.optionalBytes("receipt")
            require(receipt == null || receipt.isNotEmpty())
            proofs[address] = OwnedProof(key, receipt)
        }
    }
    var receivedOnListener = false
        private set

    fun received(source: String, batch: String) {
        receivedOnListener = true
        received.add(source to batch)
    }
    fun lookup(key: NotesSyncTransportKey): ProviderBatchAccess.Committed? {
        require(key.businessEpoch == epoch)
        val actual = proofs[key.lookupAddress()]
        if (actual == null) {
            missing.add(key)
            return null
        }
        val receipt = actual.receipt
        if (receipt == null) {
            // A missing APPLY proof needs business work but is not a RECEIVE.
            received.add(key.sourceReplicaId to key.batchId)
            return null
        }
        if (actual.key != key) throw ProviderBatchStore.BatchException(20)
        used.add(key.sourceReplicaId to key.batchId)
        return ProviderBatchAccess.Committed(actual.key.toSdk(), receipt)
    }
    fun receivedWire() = received.map { mapOf("sourceReplicaId" to it.first, "batchId" to it.second) }
    fun usedWire() = used.map { mapOf("sourceReplicaId" to it.first, "batchId" to it.second) }
    fun lookupWire() = missing.map { it.wire() }
}

internal class NotesSyncTransportAllowed(args: NotesSyncTransportValues) {
    private val batch = args.string("batchId")
    private val device = args.string("deviceId")
    private val application = args.string("applicationId")
    private val installation = args.string("installationId")
    private val space = args.string("spaceId")
    fun isFileScope() = space == "globalsend.files"
    fun matches(batch: String, device: String, app: String, install: String, space: String) =
        this.batch == batch && this.device == device && application == app && installation == install && this.space == space
}

/** Optional identity evidence from one completed direct listener turn only. */
internal class NotesSyncTransportDirectPeer(knownRevoked: CenterClient.KnownRevoked) {
    private val peers = linkedSetOf<List<String>>()
    val revoked = CenterClient.KnownRevoked { device, app, install ->
        val denied = knownRevoked.isRevoked(device, app, install)
        if (!denied) peers.add(listOf(device, app, install))
        denied
    }
    fun wire(completed: Boolean): List<Map<String, String>>? {
        if (!completed || peers.isEmpty()) return null
        // TLS may also verify our own certificate. The receiver excludes the
        // local installation, then matches the remote one against the batch.
        return peers.map { peer ->
            mapOf("deviceId" to peer[0], "applicationId" to peer[1], "installationId" to peer[2])
        }
    }
}
