package com.clawbridge.mobile.net

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.wifi.WifiManager
import android.os.Build
import android.os.PowerManager
import com.clawbridge.mobile.data.LanCredentialStore
import com.clawbridge.mobile.data.LanPairingSnapshot
import com.clawbridge.mobile.data.SettingsStore
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.BufferOverflow
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import okhttp3.Dns
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.InetAddress
import java.net.NetworkInterface
import java.net.Proxy
import java.net.SocketTimeoutException
import java.util.UUID
import java.util.concurrent.TimeUnit

data class DiscoveredBridgeEndpoint(
    val host: String,
    val port: Int,
    val deviceId: String = "",
    val deviceName: String = "",
)

/**
 * LAN Direct WebSocket Transport (`ws://<ip>:<lanPort>` + UDP 18792 Broadcast Discovery).
 *
 * Strictly obeys P4 & Iron Rules:
 *   - Uses `Proxy.NO_PROXY` + `Dns.SYSTEM` so mobile VPNs/proxies never hijack LAN traffic
 *   - Paired devices try known LAN IP first (fast path), then UDP broadcast discovery (`CLAWBRIDGE_DISCOVER v1`,
 *     3s timeout × up to 2 retries) to handle DHCP IP changes
 *   - Unpaired devices enter 6-digit LAN pairing guide and store issued `lanToken` in Android Keystore
 *   - When PC LAN mode is off or unreachable, transitions cleanly to `SocketStatus.ERROR` with explicit
 *     mismatch & manual-IP guidance — NEVER spins infinitely and NEVER silently falls back to WAN
 */
class LanTransport(
    context: Context,
    private val settingsStore: SettingsStore,
    private val lanCredentialStore: LanCredentialStore,
    private val discoveryUdpPort: Int = DEFAULT_DISCOVERY_UDP_PORT,
) : ConnectionTransport {

    companion object {
        const val PROTOCOL_VERSION = 1
        const val DEFAULT_DISCOVERY_UDP_PORT = 18792
        const val DISCOVER_MAGIC = "CLAWBRIDGE_DISCOVER v1"
        private const val DISCOVERY_TIMEOUT_MS = 3_000
        private const val DISCOVERY_MAX_RETRIES = 2
        private const val APP_PING_INTERVAL_MS = 15_000L
    }

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val json = Json { ignoreUnknownKeys = true }

    private val lanHttpClient: OkHttpClient = OkHttpClient.Builder()
        .proxy(Proxy.NO_PROXY)
        .dns(Dns.SYSTEM)
        .connectTimeout(2500, TimeUnit.MILLISECONDS)
        .readTimeout(0, TimeUnit.MILLISECONDS)
        .pingInterval(20, TimeUnit.SECONDS)
        .build()

    private val probeHttpClient: OkHttpClient = OkHttpClient.Builder()
        .proxy(Proxy.NO_PROXY)
        .dns(Dns.SYSTEM)
        .connectTimeout(1600, TimeUnit.MILLISECONDS)
        .readTimeout(1600, TimeUnit.MILLISECONDS)
        .build()

    private val fastProbeHttpClient: OkHttpClient = OkHttpClient.Builder()
        .proxy(Proxy.NO_PROXY)
        .dns(Dns.SYSTEM)
        .connectTimeout(1100, TimeUnit.MILLISECONDS)
        .readTimeout(1100, TimeUnit.MILLISECONDS)
        .build()

    private val _uiState = MutableStateFlow(buildInitialState())
    override val uiState: StateFlow<ConnectionUiState> = _uiState.asStateFlow()

    private val _incomingFrames = MutableSharedFlow<RelayFrame>(
        replay = 0,
        extraBufferCapacity = 512,
        onBufferOverflow = BufferOverflow.DROP_OLDEST
    )
    override val incomingFrames: SharedFlow<RelayFrame> = _incomingFrames.asSharedFlow()

    private var workerJob: Job? = null
    private var pingJob: Job? = null
    @Volatile private var activeSocket: WebSocket? = null
    @Volatile private var currentEndpoint: DiscoveredBridgeEndpoint? = null
    @Volatile private var lastRxAtMs: Long = 0L
    @Volatile private var lastConnectAttemptStartMs: Long = 0L
    @Volatile private var retryTrigger = CompletableDeferred<Unit>()
    @Volatile private var cachedWifiNetHandle: Long = -1L
    @Volatile private var cachedBoundWsClient: OkHttpClient? = null
    @Volatile private var cachedBoundProbeClient: OkHttpClient? = null
    @Volatile private var cachedBoundFastProbeClient: OkHttpClient? = null
    @Volatile private var running = false

    private enum class SocketExitKind {
        STOPPED,
        SERVER_EXPLICIT_OFF,
        AUTH_OR_RATE_REJECTED,
        PAIRING_RETRY,
        TRANSIENT_DROP,
    }

    private fun findLocalLanNetwork(): android.net.Network? {
        val cm = appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return null
        runCatching {
            val active = cm.activeNetwork
            if (active != null) {
                val caps = cm.getNetworkCapabilities(active)
                if (caps != null &&
                    !caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) &&
                    (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) || caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET))
                ) {
                    return active
                }
            }
            @Suppress("DEPRECATION")
            for (net in cm.allNetworks) {
                val caps = cm.getNetworkCapabilities(net) ?: continue
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) continue
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) || caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) {
                    return net
                }
            }
        }
        return null
    }

    private fun resolveLanClients(): Triple<OkHttpClient, OkHttpClient, OkHttpClient> {
        val wifiNet = findLocalLanNetwork()
        val sf = runCatching { wifiNet?.socketFactory }.getOrNull()
        if (wifiNet == null || sf == null) {
            return Triple(lanHttpClient, probeHttpClient, fastProbeHttpClient)
        }
        val handle = wifiNet.networkHandle
        val wsC = cachedBoundWsClient
        val prC = cachedBoundProbeClient
        val fpC = cachedBoundFastProbeClient
        if (cachedWifiNetHandle == handle && wsC != null && prC != null && fpC != null) {
            return Triple(wsC, prC, fpC)
        }
        val builtWs = lanHttpClient.newBuilder().socketFactory(sf).build()
        val builtPr = probeHttpClient.newBuilder().socketFactory(sf).build()
        val builtFp = fastProbeHttpClient.newBuilder().socketFactory(sf).build()
        cachedWifiNetHandle = handle
        cachedBoundWsClient = builtWs
        cachedBoundProbeClient = builtPr
        cachedBoundFastProbeClient = builtFp
        return Triple(builtWs, builtPr, builtFp)
    }

    private fun isDeviceInteractive(): Boolean {
        val pm = appContext.getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return true
        return runCatching { pm.isInteractive }.getOrDefault(true)
    }

    private fun buildInitialState(): ConnectionUiState {
        val snap = lanCredentialStore.getSnapshot()
        return ConnectionUiState(
            connectionMode = ConnectionMode.LAN,
            socketStatus = SocketStatus.DISCONNECTED,
            paired = snap.isPaired,
            lanKnownIp = snap.knownIp,
            lanManualHost = snap.manualHostOverride,
            lanPairedDeviceName = snap.bridgeDeviceName,
            networkTypeLabel = "局域网直连",
        )
    }

    override fun start() {
        running = true
        if (workerJob?.isActive == true && activeSocket != null) return
        launchConnectAttempt(preferManualOnly = false, fastAutoProbe = false)
    }

    /**
     * Fast Wi-Fi probe used when auto-switching onto a newly joined Wi-Fi network:
     * connects in ~100ms on Home Wi-Fi, and finishes probing in ~3s on outside public Wi-Fi
     * so `RelaySocketClient` can cleanly fall back to WAN Relay if the PC isn't on this LAN.
     */
    fun startAutoProbe() {
        running = true
        val old = activeSocket
        if (old != null && _uiState.value.socketStatus == SocketStatus.CONNECTED && _uiState.value.desktopOnline) {
            return
        }
        activeSocket = null
        runCatching { old?.cancel() }
        launchConnectAttempt(preferManualOnly = false, fastAutoProbe = true)
    }

    override fun stop() {
        running = false
        pingJob?.cancel()
        pingJob = null
        workerJob?.cancel()
        workerJob = null
        val old = activeSocket
        activeSocket = null
        runCatching { old?.close(1000, "switched_to_wan") }
        val snap = lanCredentialStore.getSnapshot()
        _uiState.update {
            it.copy(
                socketStatus = SocketStatus.DISCONNECTED,
                desktopOnline = false,
                pairingBusy = false,
                paired = snap.isPaired,
                lanKnownIp = snap.knownIp,
                lanManualHost = snap.manualHostOverride,
                lanPairedDeviceName = snap.bridgeDeviceName,
            )
        }
    }

    override fun reconnectNow() {
        if (!running) return
        val old = activeSocket
        activeSocket = null
        runCatching { old?.cancel() }
        if (!retryTrigger.isCompleted) {
            retryTrigger.complete(Unit)
        }
        launchConnectAttempt(preferManualOnly = false, fastAutoProbe = false)
    }

    private fun wakeOrReconnectImmediate() {
        if (!running) return
        if (!retryTrigger.isCompleted) {
            retryTrigger.complete(Unit)
        }
        val st = _uiState.value
        val activeJob = workerJob?.isActive == true
        val recentlyStarted = System.currentTimeMillis() - lastConnectAttemptStartMs < 1_200L
        if (!activeJob || st.socketStatus == SocketStatus.ERROR || (!recentlyStarted && activeSocket == null)) {
            reconnectNow()
        }
    }

    fun connectWithManualHost(rawInput: String) {
        val trimmed = rawInput.trim()
        val parsed = LanCredentialStore.parseHostAndPort(trimmed)
        if (parsed == null) {
            _uiState.update {
                it.copy(
                    socketStatus = SocketStatus.ERROR,
                    lastError = "请输入有效的局域网 IP 地址（例如 10.0.0.198 或 192.168.1.5:18791）"
                )
            }
            return
        }
        lanCredentialStore.setManualHostOverride(trimmed)
        lanCredentialStore.updateKnownEndpoint(parsed.first, parsed.second)
        val old = activeSocket
        activeSocket = null
        runCatching { old?.cancel() }
        running = true
        launchConnectAttempt(preferManualOnly = true, fastAutoProbe = false)
    }

    override fun sendPingNow() {
        sendEnvelope("ping", buildJsonObject { })
    }

    override fun pulseFromDoze() {
        if (!running) return
        val ws = activeSocket
        val st = _uiState.value
        if (ws == null || st.socketStatus != SocketStatus.CONNECTED || (st.paired && !st.desktopOnline)) {
            wakeOrReconnectImmediate()
            return
        }
        val beforeRx = lastRxAtMs
        if (!sendEnvelope("ping", buildJsonObject { })) {
            reconnectNow()
            return
        }
        scope.launch {
            delay(4_000L)
            if (running && activeSocket === ws && lastRxAtMs <= beforeRx) {
                reconnectNow()
            }
        }
    }

    override fun onForegroundResume() {
        if (!running) return
        val ws = activeSocket
        val st = _uiState.value
        if (ws == null || st.socketStatus != SocketStatus.CONNECTED || (st.paired && !st.desktopOnline)) {
            wakeOrReconnectImmediate()
            return
        }
        // Verify socket isn't a half-open frozen zombie after returning from background
        val beforeRx = lastRxAtMs
        if (!sendEnvelope("ping", buildJsonObject { })) {
            reconnectNow()
            return
        }
        scope.launch {
            delay(1_400L)
            if (running && activeSocket === ws && lastRxAtMs <= beforeRx) {
                reconnectNow()
            }
        }
    }

    override fun submitPairingCode(code: String) {
        val trimmed = code.trim()
        if (!trimmed.matches(Regex("^\\d{6}$"))) {
            _uiState.update { it.copy(pairingError = "请输入桌面端显示的 6 位内网配对码", pairingBusy = false) }
            return
        }

        scope.launch {
            val deviceId = settingsStore.ensureDeviceId()
            val snap = lanCredentialStore.getSnapshot()
            val endpoint = currentEndpoint
                ?: LanCredentialStore.parseHostAndPort(snap.manualHostOverride)?.let { DiscoveredBridgeEndpoint(it.first, it.second) }
                ?: snap.knownIp.takeIf { it.isNotBlank() }?.let { DiscoveredBridgeEndpoint(it, snap.knownPort) }

            if (endpoint == null) {
                _uiState.update {
                    it.copy(
                        pairingBusy = false,
                        pairingError = "尚未发现电脑地址，请先确认同一 WiFi 点击重新扫描，或在下方输入电脑局域网 IP"
                    )
                }
                return@launch
            }

            _uiState.update {
                it.copy(
                    pairingBusy = true,
                    pairingError = null,
                    pairingSuccessHint = false,
                    socketStatus = SocketStatus.CONNECTING,
                )
            }

            // Open WebSocket and immediately send `pair.request` as the first frame
            workerJob?.cancel()
            workerJob = scope.launch {
                openAuthenticatedOrPairingSocket(
                    endpoint = endpoint,
                    deviceId = deviceId,
                    lanToken = "",
                    pairCodeToSubmit = trimmed
                )
            }
        }
    }

    override fun unpairAndReset() {
        scope.launch {
            sendEnvelope("pair.unpair", buildJsonObject { })
            lanCredentialStore.clearLanPairing(keepKnownIp = true)
            val old = activeSocket
            activeSocket = null
            runCatching { old?.close(1000, "lan_unpaired") }
            val snap = lanCredentialStore.getSnapshot()
            _uiState.update {
                it.copy(
                    paired = false,
                    desktopOnline = false,
                    pairingBusy = false,
                    pairingError = null,
                    pairingSuccessHint = false,
                    lanPairedDeviceName = "",
                    lanKnownIp = snap.knownIp,
                )
            }
            if (running) {
                launchConnectAttempt(preferManualOnly = false, fastAutoProbe = false)
            }
        }
    }

    fun notifyNetworkChanged(forceReconnect: Boolean = false) {
        _uiState.update { it.copy(networkTypeLabel = detectNetworkLabel()) }
        if (running && (forceReconnect || activeSocket == null || _uiState.value.socketStatus != SocketStatus.CONNECTED)) {
            val old = activeSocket
            if (forceReconnect && old != null) {
                activeSocket = null
                runCatching { old.cancel() }
            }
            wakeOrReconnectImmediate()
        }
    }

    override fun sendEnvelope(
        type: String,
        payload: JsonObject,
        reqId: String
    ): Boolean {
        val ws = activeSocket ?: return false
        val frame = buildJsonObject {
            put("v", JsonPrimitive(PROTOCOL_VERSION))
            put("type", JsonPrimitive(type))
            put("reqId", JsonPrimitive(reqId))
            put("ts", JsonPrimitive(System.currentTimeMillis()))
            put("payload", payload)
        }
        return ws.send(frame.toString())
    }

    private fun reportClientModeToBridge() {
        sendEnvelope(
            "client.mode",
            buildJsonObject {
                put("mode", JsonPrimitive(ConnectionMode.LAN.wireValue))
            }
        )
    }

    private suspend fun awaitInterruptibleBackoff(delayMs: Long) {
        retryTrigger = CompletableDeferred()
        val waitJob = scope.launch { delay(delayMs) }
        kotlinx.coroutines.selects.select<Unit> {
            waitJob.onJoin { }
            retryTrigger.onAwait { waitJob.cancel() }
        }
    }

    private fun launchConnectAttempt(preferManualOnly: Boolean, fastAutoProbe: Boolean) {
        workerJob?.cancel()
        workerJob = scope.launch {
            var isAutoProbeCycle = fastAutoProbe
            var consecutiveFailures = 0
            var silentRecovery = false

            while (running) {
                lastConnectAttemptStartMs = System.currentTimeMillis()
                val deviceId = settingsStore.ensureDeviceId()
                val snap = lanCredentialStore.getSnapshot()
                val lanToken = lanCredentialStore.getLanToken()

                // Keep existing ERROR banner steady during quiet background 5s re-polls so UI never flickers;
                // otherwise show smooth CONNECTING progress without false "PC LAN off" alarms.
                val preserveErrorBannerDuringQuietRetry =
                    consecutiveFailures >= 2 && _uiState.value.socketStatus == SocketStatus.ERROR && !preferManualOnly

                if (!preserveErrorBannerDuringQuietRetry) {
                    _uiState.update {
                        it.copy(
                            connectionMode = ConnectionMode.LAN,
                            socketStatus = SocketStatus.CONNECTING,
                            paired = lanToken.isNotBlank(),
                            desktopOnline = false,
                            lanKnownIp = snap.knownIp,
                            lanManualHost = snap.manualHostOverride,
                            lanPairedDeviceName = snap.bridgeDeviceName,
                            lanDiscoveryFailed = false,
                            lanServerOffSuspected = false,
                            lastError = null,
                            networkTypeLabel = detectNetworkLabel(),
                            modeSwitchingHint = when {
                                silentRecovery -> "正在自动恢复内网直连..."
                                isAutoProbeCycle -> "检测到 Wi-Fi，正在主动尝试内网直连..."
                                else -> "正在扫描并直连局域网电脑..."
                            },
                        )
                    }
                }

                // 1. Fast Path: Known IP (for paired devices) OR user-entered Manual Host Override
                val fastCandidate: Pair<String, Int>? =
                    LanCredentialStore.parseHostAndPort(snap.manualHostOverride)
                        ?: snap.knownIp.takeIf { it.isNotBlank() }?.let { it to snap.knownPort }

                var targetEndpoint: DiscoveredBridgeEndpoint? = null
                if (fastCandidate != null) {
                    val (fastHost, fastPort) = fastCandidate
                    val probed = probeHealthz(fastHost, fastPort, fast = isAutoProbeCycle || silentRecovery)
                    if (!running) return@launch
                    if (probed != null) {
                        targetEndpoint = probed
                    } else if (preferManualOnly) {
                        _uiState.update {
                            it.copy(
                                socketStatus = SocketStatus.ERROR,
                                desktopOnline = false,
                                lanDiscoveryFailed = true,
                                lanServerOffSuspected = true,
                                modeSwitchingHint = null,
                                lastError = "无法连接到 $fastHost:$fastPort，请确认手机与电脑处于同一 Wi-Fi 且电脑端内网通道开启"
                            )
                        }
                        return@launch
                    }
                }

                // 2. UDP Broadcast Discovery if fastCandidate missed (e.g. PC DHCP IP changed)
                if (targetEndpoint == null) {
                    val maxRetries = if (isAutoProbeCycle || silentRecovery) 0 else DISCOVERY_MAX_RETRIES
                    val udpTimeoutMs = if (isAutoProbeCycle) 2_000 else if (silentRecovery) 1_600 else DISCOVERY_TIMEOUT_MS
                    for (attempt in 0..maxRetries) {
                        if (!running) return@launch
                        if (!preserveErrorBannerDuringQuietRetry) {
                            _uiState.update {
                                it.copy(
                                    socketStatus = SocketStatus.CONNECTING,
                                    modeSwitchingHint = when {
                                        silentRecovery -> "正在重新发现局域网电脑..."
                                        isAutoProbeCycle -> "检测到 Wi-Fi，正在局域网广播寻找电脑..."
                                        attempt == 0 -> "正在局域网广播发现电脑 (UDP $discoveryUdpPort)..."
                                        else -> "正在重试局域网发现 (${attempt}/$maxRetries)..."
                                    }
                                )
                            }
                        }
                        targetEndpoint = discoverViaUdpOnce(udpTimeoutMs)
                        if (targetEndpoint != null) break
                    }
                }

                if (!running) return@launch

                if (targetEndpoint == null) {
                    // Initial automatic Wi-Fi probe on an outside Wi-Fi must exit immediately so RelaySocketClient can fall back to WAN!
                    if (isAutoProbeCycle) {
                        _uiState.update {
                            it.copy(
                                socketStatus = SocketStatus.ERROR,
                                desktopOnline = false,
                                lanDiscoveryFailed = true,
                                lanServerOffSuspected = true,
                                modeSwitchingHint = null,
                                lastError = "未发现电脑，请确认同一 WiFi 或手动输入 IP（电脑端需开启「内网直连」模式）"
                            )
                        }
                        return@launch
                    }

                    consecutiveFailures += 1
                    val interactive = isDeviceInteractive()
                    // Never surface false red ERROR while screen is off / frozen in background; wait quietly until resumed!
                    if (!interactive) {
                        awaitInterruptibleBackoff(6_000L)
                        silentRecovery = true
                        continue
                    }

                    // On first transient miss after thawing from background, do one silent 400ms retry before showing ERROR
                    if (silentRecovery && consecutiveFailures <= 1) {
                        awaitInterruptibleBackoff(400L)
                        continue
                    }

                    _uiState.update {
                        it.copy(
                            socketStatus = SocketStatus.ERROR,
                            desktopOnline = false,
                            lanDiscoveryFailed = true,
                            lanServerOffSuspected = true,
                            modeSwitchingHint = null,
                            lastError = "未发现电脑，请确认同一 WiFi 或手动输入 IP（电脑端需开启「内网直连」模式）"
                        )
                    }
                    if (lanToken.isBlank()) {
                        return@launch
                    }
                    // Paired LAN mode: quietly re-poll every 5s (or 0ms on foreground resume / manual tap) so it auto-heals!
                    awaitInterruptibleBackoff(5_000L)
                    silentRecovery = true
                    continue
                }

                currentEndpoint = targetEndpoint
                lanCredentialStore.updateKnownEndpoint(targetEndpoint.host, targetEndpoint.port)

                if (lanToken.isBlank()) {
                    // Unpaired: endpoint verified reachable! Display 6-digit LAN pairing guide cleanly.
                    _uiState.update {
                        it.copy(
                            socketStatus = SocketStatus.CONNECTED,
                            paired = false,
                            desktopOnline = false,
                            lanConnectedHost = "${targetEndpoint.host}:${targetEndpoint.port}",
                            lanKnownIp = targetEndpoint.host,
                            lanDiscoveredDeviceName = targetEndpoint.deviceName,
                            lanDiscoveryFailed = false,
                            lanServerOffSuspected = false,
                            lastError = null,
                            modeSwitchingHint = null,
                        )
                    }
                    return@launch
                }

                val (exitKind, wasAuthenticated) = openAuthenticatedOrPairingSocket(
                    endpoint = targetEndpoint,
                    deviceId = deviceId,
                    lanToken = lanToken,
                    pairCodeToSubmit = null
                )
                if (!running) return@launch

                when (exitKind) {
                    SocketExitKind.STOPPED,
                    SocketExitKind.SERVER_EXPLICIT_OFF,
                    SocketExitKind.AUTH_OR_RATE_REJECTED,
                    SocketExitKind.PAIRING_RETRY -> return@launch

                    SocketExitKind.TRANSIENT_DROP -> {
                        // Connection dropped (e.g. background HyperOS freeze / router idle reset).
                        // Auto-reconnect silently without flashing false "PC LAN mode is OFF" error!
                        isAutoProbeCycle = false
                        silentRecovery = true
                        if (wasAuthenticated) {
                            consecutiveFailures = 0
                        } else {
                            consecutiveFailures += 1
                        }
                        val waitMs = when {
                            !isDeviceInteractive() -> 4_000L
                            consecutiveFailures == 0 -> 250L
                            consecutiveFailures == 1 -> 700L
                            else -> 2_500L
                        }
                        if (consecutiveFailures >= 3 && isDeviceInteractive()) {
                            _uiState.update {
                                it.copy(
                                    socketStatus = SocketStatus.ERROR,
                                    desktopOnline = false,
                                    pairingBusy = false,
                                    lanServerOffSuspected = true,
                                    lanDiscoveryFailed = true,
                                    modeSwitchingHint = null,
                                    lastError = "无法直连电脑 (${targetEndpoint.host}:${targetEndpoint.port})：连接中断，正在后台重试..."
                                )
                            }
                        } else {
                            _uiState.update {
                                it.copy(
                                    socketStatus = SocketStatus.CONNECTING,
                                    desktopOnline = false,
                                    pairingBusy = false,
                                    lanServerOffSuspected = false,
                                    lanDiscoveryFailed = false,
                                    lastError = null,
                                    modeSwitchingHint = "正在自动重连内网电脑...",
                                )
                            }
                        }
                        awaitInterruptibleBackoff(waitMs)
                    }
                }
            }
        }
    }

    private suspend fun probeHealthz(host: String, port: Int, fast: Boolean = false): DiscoveredBridgeEndpoint? = withContext(Dispatchers.IO) {
        // Thaw-grace retry: on Xiaomi HyperOS / MIUI, returning from background can throw an immediate (<150ms)
        // UID firewall IOException while netd unfreezes the process. Retry fast-fails (<450ms) cleanly!
        val thawDelays = if (fast) longArrayOf(0L, 250L, 550L) else longArrayOf(0L, 250L, 550L, 950L)
        for (i in thawDelays.indices) {
            if (!running) return@withContext null
            if (thawDelays[i] > 0L) delay(thawDelays[i])
            val t0 = System.currentTimeMillis()
            val hit = runCatching {
                val (_, boundProbe, boundFastProbe) = resolveLanClients()
                val req = Request.Builder()
                    .url("http://$host:$port/healthz")
                    .get()
                    .build()
                val client = if (fast) boundFastProbe else boundProbe
                client.newCall(req).execute().use { resp ->
                    if (!resp.isSuccessful) return@use null
                    val body = resp.body?.string() ?: return@use null
                    val obj = json.parseToJsonElement(body).jsonObject
                    val ok = obj["ok"]?.jsonPrimitive?.booleanOrNull ?: false
                    val enabled = obj["lanEnabled"]?.jsonPrimitive?.booleanOrNull ?: false
                    if (!ok || !enabled) return@use null
                    val name = obj["deviceName"]?.jsonPrimitive?.contentOrNull ?: ""
                    DiscoveredBridgeEndpoint(host = host, port = port, deviceName = name)
                }
            }.getOrNull()
            if (hit != null) return@withContext hit
            val elapsed = System.currentTimeMillis() - t0
            // If it timed out normally (>= 600ms) rather than failing instantaneously from OS background freeze, don't repeat
            if (elapsed >= 600L) break
        }
        null
    }

    private suspend fun discoverViaUdpOnce(timeoutMs: Int): DiscoveredBridgeEndpoint? = withContext(Dispatchers.IO) {
        val wm = appContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
        val multicastLock = runCatching {
            wm?.createMulticastLock("ClawBridge:LanUdpDiscover")?.apply {
                setReferenceCounted(false)
                acquire()
            }
        }.getOrNull()

        var sock: DatagramSocket? = null
        try {
            sock = DatagramSocket().apply {
                broadcast = true
                soTimeout = (timeoutMs / 2).coerceAtLeast(800)
            }
            runCatching { findLocalLanNetwork()?.bindSocket(sock) }
            val payloadBytes = DISCOVER_MAGIC.toByteArray(Charsets.UTF_8)
            val targets = collectBroadcastTargets()

            val deadline = System.currentTimeMillis() + timeoutMs
            var sentCount = 0
            val recvBuf = ByteArray(2048)

            while (running && System.currentTimeMillis() < deadline) {
                if (sentCount < 2) {
                    for (addr in targets) {
                        runCatching {
                            sock.send(DatagramPacket(payloadBytes, payloadBytes.size, addr, discoveryUdpPort))
                        }
                    }
                    sentCount++
                }

                val pkt = DatagramPacket(recvBuf, recvBuf.size)
                try {
                    sock.receive(pkt)
                    val text = String(pkt.data, pkt.offset, pkt.length, Charsets.UTF_8).trim()
                    val obj = runCatching { json.parseToJsonElement(text).jsonObject }.getOrNull() ?: continue
                    val lanEnabled = obj["lanEnabled"]?.jsonPrimitive?.booleanOrNull ?: false
                    if (!lanEnabled) continue
                    val port = obj["lanPort"]?.jsonPrimitive?.intOrNull ?: LanPairingSnapshot.DEFAULT_LAN_PORT
                    val devId = obj["deviceId"]?.jsonPrimitive?.contentOrNull ?: ""
                    val devName = obj["deviceName"]?.jsonPrimitive?.contentOrNull ?: "ClawBridge-PC"
                    val senderIp = pkt.address?.hostAddress?.takeIf { it.isNotBlank() } ?: continue
                    return@withContext DiscoveredBridgeEndpoint(
                        host = senderIp,
                        port = port,
                        deviceId = devId,
                        deviceName = devName,
                    )
                } catch (_: SocketTimeoutException) {
                    // Loop if still before deadline (sends 2nd burst at midpoint)
                }
            }
            null
        } catch (_: Exception) {
            null
        } finally {
            runCatching { sock?.close() }
            runCatching { if (multicastLock?.isHeld == true) multicastLock.release() }
        }
    }

    private fun collectBroadcastTargets(): List<InetAddress> {
        val result = linkedSetOf<InetAddress>()
        runCatching { result.add(InetAddress.getByName("255.255.255.255")) }
        runCatching {
            val ifaces = NetworkInterface.getNetworkInterfaces()
            while (ifaces != null && ifaces.hasMoreElements()) {
                val nif = ifaces.nextElement()
                if (!nif.isUp || nif.isLoopback) continue
                for (ia in nif.interfaceAddresses) {
                    val bcast = ia.broadcast
                    if (bcast is Inet4Address) {
                        result.add(bcast)
                    }
                }
            }
        }
        return result.toList()
    }

    private suspend fun openAuthenticatedOrPairingSocket(
        endpoint: DiscoveredBridgeEndpoint,
        deviceId: String,
        lanToken: String,
        pairCodeToSubmit: String?,
    ): Pair<SocketExitKind, Boolean> {
        val closedGate = CompletableDeferred<SocketExitKind>()
        val everAuthenticated = java.util.concurrent.atomic.AtomicBoolean(false)
        val wsUrl = "ws://${endpoint.host}:${endpoint.port}"
        val req = try {
            Request.Builder().url(wsUrl).build()
        } catch (e: Exception) {
            _uiState.update {
                it.copy(
                    socketStatus = SocketStatus.ERROR,
                    pairingBusy = false,
                    modeSwitchingHint = null,
                    lastError = "内网直连地址无效: ${e.message}"
                )
            }
            return SocketExitKind.AUTH_OR_RATE_REJECTED to false
        }

        val listener = object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                if (!running) {
                    webSocket.close(1000, "stopped")
                    if (!closedGate.isCompleted) closedGate.complete(SocketExitKind.STOPPED)
                    return
                }
                activeSocket = webSocket
                lastRxAtMs = System.currentTimeMillis()
                val deviceName = "${Build.MANUFACTURER} ${Build.MODEL}".trim()

                if (!pairCodeToSubmit.isNullOrBlank()) {
                    sendEnvelope(
                        "pair.request",
                        buildJsonObject {
                            put("code", JsonPrimitive(pairCodeToSubmit))
                            put("deviceId", JsonPrimitive(deviceId))
                            put("deviceName", JsonPrimitive(deviceName))
                        }
                    )
                } else {
                    sendEnvelope(
                        "auth",
                        buildJsonObject {
                            put("deviceId", JsonPrimitive(deviceId))
                            put("lanToken", JsonPrimitive(lanToken))
                            put("deviceName", JsonPrimitive(deviceName))
                            put("mode", JsonPrimitive(ConnectionMode.LAN.wireValue))
                        }
                    )
                }
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                lastRxAtMs = System.currentTimeMillis()
                acquireBriefWakeLock()
                if (handleIncomingLanText(endpoint, text)) {
                    everAuthenticated.set(true)
                }
            }

            override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                webSocket.close(code.coerceIn(1000, 4999), reason)
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                if (activeSocket === webSocket) activeSocket = null
                pingJob?.cancel()
                pingJob = null

                val exitKind = if (!running || code == 1000) {
                    if (!pairCodeToSubmit.isNullOrBlank() && !lanCredentialStore.getSnapshot().isPaired && running) {
                        _uiState.update {
                            it.copy(
                                socketStatus = SocketStatus.CONNECTED,
                                desktopOnline = false,
                                pairingBusy = false,
                                modeSwitchingHint = null,
                            )
                        }
                        SocketExitKind.PAIRING_RETRY
                    } else {
                        SocketExitKind.STOPPED
                    }
                } else {
                    when (code) {
                        1001 -> {
                            // Desktop explicitly stopped LAN Direct server (`lan_server_stopped`) -> P5.4 immediate clear error!
                            _uiState.update {
                                it.copy(
                                    socketStatus = SocketStatus.ERROR,
                                    desktopOnline = false,
                                    pairingBusy = false,
                                    lanServerOffSuspected = true,
                                    lanDiscoveryFailed = true,
                                    modeSwitchingHint = null,
                                    lastError = "电脑端已关闭内网直连模式，请在电脑端重新开启或切回外网模式"
                                )
                            }
                            SocketExitKind.SERVER_EXPLICIT_OFF
                        }
                        4029 -> {
                            _uiState.update {
                                it.copy(
                                    socketStatus = SocketStatus.ERROR,
                                    desktopOnline = false,
                                    pairingBusy = false,
                                    modeSwitchingHint = null,
                                    lastError = it.pairingError ?: it.lastError ?: "连续验证失败次数过多，该 IP 已被锁定 5 分钟"
                                )
                            }
                            SocketExitKind.AUTH_OR_RATE_REJECTED
                        }
                        4003, 4004 -> {
                            // Token rejected or desktop unpaired -> show pairing guide cleanly
                            val curErr = _uiState.value.pairingError ?: _uiState.value.lastError
                            _uiState.update {
                                it.copy(
                                    socketStatus = SocketStatus.CONNECTED,
                                    paired = lanCredentialStore.getSnapshot().isPaired,
                                    desktopOnline = false,
                                    pairingBusy = false,
                                    modeSwitchingHint = null,
                                    lastError = curErr
                                )
                            }
                            SocketExitKind.AUTH_OR_RATE_REJECTED
                        }
                        else -> {
                            // If pairing just failed with wrong code (< 5 attempts), keep socketStatus CONNECTED so user can re-enter code
                            if (!pairCodeToSubmit.isNullOrBlank() && !lanCredentialStore.getSnapshot().isPaired) {
                                _uiState.update {
                                    it.copy(
                                        socketStatus = SocketStatus.CONNECTED,
                                        desktopOnline = false,
                                        pairingBusy = false,
                                        modeSwitchingHint = null,
                                    )
                                }
                                SocketExitKind.PAIRING_RETRY
                            } else {
                                // Unexpected drop (e.g. code 4000 session replacement or 1006 background pong timeout) -> auto-reconnect!
                                SocketExitKind.TRANSIENT_DROP
                            }
                        }
                    }
                }
                if (!closedGate.isCompleted) closedGate.complete(exitKind)
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                if (activeSocket === webSocket) activeSocket = null
                pingJob?.cancel()
                pingJob = null
                val exitKind = if (!running) {
                    SocketExitKind.STOPPED
                } else if (!pairCodeToSubmit.isNullOrBlank() && !lanCredentialStore.getSnapshot().isPaired) {
                    _uiState.update {
                        it.copy(
                            socketStatus = SocketStatus.ERROR,
                            desktopOnline = false,
                            pairingBusy = false,
                            lanServerOffSuspected = true,
                            lanDiscoveryFailed = true,
                            modeSwitchingHint = null,
                            lastError = "无法直连电脑 (${endpoint.host}:${endpoint.port})：${t.message ?: "连接失败"}。请确认电脑端已开启内网模式"
                        )
                    }
                    SocketExitKind.PAIRING_RETRY
                } else {
                    // Paired connection dropped in background or mid-thaw -> let reconnect loop silently recover!
                    SocketExitKind.TRANSIENT_DROP
                }
                if (!closedGate.isCompleted) closedGate.complete(exitKind)
            }
        }

        val (boundWsClient, _, _) = resolveLanClients()
        activeSocket = boundWsClient.newWebSocket(req, listener)
        val outcome = closedGate.await()
        return outcome to everAuthenticated.get()
    }

    private fun startPingLoop() {
        pingJob?.cancel()
        pingJob = scope.launch {
            delay(200)
            sendEnvelope("ping", buildJsonObject { })
            while (running && activeSocket != null) {
                delay(APP_PING_INTERVAL_MS)
                sendEnvelope("ping", buildJsonObject { })
            }
        }
    }

    private fun handleIncomingLanText(endpoint: DiscoveredBridgeEndpoint, text: String): Boolean {
        val obj = runCatching { json.parseToJsonElement(text).jsonObject }.getOrNull() ?: return false
        val version = obj["v"]?.jsonPrimitive?.intOrNull
        val reqId = obj["reqId"]?.jsonPrimitive?.contentOrNull ?: UUID.randomUUID().toString()
        val ts = obj["ts"]?.jsonPrimitive?.longOrNull ?: System.currentTimeMillis()

        if (version != PROTOCOL_VERSION) {
            val msg = "协议版本不匹配：手机端 v=$PROTOCOL_VERSION，收到 v=${version ?: "null"}"
            _uiState.update { it.copy(protocolError = msg, lastError = msg) }
            return false
        }

        val type = obj["type"]?.jsonPrimitive?.contentOrNull ?: return false
        val payload = (obj["payload"] as? JsonObject) ?: buildJsonObject { }

        when (type) {
            "auth.ack" -> {
                val ok = payload["ok"]?.jsonPrimitive?.booleanOrNull ?: false
                if (!ok) return false
                val bridgeName = payload["bridgeDeviceName"]?.jsonPrimitive?.contentOrNull
                    ?: endpoint.deviceName.ifBlank { "ClawBridge-PC" }
                lanCredentialStore.updateKnownEndpoint(endpoint.host, endpoint.port)
                _uiState.update {
                    it.copy(
                        socketStatus = SocketStatus.CONNECTED,
                        paired = true,
                        desktopOnline = true,
                        lanConnectedHost = "${endpoint.host}:${endpoint.port}",
                        lanKnownIp = endpoint.host,
                        lanPairedDeviceName = bridgeName,
                        lanDiscoveredDeviceName = bridgeName,
                        lanDiscoveryFailed = false,
                        lanServerOffSuspected = false,
                        protocolError = null,
                        lastError = null,
                        pairingError = null,
                        pairingBusy = false,
                        modeSwitchingHint = null,
                        networkTypeLabel = detectNetworkLabel(),
                    )
                }
                startPingLoop()
                reportClientModeToBridge()
                return true
            }

            "auth.error" -> {
                val code = payload["code"]?.jsonPrimitive?.contentOrNull ?: ""
                val msg = payload["message"]?.jsonPrimitive?.contentOrNull ?: "内网鉴权失败"
                if (code == "invalid_lan_token") {
                    lanCredentialStore.clearLanPairing(keepKnownIp = true)
                    _uiState.update {
                        it.copy(
                            paired = false,
                            desktopOnline = false,
                            pairingBusy = false,
                            pairingError = msg,
                            lastError = msg,
                            modeSwitchingHint = null,
                        )
                    }
                } else {
                    _uiState.update {
                        it.copy(
                            desktopOnline = false,
                            pairingBusy = false,
                            pairingError = msg,
                            lastError = msg,
                            modeSwitchingHint = null,
                        )
                    }
                }
            }

            "pair.result" -> {
                val success = payload["success"]?.jsonPrimitive?.booleanOrNull ?: false
                if (success) {
                    val issuedToken = payload["lanToken"]?.jsonPrimitive?.contentOrNull ?: ""
                    val bridgeId = payload["bridgeDeviceId"]?.jsonPrimitive?.contentOrNull ?: endpoint.deviceId
                    val bridgeName = payload["bridgeDeviceName"]?.jsonPrimitive?.contentOrNull
                        ?: endpoint.deviceName.ifBlank { "ClawBridge-PC" }
                    if (issuedToken.isNotBlank()) {
                        // Encrypt & persist lanToken in Android Keystore!
                        lanCredentialStore.saveLanPairing(
                            lanToken = issuedToken,
                            bridgeDeviceId = bridgeId,
                            bridgeDeviceName = bridgeName,
                            connectedIp = endpoint.host,
                            connectedPort = endpoint.port,
                        )
                    }
                    _uiState.update {
                        it.copy(
                            socketStatus = SocketStatus.CONNECTED,
                            paired = true,
                            desktopOnline = true,
                            lanConnectedHost = "${endpoint.host}:${endpoint.port}",
                            lanKnownIp = endpoint.host,
                            lanPairedDeviceName = bridgeName,
                            lanDiscoveredDeviceName = bridgeName,
                            lanDiscoveryFailed = false,
                            lanServerOffSuspected = false,
                            pairingBusy = false,
                            pairingError = null,
                            pairingSuccessHint = true,
                            lastError = null,
                            modeSwitchingHint = null,
                        )
                    }
                    startPingLoop()
                    reportClientModeToBridge()
                    return true
                } else {
                    val code = payload["code"]?.jsonPrimitive?.contentOrNull ?: ""
                    val errMsg = payload["message"]?.jsonPrimitive?.contentOrNull ?: "内网配对失败，请核对桌面端 6 位配对码"
                    _uiState.update {
                        it.copy(
                            socketStatus = if (code == "rate_limited") SocketStatus.ERROR else SocketStatus.CONNECTED,
                            pairingBusy = false,
                            pairingError = errMsg,
                            pairingSuccessHint = false,
                            lastError = if (code == "rate_limited") errMsg else it.lastError,
                            modeSwitchingHint = null,
                        )
                    }
                    if (code != "rate_limited") {
                        // Close temporary pairing socket cleanly so next code attempt opens fresh first-frame pair.request
                        val ws = activeSocket
                        activeSocket = null
                        runCatching { ws?.close(1000, "retry_pair_code") }
                    }
                }
            }

            "pair.unpaired" -> {
                lanCredentialStore.clearLanPairing(keepKnownIp = true)
                _uiState.update {
                    it.copy(
                        paired = false,
                        desktopOnline = false,
                        pairingSuccessHint = false,
                        lanPairedDeviceName = "",
                    )
                }
            }

            "pong" -> {
                val clientTs = payload["clientTs"]?.jsonPrimitive?.longOrNull
                val rtt = if (clientTs != null) (System.currentTimeMillis() - clientTs).coerceAtLeast(1L) else null
                _uiState.update { cur ->
                    cur.copy(
                        latencyMs = rtt ?: cur.latencyMs,
                        desktopOnline = cur.paired,
                        networkTypeLabel = detectNetworkLabel()
                    )
                }
            }

            "protocol.error" -> {
                val msg = payload["message"]?.jsonPrimitive?.contentOrNull ?: "协议错误"
                _uiState.update { it.copy(protocolError = msg, lastError = msg) }
            }

            else -> {
                _incomingFrames.tryEmit(RelayFrame(type, reqId, ts, payload))
            }
        }
        return false
    }

    private fun acquireBriefWakeLock() {
        runCatching {
            val pm = appContext.getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return
            if (!pm.isInteractive) {
                val wl = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "ClawBridge:LanRxWake")
                wl.setReferenceCounted(false)
                wl.acquire(4_000L)
            }
        }
    }

    private fun detectNetworkLabel(): String {
        val snap = PhysicalNetworkDetector.detect(appContext)
        return when (snap.kind) {
            NetworkBearerKind.WIFI -> "Wi-Fi 局域网"
            NetworkBearerKind.ETHERNET -> "有线局域网"
            NetworkBearerKind.CELLULAR -> "5G/4G 移动网（内网直连需连同一 Wi-Fi）"
            NetworkBearerKind.NONE -> "无网络"
            NetworkBearerKind.OTHER -> "局域网"
        }
    }
}
