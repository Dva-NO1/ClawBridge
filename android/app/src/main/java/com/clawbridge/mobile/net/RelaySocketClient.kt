package com.clawbridge.mobile.net

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import com.clawbridge.mobile.data.AppSettings
import com.clawbridge.mobile.data.LanCredentialStore
import com.clawbridge.mobile.data.LanPairingSnapshot
import com.clawbridge.mobile.data.SettingsStore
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
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonObject

internal sealed class AutoNetworkDecision {
    data object KeepCurrent : AutoNetworkDecision()
    data class SwitchToLanAutoProbe(val hint: String) : AutoNetworkDecision()
    data class SwitchToWan(val hint: String) : AutoNetworkDecision()
}

/**
 * Pure, deterministic state-machine policy for Wi-Fi / 5G·4G automatic mode switching.
 *
 * Rules:
 *   1. When `autoNetworkSwitch` is OFF or user manually pinned a mode on this exact `networkKey`, keep current mode.
 *   2. On `WIFI` / `ETHERNET`: proactively switch to `LAN` (`SwitchToLanAutoProbe`) unless this exact Wi-Fi
 *      network already failed an automatic LAN probe (`autoProbeFailedNetworkKey == net.networkKey`) and fell back to WAN.
 *   3. On `CELLULAR` (5G/4G): proactively switch to `WAN` (`SwitchToWan`) whenever WAN Relay is configured or paired.
 */
internal fun decideAutoNetworkAction(
    net: PhysicalNetworkSnapshot,
    currentMode: ConnectionMode,
    autoNetworkSwitchEnabled: Boolean,
    isWanConfiguredOrPaired: Boolean,
    manualOverrideNetworkKey: String?,
    autoProbeFailedNetworkKey: String?,
): AutoNetworkDecision {
    if (!autoNetworkSwitchEnabled) return AutoNetworkDecision.KeepCurrent
    if (manualOverrideNetworkKey != null && manualOverrideNetworkKey == net.networkKey) {
        return AutoNetworkDecision.KeepCurrent
    }

    return when {
        net.kind.isLocalLanCapable -> {
            if (autoProbeFailedNetworkKey != null && autoProbeFailedNetworkKey == net.networkKey) {
                AutoNetworkDecision.KeepCurrent
            } else if (currentMode != ConnectionMode.LAN) {
                AutoNetworkDecision.SwitchToLanAutoProbe(
                    hint = "检测到 ${net.displayLabel}，已自动切换为内网直连..."
                )
            } else {
                AutoNetworkDecision.KeepCurrent
            }
        }

        net.kind == NetworkBearerKind.CELLULAR -> {
            if (currentMode != ConnectionMode.WAN && isWanConfiguredOrPaired) {
                AutoNetworkDecision.SwitchToWan(
                    hint = "检测到 5G/4G 移动网络，已自动切换为外网中继"
                )
            } else {
                AutoNetworkDecision.KeepCurrent
            }
        }

        else -> AutoNetworkDecision.KeepCurrent
    }
}

/**
 * Dual-Mode Connection Coordinator (`ConnectionTransport` facade) with Smart Wi-Fi / 5G Auto-Roaming.
 *
 * Strictly enforces:
 *   - Single active transport at any time (`RelayTransport` OR `LanTransport` — never both simultaneously on phone)
 *   - Automatic Wi-Fi -> LAN proactive connect & 5G/4G -> WAN automatic handover when `autoNetworkSwitch` is enabled
 *   - Smart outside-Wi-Fi fallback: if an automatic Wi-Fi -> LAN probe fails to find the PC (e.g., coffee shop / office Wi-Fi)
 *     and WAN Relay is configured, automatically falls back to WAN for that Wi-Fi network without infinite retry loops
 *   - Respects manual user mode switches on the current network until the network changes or auto-roaming is resumed
 */
class RelaySocketClient(
    context: Context,
    private val settingsStore: SettingsStore,
    val lanCredentialStore: LanCredentialStore = LanCredentialStore(context),
    private val networkDetector: (Context) -> PhysicalNetworkSnapshot = { PhysicalNetworkDetector.detect(it) },
) : ConnectionTransport {

    companion object {
        const val PROTOCOL_VERSION = 1
        private const val HANDOVER_DEBOUNCE_MS = 450L
        private const val BANNER_HOLD_MS = 4_000L
    }

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    val relayTransport = RelayTransport(appContext, settingsStore)
    val lanTransport = LanTransport(appContext, settingsStore, lanCredentialStore)

    @Volatile
    private var activeMode: ConnectionMode = ConnectionMode.WAN

    @Volatile
    private var started = false

    private var networkCallbackRegistered = false
    private var handoverDebounceJob: Job? = null

    @Volatile
    private var latestSettings: AppSettings = AppSettings()

    @Volatile
    private var lastPhysicalNet: PhysicalNetworkSnapshot =
        PhysicalNetworkSnapshot(NetworkBearerKind.OTHER, "init", "检测中")

    @Volatile
    private var manualOverrideNetworkKey: String? = null

    @Volatile
    private var autoProbeFailedNetworkKey: String? = null

    @Volatile
    private var activeSwitchIsAutoWifiProbe: Boolean = false

    @Volatile
    private var transientHint: String? = null

    @Volatile
    private var transientHintUntilMs: Long = 0L

    private val _uiState = MutableStateFlow(ConnectionUiState())
    override val uiState: StateFlow<ConnectionUiState> = _uiState.asStateFlow()

    private val _incomingFrames = MutableSharedFlow<RelayFrame>(
        replay = 0,
        extraBufferCapacity = 512,
        onBufferOverflow = BufferOverflow.DROP_OLDEST
    )
    override val incomingFrames: SharedFlow<RelayFrame> = _incomingFrames.asSharedFlow()

    init {
        scope.launch {
            settingsStore.settingsFlow.collect { cfg ->
                val prevAuto = latestSettings.autoNetworkSwitch
                latestSettings = cfg
                refreshDecoratedState()
                if (!prevAuto && cfg.autoNetworkSwitch && started) {
                    manualOverrideNetworkKey = null
                    autoProbeFailedNetworkKey = null
                    evaluateNetworkAndMaybeSwitch(forceCheck = true)
                }
            }
        }

        scope.launch {
            relayTransport.uiState.collect { wanState ->
                if (activeMode == ConnectionMode.WAN) {
                    _uiState.value = decorateState(wanState.copy(connectionMode = ConnectionMode.WAN))
                }
            }
        }

        scope.launch {
            lanTransport.uiState.collect { lanState ->
                if (activeMode == ConnectionMode.LAN) {
                    // Check smart fallback if an automatic Wi-Fi -> LAN probe confirmed PC is not on this Wi-Fi
                    if (activeSwitchIsAutoWifiProbe) {
                        if (lanState.socketStatus == SocketStatus.CONNECTED) {
                            activeSwitchIsAutoWifiProbe = false
                            setTransientBanner("已通过 Wi-Fi 自动直连内网电脑")
                        } else if (lanState.socketStatus == SocketStatus.ERROR && lanState.lanDiscoveryFailed) {
                            activeSwitchIsAutoWifiProbe = false
                            val cfg = latestSettings
                            if (cfg.autoNetworkSwitch && (cfg.isRelayConfigured || cfg.isPaired)) {
                                autoProbeFailedNetworkKey = lastPhysicalNet.networkKey
                                performInternalModeSwitch(
                                    targetMode = ConnectionMode.WAN,
                                    isAutoWifiProbe = false,
                                    bannerHint = "当前 Wi-Fi 未发现电脑，已自动回退外网中继"
                                )
                                return@collect
                            }
                        }
                    }
                    _uiState.value = decorateState(lanState.copy(connectionMode = ConnectionMode.LAN))
                }
            }
        }

        scope.launch {
            relayTransport.incomingFrames.collect { frame ->
                if (activeMode == ConnectionMode.WAN) {
                    _incomingFrames.tryEmit(frame)
                }
            }
        }

        scope.launch {
            lanTransport.incomingFrames.collect { frame ->
                if (activeMode == ConnectionMode.LAN) {
                    _incomingFrames.tryEmit(frame)
                }
            }
        }
    }

    private fun setTransientBanner(text: String, durationMs: Long = BANNER_HOLD_MS) {
        transientHint = text
        transientHintUntilMs = System.currentTimeMillis() + durationMs
        scope.launch {
            delay(durationMs + 60L)
            if (System.currentTimeMillis() >= transientHintUntilMs) {
                transientHint = null
                refreshDecoratedState()
            }
        }
    }

    private fun decorateState(base: ConnectionUiState): ConnectionUiState {
        val now = System.currentTimeMillis()
        val activeBanner = transientHint?.takeIf { now < transientHintUntilMs }
        val pausedOnThisNet = latestSettings.autoNetworkSwitch &&
            manualOverrideNetworkKey != null &&
            manualOverrideNetworkKey == lastPhysicalNet.networkKey

        return base.copy(
            physicalNetworkKind = lastPhysicalNet.kind,
            networkTypeLabel = if (lastPhysicalNet.networkKey != "init") lastPhysicalNet.displayLabel else base.networkTypeLabel,
            autoNetworkSwitch = latestSettings.autoNetworkSwitch,
            autoSwitchPausedOnCurrentNet = pausedOnThisNet,
            modeSwitchingHint = activeBanner ?: base.modeSwitchingHint,
        )
    }

    private fun refreshDecoratedState() {
        val raw = if (activeMode == ConnectionMode.LAN) {
            lanTransport.uiState.value.copy(connectionMode = ConnectionMode.LAN)
        } else {
            relayTransport.uiState.value.copy(connectionMode = ConnectionMode.WAN)
        }
        _uiState.value = decorateState(raw)
    }

    private fun currentDelegate(): ConnectionTransport =
        if (activeMode == ConnectionMode.LAN) lanTransport else relayTransport

    override fun start() {
        registerNetworkMonitor()
        if (started) {
            currentDelegate().start()
            return
        }
        started = true
        scope.launch {
            val savedCfg = settingsStore.settingsFlow.first()
            latestSettings = savedCfg
            val net = networkDetector(appContext)
            lastPhysicalNet = net

            val initialDecision = decideAutoNetworkAction(
                net = net,
                currentMode = savedCfg.connectionMode,
                autoNetworkSwitchEnabled = savedCfg.autoNetworkSwitch,
                isWanConfiguredOrPaired = savedCfg.isRelayConfigured || savedCfg.isPaired,
                manualOverrideNetworkKey = null,
                autoProbeFailedNetworkKey = null,
            )

            when (initialDecision) {
                is AutoNetworkDecision.SwitchToLanAutoProbe -> {
                    performInternalModeSwitch(
                        targetMode = ConnectionMode.LAN,
                        isAutoWifiProbe = true,
                        bannerHint = initialDecision.hint,
                    )
                }
                is AutoNetworkDecision.SwitchToWan -> {
                    performInternalModeSwitch(
                        targetMode = ConnectionMode.WAN,
                        isAutoWifiProbe = false,
                        bannerHint = initialDecision.hint,
                    )
                }
                AutoNetworkDecision.KeepCurrent -> {
                    activeMode = savedCfg.connectionMode
                    if (activeMode == ConnectionMode.LAN) {
                        relayTransport.stop()
                        _uiState.value = decorateState(lanTransport.uiState.value.copy(connectionMode = ConnectionMode.LAN))
                        if (savedCfg.autoNetworkSwitch && net.kind.isLocalLanCapable) {
                            activeSwitchIsAutoWifiProbe = true
                            lanTransport.startAutoProbe()
                        } else {
                            lanTransport.start()
                        }
                    } else {
                        lanTransport.stop()
                        _uiState.value = decorateState(relayTransport.uiState.value.copy(connectionMode = ConnectionMode.WAN))
                        relayTransport.start()
                    }
                }
            }
        }
    }

    override fun stop() {
        started = false
        handoverDebounceJob?.cancel()
        activeSwitchIsAutoWifiProbe = false
        lanTransport.stop()
        relayTransport.stop()
    }

    /**
     * Explicit user-initiated mode tap from the top segmented switch.
     * Pins the chosen mode on the current `networkKey` so auto-roaming won't immediately fight
     * the user's tap, and automatically resumes smart switching next time the network changes!
     */
    fun switchMode(targetMode: ConnectionMode) {
        scope.launch {
            val net = networkDetector(appContext)
            lastPhysicalNet = net
            if (latestSettings.autoNetworkSwitch && net.networkKey != "init" && net.networkKey != "none") {
                manualOverrideNetworkKey = net.networkKey
            }
            if (targetMode == ConnectionMode.LAN) {
                autoProbeFailedNetworkKey = null
            }
            activeSwitchIsAutoWifiProbe = false
            performInternalModeSwitch(
                targetMode = targetMode,
                isAutoWifiProbe = false,
                bannerHint = if (targetMode == ConnectionMode.LAN) {
                    "已手动切换至内网直连，正在发现局域网电脑..."
                } else {
                    "已手动切换至外网中继，正在重连..."
                }
            )
        }
    }

    /**
     * Toggles smart Wi-Fi / 5G auto-roaming ON/OFF (or resumes auto-roaming immediately if it was
     * temporarily paused by a manual tap on the current network).
     */
    fun toggleOrResumeAutoNetworkSwitch() {
        scope.launch {
            val curCfg = settingsStore.settingsFlow.first()
            val pausedOnThisNet = curCfg.autoNetworkSwitch &&
                manualOverrideNetworkKey != null &&
                manualOverrideNetworkKey == lastPhysicalNet.networkKey

            if (!curCfg.autoNetworkSwitch || pausedOnThisNet) {
                manualOverrideNetworkKey = null
                autoProbeFailedNetworkKey = null
                settingsStore.setAutoNetworkSwitch(true)
                latestSettings = curCfg.copy(autoNetworkSwitch = true)
                setTransientBanner("已开启智能随网切换（Wi-Fi 优先内网 / 5G·4G 自动外网）")
                evaluateNetworkAndMaybeSwitch(forceCheck = true)
            } else {
                activeSwitchIsAutoWifiProbe = false
                settingsStore.setAutoNetworkSwitch(false)
                latestSettings = curCfg.copy(autoNetworkSwitch = false)
                setTransientBanner("已关闭智能随网切换，保持当前手动模式")
                refreshDecoratedState()
            }
        }
    }

    fun setAutoNetworkSwitchEnabled(enabled: Boolean) {
        scope.launch {
            manualOverrideNetworkKey = null
            autoProbeFailedNetworkKey = null
            if (!enabled) activeSwitchIsAutoWifiProbe = false
            settingsStore.setAutoNetworkSwitch(enabled)
            latestSettings = latestSettings.copy(autoNetworkSwitch = enabled)
            if (enabled) {
                setTransientBanner("已开启智能随网切换")
                evaluateNetworkAndMaybeSwitch(forceCheck = true)
            } else {
                refreshDecoratedState()
            }
        }
    }

    private suspend fun performInternalModeSwitch(
        targetMode: ConnectionMode,
        isAutoWifiProbe: Boolean,
        bannerHint: String?,
    ) {
        settingsStore.setConnectionMode(targetMode)
        activeMode = targetMode
        activeSwitchIsAutoWifiProbe = isAutoWifiProbe
        if (!bannerHint.isNullOrBlank()) {
            setTransientBanner(bannerHint)
        }

        if (targetMode == ConnectionMode.LAN) {
            relayTransport.stop()
            val snap = lanCredentialStore.getSnapshot()
            _uiState.value = decorateState(
                ConnectionUiState(
                    connectionMode = ConnectionMode.LAN,
                    socketStatus = SocketStatus.CONNECTING,
                    paired = snap.isPaired,
                    lanKnownIp = snap.knownIp,
                    lanManualHost = snap.manualHostOverride,
                    lanPairedDeviceName = snap.bridgeDeviceName,
                    networkTypeLabel = lastPhysicalNet.displayLabel,
                    modeSwitchingHint = bannerHint,
                )
            )
            if (isAutoWifiProbe) {
                lanTransport.startAutoProbe()
            } else {
                lanTransport.start()
            }
        } else {
            lanTransport.stop()
            val cfg = settingsStore.settingsFlow.first()
            _uiState.value = decorateState(
                ConnectionUiState(
                    connectionMode = ConnectionMode.WAN,
                    socketStatus = SocketStatus.CONNECTING,
                    relayUrl = cfg.relayUrl,
                    paired = cfg.isPaired,
                    networkTypeLabel = lastPhysicalNet.displayLabel,
                    modeSwitchingHint = bannerHint,
                )
            )
            relayTransport.start()
        }
    }

    internal suspend fun evaluateNetworkAndMaybeSwitch(forceCheck: Boolean = false) {
        val prevKey = lastPhysicalNet.networkKey
        val net = networkDetector(appContext)
        lastPhysicalNet = net
        val keyChanged = prevKey != "init" && prevKey != net.networkKey

        if (keyChanged) {
            if (manualOverrideNetworkKey != null && manualOverrideNetworkKey != net.networkKey) {
                manualOverrideNetworkKey = null
            }
            if (autoProbeFailedNetworkKey != null && autoProbeFailedNetworkKey != net.networkKey) {
                autoProbeFailedNetworkKey = null
            }
        }

        val cfg = settingsStore.settingsFlow.first()
        latestSettings = cfg

        val decision = decideAutoNetworkAction(
            net = net,
            currentMode = activeMode,
            autoNetworkSwitchEnabled = cfg.autoNetworkSwitch,
            isWanConfiguredOrPaired = cfg.isRelayConfigured || cfg.isPaired,
            manualOverrideNetworkKey = manualOverrideNetworkKey,
            autoProbeFailedNetworkKey = autoProbeFailedNetworkKey,
        )

        when (decision) {
            is AutoNetworkDecision.SwitchToLanAutoProbe -> {
                performInternalModeSwitch(
                    targetMode = ConnectionMode.LAN,
                    isAutoWifiProbe = true,
                    bannerHint = decision.hint,
                )
            }
            is AutoNetworkDecision.SwitchToWan -> {
                performInternalModeSwitch(
                    targetMode = ConnectionMode.WAN,
                    isAutoWifiProbe = false,
                    bannerHint = decision.hint,
                )
            }
            AutoNetworkDecision.KeepCurrent -> {
                if (activeMode == ConnectionMode.LAN) {
                    if (cfg.autoNetworkSwitch && net.kind.isLocalLanCapable && (keyChanged || forceCheck) && autoProbeFailedNetworkKey != net.networkKey) {
                        activeSwitchIsAutoWifiProbe = true
                        lanTransport.startAutoProbe()
                    } else {
                        lanTransport.notifyNetworkChanged(forceReconnect = keyChanged)
                    }
                } else {
                    relayTransport.notifyNetworkChanged(forceReconnect = keyChanged)
                }
                refreshDecoratedState()
            }
        }
    }

    private fun scheduleDebouncedNetworkEvaluation() {
        handoverDebounceJob?.cancel()
        handoverDebounceJob = scope.launch {
            delay(HANDOVER_DEBOUNCE_MS)
            if (started) {
                evaluateNetworkAndMaybeSwitch(forceCheck = false)
            }
        }
    }

    fun connectLanManualHost(rawHostPort: String) {
        scope.launch {
            val net = networkDetector(appContext)
            lastPhysicalNet = net
            autoProbeFailedNetworkKey = null
            activeSwitchIsAutoWifiProbe = false
            if (activeMode != ConnectionMode.LAN) {
                settingsStore.setConnectionMode(ConnectionMode.LAN)
                activeMode = ConnectionMode.LAN
                relayTransport.stop()
            }
            lanTransport.connectWithManualHost(rawHostPort)
        }
    }

    fun getLanPairingSnapshot(): LanPairingSnapshot = lanCredentialStore.getSnapshot()

    fun unpairLanOnly() {
        lanTransport.unpairAndReset()
    }

    fun unpairWanOnly() {
        relayTransport.unpairAndReset()
    }

    override fun reconnectNow() {
        currentDelegate().reconnectNow()
    }

    override fun sendPingNow() {
        currentDelegate().sendPingNow()
    }

    override fun pulseFromDoze() {
        scope.launch {
            if (started && latestSettings.autoNetworkSwitch) {
                evaluateNetworkAndMaybeSwitch(forceCheck = false)
            }
            currentDelegate().pulseFromDoze()
        }
    }

    override fun onForegroundResume() {
        scope.launch {
            if (!started) {
                start()
                return@launch
            }
            if (latestSettings.autoNetworkSwitch) {
                evaluateNetworkAndMaybeSwitch(forceCheck = false)
            }
            currentDelegate().onForegroundResume()
        }
    }

    override fun submitPairingCode(code: String) {
        currentDelegate().submitPairingCode(code)
    }

    override fun unpairAndReset() {
        currentDelegate().unpairAndReset()
    }

    fun applyNewRelayConfig(newUrl: String, trustSelfSigned: Boolean) {
        relayTransport.applyNewRelayConfig(newUrl, trustSelfSigned)
    }

    override fun sendEnvelope(type: String, payload: JsonObject, reqId: String): Boolean {
        return currentDelegate().sendEnvelope(type, payload, reqId)
    }

    private fun registerNetworkMonitor() {
        if (networkCallbackRegistered) return
        val cm = appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return
        runCatching {
            cm.registerDefaultNetworkCallback(object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    scheduleDebouncedNetworkEvaluation()
                }

                override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
                    // Only trigger evaluation if physical network bearer/handle changed
                    val cur = networkDetector(appContext)
                    if (cur.networkKey != lastPhysicalNet.networkKey) {
                        scheduleDebouncedNetworkEvaluation()
                    }
                }

                override fun onLost(network: Network) {
                    scheduleDebouncedNetworkEvaluation()
                }
            })
            networkCallbackRegistered = true
        }
    }
}
