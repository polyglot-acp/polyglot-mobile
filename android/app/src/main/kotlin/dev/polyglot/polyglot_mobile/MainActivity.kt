package dev.polyglot.polyglot_mobile

import android.content.Intent
import android.net.Uri
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "dev.polyglot.polyglot_mobile/browser"
        ).setMethodCallHandler { call, result ->
            if (call.method == "openUrl") {
                val url = call.argument<String>("url")?.trim() ?: ""
                if (!url.startsWith("https://") && !url.startsWith("http://")) {
                    result.error("INVALID_URL", "Only http/https URLs are allowed", null)
                    return@setMethodCallHandler
                }
                try {
                    val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                    startActivity(intent)
                    result.success(true)
                } catch (err: Exception) {
                    result.error("LAUNCH_FAILED", err.message ?: "Failed to open URL", null)
                }
            } else {
                result.notImplemented()
            }
        }
    }
}
