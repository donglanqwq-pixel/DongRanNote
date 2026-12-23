package com.donglan.dongrannote

import android.os.Handler
import android.os.Looper
import dev.globalsend.sdk.AndroidCenterWork
import dev.globalsend.sdk.AndroidKeyStoreIdentity
import dev.globalsend.sdk.AndroidLocalEnrollmentScope
import dev.globalsend.sdk.AndroidLocalEnrollmentService
import dev.globalsend.sdk.CenterClient
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ExecutionException
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong

/** No cold initialization: service calls only an already registered engine relay. */
class NotesLocalEnrollmentService : AndroidLocalEnrollmentService() {
    override fun acquireWitness(caller: Application): Witness? =
        NotesLocalEnrollmentRelay.active()?.acquire(caller)
}

internal data class NotesLocalEnrollmentMetadata(val centerUrl: String, val instanceId: String, val deviceId: String)

/** Opaque one-shot tokens hold OS caller and credentials exclusively in Java memory. */
internal class NotesLocalEnrollmentTokens<T> {
    private val ids = AtomicLong()
    private val pending = mutableMapOf<Long, T>()
    private var stopped = false
    @Synchronized fun add(value: T): Long? {
        if (stopped || pending.size >= 8) return null
        val id = ids.incrementAndGet()
        pending[id] = value
        return id
    }
    @Synchronized fun take(id: Long): T? = pending.remove(id)
    @Synchronized fun stop(): List<T> {
        stopped = true
        return pending.values.toList().also { pending.clear() }
    }
}

internal class NotesLocalEnrollmentRelay(messenger: BinaryMessenger) {
    private val main = Handler(Looper.getMainLooper())
    private val channel = MethodChannel(messenger, "lightweight_notes/sync_local_enrollment")
    private val requests = NotesLocalEnrollmentTokens<Request>()
    private val running = mutableSetOf<Request>()
    @Volatile private var stopped = false
    private data class Request(val caller: AndroidLocalEnrollmentService.Application,
        val expected: NotesLocalEnrollmentMetadata? = null, val installation: String? = null,
        val publicKey: String? = null, val result: CompletableFuture<Any?> = CompletableFuture())

    init { synchronized(relays) { relays.add(this) } }

    fun acquire(caller: AndroidLocalEnrollmentService.Application): AndroidLocalEnrollmentService.Witness? {
        val metadata = request(Request(caller)) as? NotesLocalEnrollmentMetadata ?: return null
        return object : AndroidLocalEnrollmentService.Witness {
            @Volatile private var closed = false
            override fun centerUrl() = metadata.centerUrl
            override fun instanceId() = metadata.instanceId
            override fun deviceId() = metadata.deviceId
            override fun issue(real: AndroidLocalEnrollmentService.Application, installation: String,
                publicKey: String): CenterClient.JoinCredential {
                check(!closed && real == caller)
                return request(Request(real, metadata, installation, publicKey)) as? CenterClient.JoinCredential
                    ?: throw IllegalStateException("Local enrollment owner unavailable")
            }
            override fun close() { closed = true }
        }
    }

    private fun request(request: Request): Any? {
        val id = requests.add(request) ?: return null
        main.post {
            if (stopped) finish(id)
            else channel.invokeMethod("witness", mapOf("requestId" to id), object : MethodChannel.Result {
                override fun success(result: Any?) { finish(id) }
                override fun error(code: String, message: String?, details: Any?) { finish(id) }
                override fun notImplemented() { finish(id) }
            })
        }
        return try { awaitLocalEnrollmentReply(request.result) }
        finally { request.result.complete(null); finish(id) }
    }

    /** Called only by identity worker while the original Dart actor holds its center gate. */
    fun execute(id: Long, work: AndroidCenterWork, key: AndroidKeyStoreIdentity,
        metadata: NotesLocalEnrollmentMetadata, hasRegistration: Boolean): Boolean {
        val request = requests.take(id) ?: return false
        synchronized(running) {
            if (stopped || request.result.isDone) { request.result.complete(null); return false }
            running.add(request)
        }
        try {
            if (stopped || request.result.isDone || !hasRegistration) {
                request.result.complete(null)
                return false
            }
            // Scope lookup can use HTTP. A claimed token may have timed out while
            // queued behind another identity operation, so check before each call.
            if (!AndroidLocalEnrollmentScope.read(work.localEnrollmentScope()).allows(request.caller)) {
                request.result.complete(null)
                return false
            }
            if (request.expected == null) {
                request.result.complete(if (stopped) null else metadata)
                return true
            }
            check(request.expected == metadata)
            if (stopped || request.result.isDone) return false
            work.refreshSigned(key, true)
            if (stopped || request.result.isDone) return false
            val credential = work.issueLocalEnrollmentCredential(request.caller.packageName(),
                request.caller.signerSha256(), request.installation!!, request.publicKey!!)
            if (stopped || !request.result.complete(credential)) {
                credential.code().fill(0)
                request.result.complete(null)
            }
            return true
        } catch (error: Exception) {
            request.result.completeExceptionally(error)
            throw error
        } finally { synchronized(running) { running.remove(request) } }
    }

    private fun finish(id: Long) { requests.take(id)?.result?.complete(null) }
    fun stop() {
        stopped = true
        synchronized(relays) { relays.remove(this) }
        requests.stop().forEach { it.result.complete(null) }
        synchronized(running) { running.forEach { it.result.complete(null) } }
    }
    companion object {
        private val relays = mutableSetOf<NotesLocalEnrollmentRelay>()
        fun active(): NotesLocalEnrollmentRelay? = synchronized(relays) { relays.singleOrNull() }
    }
}

/** Preserve SDK refusal semantics through the service worker's future boundary. */
internal fun <T> awaitLocalEnrollmentReply(reply: CompletableFuture<T>): T = try {
    reply.get(12, TimeUnit.SECONDS)
} catch (error: ExecutionException) {
    throw (error.cause ?: error)
}
