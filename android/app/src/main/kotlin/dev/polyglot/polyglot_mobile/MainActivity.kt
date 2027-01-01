package dev.polyglot.polyglot_mobile

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import android.view.WindowManager
import androidx.core.content.FileProvider
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private lateinit var attachmentPicker: AttachmentPickerHelper
    private lateinit var voiceAudioHelper: VoiceAudioHelper
    private lateinit var lanNetworkHelper: LanNetworkHelper
    private lateinit var keyringBridgeHandler: KeyringBridgeHandler
    private val secretStoreHelper = SecretStoreHelper()

    private var attachmentsChannel: MethodChannel? = null
    private var voiceAudioChannel: MethodChannel? = null
    private var voicePcmEventChannel: EventChannel? = null
    private var voicePlaybackEventChannel: EventChannel? = null
    private var lanNetworkChannel: MethodChannel? = null
    private var lanNetworkEventChannel: EventChannel? = null
    private var lanMdnsEventChannel: EventChannel? = null
    private var secretStoreChannel: MethodChannel? = null
    private var keyringChannel: MethodChannel? = null
    private var browserChannel: MethodChannel? = null
    private var keepAliveChannel: MethodChannel? = null
    private var phoneUseChannel: MethodChannel? = null

    // Held strongly only for the lifetime of this Activity/FlutterEngine;
    // services hold WeakReferences and are explicitly unregistered in
    // cleanUpFlutterEngine() and onDestroy() to prevent Activity leaks.
    private var emergencyStopListener: ((String) -> Unit)? = null
    private var emergencyStopToken: Any? = null
    private var keepAliveTimeoutListener: ((Int?) -> Unit)? = null
    private var keepAliveTimeoutToken: Any? = null
    private var keepAliveFgsTypeListener: ((String) -> Unit)? = null
    private var keepAliveFgsTypeToken: Any? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            window.attributes = window.attributes.apply {
                layoutInDisplayCutoutMode =
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
            }
        }
        @Suppress("DEPRECATION")
        run {
            window.statusBarColor = Color.TRANSPARENT
            window.navigationBarColor = Color.TRANSPARENT
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        detachChannelsAndListeners()
        attachmentPicker = AttachmentPickerHelper(this)
        voiceAudioHelper = VoiceAudioHelper(this)
        lanNetworkHelper = LanNetworkHelper(this)
        keyringBridgeHandler = KeyringBridgeHandler(this)

        attachmentsChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "dev.polyglot.polyglot_mobile/attachments",
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                attachmentPicker.handleMethodCall(call, result)
            }
        }

        voiceAudioChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            VoiceAudioHelper.METHOD_CHANNEL,
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                voiceAudioHelper.handleMethodCall(call, result)
            }
        }

        voicePcmEventChannel = EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            VoiceAudioHelper.PCM_EVENT_CHANNEL,
        ).also { channel ->
            channel.setStreamHandler(voiceAudioHelper.pcmStreamHandler)
        }

        voicePlaybackEventChannel = EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            VoiceAudioHelper.PLAYBACK_EVENT_CHANNEL,
        ).also { channel ->
            channel.setStreamHandler(voiceAudioHelper.playbackStreamHandler)
        }

        lanNetworkChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            LanNetworkHelper.METHOD_CHANNEL,
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                lanNetworkHelper.handleMethodCall(call, result)
            }
        }

        lanNetworkEventChannel = EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            LanNetworkHelper.NETWORK_EVENT_CHANNEL,
        ).also { channel ->
            channel.setStreamHandler(lanNetworkHelper.networkStreamHandler)
        }

        lanMdnsEventChannel = EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            LanNetworkHelper.MDNS_EVENT_CHANNEL,
        ).also { channel ->
            channel.setStreamHandler(lanNetworkHelper.mdnsStreamHandler)
        }

        secretStoreChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            SecretStoreHelper.CHANNEL_NAME,
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                secretStoreHelper.handleMethodCall(call, result)
            }
        }

        keyringChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            KeyringBridgeHandler.CHANNEL_NAME,
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                keyringBridgeHandler.handleMethodCall(call, result)
            }
        }

        val activeBrowserChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "dev.polyglot.polyglot_mobile/browser",
        )
        browserChannel = activeBrowserChannel

        val activeKeepAliveChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "dev.polyglot.polyglot_mobile/keep_alive",
        )
        keepAliveChannel = activeKeepAliveChannel

        val timeoutCallback: (Int?) -> Unit = { fgsType ->
            runOnUiThread {
                if (isDestroyed || isFinishing) return@runOnUiThread
                try {
                    keepAliveChannel?.invokeMethod(
                        "onKeepAliveTimeout",
                        mapOf("fgsType" to fgsType),
                    )
                } catch (_: Exception) {
                }
            }
        }
        keepAliveTimeoutListener = timeoutCallback
        keepAliveTimeoutToken = LocalKeepAliveService.registerTimeoutListener(timeoutCallback)

        val fgsTypeCallback: (String) -> Unit = { fgsType ->
            runOnUiThread {
                if (isDestroyed || isFinishing) return@runOnUiThread
                try {
                    keepAliveChannel?.invokeMethod(
                        "onKeepAliveFgsTypeChanged",
                        mapOf("fgsType" to fgsType),
                    )
                } catch (_: Exception) {
                }
            }
        }
        keepAliveFgsTypeListener = fgsTypeCallback
        keepAliveFgsTypeToken = LocalKeepAliveService.registerFgsTypeListener(fgsTypeCallback)

        activeKeepAliveChannel.setMethodCallHandler { call, result ->
            when (call.method) {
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
                            "fgsType" to LocalKeepAliveService.activeFgsType,
                            "wakeLockHeld" to LocalKeepAliveService.wakeLockHeld,
                            "wifiLockHeld" to LocalKeepAliveService.wifiLockHeld,
                            "timedOut" to LocalKeepAliveService.timedOut,
                            "sdkInt" to Build.VERSION.SDK_INT,
                        ),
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
                "openAppDetailsSettings" -> {
                    result.success(PolyglotPhoneUseService.openAppDetailsSettings(this))
                }
                "openDeveloperOptionsSettings" -> {
                    val launched = try {
                        startActivity(
                            Intent(Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            },
                        )
                        true
                    } catch (_: Exception) {
                        try {
                            startActivity(
                                Intent(Settings.ACTION_SETTINGS).apply {
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                },
                            )
                            true
                        } catch (_: Exception) {
                            false
                        }
                    }
                    result.success(launched)
                }
                else -> result.notImplemented()
            }
        }

        activeBrowserChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "openUrl" -> {
                    val url = call.argument<String>("url")?.trim() ?: ""
                    if (!url.startsWith("https://") && !url.startsWith("http://")) {
                        result.error("INVALID_URL", "Only http/https URLs are allowed", null)
                        return@setMethodCallHandler
                    }
                    // Never clobber or downgrade an active coordinator-managed FGS
                    // (L1/L2/L3), and never spawn an untracked FGS unless explicitly
                    // requested via keepAlive=true while no service is running.
                    val requestKeepAlive = call.argument<Boolean>("keepAlive") ?: false
                    if (requestKeepAlive && !LocalKeepAliveService.serviceRunning) {
                        try {
                            LocalKeepAliveService.start(
                                this,
                                "Completing browser sign-in for local agent",
                            )
                        } catch (_: Exception) {
                            // Best-effort keep-alive; still launch browser.
                        }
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
                            ),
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
                            )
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

        val activePhoneUseChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "dev.polyglot.polyglot_mobile/phone_use",
        )
        phoneUseChannel = activePhoneUseChannel

        val stopCallback: (String) -> Unit = { reason ->
            runOnUiThread {
                if (isDestroyed || isFinishing) return@runOnUiThread
                try {
                    phoneUseChannel?.invokeMethod("onEmergencyStop", mapOf("reason" to reason))
                } catch (_: Exception) {
                }
            }
        }
        emergencyStopListener = stopCallback
        emergencyStopToken = PolyglotPhoneUseService.registerEmergencyStopListener(stopCallback)

        activePhoneUseChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getStatus" -> {
                    result.success(PolyglotPhoneUseService.getStatusMap(this))
                }
                "inspectUiTree" -> {
                    val svc = PolyglotPhoneUseService.instance
                    if (svc == null) {
                        result.success(
                            mapOf(
                                "ok" to false,
                                "error" to "AccessibilityService is not connected. Enable Polyglot PDA Phone Use in Android Accessibility settings.",
                            ),
                        )
                        return@setMethodCallHandler
                    }
                    val maxNodes = call.argument<Int>("maxNodes") ?: 160
                    val maxDepth = call.argument<Int>("maxDepth") ?: 18
                    val retryOnSparse = call.argument<Boolean>("retryOnSparse") ?: true
                    svc.inspectUiTreeAsync(
                        maxNodes = maxNodes,
                        maxDepth = maxDepth,
                        retryOnSparse = retryOnSparse,
                    ) { payload ->
                        runOnUiThread { result.success(payload) }
                    }
                }
                "takeScreenshot" -> {
                    val svc = PolyglotPhoneUseService.instance
                    if (svc == null) {
                        result.success(
                            mapOf(
                                "ok" to false,
                                "error" to "AccessibilityService is not connected.",
                            ),
                        )
                        return@setMethodCallHandler
                    }
                    val maxWidth = call.argument<Int>("maxWidth") ?: 720
                    val quality = call.argument<Int>("quality") ?: 75
                    svc.captureScreenshot(maxWidth = maxWidth, quality = quality) { payload ->
                        runOnUiThread { result.success(payload) }
                    }
                }
                "click" -> {
                    val svc = PolyglotPhoneUseService.instance
                    if (svc == null) {
                        result.success(mapOf("ok" to false, "error" to "AccessibilityService is not connected."))
                        return@setMethodCallHandler
                    }
                    val elementId = call.argument<String>("elementId")
                    val viewId = call.argument<String>("viewId")
                    val text = call.argument<String>("text")
                    val desc = call.argument<String>("desc")
                    val contains = call.argument<String>("contains")
                    val index = call.argument<Int>("index") ?: 0
                    val x = call.argument<Int>("x")
                    val y = call.argument<Int>("y")
                    val normX = (call.argument<Any>("normX") as? Number)?.toDouble()
                    val normY = (call.argument<Any>("normY") as? Number)?.toDouble()
                    val longPress = call.argument<Boolean>("longPress") ?: false
                    svc.performClick(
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
                    ) { payload ->
                        runOnUiThread { result.success(payload) }
                    }
                }
                "swipe" -> {
                    val svc = PolyglotPhoneUseService.instance
                    if (svc == null) {
                        result.success(mapOf("ok" to false, "error" to "AccessibilityService is not connected."))
                        return@setMethodCallHandler
                    }
                    val fromX = call.argument<Int>("fromX")
                    val fromY = call.argument<Int>("fromY")
                    val toX = call.argument<Int>("toX")
                    val toY = call.argument<Int>("toY")
                    val direction = call.argument<String>("direction")
                    val durationMs = call.argument<Int>("durationMs") ?: 320
                    svc.performSwipe(
                        fromX = fromX,
                        fromY = fromY,
                        toX = toX,
                        toY = toY,
                        direction = direction,
                        durationMs = durationMs,
                    ) { payload ->
                        runOnUiThread { result.success(payload) }
                    }
                }
                "typeText" -> {
                    val svc = PolyglotPhoneUseService.instance
                    if (svc == null) {
                        result.success(mapOf("ok" to false, "error" to "AccessibilityService is not connected."))
                        return@setMethodCallHandler
                    }
                    val text = call.argument<String>("text") ?: ""
                    val elementId = call.argument<String>("elementId")
                    val viewId = call.argument<String>("viewId")
                    val targetText = call.argument<String>("targetText")
                    val desc = call.argument<String>("desc")
                    val contains = call.argument<String>("contains")
                    val index = call.argument<Int>("index") ?: 0
                    val clearFirst = call.argument<Boolean>("clearFirst") ?: false
                    val submit = call.argument<Boolean>("submit") ?: false
                    result.success(
                        svc.performTypeText(
                            text = text,
                            elementId = elementId,
                            viewId = viewId,
                            targetText = targetText,
                            desc = desc,
                            contains = contains,
                            index = index,
                            clearFirst = clearFirst,
                            submit = submit,
                        ),
                    )
                }
                "waitForWindow" -> {
                    val svc = PolyglotPhoneUseService.instance
                    if (svc == null) {
                        result.success(mapOf("ok" to false, "error" to "AccessibilityService is not connected."))
                        return@setMethodCallHandler
                    }
                    val targetPackage = call.argument<String>("targetPackage")
                    val waitForChangeFrom = call.argument<String>("waitForChangeFrom")
                    val timeoutMs = call.argument<Int>("timeoutMs") ?: 3000
                    val settleMs = call.argument<Int>("settleMs") ?: 250
                    svc.waitForWindow(
                        targetPackage = targetPackage,
                        waitForChangeFrom = waitForChangeFrom,
                        timeoutMs = timeoutMs,
                        settleMs = settleMs,
                    ) { payload ->
                        runOnUiThread { result.success(payload) }
                    }
                }
                "globalAction" -> {
                    val svc = PolyglotPhoneUseService.instance
                    if (svc == null) {
                        result.success(mapOf("ok" to false, "error" to "AccessibilityService is not connected."))
                        return@setMethodCallHandler
                    }
                    val action = call.argument<String>("action") ?: ""
                    result.success(svc.performGlobalKey(action))
                }
                "listApps" -> {
                    val query = call.argument<String>("query")
                    val limit = call.argument<Int>("limit") ?: 60
                    result.success(
                        mapOf(
                            "ok" to true,
                            "apps" to PolyglotPhoneUseService.listLaunchableApps(
                                context = this,
                                query = query,
                                limit = limit,
                            ),
                        ),
                    )
                }
                "openApp" -> {
                    val packageName = call.argument<String>("packageName")
                    val appName = call.argument<String>("appName")
                    result.success(
                        PolyglotPhoneUseService.openApp(
                            context = this,
                            packageName = packageName,
                            appName = appName,
                        ),
                    )
                }
                "showOverlay" -> {
                    val label = call.argument<String>("label") ?: "PU Active"
                    val autoHideMs = (call.argument<Int>("autoHideMs") ?: 14000).toLong()
                    PolyglotPhoneUseService.instance?.showActiveOverlay(label, autoHideMs)
                    result.success(true)
                }
                "hideOverlay" -> {
                    PolyglotPhoneUseService.instance?.hideOverlay()
                    result.success(true)
                }
                "triggerEmergencyStop" -> {
                    val reason = call.argument<String>("reason") ?: "Emergency stop triggered"
                    PolyglotPhoneUseService.triggerEmergencyStop(reason)
                    result.success(true)
                }
                "resetEmergencyStop" -> {
                    PolyglotPhoneUseService.resetEmergencyStop()
                    result.success(true)
                }
                "openAccessibilitySettings" -> {
                    result.success(PolyglotPhoneUseService.openAccessibilitySettings(this))
                }
                "openAppDetailsSettings" -> {
                    result.success(PolyglotPhoneUseService.openAppDetailsSettings(this))
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun detachChannelsAndListeners() {
        PolyglotPhoneUseService.unregisterEmergencyStopListener(emergencyStopToken)
        emergencyStopToken = null
        emergencyStopListener = null

        LocalKeepAliveService.unregisterTimeoutListener(keepAliveTimeoutToken)
        keepAliveTimeoutToken = null
        keepAliveTimeoutListener = null

        LocalKeepAliveService.unregisterFgsTypeListener(keepAliveFgsTypeToken)
        keepAliveFgsTypeToken = null
        keepAliveFgsTypeListener = null

        attachmentsChannel?.setMethodCallHandler(null)
        attachmentsChannel = null
        voiceAudioChannel?.setMethodCallHandler(null)
        voiceAudioChannel = null
        voicePcmEventChannel?.setStreamHandler(null)
        voicePcmEventChannel = null
        voicePlaybackEventChannel?.setStreamHandler(null)
        voicePlaybackEventChannel = null
        if (::voiceAudioHelper.isInitialized) {
            voiceAudioHelper.dispose()
        }
        lanNetworkChannel?.setMethodCallHandler(null)
        lanNetworkChannel = null
        lanNetworkEventChannel?.setStreamHandler(null)
        lanNetworkEventChannel = null
        lanMdnsEventChannel?.setStreamHandler(null)
        lanMdnsEventChannel = null
        if (::lanNetworkHelper.isInitialized) {
            lanNetworkHelper.dispose()
        }
        secretStoreChannel?.setMethodCallHandler(null)
        secretStoreChannel = null
        keyringChannel?.setMethodCallHandler(null)
        keyringChannel = null
        if (::keyringBridgeHandler.isInitialized) {
            keyringBridgeHandler.dispose()
        }
        browserChannel?.setMethodCallHandler(null)
        browserChannel = null
        keepAliveChannel?.setMethodCallHandler(null)
        keepAliveChannel = null
        phoneUseChannel?.setMethodCallHandler(null)
        phoneUseChannel = null
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        detachChannelsAndListeners()
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        detachChannelsAndListeners()
        super.onDestroy()
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (::attachmentPicker.isInitialized &&
            attachmentPicker.handleActivityResult(requestCode, resultCode, data)
        ) {
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        if (::voiceAudioHelper.isInitialized &&
            voiceAudioHelper.handlePermissionResult(requestCode, permissions, grantResults)
        ) {
            return
        }
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }
}
