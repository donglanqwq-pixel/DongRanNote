package com.donglan.dongrannote

import dev.globalsend.sdk.AndroidBatchListener
import dev.globalsend.sdk.AndroidKeyStoreIdentity
import dev.globalsend.sdk.AndroidProviderWork
import dev.globalsend.sdk.CenterClient
import dev.globalsend.sdk.ProviderBatchAccess
import dev.globalsend.sdk.ProviderBatchStore
import java.util.concurrent.CompletableFuture

/** Borrows only the independent object store. Dart owns rounds, grants and business commits. */
internal class NotesSyncObjectTransport(
    private val identity: () -> AndroidKeyStoreIdentity,
) {
    private val gate = Any()
    private var binding: Binding? = null

    private class Binding(
        val center: Long,
        val store: Long,
        val group: String,
        val work: AndroidProviderWork,
        val listener: AndroidBatchListener,
    ) {
        var serving: CompletableFuture<Void>? = null
        var sending: CompletableFuture<Void>? = null
        var closing: CompletableFuture<Void>? = null
    }

    fun open(args: NotesSyncTransportValues): Int = synchronized(gate) {
        check(binding == null)
        val center = args.long("centerId")
        val store = args.long("storeId")
        val group = args.string("groupId")
        val address = args.string("address")
        NotesSyncTransportValues.requireIpv4(address)
        val work = AndroidProviderWork.fromDart(center, store)
        // Accept wakes on incoming connections or close(). Empty polls need
        // not cross the Flutter bridge several times per second.
        val listener = AndroidBatchListener(address, 0, 1800)
        binding = Binding(center, store, group, work, listener)
        listener.localPort()
    }

    fun serve() {
        val done = CompletableFuture<Void>()
        val current = synchronized(gate) {
            val found = binding ?: throw IllegalStateException()
            check(found.closing == null && found.serving == null)
            found.serving = done
            found
        }
        try {
            // The native object round checks the exact approved installation and space.
            // Frames stay in its bounded ephemeral inbox; no business receipt is invented.
            current.listener.serveWorkOnce(current.work, current.group, identity(), 5000, 5000,
                revoked(current.work, current.group), object : ProviderBatchAccess.Callbacks {
                    override fun received(sourceReplica: String, batchId: String) {
                        throw IllegalStateException("对象监听不接受持久批次")
                    }

                    override fun lookup(key: ProviderBatchStore.ApplicationKey): ProviderBatchAccess.Committed? = null
                })
        } catch (error: Exception) {
            if (synchronized(gate) { current.closing == null }) throw error
        } finally {
            synchronized(gate) { current.serving = null }
            done.complete(null)
        }
    }

    fun send(args: NotesSyncTransportValues) {
        val done = CompletableFuture<Void>()
        val current = synchronized(gate) {
            val found = binding ?: throw IllegalStateException()
            check(found.closing == null && found.sending == null)
            require(found.center == args.long("centerId") && found.store == args.long("storeId") &&
                found.group == args.string("groupId"))
            found.sending = done
            found
        }
        try {
            current.work.sendObjectFrame(current.group, args.string("deviceId"),
                args.string("installationId"), args.string("spaceId"), args.long("round"),
                args.bytes("frame"), 5000, 5000, identity())
        } finally {
            synchronized(gate) { current.sending = null }
            done.complete(null)
        }
    }

    /** Interrupt just this listener, then wait for its borrowed owner to be returned. */
    fun close() {
        val current: Binding
        val completion: CompletableFuture<Void>
        val serving: CompletableFuture<Void>?
        val sending: CompletableFuture<Void>?
        val ownsClose: Boolean
        synchronized(gate) {
            current = binding ?: return
            val prior = current.closing
            ownsClose = prior == null
            completion = prior ?: CompletableFuture<Void>().also { current.closing = it }
            serving = current.serving
            sending = current.sending
        }
        if (!ownsClose) {
            completion.join()
            return
        }
        try {
            current.listener.close()
            serving?.join()
            sending?.join()
            synchronized(gate) { if (binding === current) binding = null }
            completion.complete(null)
        } catch (error: Throwable) {
            synchronized(gate) { current.closing = null }
            completion.completeExceptionally(error)
            throw error
        }
    }

    private fun revoked(work: AndroidProviderWork, group: String) =
        CenterClient.KnownRevoked { device, app, install ->
            try { work.peerDenied(group, device, app, install) }
            catch (_: Exception) { true }
            catch (_: LinkageError) { true }
        }
}
