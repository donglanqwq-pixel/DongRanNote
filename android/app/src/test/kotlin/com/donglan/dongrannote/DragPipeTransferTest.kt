package com.donglan.dongrannote

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.SocketTimeoutException
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class DragPipeTransferTest {
    @Test
    fun partialWritesPreserveBytesAndContinueWhileReceiverMakesProgress() {
        val original = ByteArray(150_001) { it.toByte() }
        val destination = ByteArrayOutputStream()
        val waits = mutableListOf<Int>()
        var now = 0L
        var writable = false
        writeDragChunks(original, idleLimitMs = 15, now = { now },
            write = { bytes, offset, requested ->
                if (!writable) 0 else {
                    writable = false
                    val written = minOf(8192, requested)
                    destination.write(bytes, offset, written)
                    written
                }
            },
            waitWritable = { limit ->
                waits.add(limit)
                now += 12
                writable = true
                true
            })
        assertArrayEquals(original, destination.toByteArray())
        assertEquals(setOf(15), waits.toSet())
    }

    @Test
    fun waitTimeoutFailsInsteadOfClosingAsSuccessfulEof() {
        var waitTime = 0
        assertThrows(SocketTimeoutException::class.java) {
            writeDragChunks(byteArrayOf(1), idleLimitMs = 15, now = { 0L },
                write = { _, _, _ -> 0 },
                waitWritable = { remaining -> waitTime = remaining; false })
        }
        assertEquals(15, waitTime)
    }

    @Test
    fun writableEventsWithoutProgressDoNotExtendTheDeadline() {
        var now = 0L
        val waits = mutableListOf<Int>()
        assertThrows(SocketTimeoutException::class.java) {
            writeDragChunks(byteArrayOf(1), idleLimitMs = 15, now = { now },
                write = { _, _, _ -> 0 },
                waitWritable = { remaining -> waits.add(remaining); now += 5; true })
        }
        assertEquals(listOf(15, 10, 5), waits)
    }

    @Test
    fun closedReceiverStopsTheTransferImmediately() {
        assertThrows(IOException::class.java) {
            writeDragChunks(byteArrayOf(1), idleLimitMs = 15, now = { 0L },
                write = { _, _, _ -> 0 },
                waitWritable = { throw IOException("receiver closed") })
        }
    }
}
