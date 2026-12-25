package com.whatmash.app

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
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
import android.os.StatFs
import androidx.annotation.RequiresApi
import androidx.core.content.ContextCompat
import java.net.Inet4Address
import java.net.Inet6Address
import java.net.InetAddress
import java.security.MessageDigest
import java.util.ArrayDeque
import java.util.Locale
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * Bounded LAN update discovery manager using Android [NsdManager].
 *
 * Security & privacy properties:
 * - No continuous background scanning: discovery stops automatically on timeout,
 *   on the first matching resolved service, or when [stopDiscovery] is called.
 * - [WifiManager.MulticastLock] is acquired strictly during active discovery and
 *   always released on timeout, cancellation, error, or completion.
 * - Resolved host addresses are strictly restricted to RFC-1918 IPv4 or IPv6
 *   link-local/ULA addresses; public IPs are always rejected.
 * - Wi-Fi fingerprinting hashes network handle and link properties only (no SSID,
 *   BSSID, or location permissions required).
 */
class LanDiscoveryManager(
    context: Context,
    private val onEvent: (Map<String, Any?>) -> Unit
) {
    private val appContext = context.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())
    private val nsdManager: NsdManager? =
        appContext.getSystemService(Context.NSD_SERVICE) as? NsdManager
    private val wifiManager: WifiManager? =
        appContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
    private val connectivityManager: ConnectivityManager? =
        appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager

    private val lock = Any()

    @Volatile
    private var disposed = false

    private var resolveExecutor: ExecutorService? = null
    private var multicastLock: WifiManager.MulticastLock? = null
    private var discoveryListener: NsdManager.DiscoveryListener? = null
    private var timeoutRunnable: Runnable? = null

    private var isDiscovering = false
    private var foundAny = false
    private var discoveryGeneration = 0L

    // API 24-33 single-flight resolution state
    private var isResolving = false
    private val pendingResolveQueue = ArrayDeque<NsdServiceInfo>()
    private val queuedServiceNames = mutableSetOf<String>()

    // API 34+ active service info callbacks to unregister cleanly
    private val activeServiceInfoCallbacks = mutableListOf<Any>()

    // Wi-Fi connectivity monitoring state (active only while Flutter listens on update_events)
    private var wifiCallback: ConnectivityManager.NetworkCallback? = null
    private val activeWifiNetworks = mutableSetOf<Network>()
    private var lastWifiConnected: Boolean? = null
    private var lastWifiFingerprint: String? = null

    fun startDiscovery(timeoutMs: Long = DEFAULT_TIMEOUT_MS): Boolean {
        val boundedTimeout = timeoutMs.coerceIn(MIN_TIMEOUT_MS, MAX_TIMEOUT_MS)

        synchronized(lock) {
            if (disposed) return false
        }

        // Stop any prior discovery session cleanly before starting a new one.
        stopDiscovery(emitFinished = false)

        val manager = nsdManager
        if (manager == null || !isOnWifi(appContext) || !isLocalNetworkPermissionGranted(appContext)) {
            emitEvent(
                mapOf(
                    "type" to EVENT_DISCOVERY_FINISHED,
                    "found" to false
                )
            )
            return false
        }

        val sessionId: Long
        val listener: NsdManager.DiscoveryListener
        val timeoutTask: Runnable

        synchronized(lock) {
            if (disposed) return false

            acquireMulticastLockLocked()

            sessionId = ++discoveryGeneration
            isDiscovering = true
            foundAny = false
            isResolving = false
            pendingResolveQueue.clear()
            queuedServiceNames.clear()

            listener = createDiscoveryListener(sessionId)
            discoveryListener = listener

            timeoutTask = Runnable {
                handleDiscoveryTimeout(sessionId)
            }
            timeoutRunnable = timeoutTask
        }

        mainHandler.postDelayed(timeoutTask, boundedTimeout)

        return try {
            manager.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, listener)
            true
        } catch (_: Exception) {
            finishDiscoverySession(sessionId, emitFinished = true, foundOverride = false)
            false
        }
    }

    fun stopDiscovery(emitFinished: Boolean = false) {
        val shouldEmit: Boolean
        val found: Boolean
        val listenerToStop: NsdManager.DiscoveryListener?
        val callbacksToUnregister: List<Any>
        val timeoutToCancel: Runnable?

        synchronized(lock) {
            if (!isDiscovering && discoveryListener == null && multicastLock == null) {
                return
            }

            shouldEmit = emitFinished && isDiscovering
            found = foundAny
            discoveryGeneration++
            isDiscovering = false
            isResolving = false
            pendingResolveQueue.clear()
            queuedServiceNames.clear()

            listenerToStop = discoveryListener
            discoveryListener = null

            callbacksToUnregister = ArrayList(activeServiceInfoCallbacks)
            activeServiceInfoCallbacks.clear()

            timeoutToCancel = timeoutRunnable
            timeoutRunnable = null

            releaseMulticastLockLocked()
        }

        timeoutToCancel?.let { mainHandler.removeCallbacks(it) }
        unregisterCallbacksSafely(callbacksToUnregister)
        stopServiceDiscoverySafely(listenerToStop)

        if (shouldEmit) {
            emitEvent(
                mapOf(
                    "type" to EVENT_DISCOVERY_FINISHED,
                    "found" to found
                )
            )
        }
    }

    fun startWifiMonitoring() {
        val cm = connectivityManager ?: return
        stopWifiMonitoring()

        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                handleWifiNetworkUpdate(cm, network, available = true)
            }

            override fun onCapabilitiesChanged(
                network: Network,
                networkCapabilities: NetworkCapabilities
            ) {
                val isWifi = networkCapabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
                handleWifiNetworkUpdate(cm, network, available = isWifi)
            }

            override fun onLinkPropertiesChanged(
                network: Network,
                linkProperties: LinkProperties
            ) {
                val caps = try {
                    cm.getNetworkCapabilities(network)
                } catch (_: Exception) {
                    null
                }
                if (caps?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true) {
                    handleWifiNetworkUpdate(
                        cm = cm,
                        network = network,
                        available = true,
                        linkPropertiesOverride = linkProperties
                    )
                }
            }

            override fun onLost(network: Network) {
                handleWifiNetworkUpdate(cm, network, available = false)
            }
        }

        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .build()

        synchronized(lock) {
            if (disposed) return
            activeWifiNetworks.clear()
            lastWifiConnected = null
            lastWifiFingerprint = null
            wifiCallback = callback
        }

        try {
            cm.registerNetworkCallback(request, callback)
        } catch (_: Exception) {
            synchronized(lock) {
                if (wifiCallback === callback) {
                    wifiCallback = null
                }
            }
        }
    }

    fun stopWifiMonitoring() {
        val cm = connectivityManager
        val callbackToUnregister: ConnectivityManager.NetworkCallback?
        synchronized(lock) {
            callbackToUnregister = wifiCallback
            wifiCallback = null
            activeWifiNetworks.clear()
            lastWifiConnected = null
            lastWifiFingerprint = null
        }

        if (cm != null && callbackToUnregister != null) {
            try {
                cm.unregisterNetworkCallback(callbackToUnregister)
            } catch (_: IllegalArgumentException) {
                // Already unregistered.
            } catch (_: Exception) {
                // Ignore defensive unregister errors.
            }
        }
    }

    fun dispose() {
        synchronized(lock) {
            disposed = true
        }
        stopWifiMonitoring()
        stopDiscovery(emitFinished = false)

        val executorToShutdown: ExecutorService?
        synchronized(lock) {
            executorToShutdown = resolveExecutor
            resolveExecutor = null
        }
        executorToShutdown?.shutdownNow()
    }

    private fun handleWifiNetworkUpdate(
        cm: ConnectivityManager,
        network: Network,
        available: Boolean,
        linkPropertiesOverride: LinkProperties? = null
    ) {
        val connected: Boolean
        val fingerprint: String?
        val shouldEmit: Boolean

        synchronized(lock) {
            if (disposed || wifiCallback == null) return

            if (available) {
                activeWifiNetworks.add(network)
            } else {
                activeWifiNetworks.remove(network)
            }

            val currentNetwork = when {
                available -> network
                else -> activeWifiNetworks.lastOrNull()
            }

            connected = currentNetwork != null
            fingerprint = if (currentNetwork != null) {
                val props = if (currentNetwork == network && linkPropertiesOverride != null) {
                    linkPropertiesOverride
                } else {
                    try {
                        cm.getLinkProperties(currentNetwork)
                    } catch (_: Exception) {
                        null
                    }
                }
                if (props != null) {
                    computeFingerprint(currentNetwork, props)
                } else {
                    null
                }
            } else {
                null
            }

            shouldEmit = connected != lastWifiConnected || fingerprint != lastWifiFingerprint
            lastWifiConnected = connected
            lastWifiFingerprint = fingerprint
        }

        if (shouldEmit) {
            emitEvent(
                mapOf(
                    "type" to EVENT_WIFI_CHANGED,
                    "connected" to connected,
                    "fingerprint" to fingerprint
                )
            )
        }
    }

    private fun createDiscoveryListener(sessionId: Long): NsdManager.DiscoveryListener =
        object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(serviceType: String) {
                // Bounded discovery is running.
            }

            override fun onServiceFound(serviceInfo: NsdServiceInfo) {
                val normalizedType = serviceInfo.serviceType?.trimEnd('.') ?: ""
                if (normalizedType != NORMALIZED_SERVICE_TYPE) {
                    return
                }
                synchronized(lock) {
                    if (disposed || !isDiscovering || sessionId != discoveryGeneration) {
                        return
                    }
                }
                resolveCandidate(serviceInfo, sessionId)
            }

            override fun onServiceLost(serviceInfo: NsdServiceInfo) {
                // No-op: bounded discovery stops on timeout or first match.
            }

            override fun onDiscoveryStopped(serviceType: String) {
                finishDiscoverySession(sessionId, emitFinished = true)
            }

            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                finishDiscoverySession(sessionId, emitFinished = true, foundOverride = false)
            }

            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {
                finishDiscoverySession(sessionId, emitFinished = true)
            }
        }

    private fun resolveCandidate(serviceInfo: NsdServiceInfo, sessionId: Long) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            resolveWithServiceInfoCallback(serviceInfo, sessionId)
        } else {
            enqueueLegacyResolve(serviceInfo, sessionId)
        }
    }

    @RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
    private fun resolveWithServiceInfoCallback(serviceInfo: NsdServiceInfo, sessionId: Long) {
        val manager = nsdManager ?: return
        val executor = getOrCreateResolveExecutor() ?: return

        lateinit var callback: NsdManager.ServiceInfoCallback
        callback = object : NsdManager.ServiceInfoCallback {
            override fun onServiceInfoCallbackRegistrationFailed(errorCode: Int) {
                removeAndUnregisterCallback(callback)
            }

            override fun onServiceUpdated(updatedInfo: NsdServiceInfo) {
                val handled = handleResolvedService(updatedInfo, sessionId)
                if (handled) {
                    removeAndUnregisterCallback(callback)
                }
            }

            override fun onServiceLost() {
                // Ignore transient loss while waiting for matching service.
            }

            override fun onServiceInfoCallbackUnregistered() {
                synchronized(lock) {
                    activeServiceInfoCallbacks.remove(callback)
                }
            }
        }

        synchronized(lock) {
            if (disposed || !isDiscovering || sessionId != discoveryGeneration) {
                return
            }
            activeServiceInfoCallbacks.add(callback)
        }

        try {
            manager.registerServiceInfoCallback(serviceInfo, executor, callback)
        } catch (_: Exception) {
            synchronized(lock) {
                activeServiceInfoCallbacks.remove(callback)
            }
        }
    }

    @RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
    private fun removeAndUnregisterCallback(callback: NsdManager.ServiceInfoCallback) {
        synchronized(lock) {
            activeServiceInfoCallbacks.remove(callback)
        }
        try {
            nsdManager?.unregisterServiceInfoCallback(callback)
        } catch (_: Exception) {
            // Already unregistered.
        }
    }

    private fun enqueueLegacyResolve(serviceInfo: NsdServiceInfo, sessionId: Long) {
        val nextToResolve: NsdServiceInfo?
        synchronized(lock) {
            if (disposed || !isDiscovering || sessionId != discoveryGeneration) {
                return
            }
            val key = serviceInfo.serviceName ?: ""
            if (key.isNotEmpty() && !queuedServiceNames.add(key)) {
                return
            }
            pendingResolveQueue.addLast(serviceInfo)
            if (isResolving) {
                return
            }
            nextToResolve = pendingResolveQueue.pollFirst()
            isResolving = nextToResolve != null
        }

        if (nextToResolve != null) {
            startLegacyResolve(nextToResolve, sessionId)
        }
    }

    @Suppress("DEPRECATION")
    private fun startLegacyResolve(serviceInfo: NsdServiceInfo, sessionId: Long) {
        val manager = nsdManager ?: return
        val resolveListener = object : NsdManager.ResolveListener {
            override fun onResolveFailed(info: NsdServiceInfo, errorCode: Int) {
                continueLegacyResolveQueue(sessionId)
            }

            override fun onServiceResolved(info: NsdServiceInfo) {
                val matched = handleResolvedService(info, sessionId)
                if (!matched) {
                    continueLegacyResolveQueue(sessionId)
                }
            }
        }

        try {
            manager.resolveService(serviceInfo, resolveListener)
        } catch (_: Exception) {
            continueLegacyResolveQueue(sessionId)
        }
    }

    private fun continueLegacyResolveQueue(sessionId: Long) {
        val nextToResolve: NsdServiceInfo?
        synchronized(lock) {
            if (disposed || !isDiscovering || sessionId != discoveryGeneration) {
                isResolving = false
                return
            }
            nextToResolve = pendingResolveQueue.pollFirst()
            isResolving = nextToResolve != null
        }

        if (nextToResolve != null) {
            startLegacyResolve(nextToResolve, sessionId)
        }
    }

    private fun handleResolvedService(info: NsdServiceInfo, sessionId: Long): Boolean {
        synchronized(lock) {
            if (disposed || !isDiscovering || sessionId != discoveryGeneration) {
                return false
            }
        }

        val port = info.port
        if (port !in 1..65535) {
            return false
        }

        val hostAddress = selectPrivateLanHost(info) ?: return false

        val attrs = try {
            info.attributes ?: emptyMap()
        } catch (_: Exception) {
            emptyMap()
        }

        val packageId = readTxtAttribute(attrs, "pkg")
        if (packageId != null && packageId != appContext.packageName) {
            return false
        }

        val channel = readTxtAttribute(attrs, "channel")
        val protocol = readTxtAttribute(attrs, "proto") ?: "https"
        val certPinSha256 = readTxtAttribute(attrs, "cert_sha256")?.lowercase(Locale.ROOT)
        val versionCode = readTxtAttribute(attrs, "vcode")?.toLongOrNull()
        val versionName = readTxtAttribute(attrs, "vname")

        val shouldStopAndEmit: Boolean
        synchronized(lock) {
            if (disposed || !isDiscovering || sessionId != discoveryGeneration) {
                return false
            }
            foundAny = true
            shouldStopAndEmit = true
        }

        if (shouldStopAndEmit) {
            emitEvent(
                mapOf(
                    "type" to EVENT_SERVER_DISCOVERED,
                    "serviceName" to (info.serviceName ?: ""),
                    "host" to hostAddress,
                    "port" to port,
                    "protocol" to protocol,
                    "packageId" to packageId,
                    "channel" to channel,
                    "certPinSha256" to certPinSha256,
                    "versionCode" to versionCode,
                    "versionName" to versionName
                )
            )
            // Stop automatically on first resolved matching service.
            finishDiscoverySession(sessionId, emitFinished = true, foundOverride = true)
            return true
        }

        return false
    }

    private fun selectPrivateLanHost(info: NsdServiceInfo): String? {
        val candidates: List<InetAddress> = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            info.hostAddresses
        } else {
            @Suppress("DEPRECATION")
            listOfNotNull(info.host)
        }

        val privateAddresses = candidates.filter { isPrivateLanAddress(it) }
        if (privateAddresses.isEmpty()) {
            return null
        }

        // Prefer RFC-1918 IPv4 when both IPv4 and IPv6 are available.
        val chosen = privateAddresses.firstOrNull { it is Inet4Address } ?: privateAddresses.first()
        val rawHost = chosen.hostAddress ?: return null
        return if (chosen is Inet6Address) {
            rawHost.substringBefore('%')
        } else {
            rawHost
        }
    }

    private fun handleDiscoveryTimeout(sessionId: Long) {
        finishDiscoverySession(sessionId, emitFinished = true)
    }

    private fun finishDiscoverySession(
        sessionId: Long,
        emitFinished: Boolean,
        foundOverride: Boolean? = null
    ) {
        val shouldEmit: Boolean
        val found: Boolean
        val listenerToStop: NsdManager.DiscoveryListener?
        val callbacksToUnregister: List<Any>
        val timeoutToCancel: Runnable?

        synchronized(lock) {
            if (!isDiscovering || sessionId != discoveryGeneration) {
                return
            }

            shouldEmit = emitFinished
            found = foundOverride ?: foundAny
            discoveryGeneration++
            isDiscovering = false
            isResolving = false
            pendingResolveQueue.clear()
            queuedServiceNames.clear()

            listenerToStop = discoveryListener
            discoveryListener = null

            callbacksToUnregister = ArrayList(activeServiceInfoCallbacks)
            activeServiceInfoCallbacks.clear()

            timeoutToCancel = timeoutRunnable
            timeoutRunnable = null

            releaseMulticastLockLocked()
        }

        timeoutToCancel?.let { mainHandler.removeCallbacks(it) }
        unregisterCallbacksSafely(callbacksToUnregister)
        stopServiceDiscoverySafely(listenerToStop)

        if (shouldEmit) {
            emitEvent(
                mapOf(
                    "type" to EVENT_DISCOVERY_FINISHED,
                    "found" to found
                )
            )
        }
    }

    private fun stopServiceDiscoverySafely(listener: NsdManager.DiscoveryListener?) {
        if (listener == null) return
        try {
            nsdManager?.stopServiceDiscovery(listener)
        } catch (_: IllegalArgumentException) {
            // Already stopped or listener not registered.
        } catch (_: Exception) {
            // Defensive cleanup.
        }
    }

    private fun unregisterCallbacksSafely(callbacks: List<Any>) {
        if (callbacks.isEmpty()) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val manager = nsdManager ?: return
            for (cb in callbacks) {
                if (cb is NsdManager.ServiceInfoCallback) {
                    try {
                        manager.unregisterServiceInfoCallback(cb)
                    } catch (_: Exception) {
                        // Already unregistered.
                    }
                }
            }
        }
    }

    private fun acquireMulticastLockLocked() {
        releaseMulticastLockLocked()
        val wm = wifiManager ?: return
        try {
            val lock = wm.createMulticastLock(MULTICAST_LOCK_TAG).apply {
                setReferenceCounted(false)
                acquire()
            }
            multicastLock = lock
        } catch (_: Exception) {
            multicastLock = null
        }
    }

    private fun releaseMulticastLockLocked() {
        val lock = multicastLock ?: return
        multicastLock = null
        try {
            if (lock.isHeld) {
                lock.release()
            }
        } catch (_: Exception) {
            // Ignore release errors.
        }
    }

    private fun getOrCreateResolveExecutor(): ExecutorService? {
        synchronized(lock) {
            if (disposed) return null
            val existing = resolveExecutor
            if (existing != null && !existing.isShutdown) {
                return existing
            }
            return Executors.newSingleThreadExecutor { runnable ->
                Thread(runnable, "WhatMashNsdResolve").apply { isDaemon = true }
            }.also { resolveExecutor = it }
        }
    }

    private fun emitEvent(event: Map<String, Any?>) {
        onEvent(event)
    }

    private fun readTxtAttribute(attrs: Map<String, ByteArray?>, key: String): String? {
        val raw = attrs[key] ?: return null
        val value = String(raw, Charsets.UTF_8).trim()
        return value.takeIf { it.isNotEmpty() }
    }

    companion object {
        const val SERVICE_TYPE = "_whatmash-update._tcp."
        private const val NORMALIZED_SERVICE_TYPE = "_whatmash-update._tcp"
        const val DEFAULT_TIMEOUT_MS = 10_000L
        private const val MIN_TIMEOUT_MS = 1_000L
        private const val MAX_TIMEOUT_MS = 60_000L
        private const val MULTICAST_LOCK_TAG = "WhatMashLanDiscovery"

        private const val EVENT_SERVER_DISCOVERED = "server_discovered"
        private const val EVENT_DISCOVERY_FINISHED = "discovery_finished"
        private const val EVENT_WIFI_CHANGED = "wifi_changed"

        /**
         * Returns `true` strictly for RFC-1918 IPv4 (`10/8`, `172.16/12`, `192.168/16`)
         * or IPv6 link-local (`fe80::/10`) / ULA (`fc00::/7`) addresses.
         * IPv4-mapped IPv6 addresses (`::ffff:a.b.c.d`) are checked against RFC-1918.
         * All public, loopback, unspecified, and multicast addresses are rejected.
         */
        fun isPrivateLanAddress(address: InetAddress): Boolean {
            if (address.isAnyLocalAddress || address.isLoopbackAddress || address.isMulticastAddress) {
                return false
            }

            val bytes = address.address ?: return false
            return when (bytes.size) {
                4 -> isRfc1918Ipv4(bytes, offset = 0)
                16 -> {
                    if (isIpv4MappedIpv6(bytes)) {
                        isRfc1918Ipv4(bytes, offset = 12)
                    } else {
                        val b0 = bytes[0].toInt() and 0xFF
                        val b1 = bytes[1].toInt() and 0xFF
                        val isLinkLocal = b0 == 0xFE && (b1 and 0xC0) == 0x80
                        val isUla = (b0 and 0xFE) == 0xFC
                        isLinkLocal || isUla
                    }
                }
                else -> false
            }
        }

        private fun isRfc1918Ipv4(bytes: ByteArray, offset: Int): Boolean {
            val b0 = bytes[offset].toInt() and 0xFF
            val b1 = bytes[offset + 1].toInt() and 0xFF
            return b0 == 10 ||
                (b0 == 172 && b1 in 16..31) ||
                (b0 == 192 && b1 == 168)
        }

        private fun isIpv4MappedIpv6(bytes: ByteArray): Boolean {
            for (i in 0 until 10) {
                if (bytes[i] != 0.toByte()) return false
            }
            return (bytes[10].toInt() and 0xFF) == 0xFF &&
                (bytes[11].toInt() and 0xFF) == 0xFF
        }

        fun isOnWifi(context: Context): Boolean {
            val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                ?: return false
            val active = cm.activeNetwork ?: return false
            val caps = cm.getNetworkCapabilities(active) ?: return false
            return caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
        }

        /**
         * Returns a deterministic SHA-256 hash of the active Wi-Fi network handle and
         * link properties without requiring SSID/BSSID or any location permission.
         */
        fun getWifiNetworkFingerprint(context: Context): String? {
            val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                ?: return null
            val active = cm.activeNetwork ?: return null
            val caps = cm.getNetworkCapabilities(active) ?: return null
            if (!caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) {
                return null
            }
            val linkProperties = try {
                cm.getLinkProperties(active)
            } catch (_: Exception) {
                null
            } ?: return null

            return computeFingerprint(active, linkProperties)
        }

        private fun computeFingerprint(network: Network, linkProperties: LinkProperties): String {
            val addresses = linkProperties.linkAddresses
                .mapNotNull { la ->
                    val host = la.address?.hostAddress?.substringBefore('%') ?: return@mapNotNull null
                    "$host/${la.prefixLength}"
                }
                .sorted()
                .joinToString(",")

            val gateways = linkProperties.routes
                .mapNotNull { route -> route.gateway?.hostAddress?.substringBefore('%') }
                .filter { it.isNotEmpty() }
                .distinct()
                .sorted()
                .joinToString(",")

            val dns = linkProperties.dnsServers
                .mapNotNull { it.hostAddress?.substringBefore('%') }
                .sorted()
                .joinToString(",")

            val payload = listOf(
                "handle=${network.networkHandle}",
                "iface=${linkProperties.interfaceName ?: ""}",
                "addrs=$addresses",
                "gw=$gateways",
                "dns=$dns"
            ).joinToString("|")

            val digest = MessageDigest.getInstance("SHA-256")
                .digest(payload.toByteArray(Charsets.UTF_8))
            return digest.joinToString("") { "%02x".format(Locale.ROOT, it) }
        }

        fun getAvailableStorageBytes(context: Context): Long =
            try {
                StatFs(context.cacheDir.absolutePath).availableBytes
            } catch (_: Exception) {
                0L
            }

        fun isLocalNetworkPermissionGranted(context: Context): Boolean =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                ContextCompat.checkSelfPermission(
                    context,
                    Manifest.permission.NEARBY_WIFI_DEVICES
                ) == PackageManager.PERMISSION_GRANTED
            } else {
                true
            }
    }
}
