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

internal fun PolyglotPhoneUseService.performTypeTextImpl(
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
    val selector = PolyglotPhoneUseService.UiSelector(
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

private fun PolyglotPhoneUseService.applySubmitToNodeOrIme(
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

private fun PolyglotPhoneUseService.imeActionLabel(action: Int): String = when (action) {
    EditorInfo.IME_ACTION_GO -> "ime_go"
    EditorInfo.IME_ACTION_SEARCH -> "ime_search"
    EditorInfo.IME_ACTION_SEND -> "ime_send"
    EditorInfo.IME_ACTION_NEXT -> "ime_next"
    EditorInfo.IME_ACTION_DONE -> "ime_done"
    else -> "ime_action_$action"
}

private fun PolyglotPhoneUseService.trySubmitViaAccessibilityIme(): String? {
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

private fun PolyglotPhoneUseService.tryTypeViaAccessibilityIme(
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
            "foregroundPackage" to PolyglotPhoneUseService.lastForegroundPackage,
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

private fun PolyglotPhoneUseService.tryTypeViaClipboardFallback(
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
                    "foregroundPackage" to PolyglotPhoneUseService.lastForegroundPackage,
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
        "foregroundPackage" to PolyglotPhoneUseService.lastForegroundPackage,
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

internal fun PolyglotPhoneUseService.inspectImeStatus(): Pair<Boolean, Boolean> {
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

