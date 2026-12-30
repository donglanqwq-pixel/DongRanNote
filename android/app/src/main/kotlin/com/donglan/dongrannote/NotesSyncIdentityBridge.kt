package com.donglan.dongrannote

import android.content.Context
import android.os.Handler
import android.os.Looper
import dev.globalsend.sdk.AndroidCenterWork
import dev.globalsend.sdk.AndroidKeyStoreIdentity
import dev.globalsend.sdk.CenterClient
import dev.globalsend.sdk.FlutterEngineOwners
import dev.globalsend.sdk.Identity
import dev.globalsend.sdk.ProviderBatchStore
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.security.GeneralSecurityException
import java.security.KeyStore
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionException
import java.util.concurrent.Executors

/** Private, same-process identity bridge. Dart retains ownership of center/store. */
internal class NotesSyncIdentityBridge(
    context: Context,
    messenger: BinaryMessenger,
    private val engineOwners: () -> FlutterEngineOwners,
    ready: CompletableFuture<Void>,
) : MethodChannel.MethodCallHandler {
    private val context = context.applicationContext
    private val channel = MethodChannel(messenger, "lightweight_notes/sync_identity")
    private val main = Handler(Looper.getMainLooper())
    private val admission = Any()
    private val worker = Executors.newSingleThreadExecutor { task ->
        Thread(task, "notes-sync-identity").apply { isDaemon = true }
    }
    private var disposed = false
    private var disposalFuture: CompletableFuture<Void>? = null
    private var disposalFailed = false
    private val readiness = NotesSyncEngineReadiness(ready)
    private var stopFuture: CompletableFuture<Void>? = null
    // Accessed only on worker, including cleanup queued after accepted calls.
    @Volatile private var identity: AndroidKeyStoreIdentity? = null
    private var installationId: String? = null
    private var handoff: CenterClient.AndroidTrustHandoff? = null

    init { channel.setMethodCallHandler(this) }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        synchronized(admission) {
            if (disposed) {
                main.post { result.error("closed", "设备身份接口已关闭", null) }
                return
            }
            if (call.method !in METHODS) {
                main.post { result.notImplemented() }
                return
            }
            worker.execute {
                // Only the operation is caught: posting a reply never triggers a second reply.
                val reply: () -> Unit = try {
                    readiness.await()
                    val value = execute(call.method, NotesSyncIdentityArguments(call.arguments))
                    val success: () -> Unit = { result.success(value) }
                    success
                } catch (error: Exception) {
                    failureReply(error, result)
                } catch (_: LinkageError) {
                    { result.error("sdk_unavailable", "文件发送 SDK 不可用", null) }
                }
                main.post { reply() }
            }
        }
    }

    private fun execute(method: String, args: NotesSyncIdentityArguments): Any? = when (method) {
        "deviceName" -> {
            val configured = try {
                android.provider.Settings.Global.getString(context.contentResolver, "device_name")
            } catch (_: SecurityException) { null }
            sequenceOf(configured, android.os.Build.MODEL)
                .mapNotNull { it?.trim() }
                .firstOrNull { it.isNotEmpty() && !it.equals("localhost", true) }
        }
        "fetchTrust" -> {
            val trust = CenterClient.fetchTrustAndroid(CenterClient.TrustOptions(
                args.string("origin"), args.string("prefix"), byteArrayOf(), "",
                args.optionalString("expectedInstanceId") ?: "",
                args.optionalBytes("expectedIssuerPublicKeyPem") ?: byteArrayOf(), 5000, 15000))
            mapOf("instanceId" to trust.instanceId(), "issuerPublicKeyPem" to trust.issuerPublicKeyPem())
        }
        "openIdentity" -> openIdentity(args)
        "hasIdentity" -> {
            // No enumeration or key export. The SDK still acquires its own
            // exclusive lease and validates the certificate when opening.
            val store = KeyStore.getInstance("AndroidKeyStore")
            store.load(null)
            mapOf("exists" to store.containsAlias(Identity.keyAlias(
                APPLICATION_ID, args.string("installationId"))))
        }
        "prepareCenter" -> {
            if (handoff != null) throw BridgeStateException("ticket_pending", "请先释放上一张账号中心票据")
            val key = requireIdentity()
            val options = CenterClient.Options(args.string("origin"), args.string("prefix"),
                byteArrayOf(), "", args.string("instanceId"), args.bytes("issuerPublicKeyPem"),
                installationId!!, APPLICATION_ID, key.certificatePem(), 5000, 15000)
            val path = NotesSyncIdentityArguments.privateStatePath(
                File(context.applicationInfo.dataDir), args.string("statePath"))
            val owners = engineOwners()
            val prepared = CenterClient.prepareAndroidTrustForDart(options, path, owners)
            handoff = prepared
            mapOf("ticket" to prepared.ticket(), "engineOwnerScope" to owners.scopeId())
        }
        "releaseTicket" -> {
            val ticket = args.integer("ticket")
            val pending = handoff ?: throw IllegalArgumentException()
            require(pending.ticket() == ticket)
            pending.close()
            handoff = null
            null
        }
        "enroll" -> {
            AndroidCenterWork.fromDart(args.integer("centerId"))
                .enrollSigned(args.string("name"), args.string("enrollmentCode"), requireIdentity())
            null
        }
        "join" -> {
            AndroidCenterWork.fromDart(args.integer("centerId"))
                .joinSigned(args.string("joinCredential"), requireIdentity())
            null
        }
        "refresh" -> mapOf("refreshed" to AndroidCenterWork.fromDart(args.integer("centerId"))
            .refreshSigned(requireIdentity(), args.boolean("onlyIfDue")))
        "closeIdentity" -> { closeIdentity(); null }
        else -> throw IllegalArgumentException()
    }

    private fun openIdentity(args: NotesSyncIdentityArguments): Map<String, ByteArray> {
        val requestedInstallation = args.string("installationId")
        val create = args.boolean("create")
        val before = args.optionalInteger("certificateNotBeforeMs")
        val after = args.optionalInteger("certificateNotAfterMs")
        if (identity != null && installationId != requestedInstallation) {
            throw BridgeStateException("identity_busy", "请先关闭当前安装身份")
        }
        if (identity == null) {
            val opened = if (create) {
                require(before != null && after != null)
                AndroidKeyStoreIdentity.create(context, APPLICATION_ID, requestedInstallation, before, after)
            } else AndroidKeyStoreIdentity.open(context, APPLICATION_ID, requestedInstallation)
            identity = opened
            installationId = requestedInstallation
        }
        val key = requireIdentity()
        return mapOf("certificatePem" to key.certificatePem(), "publicKeyPem" to key.publicKeyPem())
    }

    private fun requireIdentity(): AndroidKeyStoreIdentity = identity
        ?: throw BridgeStateException("closed", "请先打开设备安装身份")

    /** Borrow only while the transport component retains its execution lease. */
    fun borrowIdentity(): AndroidKeyStoreIdentity = requireIdentity()

    /** Activity reattachment can retry the same failed predecessor cleanup. */
    fun updateReady(ready: CompletableFuture<Void>) { readiness.update(ready) }

    /** Stop new calls but retain the key until the engine's native owner scope closes. */
    fun stopAccepting(): CompletableFuture<Void> = synchronized(admission) {
        stopFuture?.let { return@synchronized it }
        disposed = true
        val future = CompletableFuture<Void>()
        stopFuture = future
        val detachAndDrain = {
            channel.setMethodCallHandler(null)
            worker.execute { main.post { future.complete(null) } }
        }
        if (Looper.myLooper() == main.looper) detachAndDrain()
        else main.post { detachAndDrain() }
        future
    }

    private fun closeIdentity() {
        handoff?.close()
        handoff = null
        identity?.close()
        identity = null
        installationId = null
    }

    /**
     * Caller must first drain transports and close its Dart owners. Await the returned
     * future for this component's cleanup; retry dispose after failure to release remaining
     * resources. Pending/successful calls share the same future. Never blocks UI.
     */
    fun dispose(): CompletableFuture<Void> = synchronized(admission) {
        disposalFuture?.let { if (!disposalFailed) return@synchronized it }
        val future = CompletableFuture<Void>()
        disposalFuture = future
        disposalFailed = false
        val firstAttempt = !disposed
        disposed = true
        val enqueueCleanup = {
            worker.execute {
                try {
                    closeIdentity()
                    worker.shutdown()
                    future.complete(null)
                } catch (error: Exception) {
                    synchronized(admission) {
                        disposalFailed = true
                        future.completeExceptionally(error)
                    }
                } catch (error: LinkageError) {
                    synchronized(admission) {
                        disposalFailed = true
                        future.completeExceptionally(error)
                    }
                }
            }
        }
        if (firstAttempt) {
            // Stop channel delivery before queuing cleanup. The admission gate has
            // already rejected new work, including calls arriving before this post.
            val detachAndEnqueue = {
                channel.setMethodCallHandler(null)
                enqueueCleanup()
            }
            if (Looper.myLooper() == main.looper) detachAndEnqueue()
            else main.post { detachAndEnqueue() }
        } else enqueueCleanup()
        future
    }

    private fun failureReply(error: Exception, result: MethodChannel.Result): () -> Unit {
        val code: String
        val message: String
        val details: Map<String, Any>?
        when (error) {
            is CompletionException -> {
                code = "engine_cleanup"; message = "上一引擎的发送资源尚未成功释放，请重试"; details = null
            }
            is BridgeStateException -> { code = error.code; message = error.publicMessage; details = null }
            is CenterClient.CenterException -> {
                code = "sdk_center"; message = "账号中心操作失败"
                details = mapOf("status" to error.status(), "httpStatus" to error.httpStatus(),
                    "transportKind" to error.transportKind())
            }
            is Identity.IdentityException -> {
                code = "sdk_identity"; message = "设备安装身份操作失败"
                details = mapOf("status" to error.status())
            }
            is ProviderBatchStore.BatchException -> {
                code = "sdk_batch"; message = "文件发送 SDK 工作句柄操作失败"
                details = mapOf("status" to error.status())
            }
            is IllegalArgumentException -> { code = "invalid_arguments"; message = "设备身份参数无效"; details = null }
            is IllegalStateException -> { code = "identity_state"; message = "请先释放待领取票据并核对已打开的安装身份"; details = null }
            is IOException -> { code = "io"; message = "无法访问设备身份或私有状态"; details = null }
            is GeneralSecurityException -> { code = "security"; message = "系统密钥操作失败"; details = null }
            else -> { code = "identity_failed"; message = "设备身份操作失败"; details = null }
        }
        return { result.error(code, message, details) }
    }

    private class BridgeStateException(val code: String, val publicMessage: String) : IllegalStateException()

    companion object {
        private const val APPLICATION_ID = "com.donglan.dongrannote"
        private val METHODS = setOf("deviceName", "fetchTrust", "openIdentity", "hasIdentity", "prepareCenter", "releaseTicket",
            "enroll", "join", "refresh", "closeIdentity")
    }
}

/** Codec and sandbox checks are pure JVM logic; never coerce a Double into a handle. */
internal class NotesSyncIdentityArguments(arguments: Any?) {
    private val fields: Map<*, *> = if (arguments == null) emptyMap<Any, Any>()
        else arguments as? Map<*, *> ?: throw IllegalArgumentException()
    fun string(name: String): String = fields[name] as? String ?: throw IllegalArgumentException()
    fun boolean(name: String): Boolean = fields[name] as? Boolean ?: throw IllegalArgumentException()
    fun bytes(name: String): ByteArray = (fields[name] as? ByteArray)?.clone() ?: throw IllegalArgumentException()
    fun optionalString(name: String): String? = fields[name]?.let { it as? String ?: throw IllegalArgumentException() }
    fun optionalBytes(name: String): ByteArray? = fields[name]?.let { (it as? ByteArray)?.clone() ?: throw IllegalArgumentException() }
    fun integer(name: String): Long = optionalInteger(name) ?: throw IllegalArgumentException()
    fun optionalInteger(name: String): Long? = when (val value = fields[name]) {
        null -> null
        is Long -> value
        is Int -> value.toLong()
        else -> throw IllegalArgumentException()
    }

    companion object {
        fun privateStatePath(dataDir: File, path: String): String {
            require(path.isNotBlank() && File(path).isAbsolute)
            val root = dataDir.canonicalFile.toPath()
            val candidate = File(path).canonicalFile.toPath()
            require(candidate != root && candidate.startsWith(root))
            return candidate.toString()
        }
    }
}
