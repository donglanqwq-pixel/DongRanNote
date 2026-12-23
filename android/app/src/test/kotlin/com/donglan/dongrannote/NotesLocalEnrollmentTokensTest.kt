package com.donglan.dongrannote

import org.junit.Assert.*
import org.junit.Test
import java.util.concurrent.CompletableFuture

class NotesLocalEnrollmentTokensTest {
    @Test fun tokensAreOneShotAndStopDisablesAdmission() {
        val tokens = NotesLocalEnrollmentTokens<String>()
        val first = tokens.add("caller-probe")!!
        val second = tokens.add("caller-issue")!!
        assertNotEquals(first, second)
        assertEquals("caller-probe", tokens.take(first))
        assertNull(tokens.take(first))
        assertEquals(listOf("caller-issue"), tokens.stop())
        assertNull(tokens.take(second))
        assertNull(tokens.add("after-stop"))
    }

    @Test fun boundDoesNotEvictAnExistingCaller() {
        val tokens = NotesLocalEnrollmentTokens<Int>()
        val ids = (0..7).map { tokens.add(it)!! }
        assertNull(tokens.add(8))
        assertEquals(0, tokens.take(ids.first()))
        assertNotNull(tokens.add(9))
        assertEquals(8, tokens.stop().size)
    }
    @Test fun timedOutClaimCannotResumeAndStoppedPendingReplyIsUnavailable() {
        val tokens = NotesLocalEnrollmentTokens<CompletableFuture<Any?>>()
        val timedOut = CompletableFuture<Any?>()
        val claimed = tokens.take(tokens.add(timedOut)!!)!!
        timedOut.complete(null) // Same completion as the service timeout finally.
        assertTrue(claimed.isDone)
        assertFalse(claimed.complete("late credential"))
        assertNull(tokens.take(1))
        val waiting = CompletableFuture<Any?>()
        val waitingId = tokens.add(waiting)!!
        tokens.stop().forEach { it.complete(null) }
        assertTrue(waiting.isDone)
        assertNull(tokens.take(waitingId))
        assertNull(awaitLocalEnrollmentReply(waiting))
    }

    @Test fun futureBoundaryPreservesOriginalSdkExceptionObject() {
        val refusal = IllegalStateException("refused")
        val reply = CompletableFuture<Any?>()
        reply.completeExceptionally(refusal)
        val actual = assertThrows(IllegalStateException::class.java) { awaitLocalEnrollmentReply(reply) }
        assertSame(refusal, actual)
    }
}
