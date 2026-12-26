package com.donglan.dongrannote

import android.content.Intent
import android.os.Bundle
import android.os.SystemClock
import android.util.Log
import android.view.MotionEvent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

open class MainActivity : FlutterActivity() {
    private var gsJoin: NotesGsJoin? = null
    private var filesBridge: NotesFilesBridge? = null
    private var dragBridge: NotesDragBridge? = null

    // Distinguish gaps in touch delivery from stalls after Flutter receives
    // the event. Only aggregated timings, never coordinates or input content.
    private var lastMove = 0L
    private var largestGap = 0L
    private var gapAt = 0L
    private var deliveryLag = 0L

    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                lastMove = SystemClock.uptimeMillis()
                largestGap = 0
                gapAt = 0
                deliveryLag = 0
            }
            MotionEvent.ACTION_MOVE -> {
                val now = SystemClock.uptimeMillis()
                if (now - lastMove > largestGap) {
                    largestGap = now - lastMove
                    gapAt = now - event.downTime
                }
                lastMove = now
                deliveryLag = maxOf(deliveryLag, now - event.eventTime)
            }
            MotionEvent.ACTION_UP -> if (largestGap > 0 && event.eventTime - event.downTime >= 400) {
                Log.d("NoteFrame", "moveGapMs=$largestGap endMs=$gapAt lagMs=$deliveryLag")
            }
        }
        return super.dispatchTouchEvent(event)
    }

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
