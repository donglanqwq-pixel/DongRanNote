package com.donglan.dongrannote

import android.app.Activity
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.security.MessageDigest

/** Only a pinned GS installation can return an installation invitation. */
internal class NotesGsJoin(private val activity: Activity, messenger: BinaryMessenger) {
    private companion object {
        const val GS = "dev.globalsend.globalsend"
        const val REQUEST = 0x47A1
    }

    private val channel = MethodChannel(messenger, "com.donglan.dongrannote/gsJoin")
    private var pending: MethodChannel.Result? = null

    init {
        channel.setMethodCallHandler { call, reply ->
            if (call.method != "approve") reply.notImplemented()
            else if (pending != null) reply.error("busy", null, null)
            else launch(call.arguments as? String, reply)
        }
    }

    @Suppress("DEPRECATION")
    private fun launch(pin: String?, reply: MethodChannel.Result) {
        try {
            val pm = activity.packageManager
            val target = ComponentName(GS, "$GS.SdkJoinApprovalActivity")
            val info = pm.getActivityInfo(target, PackageManager.GET_META_DATA)
            val meta = info.metaData
            if (!info.exported || !info.enabled || meta == null ||
                meta.getInt("dev.globalsend.sdk.join.protocol") != 2 ||
                activity.packageName !in meta.getString("dev.globalsend.sdk.join.applications").orEmpty().split(';')) {
                return reply.error("unsupported", null, null)
            }
            val signatures = if (Build.VERSION.SDK_INT >= 28) {
                pm.getPackageInfo(GS, PackageManager.GET_SIGNING_CERTIFICATES).signingInfo?.apkContentsSigners
            } else pm.getPackageInfo(GS, PackageManager.GET_SIGNATURES).signatures
            val signer = signatures?.singleOrNull()
            val expected = if (!pin.isNullOrEmpty()) pin else {
                if (pm.checkSignatures(activity.packageName, GS) != PackageManager.SIGNATURE_MATCH)
                    return reply.error("untrusted", null, null)
                BuildConfig.DAILY_GS_SIGNER
            }
            if (signer == null || expected.isEmpty() ||
                !MessageDigest.getInstance("SHA-256").digest(signer.toByteArray())
                    .joinToString("") { "%02x".format(it) }.equals(expected, ignoreCase = true)) {
                return reply.error("untrusted", null, null)
            }
            pending = reply
            activity.startActivityForResult(Intent("dev.globalsend.action.REQUEST_SDK_JOIN").setComponent(target), REQUEST)
        } catch (_: Exception) {
            pending = null
            reply.error("unavailable", null, null)
        }
    }

    fun receive(request: Int, result: Int, data: Intent?): Boolean {
        if (request != REQUEST) return false
        val reply = pending ?: return true
        pending = null
        try {
            when {
                result == Activity.RESULT_CANCELED -> reply.success(null)
                result == Activity.RESULT_OK && data != null -> reply.success(mapOf(
                    "applicationId" to data.getStringExtra("applicationId"),
                    "centerUrl" to data.getStringExtra("centerUrl"),
                    "joinCredential" to data.getStringExtra("joinCredential"),
                    "expiresAtMs" to data.getLongExtra("expiresAtMs", 0L)
                ))
                else -> reply.error(when (data?.getStringExtra("error")) {
                    "center_unavailable" -> "center_unavailable"
                    "installation_exists" -> "installation_exists"
                    else -> "unavailable"
                }, null, null)
            }
        } catch (_: RuntimeException) {
            reply.error("unavailable", null, null)
        }
        return true
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        pending?.success(null)
        pending = null
    }
}
