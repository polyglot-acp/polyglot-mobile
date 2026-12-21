package dev.polyglot.polyglot_mobile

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
 * Tiered foreground keep-alive service for Polyglot PDA (L1/L2/L3).
 *
 * - Elevates process OOM class to `PERCEPTIBLE_APP` (`oom_score_adj = 200`)
 *   so Android's `lmkd` does not reap active on-device ACP/PRoot turns when
 *   switching apps or locking the screen.
 * - Optionally acquires a partial CPU [PowerManager.WakeLock] and
 *   [WifiManager.WifiLock] during active turns (L1/L2) or continuously (L3)
 *   so Doze/BPF background restrictions do not stall streaming inference or
 *   long-running container commands.
 */
class LocalKeepAliveService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            releaseLocks()
            stopForegroundCompat()
            serviceRunning = false
            stopSelf()
            return START_NOT_STICKY
        }

        val reason = intent?.getStringExtra(EXTRA_REASON)?.takeIf { it.isNotBlank() }
            ?: "Keeping local agent active"
        val holdWakeLock = intent?.getBooleanExtra(EXTRA_WAKE_LOCK, false) ?: false
        val holdWifiLock = intent?.getBooleanExtra(EXTRA_WIFI_LOCK, false) ?: false
        val sticky = intent?.getBooleanExtra(EXTRA_STICKY, false) ?: false

        ensureNotificationChannel()
        val notification = buildNotification(reason)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        serviceRunning = true
        updateLocks(holdWakeLock = holdWakeLock, holdWifiLock = holdWifiLock)
        return if (sticky) START_STICKY else START_NOT_STICKY
    }

    override fun onDestroy() {
        releaseLocks()
        stopForegroundCompat()
        serviceRunning = false
        super.onDestroy()
    }

    private fun updateLocks(holdWakeLock: Boolean, holdWifiLock: Boolean) {
        if (holdWakeLock) {
            acquireWakeLock()
        } else {
            releaseWakeLock()
        }
        if (holdWifiLock) {
            acquireWifiLock()
        } else {
            releaseWifiLock()
        }
    }

    private fun acquireWakeLock() {
        try {
            val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return
            val existing = wakeLock
            if (existing == null) {
                val created = pm.newWakeLock(
                    PowerManager.PARTIAL_WAKE_LOCK,
                    "PolyglotPDA::AgentKeepAlive",
                ).apply {
                    setReferenceCounted(false)
                }
                created.acquire(WAKE_LOCK_TIMEOUT_MS)
                wakeLock = created
            } else {
                // Renew safety timeout when state updates cleanly.
                existing.acquire(WAKE_LOCK_TIMEOUT_MS)
            }
            wakeLockHeld = wakeLock?.isHeld == true
        } catch (_: Exception) {
            wakeLockHeld = false
        }
    }

    private fun releaseWakeLock() {
        try {
            wakeLock?.let {
                if (it.isHeld) it.release()
            }
        } catch (_: Exception) {
            // Best-effort release.
        } finally {
            wakeLock = null
            wakeLockHeld = false
        }
    }

    private fun acquireWifiLock() {
        try {
            val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
                ?: return
            val existing = wifiLock
            if (existing == null) {
                val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    WifiManager.WIFI_MODE_FULL_LOW_LATENCY
                } else {
                    @Suppress("DEPRECATION")
                    WifiManager.WIFI_MODE_FULL_HIGH_PERF
                }
                val created = wm.createWifiLock(mode, "PolyglotPDA::AgentWifiLock").apply {
                    setReferenceCounted(false)
                }
                created.acquire()
                wifiLock = created
            } else if (!existing.isHeld) {
                existing.acquire()
            }
            wifiLockHeld = wifiLock?.isHeld == true
        } catch (_: Exception) {
            wifiLockHeld = false
        }
    }

    private fun releaseWifiLock() {
        try {
            wifiLock?.let {
                if (it.isHeld) it.release()
            }
        } catch (_: Exception) {
            // Best-effort release.
        } finally {
            wifiLock = null
            wifiLockHeld = false
        }
    }

    private fun releaseLocks() {
        releaseWakeLock()
        releaseWifiLock()
    }

    private fun stopForegroundCompat() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
    }

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            ?: return
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "Local Agent Keep-Alive",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "Prevents Android from killing active on-device ACP agents and Linux container commands in the background."
            setShowBadge(false)
        }
        manager.createNotificationChannel(channel)
    }

    private fun buildNotification(reason: String): Notification {
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val pendingFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val contentIntent = PendingIntent.getActivity(this, 0, launchIntent, pendingFlags)

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        return builder
            .setContentTitle("Polyglot PDA")
            .setContentText(reason)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(contentIntent)
            .build()
    }

    companion object {
        const val CHANNEL_ID = "polyglot_local_agent"
        const val NOTIFICATION_ID = 41001
        const val ACTION_START = "dev.polyglot.polyglot_mobile.action.START_KEEP_ALIVE"
        const val ACTION_STOP = "dev.polyglot.polyglot_mobile.action.STOP_KEEP_ALIVE"
        const val EXTRA_REASON = "reason"
        const val EXTRA_WAKE_LOCK = "wakeLock"
        const val EXTRA_WIFI_LOCK = "wifiLock"
        const val EXTRA_STICKY = "sticky"
        private const val WAKE_LOCK_TIMEOUT_MS = 4L * 60L * 60L * 1000L // 4h safety cap

        @Volatile
        var serviceRunning: Boolean = false
            private set

        @Volatile
        var wakeLockHeld: Boolean = false
            private set

        @Volatile
        var wifiLockHeld: Boolean = false
            private set

        fun start(
            context: Context,
            reason: String,
            wakeLock: Boolean = false,
            wifiLock: Boolean = false,
            sticky: Boolean = false,
        ) {
            val intent = Intent(context, LocalKeepAliveService::class.java).apply {
                action = ACTION_START
                putExtra(EXTRA_REASON, reason)
                putExtra(EXTRA_WAKE_LOCK, wakeLock)
                putExtra(EXTRA_WIFI_LOCK, wifiLock)
                putExtra(EXTRA_STICKY, sticky)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun stop(context: Context) {
            serviceRunning = false
            wakeLockHeld = false
            wifiLockHeld = false
            val intent = Intent(context, LocalKeepAliveService::class.java).apply {
                action = ACTION_STOP
            }
            try {
                context.stopService(intent)
            } catch (_: Exception) {
                // Ignore if service was not running.
            }
        }
    }
}
