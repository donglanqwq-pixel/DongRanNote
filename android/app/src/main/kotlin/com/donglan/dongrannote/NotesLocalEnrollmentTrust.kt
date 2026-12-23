package com.donglan.dongrannote

import dev.globalsend.sdk.AndroidLocalEnrollmentScope
import java.net.URI

/** Independently verified release identities; never populated from discovered APKs. */
internal object NotesLocalEnrollmentTrust {
    data class Release(val name: String, val packageName: String, val signer: String)
    val releases = listOf(Release("Neri vivo", "moe.ouom.neriplayer.vivo",
        "70ba48ad41fc46f30270a7fe86cd057915cc6a15b6a2bc509a1922a632618a67"))

    fun apps(): List<AndroidLocalEnrollmentScope.App> = releases.map {
        AndroidLocalEnrollmentScope.App(it.packageName, it.signer)
    }

    fun trusts(packageName: String, signer: String): Boolean = releases.any {
        it.packageName == packageName && it.signer == signer
    }

    /** Compare canonical HTTPS origin and path; reject user-info, query and fragments. */
    fun matchesCenter(foundUrl: String, origin: String, prefix: String): Boolean = try {
        val base = URI(origin)
        val found = URI(foundUrl)
        validHttps(base) && (base.rawPath.isNullOrEmpty() || base.rawPath == "/") &&
            (prefix.isEmpty() || (prefix.startsWith("/") && !prefix.endsWith("/") &&
                URI(prefix).rawPath == prefix && URI(prefix).normalize().rawPath == prefix)) &&
            validHttps(found) && base.host.equals(found.host, ignoreCase = true) &&
            port(base) == port(found) && found.rawPath.orEmpty() == prefix &&
            found.normalize().rawPath == found.rawPath
    } catch (_: IllegalArgumentException) { false }
    catch (_: java.net.URISyntaxException) { false }

    private fun validHttps(uri: URI): Boolean = uri.scheme == "https" && uri.host != null &&
        uri.rawUserInfo == null && uri.rawQuery == null && uri.rawFragment == null &&
        (uri.port == -1 || uri.port in 1..65535)
    private fun port(uri: URI): Int = if (uri.port == -1) 443 else uri.port
}
