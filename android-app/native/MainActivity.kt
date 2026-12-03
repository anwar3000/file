package ae.llct.pi_cloud

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "picloud/bg").setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "start" -> {
                        val i = Intent(this, TransferService::class.java)
                            .putExtra("title", call.argument<String>("title"))
                            .putExtra("text", call.argument<String>("text"))
                        if (Build.VERSION.SDK_INT >= 26) startForegroundService(i) else startService(i)
                        result.success(true)
                    }
                    "update" -> {
                        TransferService.update(this, call.argument<String>("title") ?: "Pi Cloud",
                            call.argument<String>("text") ?: "", call.argument<Int>("progress") ?: -1)
                        result.success(true)
                    }
                    "stop" -> {
                        stopService(Intent(this, TransferService::class.java))
                        val t = call.argument<String>("title")
                        if (!t.isNullOrEmpty()) TransferService.done(this, t, call.argument<String>("text") ?: "")
                        result.success(true)
                    }
                    "askNotify" -> {
                        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED)
                            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 7)
                        result.success(true)
                    }
                    "batteryOk" -> {
                        val pm = getSystemService(POWER_SERVICE) as PowerManager
                        result.success(Build.VERSION.SDK_INT < 23 || pm.isIgnoringBatteryOptimizations(packageName))
                    }
                    "askBattery" -> {
                        if (Build.VERSION.SDK_INT >= 23)
                            startActivity(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$packageName")))
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("bg", e.message, null) // e.g. Android won't start it from the background: the transfer still runs
            }
        }
    }
}
