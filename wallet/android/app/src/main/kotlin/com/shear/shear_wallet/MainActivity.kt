package com.shear.shear_wallet

import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsAnimation
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        askInsetsAnewAfterKeyboard()
    }

    // When the keyboard's animation ends, the Flutter view is handed the insets it kept from the
    // animation's start. On some phones that report is the one from when the keyboard came up,
    // so after the keyboard is gone the page stays cut at the keyboard's height and the bottom
    // system bar covers the tab names until the app is restarted.
    //
    // So the content view, the Flutter view's parent, remembers the insets it was last given.
    // When a keyboard animation ends it hands them down once more, at once: its callback is
    // called before the Flutter view's, which at that moment still keeps and swallows what it
    // is given, so what the Flutter view then hands on at its own end step is the fresh report.
    // After that the window is asked for its insets as they are now, posted, so it runs after
    // the Flutter view's end step and puts right whatever that step handed on. Nothing is handed
    // down or asked before the end: the view would then apply every frame of the keyboard going
    // down to a page that is already whole. None of this changes anything when the insets were
    // right.
    private fun askInsetsAnewAfterKeyboard() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        val content: View = findViewById(android.R.id.content) ?: return
        var last: WindowInsets? = null
        content.setOnApplyWindowInsetsListener { view, insets ->
            last = insets
            view.onApplyWindowInsets(insets)
        }
        content.setWindowInsetsAnimationCallback(
            object : WindowInsetsAnimation.Callback(DISPATCH_MODE_CONTINUE_ON_SUBTREE) {
                override fun onProgress(
                    insets: WindowInsets,
                    running: MutableList<WindowInsetsAnimation>,
                ): WindowInsets = insets

                override fun onEnd(animation: WindowInsetsAnimation) {
                    val kept = last
                    if (kept != null && (animation.typeMask and WindowInsets.Type.ime()) != 0) {
                        content.dispatchApplyWindowInsets(kept)
                    }
                    content.post { content.requestApplyInsets() }
                }
            },
        )
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // The open wallet asks to be kept running while it is minimised (lib/follow_keeper.dart).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "shear/follow_keeper")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "hold" -> try {
                        startForegroundService(Intent(this, FollowService::class.java))
                        result.success(null)
                    } catch (e: RuntimeException) {
                        // The system refused (the app was not on screen): the wallet is not held.
                        result.error("refused", null, null)
                    }
                    "release" -> {
                        stopService(Intent(this, FollowService::class.java))
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        // The app is closed: nothing is left running. (A rotation or a system rebuild of the
        // activity is not a close.)
        if (isFinishing) {
            stopService(Intent(this, FollowService::class.java))
        }
        super.onDestroy()
    }
}
