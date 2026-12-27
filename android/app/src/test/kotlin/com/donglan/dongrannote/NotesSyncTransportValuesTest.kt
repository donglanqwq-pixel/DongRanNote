package com.donglan.dongrannote

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import dev.globalsend.sdk.CenterClient
import dev.globalsend.sdk.ProviderBatchStore
import java.io.IOException
import java.net.SocketTimeoutException
import java.security.GeneralSecurityException
import javax.net.ssl.SSLException

class NotesSyncTransportValuesTest {
    private fun key(epoch: String = "epoch", digest: ByteArray = ByteArray(32) { it.toByte() }): Map<String, Any> =
        mapOf("applicationId" to "app", "spaceId" to "library", "replicaId" to "local",
            "businessEpoch" to epoch, "sourceReplicaId" to "remote", "batchId" to "batch", "contentDigest" to digest)

    @Test fun codecRetainsHandlesAndRejectsNonIntegerPorts() {
        assertEquals(0, NotesSyncTransportValues(emptyMap<String, Any>()).optionalPort("controlPort"))
        assertEquals(61001, NotesSyncTransportValues(mapOf("controlPort" to 61001)).optionalPort("controlPort"))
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

    @Test fun keysCompareAllFieldsAndCopyDigestValues() {
        val bytes = ByteArray(32) { it.toByte() }
        val original = NotesSyncTransportKey.parse(NotesSyncTransportValues(key(digest = bytes)))
        val equivalent = NotesSyncTransportKey.parse(NotesSyncTransportValues(key()))
        bytes[0] = 99
        assertEquals(original, equivalent)
        assertEquals(original.hashCode(), equivalent.hashCode())
        for (field in listOf("applicationId", "spaceId", "replicaId", "businessEpoch", "sourceReplicaId", "batchId")) {
            assertNotEquals(original, NotesSyncTransportKey.parse(NotesSyncTransportValues(key() + (field to "other"))))
        }
        assertNotEquals(original, NotesSyncTransportKey.parse(NotesSyncTransportValues(key(digest = ByteArray(32)))))
        val copy = original.wire()["contentDigest"] as ByteArray
        copy[0] = 99
        assertEquals(original, equivalent)
    }

    @Test fun sdkLookupEpochIsReplacedByThePinnedEpoch() {
        val sdkKey = ProviderBatchStore.ApplicationKey("app", "library", "local", "",
            "remote", "batch", ByteArray(32) { it.toByte() })
        val pinned = NotesSyncTransportKey.wantedFromSdk(sdkKey, "epoch")
        assertEquals(NotesSyncTransportKey.parse(NotesSyncTransportValues(key())), pinned)
        assertEquals("epoch", pinned.toSdk().businessEpoch())
    }

    @Test fun proofsDistinguishUnknownFromKnownAbsentAndReturnOriginalReceipt() {
        val parsed = NotesSyncTransportKey.parse(NotesSyncTransportValues(key()))
        val receipt = byteArrayOf(7, 8, 9)
        val committed = NotesSyncTransportProofs("epoch", listOf(mapOf("key" to key(), "receipt" to receipt)))
        receipt[0] = 0
        val actual = committed.lookup(parsed)!!
        assertArrayEquals(byteArrayOf(7, 8, 9), actual.receipt())
        assertEquals("epoch", actual.key().businessEpoch())
        assertArrayEquals(key()["contentDigest"] as ByteArray, actual.key().contentDigest())
        assertTrue(committed.receivedWire().isEmpty())
        assertTrue(committed.lookupWire().isEmpty())
        val absent = NotesSyncTransportProofs("epoch", listOf(mapOf("key" to key(), "receipt" to null)))
        assertNull(absent.lookup(parsed))
        assertEquals(listOf(mapOf("sourceReplicaId" to "remote", "batchId" to "batch")), absent.receivedWire())
        assertTrue(absent.lookupWire().isEmpty())
        assertFalse(absent.receivedOnListener)
        absent.received("remote", "batch")
        assertTrue(absent.receivedOnListener)
        assertEquals(1, absent.receivedWire().size)
        val unknown = NotesSyncTransportProofs("epoch", emptyList<Any>())
        assertNull(unknown.lookup(parsed)); assertNull(unknown.lookup(parsed))
        assertEquals(1, unknown.lookupWire().size)
        assertTrue(unknown.receivedWire().isEmpty())
        assertThrows(IllegalArgumentException::class.java) {
            NotesSyncTransportProofs("epoch", listOf(mapOf("key" to key()), mapOf("key" to key())))
        }
    }

    @Test fun actualHistoryEpochAndDigestMismatchRequireRecoveryRatherThanAbsence() {
        val wanted = NotesSyncTransportKey.parse(NotesSyncTransportValues(key()))
        for (actualKey in listOf(key("historical-epoch"), key(digest = ByteArray(32) { 99 }))) {
            // A real historical proof is accepted intact into the owned snapshot.
            val proofs = NotesSyncTransportProofs("epoch", listOf(mapOf("key" to actualKey,
                "receipt" to byteArrayOf(7, 8, 9))))
            val error = assertThrows(ProviderBatchStore.BatchException::class.java) { proofs.lookup(wanted) }
            assertEquals(20, error.status())
            assertTrue(proofs.lookupWire().isEmpty())
            assertTrue(proofs.receivedWire().isEmpty())
        }
    }

    @Test fun knownAbsentIsLocatedByAddressRegardlessOfDigestOrHistoricalEpoch() {
        val proofs = NotesSyncTransportProofs("epoch", listOf(mapOf(
            "key" to key("historical-epoch", ByteArray(32) { 99 }), "receipt" to null)))
        val wanted = NotesSyncTransportKey.parse(NotesSyncTransportValues(key()))
        assertNull(proofs.lookup(wanted))
        assertTrue(proofs.lookupWire().isEmpty())
        assertEquals(listOf(mapOf("sourceReplicaId" to "remote", "batchId" to "batch")), proofs.receivedWire())
        val unrelated = NotesSyncTransportKey.parse(NotesSyncTransportValues(key() + ("batchId" to "other-batch")))
        assertNull(proofs.lookup(unrelated))
        assertEquals("other-batch", proofs.lookupWire().single()["batchId"])
    }

    @Test fun attachmentAllowsOnlyTheOriginalTargetAndBatch() {
        val allowed = NotesSyncTransportAllowed(NotesSyncTransportValues(mapOf("batchId" to "batch",
            "deviceId" to "device", "applicationId" to "app", "installationId" to "install", "spaceId" to "library")))
        assertTrue(allowed.matches("batch", "device", "app", "install", "library"))
        assertFalse(allowed.matches("different", "device", "app", "install", "library"))
        assertFalse(allowed.matches("batch", "other", "app", "install", "library"))
        assertFalse(allowed.matches("batch", "device", "other", "install", "library"))
        assertFalse(allowed.matches("batch", "device", "app", "other", "library"))
        assertFalse(allowed.matches("batch", "device", "app", "install", "other"))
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

    @Test fun completedTurnRetainsDistinctAllowedMembersIncludingLocalCertificate() {
        val checked = mutableListOf<String>()
        val turn = NotesSyncTransportDirectPeer(CenterClient.KnownRevoked { device, _, _ ->
            checked.add(device)
            device == "denied"
        })
        assertNull(turn.wire(completed = true))
        assertTrue(turn.revoked.isRevoked("denied", "app", "install"))
        assertNull(turn.wire(completed = true))
        assertFalse(turn.revoked.isRevoked("device", "app", "install"))
        assertFalse(turn.revoked.isRevoked("device", "app", "install"))
        assertNull(turn.wire(completed = false))
        assertEquals(listOf(mapOf("deviceId" to "device", "applicationId" to "app",
            "installationId" to "install")), turn.wire(completed = true))
        assertEquals(listOf("denied", "device", "device"), checked)
        assertFalse(turn.revoked.isRevoked("device", "app", "other-install"))
        assertEquals(listOf("install", "other-install"),
            turn.wire(completed = true)?.map { it["installationId"] })
        assertNull(NotesSyncTransportDirectPeer(CenterClient.KnownRevoked { _, _, _ -> false })
            .wire(completed = true))
    }

}
