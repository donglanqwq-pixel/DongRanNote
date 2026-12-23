package com.donglan.dongrannote

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import dev.globalsend.sdk.FlutterEngineOwners
import dev.globalsend.sdk.ProviderBatchStore
import io.flutter.embedding.engine.FlutterEngine
import java.util.IdentityHashMap
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionException
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/** One registration per actual engine, retained across Activity attachment changes. */
internal class NotesSyncEngineOwner private constructor(
    private val engine: FlutterEngine,
    context: Context,
    ready: CompletableFuture<Void>,
) {
    private val main = Handler(Looper.getMainLooper())
    private val scopeGate = Any()
    private val requestGate = Any()
    private var scope: FlutterEngineOwners? = null
    @Volatile private var destroyDeclared = false
    private var request: CompletableFuture<Void>? = null
    private var requestFailed = false
    private val identity = NotesSyncIdentityBridge(context, engine.dartExecutor.binaryMessenger, ::owners, ready)
    private val transport = NotesSyncTransportBridge(context, engine.dartExecutor.binaryMessenger, identity::borrowIdentity)
    private val cleanup = NotesSyncEngineCleanup(
        Executors.newSingleThreadExecutor { task ->
            Thread(task, "notes-sync-engine-cleanup").apply { isDaemon = true }
        },
        drain = { CompletableFuture.allOf(transport.dispose(), identity.stopAccepting()) },
        closeScope = { synchronized(scopeGate) { scope?.close(); Unit } },
        closeIdentity = identity::dispose,
    )
    private val listener = object : FlutterEngine.EngineLifecycleListener {
        override fun onPreEngineRestart() = Unit
        override fun onEngineWillDestroy() {
            destroyDeclared = true
            identity.stopAccepting()
            transport.dispose()
            retryCleanup()
        }
    }

    init { engine.addEngineLifecycleListener(listener) }

    // SDK loading and scope creation happen only on the identity worker's prepareCenter.
    private fun owners(): FlutterEngineOwners = synchronized(scopeGate) {
        scope ?: FlutterEngineOwners().also { scope = it }
    }

    /** Retains this exact cleanup object, scope and key across failed attempts. */
    fun retryCleanup(): CompletableFuture<Void> = synchronized(requestGate) {
        check(destroyDeclared)
        request?.let { if (!requestFailed) return@synchronized it }
        val future = CompletableFuture<Void>()
        request = future
        requestFailed = false
        // willDestroy is called before JNI detach and engine registry removal. Posting
        // crosses that synchronous destroy call; registry absence is the actual proof.
        main.post {
            val absent = FlutterEngine.engineForId(engine.engineId) == null
            cleanup.attempt(absent).whenComplete { _, error ->
                if (error == null) {
                    main.post {
                        engine.removeEngineLifecycleListener(listener)
                        registry.remove(engine, this)
                    }
                    future.complete(null)
                } else synchronized(requestGate) {
                    requestFailed = true
                    Log.e("NotesSyncEngineOwner", "引擎同步资源清理失败，保留原资源供重试")
                    future.completeExceptionally(error)
                }
            }
        }
        future
    }

    companion object {
        private val registry = NotesSyncEngineBindings<FlutterEngine, NotesSyncEngineOwner>()

        fun attach(engine: FlutterEngine, context: Context): NotesSyncEngineOwner {
            check(Looper.myLooper() == Looper.getMainLooper())
            // Live engines never enter the barrier. Only a declared destruction may
            // require recovery before another engine opens a predecessor's paths.
            val predecessors = registry.values().filter { it.destroyDeclared && it.engine !== engine }
            val ready = CompletableFuture.allOf(*predecessors.map { it.retryCleanup() }.toTypedArray())
            return registry.getOrCreate(engine) { NotesSyncEngineOwner(engine, context.applicationContext, ready) }
                .also {
                    check(!it.destroyDeclared)
                    it.identity.updateReady(ready)
                }
        }
    }
}

/** Pure registration logic: identity equality, without creating or caching an engine. */
internal class NotesSyncEngineBindings<K : Any, V : Any> {
    private val entries = IdentityHashMap<K, V>()
    @Synchronized fun getOrCreate(key: K, create: () -> V): V = entries[key] ?: create().also { entries[key] = it }
    @Synchronized fun values(): List<V> = entries.values.toList()
    @Synchronized fun remove(key: K, expected: V) {
        if (entries[key] === expected) entries.remove(key)
    }
}

/** Each newly accepted identity operation observes the latest explicit attach barrier. */
internal class NotesSyncEngineReadiness(initial: CompletableFuture<Void>) {
    @Volatile private var ready = initial
    fun update(next: CompletableFuture<Void>) { ready = next }
    fun await() { ready.join() }
}

/** Pure cleanup ordering, independently testable without an Android engine or native keys. */
internal class NotesSyncEngineCleanup(
    private val executor: ExecutorService,
    private val drain: () -> CompletableFuture<Void>,
    private val closeScope: () -> Unit,
    private val closeIdentity: () -> CompletableFuture<Void>,
    private val pause: () -> Unit = { Thread.sleep(50) },
) {
    private val gate = Any()
    private var pending: CompletableFuture<Void>? = null
    private var failed = false
    private var scopeClosed = false

    fun attempt(engineAbsent: Boolean): CompletableFuture<Void> = synchronized(gate) {
        pending?.let { if (!failed) return@synchronized it }
        val future = CompletableFuture<Void>()
        pending = future
        failed = false
        if (!engineAbsent) {
            failed = true
            future.completeExceptionally(IllegalStateException("旧引擎仍登记，保留同步资源"))
            return@synchronized future
        }
        executor.execute {
            try {
                drain().join()
                if (!scopeClosed) {
                    while (true) {
                        try { closeScope(); break }
                        catch (error: ProviderBatchStore.BatchException) {
                            if (error.status() != 8) throw error
                            pause()
                        }
                    }
                    scopeClosed = true
                }
                closeIdentity().join()
                executor.shutdown()
                future.complete(null)
            } catch (error: Exception) {
                fail(future, if (error is CompletionException) error.cause ?: error else error)
            } catch (error: LinkageError) { fail(future, error) }
        }
        future
    }

    private fun fail(future: CompletableFuture<Void>, error: Throwable) = synchronized(gate) {
        failed = true
        future.completeExceptionally(error)
        Unit
    }
}
