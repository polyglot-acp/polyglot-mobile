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

internal data class CandidateRoot(
    val node: AccessibilityNodeInfo,
    val windowId: Int,
    val source: String,
    val childCount: Int,
    val packageName: String,
)

internal fun PolyglotPhoneUseService.windowTypeName(type: Int): String = when (type) {
    AccessibilityWindowInfo.TYPE_APPLICATION -> "TYPE_APPLICATION"
    AccessibilityWindowInfo.TYPE_INPUT_METHOD -> "TYPE_INPUT_METHOD"
    AccessibilityWindowInfo.TYPE_SYSTEM -> "TYPE_SYSTEM"
    AccessibilityWindowInfo.TYPE_ACCESSIBILITY_OVERLAY -> "TYPE_ACCESSIBILITY_OVERLAY"
    AccessibilityWindowInfo.TYPE_SPLIT_SCREEN_DIVIDER -> "TYPE_SPLIT_SCREEN_DIVIDER"
    else -> "TYPE_$type"
}

internal fun PolyglotPhoneUseService.isAccessibilityToolActive(): Boolean? {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return null
    return try {
        serviceInfo?.isAccessibilityTool
    } catch (_: Exception) {
        null
    }
}

internal fun PolyglotPhoneUseService.snapshotAllWindows(): List<PhoneUseWindowDiag> {
    val activeRoot = try {
        rootInActiveWindow
    } catch (_: Exception) {
        null
    }
    val activeWinId = activeRoot?.windowId ?: -1
    val out = ArrayList<PhoneUseWindowDiag>()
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
            PhoneUseWindowDiag(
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
                    PhoneUseWindowDiag(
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

internal fun PolyglotPhoneUseService.collectCandidateAppRoots(): Pair<List<CandidateRoot>, List<PhoneUseWindowDiag>> {
    val candidates = ArrayList<CandidateRoot>()
    val seenWindowIds = HashSet<Int>()
    val windowDiags = ArrayList<PhoneUseWindowDiag>()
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
            PhoneUseWindowDiag(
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
            PhoneUseWindowDiag(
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

/**
 * Captures an immutable snapshot of all candidate app roots (recycling every
 * `AccessibilityNodeInfo` handle deterministically before returning) and
 * serializes it via [PhoneUseTreeSerializer]. Safe to invoke on [puWorker].
 */
internal fun PolyglotPhoneUseService.captureAndSerializeUiTree(
    boundedMaxNodes: Int,
    boundedMaxDepth: Int,
    startedAtMs: Long,
): PhoneUseSerializedTree {
    val (candidateRoots, windowDiags) = collectCandidateAppRoots()
    val a11yTool = isAccessibilityToolActive()
    val metrics = getDisplaySize()
    val snapshots = ArrayList<PhoneUseCandidateTreeSnapshot>(candidateRoots.size)

    try {
        for ((rootIndex, candidate) in candidateRoots.withIndex()) {
            val root = candidate.node
            val rawNodes = ArrayList<PhoneUseRawNode>(boundedMaxNodes.coerceAtMost(128))
            var truncated = false
            val rootPkg = root.packageName?.toString()?.trim().orEmpty()
            val rootCls = root.className?.toString()?.trim().orEmpty()

            fun walk(node: AccessibilityNodeInfo, depth: Int, path: IntArray) {
                if (depth > boundedMaxDepth || rawNodes.size >= boundedMaxNodes) {
                    if (rawNodes.size >= boundedMaxNodes) truncated = true
                    return
                }

                val rect = Rect()
                node.getBoundsInScreen(rect)
                val visible = node.isVisibleToUser && rect.width() > 0 && rect.height() > 0
                val text = node.text?.toString()?.trim().orEmpty()
                val desc = node.contentDescription?.toString()?.trim().orEmpty()
                val viewId = node.viewIdResourceName?.trim().orEmpty()
                val fullCls = node.className?.toString().orEmpty()
                val shortCls = fullCls.substringAfterLast('.').trim()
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
                    rawNodes.add(
                        PhoneUseRawNode(
                            rectLeft = rect.left,
                            rectTop = rect.top,
                            rectRight = rect.right,
                            rectBottom = rect.bottom,
                            text = text,
                            desc = desc,
                            viewId = viewId,
                            fullClassName = fullCls,
                            shortClassName = shortCls,
                            clickable = clickable,
                            editable = editable,
                            scrollable = scrollable,
                            checkable = checkable,
                            checked = if (checkable) node.isChecked else false,
                            enabled = node.isEnabled,
                            focused = focused,
                            indexPath = path.copyOf(),
                        ),
                    )
                }

                val childCount = node.childCount
                for (i in 0 until childCount) {
                    if (rawNodes.size >= boundedMaxNodes) {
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
            snapshots.add(
                PhoneUseCandidateTreeSnapshot(
                    windowId = candidate.windowId,
                    source = candidate.source,
                    rootChildCount = candidate.childCount,
                    rootPkg = rootPkg,
                    rootCls = rootCls,
                    rawNodes = rawNodes,
                    truncated = truncated,
                ),
            )
            if (rootIndex == 0 && rawNodes.isNotEmpty() && rootPkg != packageName) {
                break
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

    return PhoneUseTreeSerializer.serialize(
        candidateTrees = snapshots,
        windowDiags = windowDiags,
        hostPackageName = packageName,
        initialFgPkg = PolyglotPhoneUseService.lastForegroundPackage,
        initialFgCls = PolyglotPhoneUseService.lastForegroundClass,
        screenWidthPx = metrics.first,
        screenHeightPx = metrics.second,
        isAccessibilityTool = a11yTool,
        startedAtMs = startedAtMs,
    )
}

