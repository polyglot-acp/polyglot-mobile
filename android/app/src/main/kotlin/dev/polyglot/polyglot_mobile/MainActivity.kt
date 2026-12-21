package dev.polyglot.polyglot_mobile

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "dev.polyglot.polyglot_mobile/browser"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "openUrl" -> {
                    val url = call.argument<String>("url")?.trim() ?: ""
                    if (!url.startsWith("https://") && !url.startsWith("http://")) {
                        result.error("INVALID_URL", "Only http/https URLs are allowed", null)
                        return@setMethodCallHandler
                    }
                    try {
                        LocalKeepAliveService.start(
                            this,
                            "Completing browser sign-in for local agent",
                        )
                    } catch (_: Exception) {
                        // Best-effort keep-alive; still launch browser.
                    }
                    try {
                        val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (err: Exception) {
                        result.error("LAUNCH_FAILED", err.message ?: "Failed to open URL", null)
                    }
                }
                "startKeepAlive" -> {
                    val reason = call.argument<String>("reason")?.trim()
                        ?: "Keeping local agent network active"
                    val wakeLock = call.argument<Boolean>("wakeLock") ?: false
                    val wifiLock = call.argument<Boolean>("wifiLock") ?: false
                    val sticky = call.argument<Boolean>("sticky") ?: false
                    try {
                        LocalKeepAliveService.start(
                            this,
                            reason = reason,
                            wakeLock = wakeLock,
                            wifiLock = wifiLock,
                            sticky = sticky,
                        )
                        result.success(true)
                    } catch (err: Exception) {
                        result.error("KEEP_ALIVE_FAILED", err.message ?: "Failed to start keep-alive", null)
                    }
                }
                "stopKeepAlive" -> {
                    LocalKeepAliveService.stop(this)
                    result.success(true)
                }
                "getKeepAliveStatus" -> {
                    val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
                    val ignoringBattery = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && pm != null) {
                        pm.isIgnoringBatteryOptimizations(packageName)
                    } else {
                        true
                    }
                    result.success(
                        mapOf(
                            "isIgnoringBatteryOptimizations" to ignoringBattery,
                            "serviceRunning" to LocalKeepAliveService.serviceRunning,
                            "wakeLockHeld" to LocalKeepAliveService.wakeLockHeld,
                            "wifiLockHeld" to LocalKeepAliveService.wifiLockHeld,
                            "sdkInt" to Build.VERSION.SDK_INT,
                        )
                    )
                }
                "requestIgnoreBatteryOptimizations" -> {
                    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
                        result.success(true)
                        return@setMethodCallHandler
                    }
                    try {
                        val intent = Intent(
                            Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                            Uri.parse("package:$packageName"),
                        ).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (_: Exception) {
                        try {
                            val fallback = Intent(
                                Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS,
                            ).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(fallback)
                            result.success(true)
                        } catch (err: Exception) {
                            result.error(
                                "BATTERY_SETTINGS_FAILED",
                                err.message ?: "Cannot open battery optimization settings",
                                null,
                            )
                        }
                    }
                }
                "getNativeLibraryDir" -> {
                    result.success(applicationInfo.nativeLibraryDir ?: "")
                }
                "getAppVersion" -> {
                    try {
                        val pkgInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            packageManager.getPackageInfo(
                                packageName,
                                PackageManager.PackageInfoFlags.of(0),
                            )
                        } else {
                            @Suppress("DEPRECATION")
                            packageManager.getPackageInfo(packageName, 0)
                        }
                        val versionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                            pkgInfo.longVersionCode
                        } else {
                            @Suppress("DEPRECATION")
                            pkgInfo.versionCode.toLong()
                        }
                        val canInstall = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            packageManager.canRequestPackageInstalls()
                        } else {
                            true
                        }
                        result.success(
                            mapOf(
                                "versionName" to (pkgInfo.versionName ?: "0.1.0"),
                                "versionCode" to versionCode.toInt(),
                                "packageName" to packageName,
                                "canRequestPackageInstalls" to canInstall,
                            )
                        )
                    } catch (err: Exception) {
                        result.error("VERSION_ERROR", err.message ?: "Failed reading package info", null)
                    }
                }
                "installApk" -> {
                    val apkPath = call.argument<String>("path")?.trim() ?: ""
                    val apkFile = File(apkPath)
                    if (apkPath.isEmpty() || !apkFile.isFile) {
                        result.error("APK_NOT_FOUND", "APK file not found: $apkPath", null)
                        return@setMethodCallHandler
                    }
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                        !packageManager.canRequestPackageInstalls()
                    ) {
                        try {
                            val settingsIntent = Intent(
                                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                Uri.parse("package:$packageName"),
                            ).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(settingsIntent)
                            result.success("needs_permission")
                        } catch (err: Exception) {
                            result.error("PERMISSION_SETTINGS_FAILED", err.message ?: "Cannot open install settings", null)
                        }
                        return@setMethodCallHandler
                    }
                    try {
                        val apkUri = FileProvider.getUriForFile(
                            this,
                            "$packageName.fileprovider",
                            apkFile,
                        )
                        val installIntent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(apkUri, "application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(installIntent)
                        result.success("launched")
                    } catch (err: Exception) {
                        result.error("INSTALL_FAILED", err.message ?: "Failed launching APK installer", null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }
}
