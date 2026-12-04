package com.clawbridge.mobile.net

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import com.clawbridge.mobile.data.AppSettings
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.serialization.json.JsonObject
import java.util.UUID

enum class ConnectionMode(val wireValue: String, val displayLabel: String) {
    LAN("lan", "内网直连"),
    WAN("wan", "外网中继");

    companion object {
        fun fromWire(raw: String?): ConnectionMode =
            if (raw?.trim()?.equals("lan", ignoreCase = true) == true) LAN else WAN
    }
}

enum class NetworkBearerKind(val shortLabel: String) {
    WIFI("Wi-Fi"),
    ETHERNET("有线网络"),
    CELLULAR("5G/4G"),
    NONE("无网络"),
    OTHER("在线网络");

    val isLocalLanCapable: Boolean
        get() = this == WIFI || this == ETHERNET
}

data class PhysicalNetworkSnapshot(
    val kind: NetworkBearerKind,
    val networkKey: String,
    val displayLabel: String,
)

object PhysicalNetworkDetector {
    /**
     * Detects the real physical network bearer (Wi-Fi / Ethernet / 5G·4G Cellular) even when a
     * TUN/VPN client (such as Clash / Sing-box / v2rayNG) is active as `activeNetwork`.
     */
    fun detect(context: Context): PhysicalNetworkSnapshot {
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            ?: return PhysicalNetworkSnapshot(NetworkBearerKind.OTHER, "unknown", "未知网络")

        val active = cm.activeNetwork
            ?: return PhysicalNetworkSnapshot(NetworkBearerKind.NONE, "none", "无网络")
        val activeCaps = cm.getNetworkCapabilities(active)
            ?: return PhysicalNetworkSnapshot(NetworkBearerKind.NONE, "none", "无网络")

        // Direct check on active network first
        classifySingle(active.networkHandle, activeCaps)?.let { return it }

        // If activeNetwork is a VPN tunnel without underlying transport bits exposed, inspect non-VPN networks
        if (activeCaps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) {
            @Suppress("DEPRECATION")
            val candidates = runCatching { cm.allNetworks.toList() }.getOrDefault(emptyList())
            var cellularFallback: PhysicalNetworkSnapshot? = null
            for (net in candidates) {
                val nc = cm.getNetworkCapabilities(net) ?: continue
                if (nc.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) continue
                if (!nc.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
                    !nc.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) &&
                    !nc.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
                ) continue

                val snap = classifySingle(net.networkHandle, nc) ?: continue
                if (snap.kind.isLocalLanCapable) {
                    return snap
                }
                if (snap.kind == NetworkBearerKind.CELLULAR && cellularFallback == null) {
                    cellularFallback = snap
                }
            }
            if (cellularFallback != null) return cellularFallback
        }

        return PhysicalNetworkSnapshot(
            kind = NetworkBearerKind.OTHER,
            networkKey = "other:${active.networkHandle}",
            displayLabel = "在线网络"
        )
    }

    internal fun classifyCapabilities(
        networkHandle: Long,
        hasWifi: Boolean,
        hasEthernet: Boolean,
        hasCellular: Boolean,
    ): PhysicalNetworkSnapshot? = when {
        hasWifi -> PhysicalNetworkSnapshot(
            kind = NetworkBearerKind.WIFI,
            networkKey = "wifi:$networkHandle",
            displayLabel = "Wi-Fi"
        )
        hasEthernet -> PhysicalNetworkSnapshot(
            kind = NetworkBearerKind.ETHERNET,
            networkKey = "eth:$networkHandle",
            displayLabel = "有线局域网"
        )
        hasCellular -> PhysicalNetworkSnapshot(
            kind = NetworkBearerKind.CELLULAR,
            networkKey = "cell:$networkHandle",
            displayLabel = "5G/4G 移动网"
        )
        else -> null
    }

    private fun classifySingle(handle: Long, caps: NetworkCapabilities): PhysicalNetworkSnapshot? =
        classifyCapabilities(
            networkHandle = handle,
            hasWifi = caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI),
            hasEthernet = caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET),
            hasCellular = caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR),
        )
}

enum class SocketStatus {
    DISCONNECTED,
    CONNECTING,
    CONNECTED,
    ERROR
}

data class ConnectionUiState(
    val connectionMode: ConnectionMode = ConnectionMode.WAN,
    val socketStatus: SocketStatus = SocketStatus.DISCONNECTED,
    val relayUrl: String = AppSettings.DEFAULT_RELAY_URL,
    val paired: Boolean = false,
    val desktopOnline: Boolean = false,
    val latencyMs: Long? = null,
    val networkTypeLabel: String = "检测中",
    val physicalNetworkKind: NetworkBearerKind = NetworkBearerKind.OTHER,
    val autoNetworkSwitch: Boolean = true,
    val autoSwitchPausedOnCurrentNet: Boolean = false,
    val protocolError: String? = null,
    val lastError: String? = null,
    val pairingBusy: Boolean = false,
    val pairingError: String? = null,
    val pairingSuccessHint: Boolean = false,
    // LAN Direct specific presentation fields
    val lanConnectedHost: String = "",
    val lanKnownIp: String = "",
    val lanManualHost: String = "",
    val lanDiscoveredDeviceName: String = "",
    val lanPairedDeviceName: String = "",
    val lanDiscoveryFailed: Boolean = false,
    val lanServerOffSuspected: Boolean = false,
    val modeSwitchingHint: String? = null,
)

data class RelayFrame(
    val type: String,
    val reqId: String,
    val ts: Long,
    val payload: JsonObject
)

/**
 * Transport-agnostic client contract consumed by `MonitorRepository`, `NotificationCenter`,
 * `RelayForegroundService`, and Compose UI screens.
 *
 * Implementations:
 *   - `RelayTransport`: WAN WSS Relay (`wss://...`)
 *   - `LanTransport`: LAN Direct WebSocket (`ws://<ip>:<lanPort>`) + UDP 18792 discovery
 *   - `RelaySocketClient` (Dual-Mode Coordinator): single-active-mode facade switching cleanly between them
 */
interface ConnectionTransport {
    val uiState: StateFlow<ConnectionUiState>
    val incomingFrames: SharedFlow<RelayFrame>

    fun start()
    fun stop()
    fun reconnectNow()
    fun sendPingNow()
    fun pulseFromDoze()
    fun onForegroundResume() {
        pulseFromDoze()
    }
    fun submitPairingCode(code: String)
    fun unpairAndReset()
    fun sendEnvelope(
        type: String,
        payload: JsonObject,
        reqId: String = UUID.randomUUID().toString()
    ): Boolean
}
