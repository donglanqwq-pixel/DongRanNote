package com.donglan.dongrannote

import java.io.File
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class NotesSyncIdentityArgumentsTest {
    @Test fun localEnrollmentMethodsAreUnavailableWhileOrdinaryIdentityOperationsRemainAvailable() {
        for (method in listOf("localJoin", "localScope", "localSetScope", "localWitness", "localTrustedApps")) {
            assertTrue(method, NotesSyncLocalEnrollmentAvailability.isUnavailable(method))
        }
        for (method in listOf("fetchTrust", "openIdentity", "hasIdentity", "prepareCenter", "releaseTicket",
            "enroll", "join", "refresh", "closeIdentity")) {
            assertFalse(method, NotesSyncLocalEnrollmentAvailability.isUnavailable(method))
        }
    }

    @Test fun handlesRetainAll64BitsAndRejectFloatingPoint() {
        val handle = Long.MAX_VALUE - 2
        assertEquals(handle, NotesSyncIdentityArguments(mapOf("ticket" to handle)).integer("ticket"))
        assertEquals(7L, NotesSyncIdentityArguments(mapOf("ticket" to 7)).integer("ticket"))
        for (value in listOf(7.0, "7", true, 7.toShort())) {
            assertThrows(IllegalArgumentException::class.java) {
                NotesSyncIdentityArguments(mapOf("ticket" to value)).integer("ticket")
            }
        }
    }

    @Test fun fieldsAreStrictlyTypedAndPublicBytesAreCopied() {
        val bytes = byteArrayOf(1, 2, 3)
        val args = NotesSyncIdentityArguments(mapOf("certificate" to bytes, "create" to false))
        val copy = args.bytes("certificate")
        copy[0] = 9
        assertArrayEquals(byteArrayOf(1, 2, 3), bytes)
        assertEquals(false, args.boolean("create"))
        assertNull(args.optionalString("absent"))
        assertThrows(IllegalArgumentException::class.java) { args.string("create") }
        assertThrows(IllegalArgumentException::class.java) { args.optionalBytes("create") }
        assertThrows(IllegalArgumentException::class.java) { args.optionalInteger("create") }
        assertThrows(IllegalArgumentException::class.java) { NotesSyncIdentityArguments(listOf(1)) }
    }

    @Test fun privateStatePathRejectsEscapeAndSiblingPrefix() {
        // Canonicalization only; does not create directories or keys.
        val parent = File(checkNotNull(System.getenv("TMP")), "identity-path-boundary")
        val root = File(parent, "application").canonicalFile
        val valid = File(root, "app_flutter/sync/center.state")
        assertEquals(valid.canonicalPath,
            NotesSyncIdentityArguments.privateStatePath(root, valid.absolutePath))
        for (path in listOf(root.absolutePath,
            File(parent, "application-sibling/center.state").absolutePath,
            File(root, "../escape.state").absolutePath, "relative.state", "")) {
            assertThrows(IllegalArgumentException::class.java) {
                NotesSyncIdentityArguments.privateStatePath(root, path)
            }
        }
    }
}
