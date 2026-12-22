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

internal fun PolyglotPhoneUseService.showActiveOverlayImpl(statusText: String = "PU Active", autoHideMs: Long = 14_000L) {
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
                    PolyglotPhoneUseService.triggerEmergencyStop("Emergency STOP tapped on floating overlay")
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

internal fun PolyglotPhoneUseService.hideOverlayImpl() {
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
internal fun PolyglotPhoneUseService.suspendOverlayForTransientAction(afterDetached: () -> Unit) {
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

internal fun PolyglotPhoneUseService.resumeOverlayAfterTransientAction() {
    mainHandler.post {
        overlaySuspendedCount = (overlaySuspendedCount - 1).coerceAtLeast(0)
        if (overlaySuspendedCount == 0 && overlayWasVisibleBeforeSuspend) {
            overlayWasVisibleBeforeSuspend = false
            if (!PolyglotPhoneUseService.emergencyStopped) {
                showActiveOverlay(overlayLastLabel, overlayLastAutoHideMs)
            }
        }
    }
}

internal fun PolyglotPhoneUseService.removeOverlayOnMainThread() {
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

