package com.longjs.interviewmate

import android.view.KeyEvent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * 音量键遥控：手机连着电脑看翻译时，Flutter 打开开关后按音量下键 / 上键
 * 不改音量，而是发给 Flutter（一键隐藏电脑界面等）。其他时候音量键照常。
 */
class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var volumeKeys = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "interviewmate/keys")
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "volumeKeys" -> {
                    volumeKeys = call.arguments == true
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        channel = ch
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        val code = event.keyCode
        if (volumeKeys && (code == KeyEvent.KEYCODE_VOLUME_DOWN || code == KeyEvent.KEYCODE_VOLUME_UP)) {
            if (event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0) {
                channel?.invokeMethod("volumeKey", if (code == KeyEvent.KEYCODE_VOLUME_DOWN) "down" else "up")
            }
            return true
        }
        return super.dispatchKeyEvent(event)
    }
}
