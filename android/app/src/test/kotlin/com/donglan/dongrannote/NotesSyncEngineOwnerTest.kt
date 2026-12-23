package com.donglan.dongrannote

import dev.globalsend.sdk.ProviderBatchStore
import java.util.Collections
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertSame
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

/** Pure ownership/order checks; these do not instantiate Android or FlutterEngine. */
class NotesSyncEngineOwnerTest {
    private fun ready(): CompletableFuture<Void> = CompletableFuture.completedFuture(null)

    @Test fun sameEngineTokenReusesRegistrationButEqualDifferentTokenDoesNot() {
        data class Token(val value: Int)
        val bindings = NotesSyncEngineBindings<Token, Any>()
        val token = Token(1)
        val owner = bindings.getOrCreate(token) { Any() }
        assertSame(owner, bindings.getOrCreate(token) { throw AssertionError("must reuse") })
        assertNotSame(owner, bindings.getOrCreate(Token(1)) { Any() })
        bindings.remove(token, Any())
        assertSame(owner, bindings.getOrCreate(token) { throw AssertionError("wrong owner removed") })
        bindings.remove(token, owner)
        assertNotSame(owner, bindings.getOrCreate(token) { Any() })
    }

    @Test fun registeredEngineCannotCloseScopeAndTheSameCleanupCanRetryAfterAbsence() {
        val calls = mutableListOf<String>()
        val executor = Executors.newSingleThreadExecutor()
        val cleanup = NotesSyncEngineCleanup(executor,
            drain = { calls.add("drain"); ready() },
            closeScope = { calls.add("scope") },
            closeIdentity = { calls.add("key"); ready() })
        try {
            assertThrows(CompletionException::class.java) { cleanup.attempt(false).join() }
            assertTrue(calls.isEmpty())
            val closed = cleanup.attempt(true)
            closed.get(10, TimeUnit.SECONDS)
            assertEquals(listOf("drain", "scope", "key"), calls)
            assertSame(closed, cleanup.attempt(true))
        } finally { executor.shutdown() }
    }

    @Test fun scopeAndKeyWaitForActualAcceptedWorkAndCallbacksToDrain() {
        val calls = Collections.synchronizedList(mutableListOf<String>())
        val accepted = CompletableFuture<Void>()
        val enteredDrain = CountDownLatch(1)
        val executor = Executors.newSingleThreadExecutor()
        val cleanup = NotesSyncEngineCleanup(executor,
            drain = { calls.add("drain"); enteredDrain.countDown(); accepted },
            closeScope = { calls.add("scope") },
            closeIdentity = { calls.add("key"); ready() })
        val pending = cleanup.attempt(true)
        try {
            assertTrue(enteredDrain.await(10, TimeUnit.SECONDS))
            assertEquals(listOf("drain"), calls.toList())
            assertFalse(pending.isDone)
            assertSame(pending, cleanup.attempt(true))
            accepted.complete(null)
            pending.get(10, TimeUnit.SECONDS)
            assertEquals(listOf("drain", "scope", "key"), calls.toList())
        } finally { accepted.complete(null); executor.shutdown() }
    }

    @Test fun busyScopeRetriesBeforeReleasingKey() {
        val calls = mutableListOf<String>()
        val attempts = AtomicInteger()
        val executor = Executors.newSingleThreadExecutor()
        val cleanup = NotesSyncEngineCleanup(executor,
            drain = { calls.add("drain"); ready() },
            closeScope = {
                calls.add("scope")
                if (attempts.getAndIncrement() == 0) throw ProviderBatchStore.BatchException(8)
            },
            closeIdentity = { calls.add("key"); ready() },
            pause = { calls.add("pause") })
        try {
            cleanup.attempt(true).get(10, TimeUnit.SECONDS)
            assertEquals(listOf("drain", "scope", "pause", "scope", "key"), calls)
        } finally { executor.shutdown() }
    }

    @Test fun moreThanTwentyBusyResultsKeepTheSameScopeAndRetainKeyUntilSuccess() {
        val originalScope = Any()
        val scopes = Collections.synchronizedList(mutableListOf<Any>())
        val attempts = AtomicInteger()
        val pauses = AtomicInteger()
        val keyClosed = AtomicBoolean(false)
        val executor = Executors.newSingleThreadExecutor()
        val cleanup = NotesSyncEngineCleanup(executor, drain = ::ready,
            closeScope = {
                scopes.add(originalScope)
                assertFalse(keyClosed.get())
                if (attempts.incrementAndGet() <= 30) throw ProviderBatchStore.BatchException(8)
            },
            closeIdentity = { keyClosed.set(true); ready() },
            pause = { assertFalse(keyClosed.get()); pauses.incrementAndGet(); Unit })
        try {
            cleanup.attempt(true).get(10, TimeUnit.SECONDS)
            assertEquals(31, attempts.get())
            assertEquals(30, pauses.get())
            assertTrue(scopes.all { it === originalScope })
            assertTrue(keyClosed.get())
        } finally { executor.shutdown() }
    }

    @Test fun failedCleanupThenSameRegistrationCanRefreshReadinessAfterSuccessfulRetry() {
        val failScope = AtomicBoolean(true)
        val keyClosed = AtomicBoolean(false)
        val executor = Executors.newSingleThreadExecutor()
        val cleanup = NotesSyncEngineCleanup(executor, drain = ::ready,
            closeScope = { if (failScope.get()) throw ProviderBatchStore.BatchException(3) },
            closeIdentity = { keyClosed.set(true); ready() })
        val registry = NotesSyncEngineBindings<Any, NotesSyncEngineReadiness>()
        val newEngineToken = Any()
        try {
            val failed = cleanup.attempt(true)
            val error = assertThrows(CompletionException::class.java) { failed.join() }
            assertEquals(3, (error.cause as ProviderBatchStore.BatchException).status())
            assertFalse(keyClosed.get())
            val ownerReadiness = registry.getOrCreate(newEngineToken) { NotesSyncEngineReadiness(failed) }
            assertThrows(CompletionException::class.java) { ownerReadiness.await() }
            failScope.set(false)
            val retried = cleanup.attempt(true)
            val sameOwner = registry.getOrCreate(newEngineToken) { throw AssertionError("must reuse") }
            assertSame(ownerReadiness, sameOwner)
            sameOwner.update(retried)
            retried.get(10, TimeUnit.SECONDS)
            sameOwner.await()
            assertTrue(keyClosed.get())
        } finally { executor.shutdown() }
    }

    @Test fun identityCleanupFailureRetainsCompletedScopePhaseForRetry() {
        val scopeCloses = AtomicInteger()
        val keyCloses = AtomicInteger()
        val executor = Executors.newSingleThreadExecutor()
        val cleanup = NotesSyncEngineCleanup(executor, drain = ::ready,
            closeScope = { scopeCloses.incrementAndGet(); Unit },
            closeIdentity = {
                if (keyCloses.getAndIncrement() == 0) CompletableFuture<Void>().also {
                    it.completeExceptionally(IllegalStateException("test cleanup failure"))
                } else ready()
            })
        try {
            assertThrows(CompletionException::class.java) { cleanup.attempt(true).join() }
            assertEquals(1, scopeCloses.get())
            cleanup.attempt(true).get(10, TimeUnit.SECONDS)
            assertEquals(1, scopeCloses.get())
            assertEquals(2, keyCloses.get())
        } finally { executor.shutdown() }
    }
}
