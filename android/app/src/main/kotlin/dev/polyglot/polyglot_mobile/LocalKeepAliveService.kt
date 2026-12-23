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
import android.util.Log
import java.lang.ref.WeakReference
import java.util.concurrent.atomic.AtomicReference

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
 * - Implements Android 14/15+ [onTimeout] compliance to release locks and stop
 *   cleanly before Android raises `RemoteServiceException`.
 * - Persists active sticky tier metadata in `SharedPreferences` so `START_STICKY`
 *   null-intent restarts after process death restore the exact notification & locks
 *   or stop cleanly when no sticky tier is active.
 */
class LocalKeepAliveService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            clearPersistedState(this)
            releaseLocks()
            stopForegroundCompat()
            serviceRunning = false
            activeFgsType = ""
            timedOut = false
            stopSelf(startId)
            return START_NOT_STICKY
        }

        val reason: String
        val holdWakeLock: Boolean
        val holdWifiLock: Boolean
        val sticky: Boolean

        if (intent == null) {
            // START_STICKY process-death restart recovery: restore persisted active
            // sticky keep-alive configuration, or stop cleanly if none was persisted.
            val persisted = readPersistedState(this)
            if (persisted == null || !persisted.active || !persisted.sticky) {
                Log.i(TAG, "Null-intent restart with no active sticky keep-alive; stopping cleanly.")
                releaseLocks()
                stopForegroundCompat()
                serviceRunning = false
                activeFgsType = ""
                stopSelf(startId)
                return START_NOT_STICKY
            }
            reason = persisted.reason
            holdWakeLock = persisted.wakeLock
            holdWifiLock = persisted.wifiLock
            sticky = true
            Log.i(
                TAG,
                "Restoring sticky keep-alive after process restart (wake=$holdWakeLock, wifi=$holdWifiLock).",
            )
        } else {
            reason = intent.getStringExtra(EXTRA_REASON)?.takeIf { it.isNotBlank() }
                ?: DEFAULT_REASON
            holdWakeLock = intent.getBooleanExtra(EXTRA_WAKE_LOCK, false)
            holdWifiLock = intent.getBooleanExtra(EXTRA_WIFI_LOCK, false)
            sticky = intent.getBooleanExtra(EXTRA_STICKY, false)
            timedOut = false
            if (sticky) {
                persistActiveState(
                    context = this,
                    reason = reason,
                    wakeLock = holdWakeLock,
                    wifiLock = holdWifiLock,
                    sticky = true,
                )
            } else {
                clearPersistedState(this)
            }
        }

        ensureNotificationChannel()
        val notification = buildNotification(reason)
        if (!startForegroundCompat(notification)) {
            clearPersistedState(this)
            releaseLocks()
            serviceRunning = false
            activeFgsType = ""
            notifyFgsTypeListener("")
            stopSelf(startId)
            return START_NOT_STICKY
        }
        serviceRunning = true
        notifyFgsTypeListener(activeFgsType)
        updateLocks(holdWakeLock = holdWakeLock, holdWifiLock = holdWifiLock)
        return if (sticky) START_STICKY else START_NOT_STICKY
    }

    private fun startForegroundCompat(notification: Notification): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            try {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE,
                )
                activeFgsType = "specialUse"
                return true
            } catch (err: Exception) {
                Log.w(
                    TAG,
                    "specialUse FGS start failed (${err.javaClass.simpleName}: ${err.message}); falling back to dataSync.",
                )
            }
            return try {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
                )
                activeFgsType = "dataSync"
                true
            } catch (err: Exception) {
                Log.e(
                    TAG,
                    "Fallback dataSync FGS start failed (${err.javaClass.simpleName}: ${err.message}); stopping cleanly.",
                )
                false
            }
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            return try {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
                )
                activeFgsType = "dataSync"
                true
            } catch (err: Exception) {
                Log.e(
                    TAG,
                    "dataSync FGS start failed (${err.javaClass.simpleName}: ${err.message}); stopping cleanly.",
                )
                false
            }
        } else {
            return try {
                startForeground(NOTIFICATION_ID, notification)
                activeFgsType = "legacy"
                true
            } catch (err: Exception) {
                Log.e(
                    TAG,
                    "Legacy FGS start failed (${err.javaClass.simpleName}: ${err.message}); stopping cleanly.",
                )
                false
            }
        }
    }

    /**
     * Android 14 (API 34+) short-service timeout callback.
     */
    override fun onTimeout(startId: Int) {
        handleForegroundTimeout(startId = startId, fgsType = null)
    }

    /**
     * Android 15 (API 35+) typed foreground service timeout callback (e.g. dataSync
     * 6-hour rolling quota). Must stop cleanly before the system throws
     * `RemoteServiceException`.
     */
    override fun onTimeout(startId: Int, fgsType: Int) {
        handleForegroundTimeout(startId = startId, fgsType = fgsType)
    }

    private fun handleForegroundTimeout(startId: Int, fgsType: Int?) {
        Log.w(
            TAG,
            "Foreground service timeout received (startId=$startId, fgsType=$fgsType); releasing locks and stopping cleanly.",
        )
        clearPersistedState(this)
        releaseLocks()
        stopForegroundCompat()
        serviceRunning = false
        activeFgsType = ""
        timedOut = true
        lastTimeoutAtMs = System.currentTimeMillis()
        lastTimeoutFgsType = fgsType
        notifyTimeoutListener(fgsType)
        stopSelf(startId)
    }

    override fun onDestroy() {
        releaseLocks()
        stopForegroundCompat()
        serviceRunning = false
        activeFgsType = ""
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

    private data class PersistedKeepAliveState(
        val active: Boolean,
        val reason: String,
        val wakeLock: Boolean,
        val wifiLock: Boolean,
        val sticky: Boolean,
    )

    private data class TimeoutListenerRegistration(
        val token: Any,
        val ref: WeakReference<(Int?) -> Unit>,
    )

    private data class FgsTypeListenerRegistration(
        val token: Any,
        val ref: WeakReference<(String) -> Unit>,
    )

    companion object {
        private const val TAG = "LocalKeepAliveService"
        private const val PREFS_NAME = "polyglot_keep_alive_state"
        private const val KEY_ACTIVE = "active"
        private const val KEY_REASON = "reason"
        private const val KEY_WAKE_LOCK = "wakeLock"
        private const val KEY_WIFI_LOCK = "wifiLock"
        private const val KEY_STICKY = "sticky"
        private const val DEFAULT_REASON = "Keeping local agent active"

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
        var activeFgsType: String = ""
            private set

        @Volatile
        var wakeLockHeld: Boolean = false
            private set

        @Volatile
        var wifiLockHeld: Boolean = false
            private set

        @Volatile
        var timedOut: Boolean = false
            private set

        @Volatile
        var lastTimeoutAtMs: Long = 0L
            private set

        @Volatile
        var lastTimeoutFgsType: Int? = null
            private set

        private val timeoutListenerRef = AtomicReference<TimeoutListenerRegistration?>(null)
        private val fgsTypeListenerRef = AtomicReference<FgsTypeListenerRegistration?>(null)

        fun registerTimeoutListener(listener: (Int?) -> Unit): Any {
            val token = Any()
            timeoutListenerRef.set(TimeoutListenerRegistration(token, WeakReference(listener)))
            return token
        }

        fun unregisterTimeoutListener(token: Any?) {
            if (token == null) return
            val current = timeoutListenerRef.get()
            if (current != null && current.token === token) {
                timeoutListenerRef.compareAndSet(current, null)
            }
        }

        fun registerFgsTypeListener(listener: (String) -> Unit): Any {
            val token = Any()
            fgsTypeListenerRef.set(FgsTypeListenerRegistration(token, WeakReference(listener)))
            return token
        }

        fun unregisterFgsTypeListener(token: Any?) {
            if (token == null) return
            val current = fgsTypeListenerRef.get()
            if (current != null && current.token === token) {
                fgsTypeListenerRef.compareAndSet(current, null)
            }
        }

        private fun notifyFgsTypeListener(fgsType: String) {
            val reg = fgsTypeListenerRef.get() ?: return
            val listener = reg.ref.get()
            if (listener == null) {
                fgsTypeListenerRef.compareAndSet(reg, null)
                return
            }
            try {
                listener.invoke(fgsType)
            } catch (_: Exception) {
                // Best-effort notification.
            }
        }

        private fun notifyTimeoutListener(fgsType: Int?) {
            val reg = timeoutListenerRef.get() ?: return
            val listener = reg.ref.get()
            if (listener == null) {
                timeoutListenerRef.compareAndSet(reg, null)
                return
            }
            try {
                listener.invoke(fgsType)
            } catch (_: Exception) {
                // Best-effort notification.
            }
        }

        private fun persistActiveState(
            context: Context,
            reason: String,
            wakeLock: Boolean,
            wifiLock: Boolean,
            sticky: Boolean,
        ) {
            try {
                context.applicationContext
                    .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    .edit()
                    .putBoolean(KEY_ACTIVE, true)
                    .putString(KEY_REASON, reason)
                    .putBoolean(KEY_WAKE_LOCK, wakeLock)
                    .putBoolean(KEY_WIFI_LOCK, wifiLock)
                    .putBoolean(KEY_STICKY, sticky)
                    .apply()
            } catch (_: Exception) {
                // Best-effort persistence.
            }
        }

        private fun clearPersistedState(context: Context) {
            try {
                context.applicationContext
                    .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    .edit()
                    .putBoolean(KEY_ACTIVE, false)
                    .remove(KEY_REASON)
                    .remove(KEY_WAKE_LOCK)
                    .remove(KEY_WIFI_LOCK)
                    .remove(KEY_STICKY)
                    .apply()
            } catch (_: Exception) {
                // Best-effort clear.
            }
        }

        private fun readPersistedState(context: Context): PersistedKeepAliveState? {
            return try {
                val prefs = context.applicationContext
                    .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                val active = prefs.getBoolean(KEY_ACTIVE, false)
                if (!active) return null
                PersistedKeepAliveState(
                    active = true,
                    reason = prefs.getString(KEY_REASON, DEFAULT_REASON)
                        ?.takeIf { it.isNotBlank() }
                        ?: DEFAULT_REASON,
                    wakeLock = prefs.getBoolean(KEY_WAKE_LOCK, false),
                    wifiLock = prefs.getBoolean(KEY_WIFI_LOCK, false),
                    sticky = prefs.getBoolean(KEY_STICKY, false),
                )
            } catch (_: Exception) {
                null
            }
        }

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
            clearPersistedState(context)
            serviceRunning = false
            activeFgsType = ""
            wakeLockHeld = false
            wifiLockHeld = false
            timedOut = false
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
