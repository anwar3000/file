package ae.llct.pi_cloud

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

/**
 * Keeps Pi Cloud running at full speed while uploads, backups or copies run and the app is in the
 * background or the screen is off: a "foreground service" with a progress notification, plus a CPU
 * wake lock and a high-performance Wi-Fi lock (so Wi-Fi doesn't drop to power-saving speed).
 * The transfers themselves run in the Flutter code; this only stops Android from freezing it.
 */
class TransferService : Service() {
    companion object {
        const val CHANNEL = "transfers"
        const val DONE_CHANNEL = "transfers_done"
        const val ID = 4101
        const val DONE_ID = 4102
        private var wake: PowerManager.WakeLock? = null
        private var wifi: WifiManager.WifiLock? = null

        private fun channels(ctx: Context) {
            if (Build.VERSION.SDK_INT < 26) return
            val nm = ctx.getSystemService(NotificationManager::class.java)
            if (nm.getNotificationChannel(CHANNEL) == null)
                nm.createNotificationChannel(NotificationChannel(CHANNEL, "Uploads & backup", NotificationManager.IMPORTANCE_LOW).apply {
                    description = "Shown while files are being sent to your Pi Cloud"
                    setShowBadge(false)
                })
            if (nm.getNotificationChannel(DONE_CHANNEL) == null)
                nm.createNotificationChannel(NotificationChannel(DONE_CHANNEL, "Finished transfers", NotificationManager.IMPORTANCE_DEFAULT))
        }

        private fun openApp(ctx: Context): PendingIntent {
            val i = ctx.packageManager.getLaunchIntentForPackage(ctx.packageName)!!
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
            return PendingIntent.getActivity(ctx, 0, i, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        }

        @Suppress("DEPRECATION")
        fun build(ctx: Context, title: String, text: String, progress: Int): Notification {
            channels(ctx)
            val b = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(ctx, CHANNEL) else Notification.Builder(ctx)
            b.setSmallIcon(android.R.drawable.stat_sys_upload)
                .setContentTitle(title)
                .setContentText(text)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setContentIntent(openApp(ctx))
                .setProgress(100, progress.coerceIn(0, 100), progress < 0)
            if (Build.VERSION.SDK_INT >= 31) b.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
            return b.build()
        }

        /** Changing the text is allowed from the background (starting the service is not, on Android 12+). */
        fun update(ctx: Context, title: String, text: String, progress: Int) {
            try { ctx.getSystemService(NotificationManager::class.java).notify(ID, build(ctx, title, text, progress)) } catch (_: Exception) {}
        }

        @Suppress("DEPRECATION")
        fun done(ctx: Context, title: String, text: String) {
            channels(ctx)
            val b = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(ctx, DONE_CHANNEL) else Notification.Builder(ctx)
            b.setSmallIcon(android.R.drawable.stat_sys_upload_done).setContentTitle(title).setContentText(text)
                .setAutoCancel(true).setContentIntent(openApp(ctx))
            try { ctx.getSystemService(NotificationManager::class.java).notify(DONE_ID, b.build()) } catch (_: Exception) {}
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    @Suppress("DEPRECATION")
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val n = build(this, intent?.getStringExtra("title") ?: "Pi Cloud", intent?.getStringExtra("text") ?: "Starting…", -1)
        if (Build.VERSION.SDK_INT >= 29) startForeground(ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC) else startForeground(ID, n)
        if (wake == null) wake = (getSystemService(Context.POWER_SERVICE) as PowerManager)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "PiCloud:transfer").apply { setReferenceCounted(false); acquire(6 * 60 * 60 * 1000L) }
        if (wifi == null) wifi = (applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager)
            .createWifiLock(if (Build.VERSION.SDK_INT >= 29) WifiManager.WIFI_MODE_FULL_LOW_LATENCY else WifiManager.WIFI_MODE_FULL_HIGH_PERF, "PiCloud:transfer")
            .apply { setReferenceCounted(false); acquire() }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        try { wake?.release() } catch (_: Exception) {}
        try { wifi?.release() } catch (_: Exception) {}
        wake = null; wifi = null
        super.onDestroy()
    }
}
