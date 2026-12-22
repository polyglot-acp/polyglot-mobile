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

internal fun PolyglotPhoneUseService.performClickImpl(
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
    val selector = PolyglotPhoneUseService.UiSelector(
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
            object : AccessibilityService.GestureResultCallback() {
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

internal fun PolyglotPhoneUseService.performSwipeImpl(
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
            object : AccessibilityService.GestureResultCallback() {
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


internal fun PolyglotPhoneUseService.performGlobalKeyImpl(action: String): Map<String, Any?> {
    val code = when (action.trim().lowercase()) {
        "back" -> AccessibilityService.GLOBAL_ACTION_BACK
        "home" -> AccessibilityService.GLOBAL_ACTION_HOME
        "recents", "overview" -> AccessibilityService.GLOBAL_ACTION_RECENTS
        "notifications" -> AccessibilityService.GLOBAL_ACTION_NOTIFICATIONS
        "quick_settings" -> AccessibilityService.GLOBAL_ACTION_QUICK_SETTINGS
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

internal fun PolyglotPhoneUseService.resolveLiveNode(cached: PhoneUseCachedElement): AccessibilityNodeInfo? {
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

internal fun PolyglotPhoneUseService.performClickWithClickableAncestor(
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

internal fun PolyglotPhoneUseService.nodeMatchesSelector(node: AccessibilityNodeInfo, selector: PolyglotPhoneUseService.UiSelector): Boolean {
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

internal fun PolyglotPhoneUseService.findLiveNodeBySelector(
    selector: PolyglotPhoneUseService.UiSelector,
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

internal fun PolyglotPhoneUseService.findFirstEditable(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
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

