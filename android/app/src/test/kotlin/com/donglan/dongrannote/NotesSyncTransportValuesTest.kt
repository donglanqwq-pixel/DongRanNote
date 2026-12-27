package com.donglan.dongrannote

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import dev.globalsend.sdk.ProviderBatchStore
import java.io.IOException
import java.net.SocketTimeoutException
import java.security.GeneralSecurityException
import javax.net.ssl.SSLException

class NotesSyncTransportValuesTest {
    @Test fun codecRetainsHandlesAndRejectsNonIntegerPorts() {
        assertEquals(Long.MAX_VALUE, NotesSyncTransportValues(mapOf("id" to Long.MAX_VALUE)).long("id"))
        assertEquals(65535, NotesSyncTransportValues(mapOf("port" to 65535)).port("port"))
        for (value in listOf(1.0, "1", true, 1.toShort())) {
            assertThrows(IllegalArgumentException::class.java) {
                NotesSyncTransportValues(mapOf("id" to value)).long("id")
            }
        }
        for (port in listOf(-1L, 65536L, Long.MAX_VALUE)) {
            assertThrows(IllegalArgumentException::class.java) {
                NotesSyncTransportValues(mapOf("port" to port)).port("port")
            }
        }
    }

    @Test fun platformTransportErrorsRetainTheirStatusAndDoNotHideOtherFailures() {
        for ((error, expected) in listOf(SocketTimeoutException("private detail") to 12,
            SSLException("private detail") to 17, IOException("private detail") to 16,
            ProviderBatchStore.BatchException(20) to 20)) {
            val classified = notesSyncTransportFailure(error)
            assertEquals(expected, classified["status"])
            assertFalse(classified.values.contains("private detail"))
        }
        for (error in listOf(GeneralSecurityException("private detail"), IllegalStateException("private detail"),
            IllegalArgumentException("private detail"))) {
            assertFalse(notesSyncTransportFailure(error).containsKey("status"))
        }
    }

    @Test fun onlyExplicitNumericIpv4IsAccepted() {
        for (address in listOf("127.0.0.1", "192.168.2.5", "10.0.0.1"))
            NotesSyncTransportValues.requireIpv4(address)
        for (address in listOf("0.0.0.0", "localhost", "::1", "1.2.3.256", "01.2.3.4", "1.2.3", "1.2.3.-1")) {
            assertThrows(IllegalArgumentException::class.java) { NotesSyncTransportValues.requireIpv4(address) }
        }
    }

    @Test fun ordinaryFileTargetKeepsItsExactApplicationAndInboxScope() {
        val app = "dev.globalsend.globalsend"
        val allowed = NotesSyncTransportAllowed(NotesSyncTransportValues(mapOf(
            "batchId" to "note-export_original", "deviceId" to "device",
            "applicationId" to app, "installationId" to "gs-install", "spaceId" to "globalsend.files")))
        assertTrue(allowed.matches("note-export_original", "device", app, "gs-install", "globalsend.files"))
        assertFalse(allowed.matches("other-request", "device", app, "gs-install", "globalsend.files"))
        assertFalse(allowed.matches("note-export_original", "other-device", app, "gs-install", "globalsend.files"))
        assertFalse(allowed.matches("note-export_original", "device", "com.donglan.dongrannote", "gs-install", "globalsend.files"))
        assertFalse(allowed.matches("note-export_original", "device", app, "other-install", "globalsend.files"))
        assertFalse(allowed.matches("note-export_original", "device", app, "gs-install", "library"))
    }

    @Test fun fileScopesRejectNotebookDestinationsAndIncompleteTargets() {
        val file = mapOf("batchId" to "export", "deviceId" to "d", "applicationId" to "app",
            "installationId" to "i", "spaceId" to "globalsend.files")
        for (field in listOf("batchId", "deviceId", "applicationId", "installationId")) {
            assertThrows(IllegalArgumentException::class.java) {
                NotesSyncTransportAllowed(NotesSyncTransportValues(file + (field to "")))
            }
        }
        assertThrows(IllegalArgumentException::class.java) {
            NotesSyncTransportAllowed(NotesSyncTransportValues(file + ("spaceId" to "library")))
        }
        fun snapshot(revision: Long, rows: List<*>) = NotesSyncAttachmentScopes(
            NotesSyncTransportValues(mapOf("revision" to revision, "allowed" to rows)))
        val granted = snapshot(1, listOf(file))
        assertTrue(granted.permits("export", "d", "app", "i", "globalsend.files"))
        assertFalse(granted.permits("export", "d", "app", "other", "globalsend.files"))
        assertFalse(granted.permits("export", "d", "app", "i", "library"))
        val revoked = snapshot(2, emptyList<Any>())
        assertTrue(revoked.newerThan(granted))
        assertFalse(granted.newerThan(revoked))
        assertFalse(revoked.permits("export", "d", "app", "i", "globalsend.files"))
    }
}
