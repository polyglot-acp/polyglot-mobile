package dev.polyglot.polyglot_mobile

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.net.Inet4Address
import java.nio.charset.StandardCharsets
import java.util.ArrayDeque

/**
 * Lightweight Android bridge for PLG-42 LAN direct connectivity:
 * - Event-driven [ConnectivityManager.NetworkCallback] pushing deduplicated
 *   network topology keys (`wifi:<handle>:<prefix>`, `cellular:<handle>`,
 *   `offline`) on 0 ms Wi-Fi drop/handover without RSSI spam.
 * - Reference-counted [WifiManager.MulticastLock] with guaranteed release on
 *   teardown so bounded mDNS discovery never leaks multicast battery drain.
 * - On-demand [NsdManager] discovery for `_polyglot-node._tcp.` with
 *   generation-fenced serialized service resolution and TXT attribute
 *   extraction.
 */
class LanNetworkHelper(context: Context) {
    companion object {
        const val METHOD_CHANNEL = "dev.polyglot.polyglot_mobile/lan_network"
        const val NETWORK_EVENT_CHANNEL = "dev.polyglot.polyglot_mobile/lan_network_events"
        const val MDNS_EVENT_CHANNEL = "dev.polyglot.polyglot_mobile/lan_mdns_events"
        private const val OFFLINE_NETWORK_KEY = "offline"
        private const val MAX_NSD_WINDOW_MS = 1500L
    }

    private val appContext: Context = context.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())
    private val lock = Any()

    private val connectivityManager: ConnectivityManager? =
        appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
    private val wifiManager: WifiManager? =
        appContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
    private val nsdManager: NsdManager? =
        appContext.getSystemService(Context.NSD_SERVICE) as? NsdManager

    // NetworkCallback state
    private var networkEventSink: EventChannel.EventSink? = null
    private var activeNetworkCallback: ConnectivityManager.NetworkCallback? = null
    private var lastEmittedNetworkKey: String? = null

    // Reference-counted MulticastLock state
    private var multicastLock: WifiManager.MulticastLock? = null
    private var multicastRefCount: Int = 0

    // On-demand NSD discovery state (fenced by monotonic discoveryGeneration)
    private var mdnsEventSink: EventChannel.EventSink? = null
    private var activeDiscoveryListener: NsdManager.DiscoveryListener? = null
    private var discoveryTimeoutRunnable: Runnable? = null
    private var discoveryGeneration: Long = 0L
    private val pendingResolves = ArrayDeque<NsdServiceInfo>()
    private var resolveInFlight = false
    private var disposed = false

    val networkStreamHandler = object : EventChannel.StreamHandler {
        override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
            synchronized(lock) {
                if (disposed) return
                networkEventSink = events
                lastEmittedNetworkKey = null
                registerNetworkCallbackLocked()
            }
            emitCurrentNetworkKey()
        }

        override fun onCancel(arguments: Any?) {
            synchronized(lock) {
                networkEventSink = null
                unregisterNetworkCallbackLocked()
                lastEmittedNetworkKey = null
            }
        }
    }

    val mdnsStreamHandler = object : EventChannel.StreamHandler {
        override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
            synchronized(lock) {
                if (disposed) return
                mdnsEventSink = events
            }
        }

        override fun onCancel(arguments: Any?) {
            synchronized(lock) {
                mdnsEventSink = null
            }
            stopNsdDiscovery()
        }
    }

    fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getCurrentNetworkKey" -> {
                result.success(computeCurrentNetworkKey())
            }
            "acquireMulticastLock" -> {
                val tag = call.argument<String>("tag")?.takeIf { it.isNotBlank() }
                    ?: "polyglot_mdns"
                result.success(acquireMulticastLock(tag))
            }
            "releaseMulticastLock" -> {
                releaseMulticastLock()
                result.success(true)
            }
            "startNsdDiscovery" -> {
                val serviceType = call.argument<String>("serviceType")?.trim().orEmpty()
                val rawTimeout = (call.argument<Any>("timeoutMs") as? Number)?.toLong()
                    ?: MAX_NSD_WINDOW_MS
                val timeoutMs = rawTimeout.coerceIn(100L, MAX_NSD_WINDOW_MS)
                if (serviceType.isEmpty()) {
                    result.error("INVALID_ARG", "Missing serviceType", null)
                    return
                }
                result.success(startNsdDiscovery(serviceType, timeoutMs))
            }
            "stopNsdDiscovery" -> {
                stopNsdDiscovery()
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    private fun acquireMulticastLock(tag: String): Boolean = synchronized(lock) {
        if (disposed) return false
        val wm = wifiManager ?: return false
        try {
            if (multicastRefCount == 0) {
                val created = wm.createMulticastLock(tag).apply {
                    setReferenceCounted(false)
                }
                created.acquire()
                multicastLock = created
            }
            multicastRefCount += 1
            true
        } catch (_: SecurityException) {
            false
        } catch (_: RuntimeException) {
            false
        } catch (_: Exception) {
            false
        }
    }

    private fun releaseMulticastLock() = synchronized(lock) {
        if (multicastRefCount <= 0) {
            releaseMulticastLockForceLocked()
            return
        }
        multicastRefCount -= 1
        if (multicastRefCount == 0) {
            releaseMulticastLockForceLocked()
        }
    }

    private fun releaseMulticastLockForceLocked() {
        multicastRefCount = 0
        val current = multicastLock
        multicastLock = null
        if (current != null) {
            try {
                if (current.isHeld) {
                    current.release()
                }
            } catch (_: Exception) {
                // Ignore lock release races during teardown.
            }
        }
    }

    private fun isIgnoredPreNougatNonDefaultNetwork(
        cm: ConnectivityManager,
        network: Network,
    ): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) return false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val active = try {
                cm.activeNetwork
            } catch (_: SecurityException) {
                null
            } catch (_: RuntimeException) {
                null
            }
            return active != null && active != network
        }
        return false
    }

    private fun registerNetworkCallbackLocked() {
        if (activeNetworkCallback != null) return
        val cm = connectivityManager ?: return
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                if (isIgnoredPreNougatNonDefaultNetwork(cm, network)) return
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
                    emitCurrentNetworkKey()
                } else {
                    emitNetworkKey(computeNetworkKey(cm, network))
                }
            }

            override fun onLost(network: Network) {
                if (isIgnoredPreNougatNonDefaultNetwork(cm, network)) return
                // Pass `lostNetwork = network` so when Android briefly keeps
                // `cm.activeNetwork == network` during onLost, we immediately
                // emit `offline` (0 ms failover) instead of swallowing the drop.
                emitNetworkKey(computeCurrentNetworkKey(lostNetwork = network))
            }

            override fun onCapabilitiesChanged(
                network: Network,
                networkCapabilities: NetworkCapabilities,
            ) {
                if (isIgnoredPreNougatNonDefaultNetwork(cm, network)) return
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
                    emitCurrentNetworkKey()
                } else {
                    emitNetworkKey(
                        computeNetworkKey(
                            cm = cm,
                            network = network,
                            capabilities = networkCapabilities,
                        ),
                    )
                }
            }

            override fun onLinkPropertiesChanged(
                network: Network,
                linkProperties: LinkProperties,
            ) {
                if (isIgnoredPreNougatNonDefaultNetwork(cm, network)) return
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
                    emitCurrentNetworkKey()
                } else {
                    emitNetworkKey(
                        computeNetworkKey(
                            cm = cm,
                            network = network,
                            linkProperties = linkProperties,
                        ),
                    )
                }
            }
        }
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                cm.registerDefaultNetworkCallback(callback)
            } else {
                val request = NetworkRequest.Builder()
                    .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                    .build()
                cm.registerNetworkCallback(request, callback)
            }
            activeNetworkCallback = callback
        } catch (_: SecurityException) {
            activeNetworkCallback = null
        } catch (_: RuntimeException) {
            activeNetworkCallback = null
        } catch (_: Exception) {
            activeNetworkCallback = null
        }
    }

    private fun unregisterNetworkCallbackLocked() {
        val cb = activeNetworkCallback ?: return
        activeNetworkCallback = null
        try {
            connectivityManager?.unregisterNetworkCallback(cb)
        } catch (_: Exception) {
            // Already unregistered or ConnectivityManager unavailable.
        }
    }

    private fun computeCurrentNetworkKey(lostNetwork: Network? = null): String {
        val cm = connectivityManager ?: return OFFLINE_NETWORK_KEY
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val active = try {
                cm.activeNetwork
            } catch (_: SecurityException) {
                null
            } catch (_: RuntimeException) {
                null
            }
            if (active == null || (lostNetwork != null && active == lostNetwork)) {
                return OFFLINE_NETWORK_KEY
            }
            return computeNetworkKey(cm, active)
        }
        @Suppress("DEPRECATION")
        val info = try {
            cm.activeNetworkInfo
        } catch (_: SecurityException) {
            null
        } catch (_: RuntimeException) {
            null
        }
        if (info == null || !info.isConnected) return OFFLINE_NETWORK_KEY
        @Suppress("DEPRECATION")
        return when (info.type) {
            ConnectivityManager.TYPE_WIFI -> "wifi:legacy"
            ConnectivityManager.TYPE_ETHERNET -> "ethernet:legacy"
            ConnectivityManager.TYPE_MOBILE -> "cellular:legacy"
            else -> "other:legacy"
        }
    }

    private fun computeNetworkKey(
        cm: ConnectivityManager,
        network: Network,
        capabilities: NetworkCapabilities? = null,
        linkProperties: LinkProperties? = null,
    ): String {
        val caps = capabilities ?: try {
            cm.getNetworkCapabilities(network)
        } catch (_: SecurityException) {
            null
        } catch (_: RuntimeException) {
            null
        } ?: return OFFLINE_NETWORK_KEY

        val transport = when {
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) -> "vpn"
            else -> "other"
        }
        val handle = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            try {
                network.networkHandle.toString()
            } catch (_: RuntimeException) {
                network.toString()
            }
        } else {
            network.toString()
        }
        val lp = linkProperties ?: try {
            cm.getLinkProperties(network)
        } catch (_: SecurityException) {
            null
        } catch (_: RuntimeException) {
            null
        }
        val subnetSuffix = extractIpv4SubnetKey(lp)
        return if (subnetSuffix != null) {
            "$transport:$handle:$subnetSuffix"
        } else {
            "$transport:$handle"
        }
    }

    private fun extractIpv4SubnetKey(lp: LinkProperties?): String? {
        if (lp == null) return null
        for (linkAddr in lp.linkAddresses) {
            val addr = linkAddr.address
            if (addr is Inet4Address && !addr.isLoopbackAddress && !addr.isLinkLocalAddress) {
                val raw = addr.address
                val raw0 = raw[0].toInt() and 0xff
                val raw1 = raw[1].toInt() and 0xff
                // Skip RFC 2544 benchmark / VPN TUN Fake-IP ranges (198.18.0.0/15)
                // so mobile VPN overlays do not collapse distinct Wi-Fi subnets
                // into a single negative-cache bucket.
                if (raw0 == 198 && (raw1 == 18 || raw1 == 19)) {
                    continue
                }
                val prefixLen = linkAddr.prefixLength.coerceIn(0, 32)
                val mask = if (prefixLen == 0) 0 else (-1 shl (32 - prefixLen))
                val ipInt = ((raw[0].toInt() and 0xff) shl 24) or
                    ((raw[1].toInt() and 0xff) shl 16) or
                    ((raw[2].toInt() and 0xff) shl 8) or
                    (raw[3].toInt() and 0xff)
                val netInt = ipInt and mask
                val b0 = (netInt ushr 24) and 0xff
                val b1 = (netInt ushr 16) and 0xff
                val b2 = (netInt ushr 8) and 0xff
                val b3 = netInt and 0xff
                return "$b0.$b1.$b2.$b3/$prefixLen"
            }
        }
        return null
    }

    private fun emitCurrentNetworkKey() {
        emitNetworkKey(computeCurrentNetworkKey())
    }

    private fun emitNetworkKey(nextKey: String) {
        val sinkToNotify: EventChannel.EventSink?
        synchronized(lock) {
            if (disposed || nextKey == lastEmittedNetworkKey) return
            lastEmittedNetworkKey = nextKey
            sinkToNotify = networkEventSink
        }
        if (sinkToNotify != null) {
            mainHandler.post {
                val stillActive = synchronized(lock) {
                    !disposed && networkEventSink === sinkToNotify
                }
                if (!stillActive) return@post
                try {
                    sinkToNotify.success(nextKey)
                } catch (_: Exception) {
                }
            }
        }
    }

    private fun startNsdDiscovery(serviceType: String, timeoutMs: Long): Boolean {
        val manager = nsdManager ?: return false
        stopNsdDiscovery()

        val normalizedType = if (serviceType.endsWith(".")) serviceType else "$serviceType."
        val gen: Long
        val listener: NsdManager.DiscoveryListener

        synchronized(lock) {
            if (disposed) return false
            discoveryGeneration += 1L
            gen = discoveryGeneration
            listener = object : NsdManager.DiscoveryListener {
                override fun onDiscoveryStarted(regType: String) {}
                override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                    stopNsdDiscoveryForGeneration(gen)
                }

                override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
                override fun onDiscoveryStopped(serviceType: String) {}
                override fun onServiceLost(serviceInfo: NsdServiceInfo) {}

                override fun onServiceFound(serviceInfo: NsdServiceInfo) {
                    enqueueResolve(serviceInfo, gen)
                }
            }
            activeDiscoveryListener = listener
            val timeoutTask = Runnable { stopNsdDiscoveryForGeneration(gen) }
            discoveryTimeoutRunnable = timeoutTask
            mainHandler.postDelayed(timeoutTask, timeoutMs)
        }

        return try {
            manager.discoverServices(normalizedType, NsdManager.PROTOCOL_DNS_SD, listener)
            true
        } catch (_: Exception) {
            stopNsdDiscoveryForGeneration(gen)
            false
        }
    }

    private fun enqueueResolve(serviceInfo: NsdServiceInfo, gen: Long) {
        val nextToResolve: NsdServiceInfo?
        synchronized(lock) {
            if (disposed || gen != discoveryGeneration || activeDiscoveryListener == null) {
                return
            }
            if (resolveInFlight) {
                if (pendingResolves.size < 16) {
                    pendingResolves.addLast(serviceInfo)
                }
                return
            }
            resolveInFlight = true
            nextToResolve = serviceInfo
        }
        if (nextToResolve != null) {
            resolveService(nextToResolve, gen)
        }
    }

    @Suppress("DEPRECATION")
    private fun resolveService(serviceInfo: NsdServiceInfo, gen: Long) {
        val manager = nsdManager ?: run {
            finishResolveAndPumpNext(gen)
            return
        }
        try {
            manager.resolveService(
                serviceInfo,
                object : NsdManager.ResolveListener {
                    override fun onResolveFailed(info: NsdServiceInfo, errorCode: Int) {
                        finishResolveAndPumpNext(gen)
                    }

                    override fun onServiceResolved(resolved: NsdServiceInfo) {
                        val isCurrent = synchronized(lock) {
                            !disposed &&
                                gen == discoveryGeneration &&
                                activeDiscoveryListener != null
                        }
                        if (isCurrent) {
                            emitResolvedService(resolved, gen)
                        }
                        finishResolveAndPumpNext(gen)
                    }
                },
            )
        } catch (_: Exception) {
            finishResolveAndPumpNext(gen)
        }
    }

    private fun finishResolveAndPumpNext(gen: Long) {
        val next: NsdServiceInfo?
        synchronized(lock) {
            // Stale ResolveListener callback from a superseded discovery round
            // MUST NOT clobber the active round's `resolveInFlight` flag.
            if (gen != discoveryGeneration) {
                return
            }
            if (disposed || activeDiscoveryListener == null || pendingResolves.isEmpty()) {
                resolveInFlight = false
                next = null
            } else {
                next = pendingResolves.removeFirst()
            }
        }
        if (next != null) {
            resolveService(next, gen)
        }
    }

    private fun emitResolvedService(resolved: NsdServiceInfo, gen: Long) {
        @Suppress("DEPRECATION")
        val hostAddress = resolved.host?.hostAddress?.trim().orEmpty()
        val port = resolved.port
        if (hostAddress.isEmpty() || port <= 0 || port > 65535) return

        val txtMap = HashMap<String, String>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
            for ((key, valueBytes) in resolved.attributes) {
                if (key.isNullOrBlank()) continue
                val value = if (valueBytes != null) {
                    String(valueBytes, StandardCharsets.UTF_8).trim()
                } else {
                    ""
                }
                txtMap[key.trim()] = value
            }
        }
        val payload = mapOf(
            "serviceName" to (resolved.serviceName ?: ""),
            "host" to hostAddress,
            "port" to port,
            "txt" to txtMap,
        )
        val sink = synchronized(lock) {
            if (disposed || gen != discoveryGeneration) null else mdnsEventSink
        } ?: return
        mainHandler.post {
            val stillActive = synchronized(lock) {
                !disposed && gen == discoveryGeneration && mdnsEventSink === sink
            }
            if (!stillActive) return@post
            try {
                sink.success(payload)
            } catch (_: Exception) {
            }
        }
    }

    private fun stopNsdDiscoveryForGeneration(expectedGen: Long) {
        val listenerToStop: NsdManager.DiscoveryListener?
        val timeoutTask: Runnable?
        synchronized(lock) {
            if (expectedGen != discoveryGeneration) return
            discoveryGeneration += 1L
            listenerToStop = activeDiscoveryListener
            activeDiscoveryListener = null
            timeoutTask = discoveryTimeoutRunnable
            discoveryTimeoutRunnable = null
            pendingResolves.clear()
            resolveInFlight = false
        }
        finishStopNsd(listenerToStop, timeoutTask)
    }

    fun stopNsdDiscovery() {
        val listenerToStop: NsdManager.DiscoveryListener?
        val timeoutTask: Runnable?
        synchronized(lock) {
            discoveryGeneration += 1L
            listenerToStop = activeDiscoveryListener
            activeDiscoveryListener = null
            timeoutTask = discoveryTimeoutRunnable
            discoveryTimeoutRunnable = null
            pendingResolves.clear()
            resolveInFlight = false
        }
        finishStopNsd(listenerToStop, timeoutTask)
    }

    private fun finishStopNsd(
        listenerToStop: NsdManager.DiscoveryListener?,
        timeoutTask: Runnable?,
    ) {
        if (timeoutTask != null) {
            mainHandler.removeCallbacks(timeoutTask)
        }
        if (listenerToStop != null) {
            try {
                nsdManager?.stopServiceDiscovery(listenerToStop)
            } catch (_: Exception) {
                // Already stopped or listener not registered.
            }
        }
    }

    fun dispose() {
        synchronized(lock) {
            disposed = true
            networkEventSink = null
            mdnsEventSink = null
            lastEmittedNetworkKey = null
            unregisterNetworkCallbackLocked()
            releaseMulticastLockForceLocked()
        }
        stopNsdDiscovery()
    }
}
