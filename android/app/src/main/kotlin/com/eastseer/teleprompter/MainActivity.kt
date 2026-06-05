package com.eastseer.teleprompter

import android.util.Log
import android.view.KeyEvent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.FlutterInjector
import java.io.File

class MainActivity : FlutterActivity() {
    private val assetCopyChannel = "com.eastseer.teleprompter/asset_copy"
    private val scrollControlChannel = "com.eastseer.teleprompter/hardware_scroll_control"
    private val scrollInvokeChannel = "com.eastseer.teleprompter/hardware_scroll_invoke"

    private var hardwareScrollEnabled = false
    private var scrollInvoke: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, assetCopyChannel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "copyAsset" -> {
                        val assetPath = call.argument<String>("assetPath")
                        val destPath = call.argument<String>("destPath")
                        if (assetPath.isNullOrBlank() || destPath.isNullOrBlank()) {
                            result.error("INVALID_ARGS", "assetPath/destPath required", null)
                            return@setMethodCallHandler
                        }
                        try {
                            copyAssetStreaming(assetPath, destPath)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("COPY_FAILED", e.message, null)
                        }
                    }

                    "assetExists" -> {
                        val assetPath = call.argument<String>("assetPath")
                        if (assetPath.isNullOrBlank()) {
                            result.error("INVALID_ARGS", "assetPath required", null)
                            return@setMethodCallHandler
                        }
                        result.success(assetExists(assetPath))
                    }

                    else -> result.notImplemented()
                }
            }

        scrollInvoke = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            scrollInvokeChannel,
        )

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, scrollControlChannel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "setEnabled" -> {
                        hardwareScrollEnabled = call.argument<Boolean>("enabled") ?: false
                        Log.d(TAG, "hardwareScrollEnabled=$hardwareScrollEnabled")
                        result.success(null)
                    }

                    else -> result.notImplemented()
                }
            }
    }

    private fun emitScroll(direction: String) {
        Log.d(TAG, "emitScroll: $direction")
        runOnUiThread {
            scrollInvoke?.invokeMethod("pageScroll", direction)
        }
    }

    private fun tryConsumeScrollKey(keyCode: Int): Boolean {
        if (!hardwareScrollEnabled) return false
        return when (keyCode) {
            KeyEvent.KEYCODE_VOLUME_UP,
            KeyEvent.KEYCODE_MEDIA_PREVIOUS,
            KeyEvent.KEYCODE_DPAD_UP -> {
                emitScroll("up")
                true
            }

            KeyEvent.KEYCODE_VOLUME_DOWN,
            KeyEvent.KEYCODE_MEDIA_NEXT,
            KeyEvent.KEYCODE_DPAD_DOWN -> {
                emitScroll("down")
                true
            }

            else -> false
        }
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (event.action == KeyEvent.ACTION_DOWN && tryConsumeScrollKey(event.keyCode)) {
            return true
        }
        return super.dispatchKeyEvent(event)
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        if (tryConsumeScrollKey(keyCode)) {
            return true
        }
        return super.onKeyDown(keyCode, event)
    }

    private fun lookupAssetKey(assetPath: String): String {
        return FlutterInjector.instance().flutterLoader().getLookupKeyForAsset(assetPath)
    }

    private fun assetExists(assetPath: String): Boolean {
        return try {
            assets.open(lookupAssetKey(assetPath)).use { true }
        } catch (_: Exception) {
            false
        }
    }

    private fun copyAssetStreaming(assetPath: String, destPath: String) {
        val destFile = File(destPath)
        destFile.parentFile?.mkdirs()
        if (destFile.exists()) {
            destFile.delete()
        }

        assets.open(lookupAssetKey(assetPath)).use { input ->
            destFile.outputStream().use { output ->
                val buffer = ByteArray(512 * 1024)
                while (true) {
                    val read = input.read(buffer)
                    if (read <= 0) break
                    output.write(buffer, 0, read)
                }
                output.flush()
            }
        }
    }

    companion object {
        private const val TAG = "HardwareScroll"
    }
}
