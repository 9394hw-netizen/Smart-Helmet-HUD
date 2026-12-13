package tw.smarthelmet.smart_helmet_hud

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import android.view.WindowManager
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        private const val NATIVE_SESSION_CHANNEL = "tw.smarthelmet.hud/native_session"
    }

    private var lanNsdDiscovery: LanNsdDiscovery? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Android 10~15 全螢幕 Edge-to-Edge 與挖孔屏支援，消除導覽列／狀態列生硬黑條
        WindowCompat.setDecorFitsSystemWindows(window, false)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            window.attributes = window.attributes.apply {
                layoutInDisplayCutoutMode =
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        lanNsdDiscovery = LanNsdDiscovery(this, flutterEngine.dartExecutor.binaryMessenger)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            NATIVE_SESSION_CHANNEL
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getCapabilities" -> {
                    val rawKey = try {
                        val appInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            packageManager.getApplicationInfo(
                                packageName,
                                PackageManager.ApplicationInfoFlags.of(PackageManager.GET_META_DATA.toLong())
                            )
                        } else {
                            @Suppress("DEPRECATION")
                            packageManager.getApplicationInfo(packageName, PackageManager.GET_META_DATA)
                        }
                        appInfo.metaData?.getString("com.google.android.geo.API_KEY")?.trim() ?: ""
                    } catch (_: Exception) {
                        ""
                    }
                    val nativeMapsConfigured = rawKey.isNotEmpty() && !rawKey.contains("\${")
                    result.success(
                        mapOf(
                            "platform" to "android",
                            "sdkInt" to Build.VERSION.SDK_INT,
                            "foregroundServiceSupported" to true,
                            "liveActivitiesSupported" to false,
                            "nativeMapsConfigured" to nativeMapsConfigured,
                            "ignoringBatteryOptimizations" to isIgnoringBatteryOptimizations()
                        )
                    )
                }

                "startSession" -> {
                    val args = call.arguments as? Map<*, *>
                    val intent = buildServiceIntent(HelmetForegroundService.ACTION_START, args)
                    if (HelmetForegroundService.serviceType(
                            this,
                            intent.getBooleanExtra(HelmetForegroundService.EXTRA_LOCATION_REQUIRED, false),
                            intent.getBooleanExtra(HelmetForegroundService.EXTRA_BLUETOOTH_REQUIRED, false)
                        ) == 0
                    ) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    try {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            startForegroundService(intent)
                        } else {
                            startService(intent)
                        }
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }

                "updateSession" -> {
                    if (!HelmetForegroundService.running) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    val args = call.arguments as? Map<*, *>
                    val intent = buildServiceIntent(HelmetForegroundService.ACTION_UPDATE, args)
                    // 直接透過 NotificationManager 更新通知，避免背景 startService() 觸發 Android 12+ 限制
                    result.success(HelmetForegroundService.updateNotificationDirectly(this, intent))
                }

                "stopSession" -> {
                    stopService(Intent(this, HelmetForegroundService::class.java))
                    result.success(true)
                }

                "getServiceRunning" -> result.success(HelmetForegroundService.running)

                "setKeepScreenOn" -> {
                    val enabled = call.arguments == true
                    runOnUiThread {
                        if (enabled) {
                            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        } else {
                            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        }
                    }
                    result.success(true)
                }

                "moveToBackground" -> {
                    // 騎乘導航或錄製期間將任務縮至背景，不終止 Activity 與背景服務
                    result.success(moveTaskToBack(true))
                }

                "isIgnoringBatteryOptimizations" -> {
                    result.success(isIgnoringBatteryOptimizations())
                }

                "openBatteryOptimizationSettings" -> {
                    result.success(openBatterySettings())
                }

                else -> result.notImplemented()
            }
        }
    }

    override fun onDestroy() {
        lanNsdDiscovery?.dispose()
        lanNsdDiscovery = null
        super.onDestroy()
    }

    private fun isIgnoringBatteryOptimizations(): Boolean {
        return try {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            pm.isIgnoringBatteryOptimizations(packageName)
        } catch (_: Exception) {
            false
        }
    }

    private fun openBatterySettings(): Boolean {
        // 先導向本 App 詳情頁（各品牌手機皆可於此將電池設為「不受限制」），失敗再回退系統電池最佳化清單
        val appDetailIntent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
            data = Uri.fromParts("package", packageName, null)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        val fallbackIntent = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return try {
            startActivity(appDetailIntent)
            true
        } catch (_: Exception) {
            try {
                startActivity(fallbackIntent)
                true
            } catch (_: Exception) {
                false
            }
        }
    }

    private fun buildServiceIntent(action: String, args: Map<*, *>?): Intent {
        return Intent(this, HelmetForegroundService::class.java).apply {
            this.action = action
            putExtra(HelmetForegroundService.EXTRA_LOCATION_REQUIRED, args?.get("locationRequired") == true)
            putExtra(HelmetForegroundService.EXTRA_BLUETOOTH_REQUIRED, args?.get("bluetoothRequired") == true)
            putExtra(HelmetForegroundService.EXTRA_TITLE, args?.get("title") as? String ?: "智慧安全帽 HUD")
            putExtra(HelmetForegroundService.EXTRA_SUBTITLE, args?.get("subtitle") as? String ?: "")
            putExtra(HelmetForegroundService.EXTRA_SPEED, args?.get("speedText") as? String ?: "--")
            putExtra(HelmetForegroundService.EXTRA_BLE, args?.get("bleStatus") as? String ?: "待命")
            putExtra(HelmetForegroundService.EXTRA_NAV, args?.get("navInstruction") as? String ?: "")
            putExtra(HelmetForegroundService.EXTRA_TURN_DIST, args?.get("turnDistance") as? String ?: "")
            putExtra(HelmetForegroundService.EXTRA_ALARM, args?.get("alarmState") as? String ?: "待命監控")
        }
    }
}
