package com.donglan.dongrannote

import android.app.Application
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import java.util.UUID

/** Debug-only emulator harness. Production builds never compile this source set. */
class SdkAcceptanceApplication : Application() {
    private var engine: FlutterEngine? = null
    var epoch: String = ""
        private set

    fun engine(): FlutterEngine {
        check(packageName == "com.donglan.dongrannote.sdkacceptance")
        return engine ?: FlutterEngine(this).also {
            engine = it
            epoch = UUID.randomUUID().toString()
            it.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
        }
    }

    fun destroyEngine() {
        val previous = checkNotNull(engine)
        engine = null
        previous.destroy() // Real production engine observer must drain original Work.
    }
}
