package dev.polyglot.polyglot_mobile

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings

/**
 * Launchable app inventory, app launch, and Android settings navigation
 * helpers delegated from [PolyglotPhoneUseService.Companion].
 */
internal object PhoneUseAppLauncher {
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
