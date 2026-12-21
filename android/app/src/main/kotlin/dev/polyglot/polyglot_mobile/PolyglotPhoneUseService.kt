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
import android.graphics.Bitmap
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
import android.util.Base64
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
import java.io.ByteArrayOutputStream
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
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

    private data class CachedElement(
        val id: String,
        val viewId: String,
        val className: String,
        val text: String,
        val contentDesc: String,
        val bounds: Rect,
        val indexPath: IntArray,
        val clickable: Boolean,
        val editable: Boolean,
        val scrollable: Boolean,
    )

    private data class UiSelector(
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

    private val mainHandler = Handler(Looper.getMainLooper())
    private val elementCache = ConcurrentHashMap<String, CachedElement>()
    private val windowWaiters = CopyOnWriteArrayList<WindowWaiter>()
    private val lastScreenshotAtMs = AtomicLong(0L)

    private var overlayView: View? = null
    private var overlayStatusLabel: TextView? = null
    private var overlayLayoutParams: WindowManager.LayoutParams? = null
    private var overlayLastLabel: String = "PU Active"
    private var overlayLastAutoHideMs: Long = 14_000L
    private var overlaySavedX: Int? = null
    private var overlaySavedY: Int? = null
    private var overlaySuspendedCount: Int = 0
    private var overlayWasVisibleBeforeSuspend: Boolean = false
    private val hideOverlayRunnable = Runnable {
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

    override fun onInterrupt() {
        // Required override; no-op.
    }

    override fun onUnbind(intent: Intent?): Boolean {
        failPendingWindowWaiters()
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
        mainHandler.removeCallbacksAndMessages(null)
        overlaySuspendedCount = 0
        overlayWasVisibleBeforeSuspend = false
        removeOverlayOnMainThread()
        elementCache.clear()
        if (instance === this) {
            instance = null
        }
        super.onDestroy()
    }

    private fun refreshForegroundFromRoot(): Pair<String, String> {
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

    fun showActiveOverlay(statusText: String = "PU Active", autoHideMs: Long = 14_000L) {
        mainHandler.post {
            mainHandler.removeCallbacks(hideOverlayRunnable)
            overlayLastLabel = statusText
            overlayLastAutoHideMs = autoHideMs
            if (overlaySuspendedCount > 0) {
                overlayWasVisibleBeforeSuspend = true
                return@post
            }
            if (overlayView != null) {
                overlayStatusLabel?.text = statusText
                if (autoHideMs > 0) {
                    mainHandler.postDelayed(hideOverlayRunnable, autoHideMs)
                }
                return@post
            }
            try {
                val wm = getSystemService(Context.WINDOW_SERVICE) as? WindowManager ?: return@post
                val density = resources.displayMetrics.density
                fun dp(v: Int): Int = (v * density).roundToInt()
                val (screenW, screenH) = getDisplaySize()
                val touchSlop = ViewConfiguration.get(this).scaledTouchSlop

                val container = LinearLayout(this).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                    setPadding(dp(8), dp(5), dp(7), dp(5))
                    background = GradientDrawable().apply {
                        setColor(Color.argb(232, 22, 24, 30))
                        cornerRadius = dp(18).toFloat()
                        setStroke(dp(1), Color.argb(220, 232, 93, 4))
                    }
                    elevation = dp(6).toFloat()
                }

                val dot = View(this).apply {
                    background = GradientDrawable().apply {
                        shape = GradientDrawable.OVAL
                        setColor(Color.rgb(245, 158, 11))
                    }
                    layoutParams = LinearLayout.LayoutParams(dp(7), dp(7)).apply {
                        marginEnd = dp(5)
                    }
                }

                val label = TextView(this).apply {
                    text = statusText
                    setTextColor(Color.rgb(245, 245, 247))
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 10.5f)
                    layoutParams = LinearLayout.LayoutParams(
                        LinearLayout.LayoutParams.WRAP_CONTENT,
                        LinearLayout.LayoutParams.WRAP_CONTENT,
                    ).apply {
                        marginEnd = dp(6)
                    }
                }
                overlayStatusLabel = label

                val stopBtn = TextView(this).apply {
                    text = "STOP"
                    setTextColor(Color.WHITE)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 10.5f)
                    setPadding(dp(8), dp(3), dp(8), dp(3))
                    background = GradientDrawable().apply {
                        setColor(Color.rgb(220, 38, 38))
                        cornerRadius = dp(11).toFloat()
                    }
                    setOnClickListener {
                        triggerEmergencyStop("Emergency STOP tapped on floating overlay")
                    }
                }

                container.addView(dot)
                container.addView(label)
                container.addView(stopBtn)

                // Dock on right edge at ~62% height (clears top app toolbars & bottom
                // navigation/input bars while remaining easily thumb-reachable).
                val defaultY = (screenH * 0.62f).roundToInt()
                    .coerceIn(dp(120), (screenH - dp(160)).coerceAtLeast(dp(120)))
                val params = WindowManager.LayoutParams(
                    WindowManager.LayoutParams.WRAP_CONTENT,
                    WindowManager.LayoutParams.WRAP_CONTENT,
                    WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
                    WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                        WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                        WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
                    PixelFormat.TRANSLUCENT,
                ).apply {
                    gravity = Gravity.TOP or Gravity.END
                    x = overlaySavedX ?: dp(4)
                    y = overlaySavedY ?: defaultY
                }

                // Allow user to drag the pill anywhere along the screen; STOP stays clickable.
                var dragStartX = 0
                var dragStartY = 0
                var touchStartX = 0f
                var touchStartY = 0f
                var isDragging = false
                container.setOnTouchListener { _, event ->
                    when (event.actionMasked) {
                        MotionEvent.ACTION_DOWN -> {
                            dragStartX = params.x
                            dragStartY = params.y
                            touchStartX = event.rawX
                            touchStartY = event.rawY
                            isDragging = false
                            true
                        }
                        MotionEvent.ACTION_MOVE -> {
                            val dx = touchStartX - event.rawX // Gravity.END grows leftward
                            val dy = event.rawY - touchStartY
                            if (!isDragging && (abs(dx) > touchSlop || abs(dy) > touchSlop)) {
                                isDragging = true
                            }
                            if (isDragging) {
                                params.x = (dragStartX + dx).roundToInt()
                                    .coerceIn(0, (screenW - dp(80)).coerceAtLeast(0))
                                params.y = (dragStartY + dy).roundToInt()
                                    .coerceIn(dp(24), (screenH - dp(72)).coerceAtLeast(dp(24)))
                                overlaySavedX = params.x
                                overlaySavedY = params.y
                                try {
                                    wm.updateViewLayout(container, params)
                                } catch (_: Exception) {
                                }
                            }
                            true
                        }
                        else -> isDragging
                    }
                }

                wm.addView(container, params)
                overlayView = container
                overlayLayoutParams = params
                if (autoHideMs > 0) {
                    mainHandler.postDelayed(hideOverlayRunnable, autoHideMs)
                }
            } catch (_: Exception) {
                // Best-effort overlay; never crash AccessibilityService.
            }
        }
    }

    fun hideOverlay() {
        mainHandler.post {
            mainHandler.removeCallbacks(hideOverlayRunnable)
            overlayWasVisibleBeforeSuspend = false
            removeOverlayOnMainThread()
        }
    }

    /**
     * Temporarily detaches the floating overlay during a synthetic gesture or
     * screenshot capture so agent actions are 100% click-through, screenshots
     * stay unobstructed, and target apps with `filterTouchesWhenObscured` never
     * receive `FLAG_WINDOW_IS_PARTIALLY_OBSCURED`.
     */
    private fun suspendOverlayForTransientAction(afterDetached: () -> Unit) {
        mainHandler.post {
            var detachedNow = false
            if (overlaySuspendedCount == 0) {
                overlayWasVisibleBeforeSuspend = (overlayView != null)
                if (overlayWasVisibleBeforeSuspend) {
                    mainHandler.removeCallbacks(hideOverlayRunnable)
                    removeOverlayOnMainThread()
                    detachedNow = true
                }
            }
            overlaySuspendedCount += 1
            if (detachedNow) {
                // Give SurfaceFlinger ~1 frame to commit the overlay-free layer stack.
                mainHandler.postDelayed(afterDetached, 24L)
            } else {
                afterDetached()
            }
        }
    }

    private fun resumeOverlayAfterTransientAction() {
        mainHandler.post {
            overlaySuspendedCount = (overlaySuspendedCount - 1).coerceAtLeast(0)
            if (overlaySuspendedCount == 0 && overlayWasVisibleBeforeSuspend) {
                overlayWasVisibleBeforeSuspend = false
                if (!emergencyStopped) {
                    showActiveOverlay(overlayLastLabel, overlayLastAutoHideMs)
                }
            }
        }
    }

    private fun removeOverlayOnMainThread() {
        val view = overlayView ?: return
        overlayView = null
        overlayStatusLabel = null
        overlayLayoutParams = null
        try {
            val wm = getSystemService(Context.WINDOW_SERVICE) as? WindowManager
            wm?.removeView(view)
        } catch (_: Exception) {
        }
    }

    // -------------------------------------------------------------------------
    // UI Tree Inspection & Window Diagnostics
    // -------------------------------------------------------------------------

    private data class WindowDiag(
        val id: Int,
        val type: Int,
        val typeName: String,
        val packageName: String,
        val rootClass: String,
        val childCount: Int,
        val active: Boolean,
        val focused: Boolean,
        val layer: Int,
        val bounds: List<Int>,
        val isActiveRoot: Boolean,
    ) {
        fun toMap(): Map<String, Any?> = linkedMapOf(
            "id" to id,
            "type" to typeName,
            "packageName" to packageName,
            "rootClass" to rootClass,
            "childCount" to childCount,
            "active" to active,
            "focused" to focused,
            "layer" to layer,
            "bounds" to bounds,
            "isActiveRoot" to isActiveRoot,
        )

        fun toCompactString(): String {
            val flags = ArrayList<String>(3)
            if (active) flags.add("active")
            if (focused) flags.add("focused")
            if (isActiveRoot) flags.add("activeRoot")
            val flagPart = if (flags.isNotEmpty()) ", ${flags.joinToString("/")}" else ""
            val pkgPart = packageName.ifEmpty { "?" }
            val clsPart = rootClass.ifEmpty { "null" }
            return "w#$id($typeName, pkg=$pkgPart, root=$clsPart, childCount=$childCount$flagPart)"
        }
    }

    private data class CandidateRoot(
        val node: AccessibilityNodeInfo,
        val windowId: Int,
        val source: String,
        val childCount: Int,
        val packageName: String,
    )

    private fun windowTypeName(type: Int): String = when (type) {
        AccessibilityWindowInfo.TYPE_APPLICATION -> "TYPE_APPLICATION"
        AccessibilityWindowInfo.TYPE_INPUT_METHOD -> "TYPE_INPUT_METHOD"
        AccessibilityWindowInfo.TYPE_SYSTEM -> "TYPE_SYSTEM"
        AccessibilityWindowInfo.TYPE_ACCESSIBILITY_OVERLAY -> "TYPE_ACCESSIBILITY_OVERLAY"
        AccessibilityWindowInfo.TYPE_SPLIT_SCREEN_DIVIDER -> "TYPE_SPLIT_SCREEN_DIVIDER"
        else -> "TYPE_$type"
    }

    private fun isAccessibilityToolActive(): Boolean? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return null
        return try {
            serviceInfo?.isAccessibilityTool
        } catch (_: Exception) {
            null
        }
    }

    private fun snapshotAllWindows(): List<WindowDiag> {
        val activeRoot = try {
            rootInActiveWindow
        } catch (_: Exception) {
            null
        }
        val activeWinId = activeRoot?.windowId ?: -1
        val out = ArrayList<WindowDiag>()
        val seenIds = HashSet<Int>()

        val allWindows = try {
            windows
        } catch (_: Exception) {
            emptyList()
        }
        for (win in allWindows) {
            seenIds.add(win.id)
            val rect = Rect()
            try {
                win.getBoundsInScreen(rect)
            } catch (_: Exception) {
            }
            val wRoot = try {
                win.root
            } catch (_: Exception) {
                null
            }
            val pkg: String
            val cls: String
            val children: Int
            if (wRoot != null) {
                try {
                    pkg = wRoot.packageName?.toString()?.trim().orEmpty()
                    cls = wRoot.className?.toString()?.substringAfterLast('.')?.trim().orEmpty()
                    children = wRoot.childCount
                } finally {
                    @Suppress("DEPRECATION")
                    try {
                        wRoot.recycle()
                    } catch (_: Exception) {
                    }
                }
            } else {
                pkg = ""
                cls = ""
                children = -1
            }
            out.add(
                WindowDiag(
                    id = win.id,
                    type = win.type,
                    typeName = windowTypeName(win.type),
                    packageName = pkg,
                    rootClass = cls,
                    childCount = children,
                    active = win.isActive,
                    focused = win.isFocused,
                    layer = win.layer,
                    bounds = listOf(rect.left, rect.top, rect.right, rect.bottom),
                    isActiveRoot = (win.id == activeWinId),
                ),
            )
        }

        if (activeRoot != null) {
            try {
                if (activeWinId >= 0 && !seenIds.contains(activeWinId)) {
                    val rect = Rect()
                    activeRoot.getBoundsInScreen(rect)
                    out.add(
                        WindowDiag(
                            id = activeWinId,
                            type = AccessibilityWindowInfo.TYPE_APPLICATION,
                            typeName = "ACTIVE_ROOT_ONLY",
                            packageName = activeRoot.packageName?.toString()?.trim().orEmpty(),
                            rootClass = activeRoot.className?.toString()?.substringAfterLast('.')?.trim().orEmpty(),
                            childCount = activeRoot.childCount,
                            active = true,
                            focused = true,
                            layer = 0,
                            bounds = listOf(rect.left, rect.top, rect.right, rect.bottom),
                            isActiveRoot = true,
                        ),
                    )
                }
            } finally {
                @Suppress("DEPRECATION")
                try {
                    activeRoot.recycle()
                } catch (_: Exception) {
                }
            }
        }

        return out
    }

    private fun collectCandidateAppRoots(): Pair<List<CandidateRoot>, List<WindowDiag>> {
        val candidates = ArrayList<CandidateRoot>()
        val seenWindowIds = HashSet<Int>()
        val windowDiags = ArrayList<WindowDiag>()
        val seenDiagIds = HashSet<Int>()

        val activeRoot = try {
            rootInActiveWindow
        } catch (_: Exception) {
            null
        }
        val activeWinId = activeRoot?.windowId ?: -1
        if (activeRoot != null) {
            val pkg = activeRoot.packageName?.toString()?.trim().orEmpty()
            candidates.add(
                CandidateRoot(
                    node = activeRoot,
                    windowId = activeWinId,
                    source = "rootInActiveWindow",
                    childCount = activeRoot.childCount,
                    packageName = pkg,
                ),
            )
            seenWindowIds.add(activeWinId)
        }

        val allWindows = try {
            windows
        } catch (_: Exception) {
            emptyList()
        }
        val sortedAppWindows = allWindows
            .filter { it.type == AccessibilityWindowInfo.TYPE_APPLICATION }
            .sortedWith(
                compareByDescending<AccessibilityWindowInfo> { it.isActive }
                    .thenByDescending { it.isFocused }
                    .thenByDescending { it.layer },
            )

        // Record diagnostic metadata for EVERY window in service.windows (APP, SYSTEM, IME, OVERLAY).
        for (win in allWindows) {
            seenDiagIds.add(win.id)
            val rect = Rect()
            try {
                win.getBoundsInScreen(rect)
            } catch (_: Exception) {
            }
            val wRoot = try {
                win.root
            } catch (_: Exception) {
                null
            }
            val pkg: String
            val cls: String
            val children: Int
            var keepForCandidate = false
            if (wRoot != null) {
                pkg = wRoot.packageName?.toString()?.trim().orEmpty()
                cls = wRoot.className?.toString()?.substringAfterLast('.')?.trim().orEmpty()
                children = wRoot.childCount
                if (win.type == AccessibilityWindowInfo.TYPE_APPLICATION && seenWindowIds.add(win.id)) {
                    candidates.add(
                        CandidateRoot(
                            node = wRoot,
                            windowId = win.id,
                            source = "windows[${win.id}]",
                            childCount = children,
                            packageName = pkg,
                        ),
                    )
                    keepForCandidate = true
                }
                if (!keepForCandidate) {
                    @Suppress("DEPRECATION")
                    try {
                        wRoot.recycle()
                    } catch (_: Exception) {
                    }
                }
            } else {
                pkg = ""
                cls = ""
                children = -1
            }
            windowDiags.add(
                WindowDiag(
                    id = win.id,
                    type = win.type,
                    typeName = windowTypeName(win.type),
                    packageName = pkg,
                    rootClass = cls,
                    childCount = children,
                    active = win.isActive,
                    focused = win.isFocused,
                    layer = win.layer,
                    bounds = listOf(rect.left, rect.top, rect.right, rect.bottom),
                    isActiveRoot = (win.id == activeWinId),
                ),
            )
        }

        // Preserve preferred TYPE_APPLICATION priority order after rootInActiveWindow.
        if (candidates.size > 2 && sortedAppWindows.isNotEmpty()) {
            val priorityIndex = HashMap<Int, Int>(sortedAppWindows.size)
            for ((idx, win) in sortedAppWindows.withIndex()) {
                priorityIndex[win.id] = idx
            }
            val head = candidates.first()
            val tail = candidates.drop(1).sortedBy { priorityIndex[it.windowId] ?: Int.MAX_VALUE }
            candidates.clear()
            candidates.add(head)
            candidates.addAll(tail)
        }

        if (activeRoot != null && activeWinId >= 0 && !seenDiagIds.contains(activeWinId)) {
            val rect = Rect()
            activeRoot.getBoundsInScreen(rect)
            windowDiags.add(
                WindowDiag(
                    id = activeWinId,
                    type = AccessibilityWindowInfo.TYPE_APPLICATION,
                    typeName = "ACTIVE_ROOT_ONLY",
                    packageName = activeRoot.packageName?.toString()?.trim().orEmpty(),
                    rootClass = activeRoot.className?.toString()?.substringAfterLast('.')?.trim().orEmpty(),
                    childCount = activeRoot.childCount,
                    active = true,
                    focused = true,
                    layer = 0,
                    bounds = listOf(rect.left, rect.top, rect.right, rect.bottom),
                    isActiveRoot = true,
                ),
            )
        }

        return Pair(candidates, windowDiags)
    }

    fun inspectUiTree(maxNodes: Int = 160, maxDepth: Int = 18): Map<String, Any?> {
        val startedAtMs = System.currentTimeMillis()
        val boundedMaxNodes = maxNodes.coerceIn(10, 400)
        val boundedMaxDepth = maxDepth.coerceIn(2, 32)
        val (candidateRoots, windowDiags) = collectCandidateAppRoots()
        val windowCount = windowDiags.size
        val windowsSummary = windowDiags.joinToString("; ") { it.toCompactString() }
        val a11yTool = isAccessibilityToolActive()

        if (candidateRoots.isEmpty()) {
            return linkedMapOf(
                "ok" to false,
                "error" to "No active window root available from AccessibilityService",
                "windowCount" to windowCount,
                "windowsSummary" to windowsSummary,
                "windows" to windowDiags.map { it.toMap() },
                "isAccessibilityTool" to a11yTool,
                "elapsedMs" to (System.currentTimeMillis() - startedAtMs),
            )
        }

        val metrics = getDisplaySize()
        var bestNodes = ArrayList<Map<String, Any?>>()
        var bestCache = HashMap<String, CachedElement>()
        var bestTruncated = false
        var fgPkg = lastForegroundPackage
        var fgCls = lastForegroundClass
        var primaryRootChildCount = 0
        var selectedWindowId = candidateRoots.first().windowId
        var selectedWindowSource = candidateRoots.first().source
        var selectedRootChildCount = candidateRoots.first().childCount

        try {
            for ((rootIndex, candidate) in candidateRoots.withIndex()) {
                val root = candidate.node
                if (rootIndex == 0) {
                    primaryRootChildCount = root.childCount
                }
                val nodes = ArrayList<Map<String, Any?>>(boundedMaxNodes.coerceAtMost(128))
                val nextCache = HashMap<String, CachedElement>(boundedMaxNodes)
                var counter = 0
                var truncated = false
                val rootPkg = root.packageName?.toString()?.trim().orEmpty()
                val rootCls = root.className?.toString()?.trim().orEmpty()

                fun walk(node: AccessibilityNodeInfo, depth: Int, path: IntArray) {
                    if (depth > boundedMaxDepth || nodes.size >= boundedMaxNodes) {
                        if (nodes.size >= boundedMaxNodes) truncated = true
                        return
                    }

                    val rect = Rect()
                    node.getBoundsInScreen(rect)
                    val visible = node.isVisibleToUser && rect.width() > 0 && rect.height() > 0
                    val text = node.text?.toString()?.trim().orEmpty()
                    val desc = node.contentDescription?.toString()?.trim().orEmpty()
                    val viewId = node.viewIdResourceName?.trim().orEmpty()
                    val cls = node.className?.toString()?.substringAfterLast('.')?.trim().orEmpty()
                    val clickable = node.isClickable
                    val editable = node.isEditable
                    val scrollable = node.isScrollable
                    val checkable = node.isCheckable
                    val focused = node.isFocused

                    val meaningful = visible && (
                        text.isNotEmpty() ||
                            desc.isNotEmpty() ||
                            clickable ||
                            editable ||
                            scrollable ||
                            checkable ||
                            focused
                        )

                    if (meaningful) {
                        counter += 1
                        val id = "e$counter"
                        val clippedText = if (text.length > 180) text.substring(0, 180) + "…" else text
                        val clippedDesc = if (desc.length > 140) desc.substring(0, 140) + "…" else desc
                        val shortViewId = viewId.substringAfterLast('/')

                        nextCache[id] = CachedElement(
                            id = id,
                            viewId = viewId,
                            className = node.className?.toString().orEmpty(),
                            text = text,
                            contentDesc = desc,
                            bounds = Rect(rect),
                            indexPath = path.copyOf(),
                            clickable = clickable,
                            editable = editable,
                            scrollable = scrollable,
                        )

                        val entry = LinkedHashMap<String, Any?>()
                        entry["id"] = id
                        if (cls.isNotEmpty()) entry["class"] = cls
                        if (shortViewId.isNotEmpty()) entry["viewId"] = shortViewId
                        if (clippedText.isNotEmpty()) entry["text"] = clippedText
                        if (clippedDesc.isNotEmpty()) entry["desc"] = clippedDesc
                        entry["bounds"] = listOf(rect.left, rect.top, rect.right, rect.bottom)
                        entry["center"] = listOf(rect.centerX(), rect.centerY())
                        if (clickable) entry["clickable"] = true
                        if (editable) entry["editable"] = true
                        if (scrollable) entry["scrollable"] = true
                        if (checkable) {
                            entry["checkable"] = true
                            entry["checked"] = node.isChecked
                        }
                        if (!node.isEnabled) entry["enabled"] = false
                        if (focused) entry["focused"] = true
                        nodes.add(entry)
                    }

                    val childCount = node.childCount
                    for (i in 0 until childCount) {
                        if (nodes.size >= boundedMaxNodes) {
                            truncated = true
                            break
                        }
                        val child = node.getChild(i) ?: continue
                        try {
                            val childPath = IntArray(path.size + 1)
                            System.arraycopy(path, 0, childPath, 0, path.size)
                            childPath[path.size] = i
                            walk(child, depth + 1, childPath)
                        } finally {
                            @Suppress("DEPRECATION")
                            try {
                                child.recycle()
                            } catch (_: Exception) {
                            }
                        }
                    }
                }

                walk(root, 0, IntArray(0))

                if (rootIndex == 0) {
                    if (rootPkg.isNotEmpty()) {
                        fgPkg = rootPkg
                        lastForegroundPackage = rootPkg
                    }
                    if (fgCls.isEmpty() && rootCls.isNotEmpty()) {
                        fgCls = rootCls
                    }
                    bestNodes = nodes
                    bestCache = nextCache
                    bestTruncated = truncated
                    selectedWindowId = candidate.windowId
                    selectedWindowSource = candidate.source
                    selectedRootChildCount = candidate.childCount
                    // Keep scanning other TYPE_APPLICATION windows if primary root is empty
                    // or belongs to our own overlay/host package.
                    if (bestNodes.isNotEmpty() && rootPkg != packageName) {
                        break
                    }
                } else if (nodes.size > bestNodes.size) {
                    if (rootPkg.isNotEmpty()) {
                        fgPkg = rootPkg
                        lastForegroundPackage = rootPkg
                    }
                    if (rootCls.isNotEmpty()) {
                        fgCls = rootCls
                    }
                    bestNodes = nodes
                    bestCache = nextCache
                    bestTruncated = truncated
                    selectedWindowId = candidate.windowId
                    selectedWindowSource = candidate.source
                    selectedRootChildCount = candidate.childCount
                }
            }
        } finally {
            for (candidate in candidateRoots) {
                @Suppress("DEPRECATION")
                try {
                    candidate.node.recycle()
                } catch (_: Exception) {
                }
            }
        }

        elementCache.clear()
        elementCache.putAll(bestCache)

        val result = linkedMapOf<String, Any?>(
            "ok" to true,
            "foregroundPackage" to fgPkg,
            "foregroundClass" to fgCls,
            "screenWidthPx" to metrics.first,
            "screenHeightPx" to metrics.second,
            "nodeCount" to bestNodes.size,
            "truncated" to bestTruncated,
            "rootChildCount" to selectedRootChildCount,
            "windowCount" to windowCount,
            "selectedWindowId" to selectedWindowId,
            "selectedWindowSource" to selectedWindowSource,
            "isAccessibilityTool" to a11yTool,
            "elapsedMs" to (System.currentTimeMillis() - startedAtMs),
            "nodes" to bestNodes,
        )
        if (bestNodes.isEmpty()) {
            result["primaryRootChildCount"] = primaryRootChildCount
            result["windowsSummary"] = windowsSummary
            result["windows"] = windowDiags.map { it.toMap() }
            result["diagnosticsHint"] =
                "Empty accessibility tree (fg=$fgPkg, rootChildCount=$primaryRootChildCount, " +
                "isAccessibilityTool=$a11yTool, windows=$windowCount: [$windowsSummary]). " +
                "If TYPE_APPLICATION for $fgPkg shows childCount=0, the app is actively hiding " +
                "accessibility children (use pu_screenshot + normX/normY). " +
                "If isAccessibilityTool=false right after updating the APK, toggle Polyglot PDA " +
                "Phone Use off and back on in Android Accessibility Settings."
        }
        return result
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
            lastScreenshotAtMs.set(System.currentTimeMillis())
            val (fgPkg, fgCls) = refreshForegroundFromRoot()
            suspendOverlayForTransientAction {
                try {
                    takeScreenshot(
                        Display.DEFAULT_DISPLAY,
                        mainExecutor,
                        object : TakeScreenshotCallback {
                            override fun onSuccess(screenshot: ScreenshotResult) {
                                resumeOverlayAfterTransientAction()
                                val hb = screenshot.hardwareBuffer
                                val cs = screenshot.colorSpace
                                var hwBitmap: Bitmap? = null
                                var swBitmap: Bitmap? = null
                                var scaledBitmap: Bitmap? = null
                                try {
                                    hwBitmap = Bitmap.wrapHardwareBuffer(hb, cs)
                                    if (hwBitmap == null) {
                                        onComplete(
                                            mapOf(
                                                "ok" to false,
                                                "error" to "Failed to wrap screenshot hardware buffer",
                                            ),
                                        )
                                        return
                                    }
                                    swBitmap = hwBitmap.copy(Bitmap.Config.ARGB_8888, false)
                                    val origW = swBitmap.width
                                    val origH = swBitmap.height
                                    val targetMaxW = maxWidth.coerceIn(240, 1440)
                                    val finalBitmap = if (origW > targetMaxW) {
                                        val ratio = targetMaxW.toFloat() / origW.toFloat()
                                        val targetH = (origH * ratio).roundToInt().coerceAtLeast(1)
                                        scaledBitmap = Bitmap.createScaledBitmap(swBitmap, targetMaxW, targetH, true)
                                        scaledBitmap
                                    } else {
                                        swBitmap
                                    }

                                    val out = ByteArrayOutputStream()
                                    val q = quality.coerceIn(35, 95)
                                    finalBitmap.compress(Bitmap.CompressFormat.JPEG, q, out)
                                    val bytes = out.toByteArray()
                                    val encoded = Base64.encodeToString(bytes, Base64.NO_WRAP)

                                    onComplete(
                                        mapOf(
                                            "ok" to true,
                                            "mimeType" to "image/jpeg",
                                            "base64" to encoded,
                                            "bytes" to bytes.size,
                                            "width" to finalBitmap.width,
                                            "height" to finalBitmap.height,
                                            "originalWidth" to origW,
                                            "originalHeight" to origH,
                                            "coordinateHint" to
                                                "Prefer normX/normY (0.0..1.0) in pu_click/pu_batch, or scale image pixels (${finalBitmap.width}x${finalBitmap.height}) to physical (${origW}x${origH}).",
                                            "foregroundPackage" to fgPkg,
                                            "foregroundClass" to fgCls,
                                            "elapsedMs" to (System.currentTimeMillis() - startedAtMs),
                                            "rateLimitDelayMs" to delayMs,
                                        ),
                                    )
                                } catch (err: Exception) {
                                    onComplete(
                                        mapOf(
                                            "ok" to false,
                                            "error" to (err.message ?: "Screenshot encoding failed"),
                                        ),
                                    )
                                } finally {
                                    try {
                                        hb.close()
                                    } catch (_: Exception) {
                                    }
                                    scaledBitmap?.recycle()
                                    swBitmap?.recycle()
                                    hwBitmap?.recycle()
                                }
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
    ) {
        val startedAtMs = System.currentTimeMillis()
        val (screenW, screenH) = getDisplaySize()
        var targetX = x
        var targetY = y
        var resolvedVia = if (x != null && y != null) "pxCoord" else ""
        if ((targetX == null || targetY == null) && normX != null && normY != null) {
            targetX = (normX.coerceIn(0.0, 1.0) * screenW).roundToInt()
                .coerceIn(0, (screenW - 1).coerceAtLeast(0))
            targetY = (normY.coerceIn(0.0, 1.0) * screenH).roundToInt()
                .coerceIn(0, (screenH - 1).coerceAtLeast(0))
            resolvedVia = "normCoord"
        }
        var matchedText = ""
        val selector = UiSelector(
            viewId = viewId,
            text = text,
            desc = desc,
            contains = contains,
            index = index.coerceAtLeast(0),
        )

        var resolvedNode: AccessibilityNodeInfo? = null
        var resolvedViaSelector = false

        if (selector.hasCriteria) {
            resolvedNode = findLiveNodeBySelector(selector, preferEditable = false)
            if (resolvedNode == null) {
                onComplete(
                    mapOf(
                        "ok" to false,
                        "error" to "No visible element matched selector (${selector.describe()}).",
                    ),
                )
                return
            }
            resolvedViaSelector = true
            matchedText = resolvedNode.text?.toString()?.trim().orEmpty()
                .ifEmpty { resolvedNode.contentDescription?.toString()?.trim().orEmpty() }
        } else if (!elementId.isNullOrBlank()) {
            val cached = elementCache[elementId.trim()]
            if (cached == null) {
                onComplete(
                    mapOf(
                        "ok" to false,
                        "error" to "Unknown elementId '$elementId'. Call pu_ui_tree first or pass a live selector (viewId/text/desc/contains).",
                    ),
                )
                return
            }
            matchedText = cached.text.ifEmpty { cached.contentDesc }
            resolvedNode = resolveLiveNode(cached)
            if (resolvedNode == null) {
                targetX = cached.bounds.centerX()
                targetY = cached.bounds.centerY()
            }
        }

        if (resolvedNode != null) {
            try {
                val liveBounds = Rect()
                resolvedNode.getBoundsInScreen(liveBounds)
                val centerX = if (liveBounds.width() > 0 && liveBounds.height() > 0) {
                    liveBounds.centerX()
                } else {
                    targetX ?: 0
                }
                val centerY = if (liveBounds.width() > 0 && liveBounds.height() > 0) {
                    liveBounds.centerY()
                } else {
                    targetY ?: 0
                }

                val action = if (longPress) {
                    AccessibilityNodeInfo.ACTION_LONG_CLICK
                } else {
                    AccessibilityNodeInfo.ACTION_CLICK
                }
                val performed = performClickWithClickableAncestor(resolvedNode, action)
                if (performed) {
                    val out = mutableMapOf<String, Any?>(
                        "ok" to true,
                        "method" to if (longPress) "accessibility_long_click" else "accessibility_click",
                        "resolvedVia" to if (resolvedViaSelector) "selector" else "elementId",
                        "x" to centerX,
                        "y" to centerY,
                        "screenWidthPx" to screenW,
                        "screenHeightPx" to screenH,
                        "targetLabel" to matchedText,
                        "elapsedMs" to (System.currentTimeMillis() - startedAtMs),
                    )
                    if (!elementId.isNullOrBlank() && !resolvedViaSelector) {
                        out["elementId"] = elementId.trim()
                    }
                    if (resolvedViaSelector) {
                        out["selector"] = selector.describe()
                    }
                    onComplete(out)
                    return
                }
                if (liveBounds.width() > 0 && liveBounds.height() > 0) {
                    targetX = centerX
                    targetY = centerY
                }
            } finally {
                @Suppress("DEPRECATION")
                try {
                    resolvedNode.recycle()
                } catch (_: Exception) {
                }
            }
        }

        if (targetX == null || targetY == null) {
            onComplete(
                mapOf(
                    "ok" to false,
                    "error" to "Provide a selector (viewId/text/desc/contains), elementId, normX/normY (0..1), or x and y coordinates.",
                ),
            )
            return
        }

        val clampedX = targetX.coerceIn(0, (screenW - 1).coerceAtLeast(0))
        val clampedY = targetY.coerceIn(0, (screenH - 1).coerceAtLeast(0))
        val endX = (clampedX + 1).coerceAtMost((screenW - 1).coerceAtLeast(0)).toFloat()
        val endY = (clampedY + 1).coerceAtMost((screenH - 1).coerceAtLeast(0)).toFloat()
        val durationMs = if (longPress) 650L else 85L
        val path = Path().apply {
            moveTo(clampedX.toFloat(), clampedY.toFloat())
            lineTo(endX, endY)
        }
        val stroke = GestureDescription.StrokeDescription(path, 0L, durationMs)
        val gesture = GestureDescription.Builder().addStroke(stroke).build()

        suspendOverlayForTransientAction {
            val dispatched = dispatchGesture(
                gesture,
                object : GestureResultCallback() {
                    override fun onCompleted(gestureDescription: GestureDescription?) {
                        resumeOverlayAfterTransientAction()
                        val out = mutableMapOf<String, Any?>(
                            "ok" to true,
                            "method" to if (longPress) "gesture_long_press" else "gesture_tap",
                            "resolvedVia" to when {
                                resolvedViaSelector -> "selector"
                                !elementId.isNullOrBlank() -> "elementId"
                                resolvedVia.isNotEmpty() -> resolvedVia
                                else -> "coord"
                            },
                            "x" to clampedX,
                            "y" to clampedY,
                            "screenWidthPx" to screenW,
                            "screenHeightPx" to screenH,
                            "durationMs" to durationMs,
                            "elapsedMs" to (System.currentTimeMillis() - startedAtMs),
                        )
                        if (resolvedViaSelector) {
                            out["selector"] = selector.describe()
                        } else if (!elementId.isNullOrBlank()) {
                            out["elementId"] = elementId.trim()
                        } else {
                            out["coordOnly"] = true
                        }
                        if (matchedText.isNotEmpty()) {
                            out["targetLabel"] = matchedText
                        }
                        onComplete(out)
                    }

                    override fun onCancelled(gestureDescription: GestureDescription?) {
                        resumeOverlayAfterTransientAction()
                        val (fgPkg, _) = refreshForegroundFromRoot()
                        onComplete(
                            mapOf(
                                "ok" to false,
                                "error" to "Touch gesture was cancelled by the system",
                                "x" to clampedX,
                                "y" to clampedY,
                                "foregroundPackage" to fgPkg,
                                "elapsedMs" to (System.currentTimeMillis() - startedAtMs),
                            ),
                        )
                    }
                },
                mainHandler,
            )
            if (!dispatched) {
                resumeOverlayAfterTransientAction()
                val (fgPkg, _) = refreshForegroundFromRoot()
                onComplete(
                    mapOf(
                        "ok" to false,
                        "error" to "AccessibilityService rejected dispatchGesture",
                        "x" to clampedX,
                        "y" to clampedY,
                        "foregroundPackage" to fgPkg,
                        "elapsedMs" to (System.currentTimeMillis() - startedAtMs),
                    ),
                )
            }
        }
    }

    fun performSwipe(
        fromX: Int?,
        fromY: Int?,
        toX: Int?,
        toY: Int?,
        direction: String?,
        durationMs: Int = 320,
        onComplete: (Map<String, Any?>) -> Unit,
    ) {
        val startedAtMs = System.currentTimeMillis()
        val (screenW, screenH) = getDisplaySize()
        val sx: Int
        val sy: Int
        val ex: Int
        val ey: Int

        if (fromX != null && fromY != null && toX != null && toY != null) {
            sx = fromX
            sy = fromY
            ex = toX
            ey = toY
        } else {
            val cx = (screenW * 0.5f).roundToInt()
            val cy = (screenH * 0.5f).roundToInt()
            when (direction?.trim()?.lowercase()) {
                "up" -> {
                    sx = cx
                    sy = (screenH * 0.72f).roundToInt()
                    ex = cx
                    ey = (screenH * 0.25f).roundToInt()
                }
                "down" -> {
                    sx = cx
                    sy = (screenH * 0.28f).roundToInt()
                    ex = cx
                    ey = (screenH * 0.75f).roundToInt()
                }
                "left" -> {
                    sx = (screenW * 0.80f).roundToInt()
                    sy = cy
                    ex = (screenW * 0.20f).roundToInt()
                    ey = cy
                }
                "right" -> {
                    sx = (screenW * 0.20f).roundToInt()
                    sy = cy
                    ex = (screenW * 0.80f).roundToInt()
                    ey = cy
                }
                else -> {
                    onComplete(
                        mapOf(
                            "ok" to false,
                            "error" to "Provide fromX/fromY/toX/toY or direction (up|down|left|right).",
                        ),
                    )
                    return
                }
            }
        }

        val clampedDuration = durationMs.coerceIn(60, 2000).toLong()
        val path = Path().apply {
            moveTo(sx.toFloat(), sy.toFloat())
            lineTo(ex.toFloat(), ey.toFloat())
        }
        val stroke = GestureDescription.StrokeDescription(path, 0L, clampedDuration)
        val gesture = GestureDescription.Builder().addStroke(stroke).build()

        suspendOverlayForTransientAction {
            val dispatched = dispatchGesture(
                gesture,
                object : GestureResultCallback() {
                    override fun onCompleted(gestureDescription: GestureDescription?) {
                        resumeOverlayAfterTransientAction()
                        onComplete(
                            mapOf(
                                "ok" to true,
                                "fromX" to sx,
                                "fromY" to sy,
                                "toX" to ex,
                                "toY" to ey,
                                "durationMs" to clampedDuration,
                                "screenWidthPx" to screenW,
                                "screenHeightPx" to screenH,
                                "elapsedMs" to (System.currentTimeMillis() - startedAtMs),
                            ),
                        )
                    }

                    override fun onCancelled(gestureDescription: GestureDescription?) {
                        resumeOverlayAfterTransientAction()
                        onComplete(
                            mapOf(
                                "ok" to false,
                                "error" to "Swipe gesture was cancelled by the system",
                            ),
                        )
                    }
                },
                mainHandler,
            )
            if (!dispatched) {
                resumeOverlayAfterTransientAction()
                onComplete(
                    mapOf(
                        "ok" to false,
                        "error" to "AccessibilityService rejected swipe gesture",
                    ),
                )
            }
        }
    }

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
    ): Map<String, Any?> {
        val startedAtMs = System.currentTimeMillis()
        val selector = UiSelector(
            viewId = viewId,
            text = targetText,
            desc = desc,
            contains = contains,
            index = index.coerceAtLeast(0),
        )
        var target: AccessibilityNodeInfo? = null
        if (selector.hasCriteria) {
            target = findLiveNodeBySelector(selector, preferEditable = true)
            if (target == null) {
                return mapOf(
                    "ok" to false,
                    "error" to "No visible editable field matched selector (${selector.describe()}).",
                    "elapsedMs" to (System.currentTimeMillis() - startedAtMs),
                )
            }
        } else if (!elementId.isNullOrBlank()) {
            val cached = elementCache[elementId.trim()]
                ?: return mapOf(
                    "ok" to false,
                    "error" to "Unknown elementId '$elementId'. Call pu_ui_tree first or pass a live selector.",
                    "elapsedMs" to (System.currentTimeMillis() - startedAtMs),
                )
            target = resolveLiveNode(cached)
        }
        if (target == null) {
            target = findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
        }
        if (target == null) {
            val (roots, _) = collectCandidateAppRoots()
            try {
                for (candidate in roots) {
                    val found = findFirstEditable(candidate.node)
                    if (found != null) {
                        target = found
                        break
                    }
                }
            } finally {
                for (candidate in roots) {
                    @Suppress("DEPRECATION")
                    try {
                        candidate.node.recycle()
                    } catch (_: Exception) {
                    }
                }
            }
        }

        var l1Warning: String? = null
        try {
            // -----------------------------------------------------------------
            // Tier 1: AccessibilityNodeInfo ACTION_SET_TEXT + post-refresh verify
            // -----------------------------------------------------------------
            if (target != null) {
                val targetPackage = target.packageName?.toString()?.trim().orEmpty()
                val targetClass = target.className?.toString()?.substringAfterLast('.')?.trim().orEmpty()
                val targetViewId = target.viewIdResourceName?.substringAfterLast('/')?.trim().orEmpty()
                target.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
                val existing = target.text?.toString().orEmpty()
                val beforeLength = existing.length
                val finalText = if (clearFirst || existing.isEmpty()) text else existing + text
                val args = Bundle().apply {
                    putCharSequence(
                        AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE,
                        finalText,
                    )
                }
                val ok = target.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
                if (ok) {
                    val refreshed = try {
                        target.refresh()
                    } catch (_: Exception) {
                        false
                    }
                    val afterLength = if (refreshed) {
                        target.text?.length ?: 0
                    } else {
                        -1
                    }
                    val verified = if (afterLength >= 0) {
                        if (clearFirst) afterLength == text.length else afterLength >= text.length
                    } else {
                        null
                    }
                    if (verified != false) {
                        val result = mutableMapOf<String, Any?>(
                            "ok" to true,
                            "method" to "accessibility_set_text",
                            "charactersWritten" to text.length,
                            "clearFirst" to clearFirst,
                            "targetPackage" to targetPackage,
                            "targetClass" to targetClass,
                            if (targetViewId.isNotEmpty()) "targetViewId" to targetViewId else "targetViewId" to null,
                            "beforeLength" to beforeLength,
                            "afterLength" to afterLength,
                            "verified" to verified,
                            "elapsedMs" to (System.currentTimeMillis() - startedAtMs),
                        )
                        if (submit) {
                            applySubmitToNodeOrIme(target, result)
                        }
                        return result
                    }
                    l1Warning =
                        "ACTION_SET_TEXT returned true on $targetClass but refreshed length was $afterLength (expected >= ${text.length}); falling back."
                } else {
                    l1Warning =
                        "ACTION_SET_TEXT rejected by $targetClass ($targetPackage); falling back."
                }
            }

            // -----------------------------------------------------------------
            // Tier 2: Android 13+ AccessibilityService.getInputMethod() IME
            // Works even when apps (e.g. WeChat) hide accessibility children.
            // -----------------------------------------------------------------
            val imeResult = tryTypeViaAccessibilityIme(
                text = text,
                clearFirst = clearFirst,
                submit = submit,
                startedAtMs = startedAtMs,
                l1Warning = l1Warning,
            )
            if (imeResult != null) {
                return imeResult
            }

            // -----------------------------------------------------------------
            // Tier 3: ClipboardManager + ACTION_PASTE / staged clipboard fallback
            // -----------------------------------------------------------------
            return tryTypeViaClipboardFallback(
                text = text,
                target = target,
                clearFirst = clearFirst,
                submit = submit,
                startedAtMs = startedAtMs,
                l1Warning = l1Warning,
            )
        } finally {
            if (target != null) {
                @Suppress("DEPRECATION")
                try {
                    target.recycle()
                } catch (_: Exception) {
                }
            }
        }
    }

    private fun applySubmitToNodeOrIme(
        target: AccessibilityNodeInfo?,
        result: MutableMap<String, Any?>,
    ) {
        var submitted = false
        if (target != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            submitted = target.performAction(
                AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.id,
            )
            if (submitted) {
                result["submitted"] = true
                result["imeAction"] = "ime_enter"
                return
            }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val imeAction = trySubmitViaAccessibilityIme()
            if (imeAction != null) {
                result["submitted"] = true
                result["imeAction"] = imeAction
                return
            }
        }
        result["submitted"] = submitted
        result["submitWarning"] = if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            "ACTION_IME_ENTER requires Android 11+ (API 30+)."
        } else {
            "Target field did not accept ACTION_IME_ENTER; tap the on-screen submit/search button if needed."
        }
    }

    private fun imeActionLabel(action: Int): String = when (action) {
        EditorInfo.IME_ACTION_GO -> "ime_go"
        EditorInfo.IME_ACTION_SEARCH -> "ime_search"
        EditorInfo.IME_ACTION_SEND -> "ime_send"
        EditorInfo.IME_ACTION_NEXT -> "ime_next"
        EditorInfo.IME_ACTION_DONE -> "ime_done"
        else -> "ime_action_$action"
    }

    private fun trySubmitViaAccessibilityIme(): String? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return null
        return try {
            val im = inputMethod ?: return null
            val ic = im.currentInputConnection ?: return null
            val action = (im.currentInputEditorInfo?.imeOptions ?: 0) and EditorInfo.IME_MASK_ACTION
            val hasConcreteAction = action == EditorInfo.IME_ACTION_GO ||
                action == EditorInfo.IME_ACTION_SEARCH ||
                action == EditorInfo.IME_ACTION_SEND ||
                action == EditorInfo.IME_ACTION_NEXT ||
                action == EditorInfo.IME_ACTION_DONE
            if (hasConcreteAction) {
                ic.performEditorAction(action)
                imeActionLabel(action)
            } else {
                ic.sendKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_ENTER))
                ic.sendKeyEvent(KeyEvent(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_ENTER))
                "key_enter"
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun tryTypeViaAccessibilityIme(
        text: String,
        clearFirst: Boolean,
        submit: Boolean,
        startedAtMs: Long,
        l1Warning: String?,
    ): Map<String, Any?>? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return null
        return try {
            val im = inputMethod ?: return null
            val ic = im.currentInputConnection ?: return null
            if (clearFirst) {
                ic.performContextMenuAction(android.R.id.selectAll)
                if (text.isEmpty()) {
                    ic.sendKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_DEL))
                    ic.sendKeyEvent(KeyEvent(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_DEL))
                }
            }
            if (text.isNotEmpty()) {
                ic.commitText(text, 1, null)
            }
            val result = mutableMapOf<String, Any?>(
                "ok" to true,
                "method" to "accessibility_ime",
                "charactersWritten" to text.length,
                "clearFirst" to clearFirst,
                "foregroundPackage" to lastForegroundPackage,
                "elapsedMs" to (System.currentTimeMillis() - startedAtMs),
            )
            if (l1Warning != null) {
                result["l1FallbackReason"] = l1Warning
            }
            if (submit) {
                val imeAction = trySubmitViaAccessibilityIme()
                result["submitted"] = imeAction != null
                if (imeAction != null) {
                    result["imeAction"] = imeAction
                } else {
                    result["submitWarning"] = "Accessibility IME submit action did not fire."
                }
            }
            result
        } catch (_: Exception) {
            null
        }
    }

    private fun tryTypeViaClipboardFallback(
        text: String,
        target: AccessibilityNodeInfo?,
        clearFirst: Boolean,
        submit: Boolean,
        startedAtMs: Long,
        l1Warning: String?,
    ): Map<String, Any?> {
        val cm = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
        if (cm == null) {
            return mapOf(
                "ok" to false,
                "error" to "No editable node, no active IME connection, and ClipboardManager unavailable.",
                "elapsedMs" to (System.currentTimeMillis() - startedAtMs),
            )
        }
        try {
            cm.setPrimaryClip(ClipData.newPlainText("polyglot_pu", text))
        } catch (err: Exception) {
            return mapOf(
                "ok" to false,
                "error" to "Clipboard fallback failed: ${err.message ?: "setPrimaryClip error"}",
                "elapsedMs" to (System.currentTimeMillis() - startedAtMs),
            )
        }

        if (target != null) {
            try {
                target.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
                if (clearFirst) {
                    val emptyBundle = Bundle().apply {
                        putCharSequence(
                            AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE,
                            "",
                        )
                    }
                    target.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, emptyBundle)
                }
                val pasted = target.performAction(AccessibilityNodeInfo.ACTION_PASTE)
                if (pasted) {
                    val result = mutableMapOf<String, Any?>(
                        "ok" to true,
                        "method" to "clipboard_paste",
                        "clipboardSet" to true,
                        "pasted" to true,
                        "charactersWritten" to text.length,
                        "clearFirst" to clearFirst,
                        "foregroundPackage" to lastForegroundPackage,
                        "elapsedMs" to (System.currentTimeMillis() - startedAtMs),
                    )
                    if (l1Warning != null) {
                        result["l1FallbackReason"] = l1Warning
                    }
                    if (submit) {
                        applySubmitToNodeOrIme(target, result)
                    }
                    return result
                }
            } catch (_: Exception) {
            }
        }

        val (imeAvail, hasIc) = inspectImeStatus()
        val result = mutableMapOf<String, Any?>(
            "ok" to true,
            "method" to "clipboard_staged",
            "clipboardSet" to true,
            "pasted" to false,
            "charactersWritten" to text.length,
            "imeAvailable" to imeAvail,
            "hasInputConnection" to hasIc,
            "foregroundPackage" to lastForegroundPackage,
            "elapsedMs" to (System.currentTimeMillis() - startedAtMs),
            "warning" to
                "No accessible editable node or active IME InputConnection; text was copied to the Android clipboard without pasting.",
            "hint" to
                if (!imeAvail && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    "Text is in the clipboard: long-press (longPress: true) the input field and tap Paste. " +
                        "Also toggle Polyglot PDA Phone Use off and back on once in Android Accessibility Settings to activate Android 13+ direct IME input."
                } else {
                    "Text is in the clipboard: tap the input field first to focus the keyboard and retry pu_type, " +
                        "or long-press (longPress: true) the input field and tap Paste."
                },
        )
        if (l1Warning != null) {
            result["l1FallbackReason"] = l1Warning
        }
        return result
    }

    private fun inspectImeStatus(): Pair<Boolean, Boolean> {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            return Pair(false, false)
        }
        return try {
            val im = inputMethod
            val hasIc = im?.currentInputConnection != null
            Pair(im != null, hasIc)
        } catch (_: Exception) {
            Pair(false, false)
        }
    }

    fun performGlobalKey(action: String): Map<String, Any?> {
        val code = when (action.trim().lowercase()) {
            "back" -> GLOBAL_ACTION_BACK
            "home" -> GLOBAL_ACTION_HOME
            "recents", "overview" -> GLOBAL_ACTION_RECENTS
            "notifications" -> GLOBAL_ACTION_NOTIFICATIONS
            "quick_settings" -> GLOBAL_ACTION_QUICK_SETTINGS
            else -> return mapOf(
                "ok" to false,
                "error" to "Unsupported key '$action'. Use back, home, recents, notifications, or quick_settings.",
            )
        }
        val ok = performGlobalAction(code)
        return mapOf(
            "ok" to ok,
            "action" to action.trim().lowercase(),
            if (!ok) "error" to "System rejected global action $action" else "status" to "performed",
        )
    }

    // -------------------------------------------------------------------------
    // Node Resolution Helpers
    // -------------------------------------------------------------------------

    private fun resolveLiveNode(cached: CachedElement): AccessibilityNodeInfo? {
        val root = rootInActiveWindow ?: return null
        try {
            var current: AccessibilityNodeInfo? = AccessibilityNodeInfo.obtain(root)
            for (idx in cached.indexPath) {
                val parent = current ?: break
                if (idx < 0 || idx >= parent.childCount) {
                    @Suppress("DEPRECATION")
                    try {
                        parent.recycle()
                    } catch (_: Exception) {
                    }
                    current = null
                    break
                }
                val child = parent.getChild(idx)
                @Suppress("DEPRECATION")
                try {
                    parent.recycle()
                } catch (_: Exception) {
                }
                current = child
            }
            if (current != null) {
                val rect = Rect()
                current.getBoundsInScreen(rect)
                val sameViewId = cached.viewId.isNotEmpty() &&
                    current.viewIdResourceName == cached.viewId
                val closeBounds = kotlin.math.abs(rect.centerX() - cached.bounds.centerX()) <= 48 &&
                    kotlin.math.abs(rect.centerY() - cached.bounds.centerY()) <= 48
                if (sameViewId || closeBounds) {
                    return current
                }
                @Suppress("DEPRECATION")
                try {
                    current.recycle()
                } catch (_: Exception) {
                }
            }
            return null
        } finally {
            @Suppress("DEPRECATION")
            try {
                root.recycle()
            } catch (_: Exception) {
            }
        }
    }

    private fun performClickWithClickableAncestor(
        node: AccessibilityNodeInfo,
        action: Int,
    ): Boolean {
        if (node.isClickable && node.performAction(action)) {
            return true
        }
        var currentParent = node.parent
        var hops = 0
        while (currentParent != null && hops < 3) {
            val clicked = currentParent.isClickable && currentParent.performAction(action)
            val nextParent = if (!clicked) currentParent.parent else null
            @Suppress("DEPRECATION")
            try {
                currentParent.recycle()
            } catch (_: Exception) {
            }
            if (clicked) return true
            currentParent = nextParent
            hops++
        }
        if (currentParent != null) {
            @Suppress("DEPRECATION")
            try {
                currentParent.recycle()
            } catch (_: Exception) {
            }
        }
        return node.performAction(action)
    }

    private fun nodeMatchesSelector(node: AccessibilityNodeInfo, selector: UiSelector): Boolean {
        if (!node.isVisibleToUser) return false
        val rect = Rect()
        node.getBoundsInScreen(rect)
        if (rect.width() <= 0 || rect.height() <= 0) return false

        val resId = node.viewIdResourceName?.trim().orEmpty()
        val text = node.text?.toString()?.trim().orEmpty()
        val desc = node.contentDescription?.toString()?.trim().orEmpty()

        if (!selector.viewId.isNullOrBlank()) {
            val wanted = selector.viewId.trim()
            val idMatch = resId.equals(wanted, ignoreCase = true) ||
                resId.endsWith(":id/$wanted", ignoreCase = true) ||
                resId.endsWith("/$wanted", ignoreCase = true)
            if (!idMatch) return false
        }
        if (!selector.text.isNullOrBlank()) {
            if (!text.equals(selector.text.trim(), ignoreCase = true)) return false
        }
        if (!selector.desc.isNullOrBlank()) {
            if (!desc.equals(selector.desc.trim(), ignoreCase = true)) return false
        }
        if (!selector.contains.isNullOrBlank()) {
            val needle = selector.contains.trim()
            val hayMatch = text.contains(needle, ignoreCase = true) ||
                desc.contains(needle, ignoreCase = true) ||
                resId.contains(needle, ignoreCase = true)
            if (!hayMatch) return false
        }
        return true
    }

    private fun findLiveNodeBySelector(
        selector: UiSelector,
        preferEditable: Boolean,
    ): AccessibilityNodeInfo? {
        val (roots, _) = collectCandidateAppRoots()
        if (roots.isEmpty()) return null
        val exactMatches = ArrayList<AccessibilityNodeInfo>()
        val fallbackMatches = ArrayList<AccessibilityNodeInfo>()
        try {
            fun walk(node: AccessibilityNodeInfo, depth: Int) {
                if (depth > 32) return
                if (nodeMatchesSelector(node, selector)) {
                    if (!preferEditable || node.isEditable) {
                        exactMatches.add(AccessibilityNodeInfo.obtain(node))
                    } else {
                        fallbackMatches.add(AccessibilityNodeInfo.obtain(node))
                    }
                }
                for (i in 0 until node.childCount) {
                    val child = node.getChild(i) ?: continue
                    try {
                        walk(child, depth + 1)
                    } finally {
                        @Suppress("DEPRECATION")
                        try {
                            child.recycle()
                        } catch (_: Exception) {
                        }
                    }
                }
            }
            for (candidate in roots) {
                walk(candidate.node, 0)
                if (exactMatches.isNotEmpty()) break
            }
            val chosenList = if (exactMatches.isNotEmpty()) exactMatches else fallbackMatches
            val targetIdx = selector.index.coerceAtLeast(0)
            val winner = if (targetIdx < chosenList.size) chosenList[targetIdx] else null
            for (candidate in exactMatches) {
                if (candidate !== winner) {
                    @Suppress("DEPRECATION")
                    try {
                        candidate.recycle()
                    } catch (_: Exception) {
                    }
                }
            }
            for (candidate in fallbackMatches) {
                if (candidate !== winner) {
                    @Suppress("DEPRECATION")
                    try {
                        candidate.recycle()
                    } catch (_: Exception) {
                    }
                }
            }
            return winner
        } finally {
            for (candidate in roots) {
                @Suppress("DEPRECATION")
                try {
                    candidate.node.recycle()
                } catch (_: Exception) {
                }
            }
        }
    }

    private fun findFirstEditable(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
        if (node.isEditable && node.isVisibleToUser) {
            return AccessibilityNodeInfo.obtain(node)
        }
        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            val found = try {
                findFirstEditable(child)
            } finally {
                @Suppress("DEPRECATION")
                try {
                    child.recycle()
                } catch (_: Exception) {
                }
            }
            if (found != null) return found
        }
        return null
    }

    private fun getDisplaySize(): Pair<Int, Int> {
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
            private set

        @Volatile
        var lastForegroundClass: String = ""
            private set

        @Volatile
        var onEmergencyStopListener: ((String) -> Unit)? = null

        fun triggerEmergencyStop(reason: String) {
            emergencyStopped = true
            emergencyStopReason = reason
            instance?.hideOverlay()
            onEmergencyStopListener?.invoke(reason)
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
        ): List<Map<String, Any?>> {
            val pm = context.packageManager
            val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
            val resolved = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.queryIntentActivities(intent, PackageManager.ResolveInfoFlags.of(0))
            } else {
                @Suppress("DEPRECATION")
                pm.queryIntentActivities(intent, 0)
            }
            val filter = query?.trim()?.lowercase().orEmpty()
            val seen = HashSet<String>()
            val apps = ArrayList<Map<String, Any?>>()
            for (ri in resolved) {
                val pkg = ri.activityInfo?.packageName?.trim().orEmpty()
                if (pkg.isEmpty() || !seen.add(pkg)) continue
                val label = ri.loadLabel(pm)?.toString()?.trim().orEmpty().ifEmpty { pkg }
                if (filter.isNotEmpty() &&
                    !label.lowercase().contains(filter) &&
                    !pkg.lowercase().contains(filter)
                ) {
                    continue
                }
                apps.add(mapOf("packageName" to pkg, "label" to label))
            }
            apps.sortBy { (it["label"] as? String)?.lowercase().orEmpty() }
            val cap = limit.coerceIn(1, 200)
            return if (apps.size > cap) apps.subList(0, cap) else apps
        }

        fun openApp(
            context: Context,
            packageName: String?,
            appName: String?,
        ): Map<String, Any?> {
            val pm = context.packageManager
            var resolvedPkg = packageName?.trim().orEmpty()
            var resolvedLabel = ""

            if (resolvedPkg.isEmpty() && !appName.isNullOrBlank()) {
                val q = appName.trim().lowercase()
                val all = listLaunchableApps(context, null, limit = 200)
                val exact = all.firstOrNull {
                    (it["label"] as? String)?.lowercase() == q
                }
                val partial = exact ?: all.firstOrNull {
                    (it["label"] as? String)?.lowercase()?.contains(q) == true ||
                        (it["packageName"] as? String)?.lowercase()?.contains(q) == true
                }
                if (partial != null) {
                    resolvedPkg = (partial["packageName"] as? String).orEmpty()
                    resolvedLabel = (partial["label"] as? String).orEmpty()
                }
            }

            if (resolvedPkg.isEmpty()) {
                return mapOf(
                    "ok" to false,
                    "error" to "App not found. Pass a valid packageName or call pu_list_apps.",
                )
            }

            val launchIntent = pm.getLaunchIntentForPackage(resolvedPkg)
                ?: return mapOf(
                    "ok" to false,
                    "error" to "No launchable Activity found for package '$resolvedPkg'",
                )
            launchIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(launchIntent)
            return mapOf(
                "ok" to true,
                "packageName" to resolvedPkg,
                if (resolvedLabel.isNotEmpty()) "label" to resolvedLabel else "launched" to true,
            )
        }

        fun openAccessibilitySettings(context: Context): Boolean {
            return try {
                val intent = Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                context.startActivity(intent)
                true
            } catch (_: Exception) {
                false
            }
        }

        fun openAppDetailsSettings(context: Context): Boolean {
            return try {
                val intent = Intent(
                    Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    Uri.parse("package:${context.packageName}"),
                ).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                context.startActivity(intent)
                true
            } catch (_: Exception) {
                false
            }
        }
    }
}
