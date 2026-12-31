package dev.riaz.linphone_sdk_flutter_example

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "linphone_sdk_flutter_example/settings",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "save" -> {
                    settings = call.arguments
                    result.success(null)
                }
                "load" -> result.success(settings)
                else -> result.notImplemented()
            }
        }
    }

    // Held by the process, like the session that the foreground service keeps.
    private companion object {
        var settings: Any? = null
    }
}
