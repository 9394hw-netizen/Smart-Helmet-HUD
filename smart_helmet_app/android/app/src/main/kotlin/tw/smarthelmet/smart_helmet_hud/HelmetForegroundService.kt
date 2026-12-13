package tw.smarthelmet.smart_helmet_hud

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat

/**
 * 智慧安全帽 HUD Android Foreground Service（針對 Android 8~15 最佳化）
 * - 於背景或螢幕鎖定期間維持 BLE 連線與導航同步，完整處理 Android 14/15 FGS 權限檢查避免閃退。
 * - 提供直接通知更新方法 updateNotificationDirectly()，避免 Android 12+ 背景呼叫 startService 引發例外。
 * - 採用專屬單色向量圖示 ic_stat_helmet 與動態語意色（導航電鈷藍 / 警報緋紅）。
 */
class HelmetForegroundService : Service() {

    companion object {
        const val CHANNEL_ID = "smart_helmet_hud_ongoing_v4"
        const val NOTIFICATION_ID = 4001
        const val ACTION_START = "tw.smarthelmet.hud.action.START"
        const val ACTION_UPDATE = "tw.smarthelmet.hud.action.UPDATE"
        const val ACTION_STOP = "tw.smarthelmet.hud.action.STOP"
        const val EXTRA_LOCATION_REQUIRED = "locationRequired"
        const val EXTRA_BLUETOOTH_REQUIRED = "bluetoothRequired"
        @Volatile var running = false
            private set

        const val EXTRA_TITLE = "title"
        const val EXTRA_SUBTITLE = "subtitle"
        const val EXTRA_SPEED = "speedText"
        const val EXTRA_BLE = "bleStatus"
        const val EXTRA_NAV = "navInstruction"
        const val EXTRA_TURN_DIST = "turnDistance"
        const val EXTRA_ALARM = "alarmState"

        private const val COLOR_BRAND_BLUE = 0xFF1D4ED8.toInt()
        private const val COLOR_ALERT_RED = 0xFFBE123C.toInt()

        fun serviceType(context: Context, locationRequired: Boolean, bluetoothRequired: Boolean): Int {
            val hasLoc = ContextCompat.checkSelfPermission(
                context,
                android.Manifest.permission.ACCESS_FINE_LOCATION
            ) == PackageManager.PERMISSION_GRANTED ||
                ContextCompat.checkSelfPermission(
                    context,
                    android.Manifest.permission.ACCESS_COARSE_LOCATION
                ) == PackageManager.PERMISSION_GRANTED
            val hasBt = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                ContextCompat.checkSelfPermission(
                    context,
                    android.Manifest.permission.BLUETOOTH_CONNECT
                ) == PackageManager.PERMISSION_GRANTED
            } else {
                true
            }
            var type = 0
            if (locationRequired && hasLoc) type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION
            if (bluetoothRequired && hasBt) type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
            return type
        }

        fun ensureChannel(context: Context) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                if (nm.getNotificationChannel(CHANNEL_ID) == null) {
                    val ch = NotificationChannel(
                        CHANNEL_ID,
                        "智慧安全帽騎乘與導航保活",
                        NotificationManager.IMPORTANCE_LOW
                    ).apply {
                        description = "維持背景 BLE 連線、安全監控與安全帽 OLED 導航同步"
                        setShowBadge(false)
                        lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                    }
                    nm.createNotificationChannel(ch)
                }
            }
        }

        /** 直接透過 NotificationManager 更新前景通知，避免背景重複 startService 觸發系統限制 */
        fun updateNotificationDirectly(context: Context, intent: Intent): Boolean {
            if (!running) return false
            return try {
                ensureChannel(context)
                val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                manager.notify(NOTIFICATION_ID, buildNotification(context, intent))
                true
            } catch (_: Exception) {
                false
            }
        }

        fun buildNotification(context: Context, intent: Intent?): Notification {
            val title = intent?.getStringExtra(EXTRA_TITLE) ?: "智慧安全帽 HUD 運作中"
            val speed = intent?.getStringExtra(EXTRA_SPEED) ?: "--"
            val ble = intent?.getStringExtra(EXTRA_BLE) ?: "待命"
            val nav = intent?.getStringExtra(EXTRA_NAV) ?: ""
            val turnDist = intent?.getStringExtra(EXTRA_TURN_DIST) ?: ""
            val alarm = intent?.getStringExtra(EXTRA_ALARM) ?: "待命監控"
            val fallbackSub = intent?.getStringExtra(EXTRA_SUBTITLE) ?: "安全監控與 BLE 背景保活"

            val isUrgentAlarm = alarm.contains("警報") || alarm.contains("倒數")
            val summaryLine = when {
                isUrgentAlarm -> "⚠️ $alarm · $speed km/h · $ble"
                nav.isNotEmpty() -> "$speed km/h · $nav $turnDist · $ble".trim()
                else -> "$speed km/h · $ble · $alarm"
            }

            val launchIntent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val piFlags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            val pendingIntent = PendingIntent.getActivity(context, 0, launchIntent, piFlags)

            val builder = NotificationCompat.Builder(context, CHANNEL_ID)
                .setContentTitle(if (isUrgentAlarm) "智慧安全帽 · 緊急警示" else title)
                .setContentText(summaryLine)
                .setStyle(
                    NotificationCompat.BigTextStyle().bigText(
                        if (fallbackSub.isNotBlank()) "$summaryLine\n$fallbackSub" else summaryLine
                    )
                )
                .setSmallIcon(R.drawable.ic_stat_helmet)
                .setColor(if (isUrgentAlarm) COLOR_ALERT_RED else COLOR_BRAND_BLUE)
                .setColorized(isUrgentAlarm)
                .setOngoing(true)
                .setOnlyAlertOnce(!isUrgentAlarm)
                .setCategory(
                    if (isUrgentAlarm) NotificationCompat.CATEGORY_ALARM
                    else NotificationCompat.CATEGORY_NAVIGATION
                )
                .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
                .setContentIntent(pendingIntent)

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                builder.setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            }
            return builder.build()
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        ensureChannel(this)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                running = false
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
            }
            ACTION_UPDATE -> if (running) {
                updateNotificationDirectly(this, intent)
            }
            ACTION_START -> {
                val type = serviceType(
                    this,
                    intent.getBooleanExtra(EXTRA_LOCATION_REQUIRED, false),
                    intent.getBooleanExtra(EXTRA_BLUETOOTH_REQUIRED, false)
                )
                try {
                    val notification = buildNotification(this, intent)
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        check(type != 0)
                        startForeground(NOTIFICATION_ID, notification, type)
                    } else {
                        startForeground(NOTIFICATION_ID, notification)
                    }
                    running = true
                } catch (_: Exception) {
                    if (!running) stopSelf()
                }
            }
            else -> stopSelf()
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        running = false
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }
}
