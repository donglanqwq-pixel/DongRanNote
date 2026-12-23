package com.donglan.dongrannote

import android.app.Activity
import android.app.Instrumentation
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.os.Process
import android.os.ResultReceiver
import java.io.IOException
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/** Runs the production provider against real Android file descriptors. */
class DragPipeInstrumentation : Instrumentation() {
    override fun onCreate(arguments: Bundle?) {
        super.onCreate(arguments)
        start()
    }

    override fun onStart() {
        try {
            verifiesExactBytes()
            releasesWritersWhenReceiversStopReading()
            verifiesCrossAppGrant()
            finish(Activity.RESULT_OK, Bundle().apply {
                putString("stream", "\nPASS dragPipe: bytes and stalled receivers\nPASS dragPipe: cross-UID read grant and revocation\n")
            })
        } catch (failure: Throwable) {
            finish(Activity.RESULT_CANCELED, Bundle().apply { putString("stream", "\n${failure.stackTraceToString()}") })
        }
    }

    private fun offer(bytes: ByteArray): Pair<String, Uri> {
        val token = NotesDragProvider.offer("fixture.dlnote", "application/octet-stream",
            read = { it(bytes) }, release = {})
        return token to Uri.Builder().scheme("content")
            .authority("${targetContext.packageName}.drag")
            .appendPath(token).build()
    }

    private fun open(uri: Uri): ParcelFileDescriptor =
        checkNotNull(targetContext.contentResolver.openFileDescriptor(uri, "r"))

    private fun askPeer(uri: Uri): Bundle {
        val answer = CompletableFuture<Bundle>()
        val listener = object : ResultReceiver(Handler(Looper.getMainLooper())) {
            override fun onReceiveResult(resultCode: Int, resultData: Bundle) {
                answer.complete(resultData)
            }
        }
        targetContext.startActivity(Intent()
            .setClassName(context.packageName, DragPipePeerActivity::class.java.name)
            .setData(uri)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_MULTIPLE_TASK)
            .putExtra("reply", listener))
        return answer.get(15, TimeUnit.SECONDS).also {
            check(it.getInt("uid") != Process.myUid()) { "Peer did not run under another UID" }
        }
    }

    private fun verifiesCrossAppGrant() {
        val expected = ByteArray(8192) { (it * 19).toByte() }
        val (token, uri) = offer(expected)
        val permission = Intent.FLAG_GRANT_READ_URI_PERMISSION
        fun denied() {
            val answer = askPeer(uri)
            check(!answer.getBoolean("granted") && answer.getByteArray("bytes") == null) {
                "A different UID read the private provider without a grant"
            }
            check(answer.getString("failure") in setOf("SecurityException", "FileNotFoundException"))
        }
        try {
            denied()
            targetContext.grantUriPermission(context.packageName, uri, permission)
            val authorized = askPeer(uri)
            check(authorized.getBoolean("granted") &&
                authorized.getByteArray("bytes")?.contentEquals(expected) == true) {
                "Granted peer did not receive the original bytes: ${authorized.getString("failure")}"
            }
            targetContext.revokeUriPermission(uri, permission)
            denied()
        } finally {
            targetContext.revokeUriPermission(uri, permission)
            NotesDragProvider.retire(token, now = true)
        }
    }

    private fun verifiesExactBytes() {
        val bytes = ByteArray(192 * 1024) { (it * 31).toByte() }
        val (token, uri) = offer(bytes)
        val reader = Executors.newSingleThreadExecutor()
        try {
            val result = reader.submit<ByteArray> {
                ParcelFileDescriptor.AutoCloseInputStream(open(uri)).use { it.readBytes() }
            }
            check(result.get(25, TimeUnit.SECONDS).contentEquals(bytes))
        } finally {
            reader.shutdownNow()
            NotesDragProvider.retire(token, now = true)
        }
    }

    private fun releasesWritersWhenReceiversStopReading() {
        // Larger than the pipe buffer: each writer must wait on its reader.
        val (token, silent) = offer(ByteArray(2 * 1024 * 1024))
        val expected = byteArrayOf(2, 4, 8)
        val (nextToken, next) = offer(expected)
        val reader = Executors.newSingleThreadExecutor()
        try {
            open(silent).use { first ->
                open(silent).use { second ->
                    val upcoming = reader.submit<ByteArray> {
                        ParcelFileDescriptor.AutoCloseInputStream(open(next)).use { it.readBytes() }
                    }
                    check(upcoming.get(26, TimeUnit.SECONDS).contentEquals(expected)) {
                        "A stalled destination starved the next file"
                    }
                    for (stalled in arrayOf(first, second)) {
                        val problem = runCatching { stalled.checkError() }.exceptionOrNull()
                        check(problem is IOException && problem.message?.contains("接收应用未继续读取") == true) {
                            "A stalled destination did not receive the pipe error: $problem"
                        }
                    }
                }
            }
        } finally {
            reader.shutdownNow()
            NotesDragProvider.retire(token, now = true)
            NotesDragProvider.retire(nextToken, now = true)
        }
    }
}
