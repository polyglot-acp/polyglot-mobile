package dev.polyglot.polyglot_mobile

import android.graphics.Rect

internal data class PhoneUseCachedElement(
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

internal data class PhoneUseWindowDiag(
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

/**
 * Immutable snapshot of a single meaningful accessibility node extracted
 * before its underlying `AccessibilityNodeInfo` is recycled.
 */
internal data class PhoneUseRawNode(
    val rectLeft: Int,
    val rectTop: Int,
    val rectRight: Int,
    val rectBottom: Int,
    val text: String,
    val desc: String,
    val viewId: String,
    val fullClassName: String,
    val shortClassName: String,
    val clickable: Boolean,
    val editable: Boolean,
    val scrollable: Boolean,
    val checkable: Boolean,
    val checked: Boolean,
    val enabled: Boolean,
    val focused: Boolean,
    val indexPath: IntArray,
)

internal data class PhoneUseCandidateTreeSnapshot(
    val windowId: Int,
    val source: String,
    val rootChildCount: Int,
    val rootPkg: String,
    val rootCls: String,
    val rawNodes: List<PhoneUseRawNode>,
    val truncated: Boolean,
)

internal data class PhoneUseSerializedTree(
    val payload: MutableMap<String, Any?>,
    val cache: Map<String, PhoneUseCachedElement>,
    val foregroundPackage: String,
    val foregroundClass: String,
    val nodeCount: Int,
)

/**
 * Pure off-main-thread serializer for immutable Phone Use accessibility tree
 * snapshots. Never retains or touches live `AccessibilityNodeInfo` handles.
 */
internal object PhoneUseTreeSerializer {
    fun serialize(
        candidateTrees: List<PhoneUseCandidateTreeSnapshot>,
        windowDiags: List<PhoneUseWindowDiag>,
        hostPackageName: String,
        initialFgPkg: String,
        initialFgCls: String,
        screenWidthPx: Int,
        screenHeightPx: Int,
        isAccessibilityTool: Boolean?,
        startedAtMs: Long,
    ): PhoneUseSerializedTree {
        val windowCount = windowDiags.size
        val windowsSummary = windowDiags.joinToString("; ") { it.toCompactString() }

        if (candidateTrees.isEmpty()) {
            return PhoneUseSerializedTree(
                payload = linkedMapOf(
                    "ok" to false,
                    "error" to "No active window root available from AccessibilityService",
                    "windowCount" to windowCount,
                    "windowsSummary" to windowsSummary,
                    "windows" to windowDiags.map { it.toMap() },
                    "isAccessibilityTool" to isAccessibilityTool,
                    "elapsedMs" to (System.currentTimeMillis() - startedAtMs),
                ),
                cache = emptyMap(),
                foregroundPackage = initialFgPkg,
                foregroundClass = initialFgCls,
                nodeCount = 0,
            )
        }

        var bestNodes = ArrayList<Map<String, Any?>>()
        var bestCache = HashMap<String, PhoneUseCachedElement>()
        var bestTruncated = false
        var fgPkg = initialFgPkg
        var fgCls = initialFgCls
        var primaryRootChildCount = 0
        var selectedWindowId = candidateTrees.first().windowId
        var selectedWindowSource = candidateTrees.first().source
        var selectedRootChildCount = candidateTrees.first().rootChildCount

        for ((rootIndex, snapshot) in candidateTrees.withIndex()) {
            if (rootIndex == 0) {
                primaryRootChildCount = snapshot.rootChildCount
            }
            val nodes = ArrayList<Map<String, Any?>>(snapshot.rawNodes.size)
            val nextCache = HashMap<String, PhoneUseCachedElement>(snapshot.rawNodes.size)

            for ((idx, raw) in snapshot.rawNodes.withIndex()) {
                val id = "e${idx + 1}"
                val clippedText = if (raw.text.length > 180) raw.text.substring(0, 180) + "…" else raw.text
                val clippedDesc = if (raw.desc.length > 140) raw.desc.substring(0, 140) + "…" else raw.desc
                val shortViewId = raw.viewId.substringAfterLast('/')
                val rect = Rect(raw.rectLeft, raw.rectTop, raw.rectRight, raw.rectBottom)

                nextCache[id] = PhoneUseCachedElement(
                    id = id,
                    viewId = raw.viewId,
                    className = raw.fullClassName,
                    text = raw.text,
                    contentDesc = raw.desc,
                    bounds = rect,
                    indexPath = raw.indexPath,
                    clickable = raw.clickable,
                    editable = raw.editable,
                    scrollable = raw.scrollable,
                )

                val entry = LinkedHashMap<String, Any?>()
                entry["id"] = id
                if (raw.shortClassName.isNotEmpty()) entry["class"] = raw.shortClassName
                if (shortViewId.isNotEmpty()) entry["viewId"] = shortViewId
                if (clippedText.isNotEmpty()) entry["text"] = clippedText
                if (clippedDesc.isNotEmpty()) entry["desc"] = clippedDesc
                entry["bounds"] = listOf(rect.left, rect.top, rect.right, rect.bottom)
                entry["center"] = listOf(rect.centerX(), rect.centerY())
                if (raw.clickable) entry["clickable"] = true
                if (raw.editable) entry["editable"] = true
                if (raw.scrollable) entry["scrollable"] = true
                if (raw.checkable) {
                    entry["checkable"] = true
                    entry["checked"] = raw.checked
                }
                if (!raw.enabled) entry["enabled"] = false
                if (raw.focused) entry["focused"] = true
                nodes.add(entry)
            }

            if (rootIndex == 0) {
                if (snapshot.rootPkg.isNotEmpty()) {
                    fgPkg = snapshot.rootPkg
                }
                if (fgCls.isEmpty() && snapshot.rootCls.isNotEmpty()) {
                    fgCls = snapshot.rootCls
                }
                bestNodes = nodes
                bestCache = nextCache
                bestTruncated = snapshot.truncated
                selectedWindowId = snapshot.windowId
                selectedWindowSource = snapshot.source
                selectedRootChildCount = snapshot.rootChildCount
                if (bestNodes.isNotEmpty() && snapshot.rootPkg != hostPackageName) {
                    break
                }
            } else if (nodes.size > bestNodes.size) {
                if (snapshot.rootPkg.isNotEmpty()) {
                    fgPkg = snapshot.rootPkg
                }
                if (snapshot.rootCls.isNotEmpty()) {
                    fgCls = snapshot.rootCls
                }
                bestNodes = nodes
                bestCache = nextCache
                bestTruncated = snapshot.truncated
                selectedWindowId = snapshot.windowId
                selectedWindowSource = snapshot.source
                selectedRootChildCount = snapshot.rootChildCount
            }
        }

        val result = linkedMapOf<String, Any?>(
            "ok" to true,
            "foregroundPackage" to fgPkg,
            "foregroundClass" to fgCls,
            "screenWidthPx" to screenWidthPx,
            "screenHeightPx" to screenHeightPx,
            "nodeCount" to bestNodes.size,
            "truncated" to bestTruncated,
            "rootChildCount" to selectedRootChildCount,
            "windowCount" to windowCount,
            "selectedWindowId" to selectedWindowId,
            "selectedWindowSource" to selectedWindowSource,
            "isAccessibilityTool" to isAccessibilityTool,
            "elapsedMs" to (System.currentTimeMillis() - startedAtMs),
            "nodes" to bestNodes,
        )
        if (bestNodes.isEmpty()) {
            result["primaryRootChildCount"] = primaryRootChildCount
            result["windowsSummary"] = windowsSummary
            result["windows"] = windowDiags.map { it.toMap() }
            result["diagnosticsHint"] =
                "Empty accessibility tree (fg=$fgPkg, rootChildCount=$primaryRootChildCount, " +
                "isAccessibilityTool=$isAccessibilityTool, windows=$windowCount: [$windowsSummary]). " +
                "If TYPE_APPLICATION for $fgPkg shows childCount=0, the app is actively hiding " +
                "accessibility children (use pu_screenshot + normX/normY). " +
                "If isAccessibilityTool=false right after updating the APK, toggle Polyglot PDA " +
                "Phone Use off and back on in Android Accessibility Settings."
        }

        return PhoneUseSerializedTree(
            payload = result,
            cache = bestCache,
            foregroundPackage = fgPkg,
            foregroundClass = fgCls,
            nodeCount = bestNodes.size,
        )
    }
}
