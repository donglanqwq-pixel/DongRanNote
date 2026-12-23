package com.donglan.dongrannote

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class NotesLocalEnrollmentTrustTest {
    @Test fun trustedReleaseRequiresExactPackageAndSigner() {
        val pin = "70ba48ad41fc46f30270a7fe86cd057915cc6a15b6a2bc509a1922a632618a67"
        assertTrue(NotesLocalEnrollmentTrust.trusts("moe.ouom.neriplayer.vivo", pin))
        assertFalse(NotesLocalEnrollmentTrust.trusts("moe.ouom.neriplayer.vivo", "0".repeat(64)))
        assertFalse(NotesLocalEnrollmentTrust.trusts("com.donglan.dongrannote", pin))
        assertFalse(NotesLocalEnrollmentTrust.trusts("dev.globalsend", pin))
    }

    @Test fun exactHttpsCenterAllowsOnlyCanonicalEquivalentOrigin() {
        val origin = "https://example.com"
        assertTrue(NotesLocalEnrollmentTrust.matchesCenter("https://EXAMPLE.com:443/globalsend", origin, "/globalsend"))
        for (url in listOf("http://example.com/globalsend", "https://other.com/globalsend",
            "https://example.com:444/globalsend", "https://user@example.com/globalsend",
            "https://example.com/globalsend?x=1", "https://example.com/globalsend#x",
            "https://example.com/globalsend/", "https://example.com/a/../globalsend",
            "https://example.com/%67lobalsend", "https://example.com/invalid path")) {
            assertFalse(url, NotesLocalEnrollmentTrust.matchesCenter(url, origin, "/globalsend"))
        }
        assertFalse(NotesLocalEnrollmentTrust.matchesCenter("https://example.com/globalsend", origin, "/a/../globalsend"))
        assertFalse(NotesLocalEnrollmentTrust.matchesCenter("https://example.com/globalsend", "https://example.com?x=1", "/globalsend"))
    }
}
