package com.local.macmirror

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Handler
import android.os.Looper
import java.net.Inet4Address
import java.util.concurrent.ConcurrentHashMap

data class DiscoveredMac(
    val serviceName: String,
    val host: String,
    val port: Int
)

/**
 * Discovers Macs advertising `_macmirror._tcp.` via Android NsdManager (mDNS/Bonjour).
 */
class MacDiscovery(
    context: Context,
    private val onUpdated: (List<DiscoveredMac>) -> Unit
) {
    companion object {
        private const val SERVICE_TYPE = "_macmirror._tcp."
    }

    private val nsdManager = context.getSystemService(Context.NSD_SERVICE) as NsdManager
    private val wifiManager = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
    private val mainHandler = Handler(Looper.getMainLooper())
    private val found = ConcurrentHashMap<String, DiscoveredMac>()

    private var multicastLock: WifiManager.MulticastLock? = null
    private var discoveryListener: NsdManager.DiscoveryListener? = null

    fun start() {
        stop()
        try {
            multicastLock = wifiManager?.createMulticastLock("MacMirrorDiscovery")?.apply {
                setReferenceCounted(true)
                acquire()
            }
        } catch (_: Exception) {
        }

        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(regType: String) {}

            override fun onServiceFound(service: NsdServiceInfo) {
                if (!service.serviceType.contains("_macmirror")) return
                resolveService(service)
            }

            override fun onServiceLost(service: NsdServiceInfo) {
                found.remove(service.serviceName)
                publish()
            }

            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
        }

        discoveryListener = listener
        try {
            nsdManager.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, listener)
        } catch (_: Exception) {
        }
    }

    fun stop() {
        discoveryListener?.let {
            try {
                nsdManager.stopServiceDiscovery(it)
            } catch (_: Exception) {
            }
        }
        discoveryListener = null
        found.clear()
        try {
            if (multicastLock?.isHeld == true) {
                multicastLock?.release()
            }
        } catch (_: Exception) {
        }
        multicastLock = null
    }

    @Suppress("DEPRECATION")
    private fun resolveService(serviceInfo: NsdServiceInfo) {
        try {
            nsdManager.resolveService(serviceInfo, object : NsdManager.ResolveListener {
                override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {}

                override fun onServiceResolved(resolved: NsdServiceInfo) {
                    val hostAddr = resolved.host?.let { addr ->
                        if (addr is Inet4Address) addr.hostAddress else addr.hostAddress
                    } ?: return
                    val cleanHost = hostAddr.substringBefore('%')
                    val item = DiscoveredMac(
                        serviceName = resolved.serviceName,
                        host = cleanHost,
                        port = resolved.port
                    )
                    found[resolved.serviceName] = item
                    publish()
                }
            })
        } catch (_: Exception) {
        }
    }

    private fun publish() {
        val snapshot = found.values.sortedBy { it.serviceName }
        mainHandler.post { onUpdated(snapshot) }
    }
}
