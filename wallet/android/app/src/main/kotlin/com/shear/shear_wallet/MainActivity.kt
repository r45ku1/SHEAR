package com.shear.shear_wallet

import android.content.Intent
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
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
