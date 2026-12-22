package dev.polyglot.polyglot_mobile

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.AccessibilityServiceInfo
import android.accessibilityservice.GestureDescription
import android.app.KeyguardManager
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.Rect
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import android.util.DisplayMetrics
import android.util.TypedValue
import android.view.Display
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import android.view.inputmethod.EditorInfo
import android.widget.LinearLayout
import android.widget.TextView
import java.lang.ref.WeakReference
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * Tier-1 rootless Android Phone Use backend (ADR 0011 Stage 2).
 *
 * Exposes Accessibility UI tree inspection, Android 11+ zero-popup screenshots,
 * gesture dispatch, Unicode-safe text input, global navigation actions, and a
 * zero-extra-permission `TYPE_ACCESSIBILITY_OVERLAY` floating Kill-Switch pill.
 *
 * Security & resource hygiene:
 * - Never logs user screen contents or text inputs.
 * - Closes `HardwareBuffer` and recycles `Bitmap` / `AccessibilityNodeInfo`
 *   handles deterministically to avoid native dmabuf / binder leaks.
 * - Tapping the floating `STOP` button immediately flips [emergencyStopped]
 *   and notifies Dart so further PU tool calls are hard-blocked until resumed.
 */
class PolyglotPhoneUseService : AccessibilityService() {

    internal data class UiSelector(
        val viewId: String?,
        val text: String?,
        val desc: String?,
        val contains: String?,
        val index: Int = 0,
    ) {
        val hasCriteria: Boolean
            get() = !viewId.isNullOrBlank() ||
                !text.isNullOrBlank() ||
                !desc.isNullOrBlank() ||
                !contains.isNullOrBlank()

        fun describe(): String {
            val parts = ArrayList<String>(4)
            if (!viewId.isNullOrBlank()) parts.add("viewId=$viewId")
            if (!text.isNullOrBlank()) parts.add("text=$text")
            if (!desc.isNullOrBlank()) parts.add("desc=$desc")
            if (!contains.isNullOrBlank()) parts.add("contains=$contains")
            if (index > 0) parts.add("index=$index")
            return parts.joinToString(", ")
        }
    }

    private data class WindowWaiter(
        val targetPackage: String?,
        val waitForChangeFrom: String?,
        val settleMs: Long,
        val completed: AtomicBoolean,
        val timeoutRunnable: Runnable,
        val onComplete: (Map<String, Any?>) -> Unit,
    )

    internal class PendingTreeInspection(
        val completed: AtomicBoolean = AtomicBoolean(false),
        val onComplete: (Map<String, Any?>) -> Unit,
    ) {
        @Volatile
        var retryRunnable: Runnable? = null
    }

    internal val mainHandler = Handler(Looper.getMainLooper())
    internal val puWorker: ExecutorService = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "polyglot-pu-worker").apply {
            isDaemon = true
        }
    }
    internal val elementCache = ConcurrentHashMap<String, PhoneUseCachedElement>()
    private val windowWaiters = CopyOnWriteArrayList<WindowWaiter>()
    internal val pendingTreeInspections = CopyOnWriteArrayList<PendingTreeInspection>()
    internal val lastScreenshotAtMs = AtomicLong(0L)

    internal var overlayView: View? = null
    internal var overlayStatusLabel: TextView? = null
    internal var overlayLayoutParams: WindowManager.LayoutParams? = null
    internal var overlayLastLabel: String = "PU Active"
    internal var overlayLastAutoHideMs: Long = 14_000L
    internal var overlaySavedX: Int? = null
    internal var overlaySavedY: Int? = null
    internal var overlaySuspendedCount: Int = 0
    internal var overlayWasVisibleBeforeSuspend: Boolean = false
    internal val hideOverlayRunnable = Runnable {
        overlayWasVisibleBeforeSuspend = false
        removeOverlayOnMainThread()
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            try {
                val info = serviceInfo
                if (info != null &&
                    (info.flags and AccessibilityServiceInfo.FLAG_INPUT_METHOD_EDITOR) == 0
                ) {
                    info.flags = info.flags or AccessibilityServiceInfo.FLAG_INPUT_METHOD_EDITOR
                    serviceInfo = info
                }
            } catch (_: Exception) {
                // Best-effort runtime flag sync; XML already declares flagInputMethodEditor.
            }
        }
        refreshForegroundFromRoot()
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event == null) return
        if (event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) {
            val pkg = event.packageName?.toString()?.trim().orEmpty()
            val cls = event.className?.toString()?.trim().orEmpty()
            // Ignore transient input methods and our own accessibility overlay.
            if (pkg.isNotEmpty() && !cls.contains("AccessibilityOverlay")) {
                lastForegroundPackage = pkg
                if (cls.isNotEmpty()) {
                    lastForegroundClass = cls
                }
                notifyWindowWaiters(pkg, cls)
            }
        }
    }

    private fun matchesTargetPackage(currentPkg: String, target: String): Boolean {
        if (currentPkg.isEmpty()) return false
        val c = currentPkg.lowercase()
        val t = target.trim().lowercase()
        return c == t || c.contains(t)
    }

    private fun notifyWindowWaiters(pkg: String, cls: String) {
        if (windowWaiters.isEmpty()) return
        for (waiter in windowWaiters) {
            val matched = when {
                !waiter.targetPackage.isNullOrBlank() ->
                    matchesTargetPackage(pkg, waiter.targetPackage)
                !waiter.waitForChangeFrom.isNullOrBlank() ->
                    pkg.isNotEmpty() && !pkg.equals(waiter.waitForChangeFrom, ignoreCase = true)
                else -> true
            }
            if (matched && waiter.completed.compareAndSet(false, true)) {
                windowWaiters.remove(waiter)
                mainHandler.removeCallbacks(waiter.timeoutRunnable)
                val deliver = Runnable {
                    val (finalPkg, finalCls) = refreshForegroundFromRoot()
                    waiter.onComplete(
                        mapOf(
                            "ok" to true,
                            "matched" to true,
                            "timedOut" to false,
                            "foregroundPackage" to finalPkg.ifEmpty { pkg },
                            "foregroundClass" to finalCls.ifEmpty { cls },
                        ),
                    )
                }
                if (waiter.settleMs > 0L) {
                    mainHandler.postDelayed(deliver, waiter.settleMs)
                } else {
                    mainHandler.post(deliver)
                }
            }
        }
    }

    fun waitForWindow(
        targetPackage: String?,
        waitForChangeFrom: String?,
        timeoutMs: Int = 3000,
        settleMs: Int = 250,
        onComplete: (Map<String, Any?>) -> Unit,
    ) {
        val startedAtMs = System.currentTimeMillis()
        val cleanTarget = targetPackage?.trim()?.takeIf { it.isNotEmpty() }
        val cleanFrom = waitForChangeFrom?.trim()?.takeIf { it.isNotEmpty() }
        val boundedTimeout = timeoutMs.coerceIn(100, 5000).toLong()
        val boundedSettle = settleMs.coerceIn(0, 5000).toLong()

        val (curPkg, curCls) = refreshForegroundFromRoot()
        val alreadyMatched = when {
            cleanTarget != null -> matchesTargetPackage(curPkg, cleanTarget)
            cleanFrom != null -> curPkg.isNotEmpty() && !curPkg.equals(cleanFrom, ignoreCase = true)
            else -> true
        }

        if (alreadyMatched) {
            val deliver = Runnable {
                val (finalPkg, finalCls) = refreshForegroundFromRoot()
                onComplete(
                    mapOf(
                        "ok" to true,
                        "matched" to true,
                        "timedOut" to false,
                        "initialPackage" to curPkg,
                        "foregroundPackage" to finalPkg.ifEmpty { curPkg },
                        "foregroundClass" to finalCls.ifEmpty { curCls },
                        "elapsedMs" to (System.currentTimeMillis() - startedAtMs),
                    ),
                )
            }
            if (boundedSettle > 0L) {
                mainHandler.postDelayed(deliver, boundedSettle)
            } else {
                mainHandler.post(deliver)
            }
            return
        }

        val completed = AtomicBoolean(false)
        lateinit var waiter: WindowWaiter
        val timeoutRunnable = Runnable {
            if (completed.compareAndSet(false, true)) {
                windowWaiters.remove(waiter)
                val (finalPkg, finalCls) = refreshForegroundFromRoot()
                val lateMatch = when {
                    cleanTarget != null -> matchesTargetPackage(finalPkg, cleanTarget)
                    cleanFrom != null ->
                        finalPkg.isNotEmpty() && !finalPkg.equals(cleanFrom, ignoreCase = true)
                    else -> true
                }
                onComplete(
                    mapOf(
                        "ok" to true,
                        "matched" to lateMatch,
                        "timedOut" to !lateMatch,
                        "initialPackage" to curPkg,
                        "foregroundPackage" to finalPkg,
                        "foregroundClass" to finalCls,
                        "elapsedMs" to (System.currentTimeMillis() - startedAtMs),
                    ),
                )
            }
        }
        waiter = WindowWaiter(
            targetPackage = cleanTarget,
            waitForChangeFrom = cleanFrom,
            settleMs = boundedSettle,
            completed = completed,
            timeoutRunnable = timeoutRunnable,
            onComplete = { raw ->
                val enriched = LinkedHashMap<String, Any?>(raw)
                enriched.putIfAbsent("initialPackage", curPkg)
                enriched.putIfAbsent("elapsedMs", System.currentTimeMillis() - startedAtMs)
                onComplete(enriched)
            },
        )
        windowWaiters.add(waiter)
        mainHandler.postDelayed(timeoutRunnable, boundedTimeout)
    }

    private fun failPendingWindowWaiters() {
        for (waiter in windowWaiters) {
            if (waiter.completed.compareAndSet(false, true)) {
                mainHandler.removeCallbacks(waiter.timeoutRunnable)
                waiter.onComplete(
                    mapOf(
                        "ok" to false,
                        "error" to "AccessibilityService disconnected while waiting for window",
                    ),
                )
            }
        }
        windowWaiters.clear()
    }

    private fun failPendingTreeInspections() {
        for (pending in pendingTreeInspections) {
            pending.retryRunnable?.let { mainHandler.removeCallbacks(it) }
            if (pending.completed.compareAndSet(false, true)) {
                pending.onComplete(
                    mapOf(
                        "ok" to false,
                        "error" to "AccessibilityService disconnected while inspecting UI tree",
                    ),
                )
            }
        }
        pendingTreeInspections.clear()
    }

    override fun onInterrupt() {
        // Required override; no-op.
    }

    override fun onUnbind(intent: Intent?): Boolean {
        failPendingWindowWaiters()
        failPendingTreeInspections()
        overlaySuspendedCount = 0
        overlayWasVisibleBeforeSuspend = false
        removeOverlayOnMainThread()
        elementCache.clear()
        if (instance === this) {
            instance = null
        }
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        failPendingWindowWaiters()
        failPendingTreeInspections()
        mainHandler.removeCallbacksAndMessages(null)
        puWorker.shutdownNow()
        overlaySuspendedCount = 0
        overlayWasVisibleBeforeSuspend = false
        removeOverlayOnMainThread()
        elementCache.clear()
        if (instance === this) {
            instance = null
        }
        super.onDestroy()
    }

    internal fun refreshForegroundFromRoot(): Pair<String, String> {
        val root = try {
            rootInActiveWindow
        } catch (_: Exception) {
            null
        }
        if (root != null) {
            try {
                val pkg = root.packageName?.toString()?.trim().orEmpty()
                val cls = root.className?.toString()?.trim().orEmpty()
                if (pkg.isNotEmpty()) {
                    lastForegroundPackage = pkg
                }
                if (cls.isNotEmpty() && lastForegroundClass.isEmpty()) {
                    lastForegroundClass = cls
                }
            } finally {
                @Suppress("DEPRECATION")
                try {
                    root.recycle()
                } catch (_: Exception) {
                }
            }
        }
        return Pair(lastForegroundPackage, lastForegroundClass)
    }

    // -------------------------------------------------------------------------
    // Floating Kill-Switch Pill (TYPE_ACCESSIBILITY_OVERLAY — no SYSTEM_ALERT_WINDOW)
    // -------------------------------------------------------------------------

    // -------------------------------------------------------------------------
    // Public Overlay & Action Entrypoints (delegated to same-package helpers)
    // -------------------------------------------------------------------------

    fun showActiveOverlay(statusText: String = "PU Active", autoHideMs: Long = 14_000L) =
        showActiveOverlayImpl(statusText, autoHideMs)

    fun hideOverlay() = hideOverlayImpl()

    fun performClick(
        elementId: String?,
        viewId: String? = null,
        text: String? = null,
        desc: String? = null,
        contains: String? = null,
        index: Int = 0,
        x: Int?,
        y: Int?,
        normX: Double? = null,
        normY: Double? = null,
        longPress: Boolean,
        onComplete: (Map<String, Any?>) -> Unit,
    ) = performClickImpl(
        elementId = elementId,
        viewId = viewId,
        text = text,
        desc = desc,
        contains = contains,
        index = index,
        x = x,
        y = y,
        normX = normX,
        normY = normY,
        longPress = longPress,
        onComplete = onComplete,
    )

    fun performSwipe(
        fromX: Int?,
        fromY: Int?,
        toX: Int?,
        toY: Int?,
        direction: String?,
        durationMs: Int = 320,
        onComplete: (Map<String, Any?>) -> Unit,
    ) = performSwipeImpl(
        fromX = fromX,
        fromY = fromY,
        toX = toX,
        toY = toY,
        direction = direction,
        durationMs = durationMs,
        onComplete = onComplete,
    )

    fun performTypeText(
        text: String,
        elementId: String?,
        viewId: String? = null,
        targetText: String? = null,
        desc: String? = null,
        contains: String? = null,
        index: Int = 0,
        clearFirst: Boolean,
        submit: Boolean = false,
    ): Map<String, Any?> = performTypeTextImpl(
        text = text,
        elementId = elementId,
        viewId = viewId,
        targetText = targetText,
        desc = desc,
        contains = contains,
        index = index,
        clearFirst = clearFirst,
        submit = submit,
    )

    fun performGlobalKey(action: String): Map<String, Any?> =
        performGlobalKeyImpl(action)

    /**
     * Off-main-thread UI tree inspection with bounded non-blocking sparse-tree
     * retry (`nodeCount <= 1`, up to [SPARSE_TREE_MAX_ATTEMPTS] attempts spaced
     * [SPARSE_TREE_RETRY_DELAY_MS] apart via [mainHandler.postDelayed]).
     */
    fun inspectUiTreeAsync(
        maxNodes: Int = 160,
        maxDepth: Int = 18,
        retryOnSparse: Boolean = true,
        onComplete: (Map<String, Any?>) -> Unit,
    ) {
        val startedAtMs = System.currentTimeMillis()
        val boundedMaxNodes = maxNodes.coerceIn(10, 400)
        val boundedMaxDepth = maxDepth.coerceIn(2, 32)
        val pending = PendingTreeInspection(onComplete = onComplete)
        pendingTreeInspections.add(pending)

        fun finish(payload: Map<String, Any?>) {
            pendingTreeInspections.remove(pending)
            if (pending.completed.compareAndSet(false, true)) {
                onComplete(payload)
            }
        }

        fun runAttempt(attempt: Int, bestSoFar: PhoneUseSerializedTree?) {
            if (pending.completed.get()) return
            try {
                puWorker.execute {
                    if (pending.completed.get()) return@execute
                    val serialized = try {
                        captureAndSerializeUiTree(
                            boundedMaxNodes = boundedMaxNodes,
                            boundedMaxDepth = boundedMaxDepth,
                            startedAtMs = startedAtMs,
                        )
                    } catch (err: Exception) {
                        finish(
                            mapOf(
                                "ok" to false,
                                "error" to (err.message ?: "UI tree inspection failed"),
                                "elapsedMs" to (System.currentTimeMillis() - startedAtMs),
                            ),
                        )
                        return@execute
                    }

                    val chosen = when {
                        bestSoFar == null -> serialized
                        serialized.nodeCount > bestSoFar.nodeCount -> serialized
                        bestSoFar.payload["ok"] != true && serialized.payload["ok"] == true -> serialized
                        else -> bestSoFar
                    }

                    if (retryOnSparse &&
                        chosen.nodeCount <= 1 &&
                        attempt < SPARSE_TREE_MAX_ATTEMPTS &&
                        !puWorker.isShutdown &&
                        !pending.completed.get()
                    ) {
                        val nextRunnable = Runnable {
                            runAttempt(attempt + 1, chosen)
                        }
                        pending.retryRunnable = nextRunnable
                        mainHandler.postDelayed(nextRunnable, SPARSE_TREE_RETRY_DELAY_MS)
                        return@execute
                    }

                    if (chosen.foregroundPackage.isNotEmpty()) {
                        lastForegroundPackage = chosen.foregroundPackage
                    }
                    if (chosen.foregroundClass.isNotEmpty()) {
                        lastForegroundClass = chosen.foregroundClass
                    }
                    elementCache.clear()
                    elementCache.putAll(chosen.cache)

                    chosen.payload["elapsedMs"] = System.currentTimeMillis() - startedAtMs
                    if (attempt > 1) {
                        chosen.payload["sparseRetryAttempts"] = attempt
                    }
                    finish(chosen.payload)
                }
            } catch (_: RejectedExecutionException) {
                finish(
                    mapOf(
                        "ok" to false,
                        "error" to "Phone Use worker executor is shut down",
                        "elapsedMs" to (System.currentTimeMillis() - startedAtMs),
                    ),
                )
            }
        }

        runAttempt(attempt = 1, bestSoFar = null)
    }

    // -------------------------------------------------------------------------
    // Android 11+ Zero-Popup Screenshot (AccessibilityService.takeScreenshot)
    // -------------------------------------------------------------------------

    fun captureScreenshot(
        maxWidth: Int = 720,
        quality: Int = 75,
        onComplete: (Map<String, Any?>) -> Unit,
    ) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            onComplete(
                mapOf(
                    "ok" to false,
                    "error" to "AccessibilityService screenshot requires Android 11 (API 30)+; device is API ${Build.VERSION.SDK_INT}",
                ),
            )
            return
        }

        val startedAtMs = System.currentTimeMillis()
        val now = System.currentTimeMillis()
        val elapsed = now - lastScreenshotAtMs.get()
        val delayMs = if (elapsed in 0..1050) (1080L - elapsed) else 0L

        mainHandler.postDelayed({
            if (puWorker.isShutdown) {
                onComplete(
                    mapOf(
                        "ok" to false,
                        "error" to "Phone Use worker executor is shut down",
                    ),
                )
                return@postDelayed
            }
            lastScreenshotAtMs.set(System.currentTimeMillis())
            val (fgPkg, fgCls) = refreshForegroundFromRoot()
            suspendOverlayForTransientAction {
                try {
                    takeScreenshot(
                        Display.DEFAULT_DISPLAY,
                        puWorker,
                        object : TakeScreenshotCallback {
                            override fun onSuccess(screenshot: ScreenshotResult) {
                                resumeOverlayAfterTransientAction()
                                val payload = PhoneUseScreenshotEncoder.encode(
                                    screenshot = screenshot,
                                    maxWidth = maxWidth,
                                    quality = quality,
                                    fgPkg = fgPkg,
                                    fgCls = fgCls,
                                    startedAtMs = startedAtMs,
                                    rateLimitDelayMs = delayMs,
                                )
                                onComplete(payload)
                            }

                            override fun onFailure(errorCode: Int) {
                                resumeOverlayAfterTransientAction()
                                val reason = when (errorCode) {
                                    ERROR_TAKE_SCREENSHOT_INTERNAL_ERROR -> "internal_error"
                                    ERROR_TAKE_SCREENSHOT_NO_ACCESSIBILITY_ACCESS -> "no_accessibility_access"
                                    ERROR_TAKE_SCREENSHOT_INTERVAL_TIME_SHORT -> "rate_limited_try_again_in_1s"
                                    ERROR_TAKE_SCREENSHOT_INVALID_DISPLAY -> "invalid_display"
                                    else -> "error_code_$errorCode"
                                }
                                onComplete(
                                    mapOf(
                                        "ok" to false,
                                        "error" to "takeScreenshot failed ($reason)",
                                        "errorCode" to errorCode,
                                        "elapsedMs" to (System.currentTimeMillis() - startedAtMs),
                                    ),
                                )
                            }
                        },
                    )
                } catch (err: Exception) {
                    resumeOverlayAfterTransientAction()
                    onComplete(
                        mapOf(
                            "ok" to false,
                            "error" to (err.message ?: "takeScreenshot invocation failed"),
                        ),
                    )
                }
            }
        }, delayMs)
    }

    // -------------------------------------------------------------------------
    // Interactive Actions: Click, Swipe, Type, Global Keys
    // -------------------------------------------------------------------------

    internal fun getDisplaySize(): Pair<Int, Int> {
        val wm = getSystemService(Context.WINDOW_SERVICE) as? WindowManager
        if (wm != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val bounds = wm.currentWindowMetrics.bounds
            return Pair(bounds.width(), bounds.height())
        }
        val dm: DisplayMetrics = resources.displayMetrics
        return Pair(dm.widthPixels, dm.heightPixels)
    }

    // -------------------------------------------------------------------------
    // Companion Static Bridge for MainActivity MethodChannel
    // -------------------------------------------------------------------------

    companion object {
        const val SPARSE_TREE_MAX_ATTEMPTS = 3
        const val SPARSE_TREE_RETRY_DELAY_MS = 120L

        private data class EmergencyStopRegistration(
            val token: Any,
            val ref: WeakReference<(String) -> Unit>,
        )

        @Volatile
        var instance: PolyglotPhoneUseService? = null
            private set

        @Volatile
        var emergencyStopped: Boolean = false
            private set

        @Volatile
        var emergencyStopReason: String? = null
            private set

        @Volatile
        var lastForegroundPackage: String = ""
            internal set

        @Volatile
        var lastForegroundClass: String = ""
            internal set

        private val emergencyStopListenerRef =
            AtomicReference<EmergencyStopRegistration?>(null)

        fun registerEmergencyStopListener(listener: (String) -> Unit): Any {
            val token = Any()
            emergencyStopListenerRef.set(
                EmergencyStopRegistration(token, WeakReference(listener)),
            )
            return token
        }

        fun unregisterEmergencyStopListener(token: Any?) {
            if (token == null) return
            val current = emergencyStopListenerRef.get()
            if (current != null && current.token === token) {
                emergencyStopListenerRef.compareAndSet(current, null)
            }
        }

        fun triggerEmergencyStop(reason: String) {
            emergencyStopped = true
            emergencyStopReason = reason
            instance?.hideOverlay()
            val reg = emergencyStopListenerRef.get() ?: return
            val listener = reg.ref.get()
            if (listener == null) {
                emergencyStopListenerRef.compareAndSet(reg, null)
                return
            }
            try {
                listener.invoke(reason)
            } catch (_: Exception) {
            }
        }

        fun resetEmergencyStop() {
            emergencyStopped = false
            emergencyStopReason = null
        }

        fun isAccessibilitySettingEnabled(context: Context): Boolean {
            val expected = ComponentName(context, PolyglotPhoneUseService::class.java)
            val enabled = Settings.Secure.getString(
                context.contentResolver,
                Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES,
            ) ?: return false
            val flat = expected.flattenToString()
            val shortFlat = expected.flattenToShortString()
            return enabled.split(':').any { item ->
                item.equals(flat, ignoreCase = true) || item.equals(shortFlat, ignoreCase = true)
            }
        }

        fun getStatusMap(context: Context): Map<String, Any?> {
            val svc = instance
            val dm = context.resources.displayMetrics
            val (w, h) = svc?.getDisplaySize() ?: Pair(dm.widthPixels, dm.heightPixels)
            val (fgPkg, fgCls) = svc?.refreshForegroundFromRoot()
                ?: Pair(lastForegroundPackage, lastForegroundClass)
            val powerManager = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
            val keyguardManager =
                context.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
            val screenOn = powerManager?.isInteractive ?: true
            val deviceLocked = keyguardManager?.isKeyguardLocked ?: false
            val windowDiags = svc?.snapshotAllWindows() ?: emptyList()
            val windowsSummary = windowDiags.joinToString("; ") { it.toCompactString() }
            val a11yTool = svc?.isAccessibilityToolActive()
            val svcInfo = try {
                svc?.serviceInfo
            } catch (_: Exception) {
                null
            }
            val (imeAvailable, hasInputConnection) = svc?.inspectImeStatus() ?: Pair(false, false)
            return mapOf(
                "accessibilityEnabled" to isAccessibilitySettingEnabled(context),
                "serviceConnected" to (svc != null),
                "isAccessibilityTool" to a11yTool,
                "imeAvailable" to imeAvailable,
                "hasInputConnection" to hasInputConnection,
                "serviceFlags" to (svcInfo?.flags ?: 0),
                "serviceCapabilities" to (svcInfo?.capabilities ?: 0),
                "windowCount" to windowDiags.size,
                "windowsSummary" to windowsSummary,
                "sdkInt" to Build.VERSION.SDK_INT,
                "supportsScreenshot" to (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R),
                "screenWidthPx" to w,
                "screenHeightPx" to h,
                "density" to dm.density.toDouble(),
                "screenOn" to screenOn,
                "deviceLocked" to deviceLocked,
                "foregroundPackage" to fgPkg,
                "foregroundClass" to fgCls,
                "emergencyStopped" to emergencyStopped,
                "emergencyStopReason" to emergencyStopReason,
            )
        }

        fun listLaunchableApps(
            context: Context,
            query: String?,
            limit: Int = 60,
        ): List<Map<String, Any?>> =
            PhoneUseAppLauncher.listLaunchableApps(context, query, limit)

        fun openApp(
            context: Context,
            packageName: String?,
            appName: String?,
        ): Map<String, Any?> =
            PhoneUseAppLauncher.openApp(context, packageName, appName)

        fun openAccessibilitySettings(context: Context): Boolean =
            PhoneUseAppLauncher.openAccessibilitySettings(context)

        fun openAppDetailsSettings(context: Context): Boolean =
            PhoneUseAppLauncher.openAppDetailsSettings(context)
    }
}
