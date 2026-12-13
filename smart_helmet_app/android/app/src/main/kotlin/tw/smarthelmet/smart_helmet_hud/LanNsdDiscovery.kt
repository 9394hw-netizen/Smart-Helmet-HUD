package tw.smarthelmet.smart_helmet_hud

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.net.Inet4Address
import java.nio.charset.StandardCharsets

/**
 * Android 原生 NsdManager 區網自動探索橋接（_smarthelmet._tcp.）
 * 與 iOS / macOS Bonjour 互通，且以串行佇列安全解析服務避免舊版 Android 並行 resolve 失敗。
 */
class LanNsdDiscovery(
    context: Context,
    messenger: BinaryMessenger,
) {
    companion object {
        const val CHANNEL_NAME = "tw.smarthelmet.hud/lan_discovery"
        private const val SERVICE_TYPE = "_smarthelmet._tcp."
    }

    private val appContext = context.applicationContext
    private val nsdManager = appContext.getSystemService(Context.NSD_SERVICE) as? NsdManager
    private val mainHandler = Handler(Looper.getMainLooper())
    private val channel = MethodChannel(messenger, CHANNEL_NAME)
    private val lock = Any()

    private var registrationListener: NsdManager.RegistrationListener? = null
    private var discoveryListener: NsdManager.DiscoveryListener? = null
    private var registeredServiceName: String? = null
    private var activeDeviceId: String = ""
    private var activeRoom: String = ""
    private val resolver = SerialResolver<NsdServiceInfo>(
        schedule = { mainHandler.postDelayed(it, 6000L) },
        unschedule = { mainHandler.removeCallbacks(it) },
        resolve = ::resolveOne,
        deliver = ::handleResolvedService,
    )

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "startDiscovery" -> {
                    val args = call.arguments as? Map<*, *>
                    val deviceId = args?.get("deviceId") as? String ?: ""
                    val room = args?.get("room") as? String ?: ""
                    val port = (args?.get("port") as? Number)?.toInt() ?: 0
                    val platform = args?.get("platform") as? String ?: "android"
                    if (deviceId.isEmpty() || room.isEmpty() || port !in 1..65535) {
                        result.success(false)
                    } else {
                        startDiscovery(deviceId, room, port, platform)
                        result.success(true)
                    }
                }

                "stopDiscovery" -> {
                    stopDiscovery()
                    result.success(true)
                }

                else -> result.notImplemented()
            }
        }
    }

    fun startDiscovery(deviceId: String, room: String, port: Int, platform: String) {
        val manager = nsdManager ?: return
        stopDiscovery()
        synchronized(lock) {
            activeDeviceId = deviceId
            activeRoom = room
        }

        val safePrefix = deviceId.replace(Regex("[^A-Za-z0-9_-]"), "").take(24)
        val serviceName = "sh-$safePrefix-${room.take(6)}"
        val serviceInfo = NsdServiceInfo().apply {
            this.serviceName = serviceName
            this.serviceType = SERVICE_TYPE
            this.port = port
            setAttribute("id", deviceId)
            setAttribute("room", room)
            setAttribute("v", "2")
            setAttribute("pf", platform)
        }

        val regListener = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(info: NsdServiceInfo) {
                synchronized(lock) {
                    if (registrationListener === this) registeredServiceName = info.serviceName
                }
            }

            override fun onRegistrationFailed(info: NsdServiceInfo, errorCode: Int) {
                synchronized(lock) {
                    if (registrationListener === this) {
                        registrationListener = null
                    }
                }
            }

            override fun onServiceUnregistered(info: NsdServiceInfo) {}
            override fun onUnregistrationFailed(info: NsdServiceInfo, errorCode: Int) {}
        }

        val discListener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(regType: String) {}

            override fun onServiceFound(service: NsdServiceInfo) {
                if (!service.serviceType.contains("_smarthelmet._tcp")) return
                mainHandler.post {
                    synchronized(lock) {
                        if (discoveryListener !== this || activeRoom.isEmpty()) return@post
                        if (service.serviceName == registeredServiceName ||
                            service.serviceName == serviceName
                        ) return@post
                    }
                    resolver.enqueue(service)
                }
            }

            override fun onServiceLost(service: NsdServiceInfo) {}

            override fun onDiscoveryStopped(serviceType: String) {}

            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                synchronized(lock) {
                    if (discoveryListener === this) discoveryListener = null
                }
            }

            // 停止失敗時不可在回呼無限重試，該輪監聽器已失效。
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
        }

        synchronized(lock) {
            registrationListener = regListener
            discoveryListener = discListener
        }
        try {
            manager.registerService(serviceInfo, NsdManager.PROTOCOL_DNS_SD, regListener)
        } catch (_: Exception) {
            synchronized(lock) { registrationListener = null }
        }
        try {
            manager.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, discListener)
        } catch (_: Exception) {
            synchronized(lock) { discoveryListener = null }
        }
    }

    fun stopDiscovery() {
        val manager = nsdManager
        val reg: NsdManager.RegistrationListener?
        val disc: NsdManager.DiscoveryListener?
        synchronized(lock) {
            activeDeviceId = ""
            activeRoom = ""
            registeredServiceName = null
            resolver.clear()
            reg = registrationListener
            disc = discoveryListener
            registrationListener = null
            discoveryListener = null
        }
        if (manager != null) {
            if (disc != null) {
                try {
                    manager.stopServiceDiscovery(disc)
                } catch (_: Exception) {
                }
            }
            if (reg != null) {
                try {
                    manager.unregisterService(reg)
                } catch (_: Exception) {
                }
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun resolveOne(info: NsdServiceInfo, done: (NsdServiceInfo?) -> Unit): () -> Unit {
        val manager = checkNotNull(nsdManager)
        val listener = object : NsdManager.ResolveListener {
            override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                mainHandler.post { done(null) }
            }

            override fun onServiceResolved(serviceInfo: NsdServiceInfo) {
                mainHandler.post { done(serviceInfo) }
            }
        }
        manager.resolveService(info, listener)
        return {
            if (Build.VERSION.SDK_INT >= 34) {
                runCatching { manager.stopServiceResolution(listener) }
            }
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        stopDiscovery()
    }

    @Suppress("DEPRECATION")
    private fun handleResolvedService(info: NsdServiceInfo) {
        val expectedRoom: String
        val myDeviceId: String
        synchronized(lock) {
            expectedRoom = activeRoom
            myDeviceId = activeDeviceId
        }
        if (expectedRoom.isEmpty()) return
        val attrs = info.attributes ?: return
        val peerId = attrs["id"]?.let { String(it, StandardCharsets.UTF_8) } ?: return
        val room = attrs["room"]?.let { String(it, StandardCharsets.UTF_8) } ?: return
        if (peerId.isEmpty() || peerId == myDeviceId || room != expectedRoom) return
        val port = info.port
        if (port !in 1..65535) return

        val ipv4 = extractIpv4Address(info) ?: return
        channel.invokeMethod(
            "onPeerDiscovered",
            mapOf(
                "deviceId" to peerId,
                "host" to ipv4,
                "port" to port,
                "room" to room,
            ),
        )
    }

    @Suppress("DEPRECATION")
    private fun extractIpv4Address(info: NsdServiceInfo): String? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            for (addr in info.hostAddresses) {
                if (addr is Inet4Address && !addr.isLoopbackAddress && !addr.isLinkLocalAddress) {
                    val text = addr.hostAddress
                    if (!text.isNullOrEmpty()) return text
                }
            }
        }
        val legacy = info.host
        if (legacy is Inet4Address && !legacy.isLoopbackAddress && !legacy.isLinkLocalAddress) {
            val text = legacy.hostAddress
            if (!text.isNullOrEmpty()) return text
        }
        return null
    }
}
