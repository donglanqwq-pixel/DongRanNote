package com.donglan.dongrannote

import android.content.Intent
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

open class MainActivity : FlutterActivity() {
    private var gsJoin: NotesGsJoin? = null
    private var filesBridge: NotesFilesBridge? = null
    private var dragBridge: NotesDragBridge? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        NotesSyncEngineOwner.attach(flutterEngine, applicationContext)
        gsJoin = NotesGsJoin(this, flutterEngine.dartExecutor.binaryMessenger)
        filesBridge = NotesFilesBridge(this, flutterEngine.dartExecutor.binaryMessenger)
        dragBridge = NotesDragBridge(this, flutterEngine.dartExecutor.binaryMessenger)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        findViewById<android.view.View>(FLUTTER_VIEW_ID)?.let { dragBridge?.attach(it) }
        if (savedInstanceState == null) filesBridge?.receiveIntent(intent)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (gsJoin?.receive(requestCode, resultCode, data) != true) {
            super.onActivityResult(requestCode, resultCode, data)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        filesBridge?.receiveIntent(intent)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        // Sync resources belong to the engine; Activity detachment retains them.
        gsJoin?.dispose()
        gsJoin = null
        filesBridge?.dispose()
        filesBridge = null
        dragBridge?.dispose()
        dragBridge = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
