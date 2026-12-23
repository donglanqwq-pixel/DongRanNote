package com.donglan.dongrannote

import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.os.Process
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/** Uses the normal MainActivity bridges with a retained test engine. */
class SdkAcceptanceActivity : MainActivity() {
    private val main = Handler(Looper.getMainLooper())
    private var channel: MethodChannel? = null
    private var replaceEngine = false
    private val owner get() = application as SdkAcceptanceApplication

    override fun provideFlutterEngine(context: Context): FlutterEngine = owner.engine()
    override fun shouldDestroyEngineWithHost(): Boolean = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "lightweight_notes/sdk_acceptance").also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    "environment" -> result.success(mapOf("pid" to Process.myPid(),
                        "engineEpoch" to owner.epoch, "activity" to System.identityHashCode(this)))
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        channel?.setMethodCallHandler(null)
        channel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        when (intent.getStringExtra("note_sdk_acceptance_action")) {
            "recreate-activity" -> main.post { recreate() }
            "replace-engine" -> {
                replaceEngine = true
                finish()
            }
        }
    }

    override fun onDestroy() {
        super.onDestroy()
        if (replaceEngine) {
            main.post {
                owner.destroyEngine()
                main.post {
                    startActivity(Intent(applicationContext, SdkAcceptanceActivity::class.java)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                }
            }
        }
    }
}
