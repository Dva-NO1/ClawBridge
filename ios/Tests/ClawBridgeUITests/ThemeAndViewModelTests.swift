import Foundation
import XCTest
import ClawBridgeProtocol
import ClawBridgeSecurity
import ClawBridgeNet
import ClawBridgeCore
import ClawBridgePlatform
@testable import ClawBridgeUI

// MARK: - Deterministic Biometric Test Double for UI & RuntimeBinder Gate Verification

private final class StubUIBiometricContext: BiometricContextProtocol, @unchecked Sendable {
    private let lock = NSLock()
    var available: Bool
    var kind: BiometricHardwareKind
    var domainDigestHex: String?
    var nextEvaluation: BiometricEvaluationResult

    init(
        available: Bool = true,
        kind: BiometricHardwareKind = .faceID,
        domainDigestHex: String? = String(repeating: "a", count: 64),
        nextEvaluation: BiometricEvaluationResult = .success
    ) {
        self.available = available
        self.kind = kind
        self.domainDigestHex = domainDigestHex
        self.nextEvaluation = nextEvaluation
    }

    func probeAvailability() -> BiometricAvailabilitySnapshot {
        lock.lock()
        defer { lock.unlock() }
        return BiometricAvailabilitySnapshot(
            isAvailable: available,
            kind: kind,
            unavailabilityReason: available ? nil : .biometryUnavailable,
            domainStateDigestHex: available ? domainDigestHex : nil
        )
    }

    func evaluateBiometrics(reason: String) async -> BiometricEvaluationResult {
        lock.lock()
        let result = nextEvaluation
        lock.unlock()
        return result
    }
}

// MARK: - Module E (`ClawBridgeUI`) Comprehensive Unit & Integration Tests

final class ThemeAndViewModelTests: XCTestCase {

    // MARK: 1. 10 Curated Theme Presets (5 Dark + 5 Light) Parity with Android `ThemeColorPicker.kt`

    func testAllTenCuratedThemePresetsMatchAndroidBaselineColorsAndIds() {
        let dark = ClawThemePresets.darkPresets
        let light = ClawThemePresets.lightPresets
        XCTAssertEqual(dark.count, 5)
        XCTAssertEqual(light.count, 5)

        let allIds = (dark + light).map(\.id)
        XCTAssertEqual(Set(allIds).count, 10, "All 10 preset IDs must be globally unique")

        // Verify Dark Presets (1:1 with Android DARK_THEME_PRESETS)
        XCTAssertEqual(dark[0].id, "aurora_default")
        XCTAssertEqual(dark[0].name, "极光晴空")
        XCTAssertEqual(dark[0].previewArgb, 0xFF6384FF)
        XCTAssertFalse(dark[0].overrides.hasAnyCustom)

        XCTAssertEqual(dark[1].id, "sakura_night")
        XCTAssertEqual(dark[1].overrides.canvasArgb, 0xFF16111F)
        XCTAssertEqual(dark[1].overrides.surfaceArgb, 0xFF211A2E)
        XCTAssertEqual(dark[1].overrides.chromeBarArgb, 0xFF1A1426)
        XCTAssertEqual(dark[1].overrides.primaryArgb, 0xFFF472B6)
        XCTAssertEqual(dark[1].overrides.accentArgb, 0xFFFB7185)
        XCTAssertEqual(dark[1].overrides.userBubbleArgb, 0xFF4A2545)

        XCTAssertEqual(dark[2].id, "mint_forest")
        XCTAssertEqual(dark[2].overrides.primaryArgb, 0xFF10B981)
        XCTAssertEqual(dark[2].overrides.accentArgb, 0xFF2DD4BF)

        XCTAssertEqual(dark[3].id, "twilight_violet")
        XCTAssertEqual(dark[3].overrides.primaryArgb, 0xFF8B5CF6)
        XCTAssertEqual(dark[3].overrides.accentArgb, 0xFFC084FC)

        XCTAssertEqual(dark[4].id, "ocean_amber")
        XCTAssertEqual(dark[4].overrides.primaryArgb, 0xFFF59E0B)
        XCTAssertEqual(dark[4].overrides.accentArgb, 0xFF38BDF8)

        // Verify Light Presets (1:1 with Android LIGHT_THEME_PRESETS)
        XCTAssertEqual(light[0].id, "daylight_default")
        XCTAssertEqual(light[0].name, "晨曦晴空")
        XCTAssertEqual(light[0].previewArgb, 0xFF4F6EF7)
        XCTAssertFalse(light[0].overrides.hasAnyCustom)

        XCTAssertEqual(light[1].id, "peach_cream")
        XCTAssertEqual(light[1].overrides.canvasArgb, 0xFFFFF7F5)
        XCTAssertEqual(light[1].overrides.primaryArgb, 0xFFEC4899)
        XCTAssertEqual(light[1].overrides.userBubbleArgb, 0xFFFFE4EC)

        XCTAssertEqual(light[2].id, "mint_breeze")
        XCTAssertEqual(light[2].overrides.primaryArgb, 0xFF059669)
        XCTAssertEqual(light[2].overrides.accentArgb, 0xFF0D9488)

        XCTAssertEqual(light[3].id, "lavender_mist")
        XCTAssertEqual(light[3].overrides.primaryArgb, 0xFF7C3AED)
        XCTAssertEqual(light[3].overrides.accentArgb, 0xFF6366F1)

        XCTAssertEqual(light[4].id, "pure_paper")
        XCTAssertEqual(light[4].overrides.canvasArgb, 0xFFF8FAFC)
        XCTAssertEqual(light[4].overrides.primaryArgb, 0xFF1E293B)
        XCTAssertEqual(light[4].overrides.accentArgb, 0xFF2563EB)

        XCTAssertEqual(ClawThemePresets.presets(isDark: true), dark)
        XCTAssertEqual(ClawThemePresets.presets(isDark: false), light)
    }

    // MARK: 2. `SectionColorOverrides` `key=#RRGGBB;...` Android Wire/Storage Parity

    func testSectionColorOverridesBidirectionalWireSerializationParityWithAndroid() {
        let sakura = ClawThemePresets.darkPresets[1].overrides
        let serialized = sakura.serialize()
        XCTAssertEqual(
            serialized,
            "canvas=#16111F;surface=#211A2E;chromeBar=#1A1426;primary=#F472B6;accent=#FB7185;userBubble=#4A2545"
        )

        // Round-trip all 10 presets
        for preset in (ClawThemePresets.darkPresets + ClawThemePresets.lightPresets) {
            let encoded = preset.overrides.serialize()
            let decoded = SectionColorOverrides.deserialize(encoded)
            XCTAssertEqual(decoded, preset.overrides, "Failed round-trip for preset \(preset.id)")
        }

        // Lowercase, whitespace, 8-digit ARGB, and unknown/malformed token resilience
        let noisyRaw = "  primary = #2563eb ; unknownKey=#112233 ; malformed ; userBubble = #FFE2E8F0 ; "
        let parsed = SectionColorOverrides.deserialize(noisyRaw)
        XCTAssertNil(parsed.canvasArgb)
        XCTAssertEqual(parsed.primaryArgb, 0xFF2563EB)
        XCTAssertEqual(parsed.userBubbleArgb, 0xFFE2E8F0)
        XCTAssertEqual(parsed.serialize(), "primary=#2563EB;userBubble=#E2E8F0")

        // Mutating & clearing individual sections
        let cleared = parsed.withColor(.primary, argb: nil).withColor(.userBubble, argb: nil)
        XCTAssertFalse(cleared.hasAnyCustom)
        XCTAssertEqual(cleared.serialize(), "")
    }

    // MARK: 3. WCAG Relative Luminance (`> 0.48`) & Automatic Foreground Ink Contrast Flip

    func testWCAGLuminanceThresholdAutomaticForegroundInkContrastFlip() {
        XCTAssertEqual(ClawColorMath.luminance(0xFF000000), 0.0, accuracy: 0.0001)
        XCTAssertEqual(ClawColorMath.luminance(0xFFFFFFFF), 1.0, accuracy: 0.0001)

        // Case A: User is in Dark Mode (`isDarkMode: true`) but picks a bright ivory surface (`0xFFFAF9FF`, lum > 0.48)
        let darkWithBrightSurface = ClawPalette.build(
            from: ClawThemeConfig(
                isDarkMode: true,
                darkOverrides: SectionColorOverrides(
                    surfaceArgb: 0xFFFAF9FF,
                    primaryArgb: 0xFFFBBF24, // Bright amber (`lum > 0.48`) -> dark `onPrimary`
                    userBubbleArgb: 0xFFFFE4EC // Light pastel bubble (`lum > 0.48`) -> dark bubble ink
                )
            )
        )
        XCTAssertTrue(ClawColorMath.luminance(0xFFFAF9FF) > 0.48)
        XCTAssertFalse(darkWithBrightSurface.isDark, "Palette must flip to light ink scheme when custom surface luminance > 0.48")
        XCTAssertEqual(darkWithBrightSurface.textPrimaryArgb, 0xFF111827)
        XCTAssertEqual(darkWithBrightSurface.onPrimaryArgb, 0xFF0F172A)
        XCTAssertEqual(darkWithBrightSurface.userBubbleTextArgb, 0xFF111827)

        // Case B: User is in Light Mode (`isDarkMode: false`) but picks a deep midnight surface (`0xFF0E1320`, lum <= 0.48)
        let lightWithDarkSurface = ClawPalette.build(
            from: ClawThemeConfig(
                isDarkMode: false,
                lightOverrides: SectionColorOverrides(
                    surfaceArgb: 0xFF0E1320,
                    primaryArgb: 0xFF2563EB, // Deep royal blue (`lum <= 0.48`) -> white `onPrimary`
                    userBubbleArgb: 0xFF1E3A5F // Dark navy bubble (`lum <= 0.48`) -> light bubble ink
                )
            )
        )
        XCTAssertTrue(ClawColorMath.luminance(0xFF0E1320) <= 0.48)
        XCTAssertTrue(lightWithDarkSurface.isDark, "Palette must flip to light-on-dark ink when custom surface luminance <= 0.48")
        XCTAssertEqual(lightWithDarkSurface.textPrimaryArgb, 0xFFF4F7FE)
        XCTAssertEqual(lightWithDarkSurface.onPrimaryArgb, 0xFFFFFFFF)
        XCTAssertEqual(lightWithDarkSurface.userBubbleTextArgb, 0xFFF8FAFC)
    }

    // MARK: 4. 2D HSV Color Picker `argbToHSV` <-> `hsvToARGB` Round-Trip Precision

    func testHsvAndArgbRoundTripPrecisionAcrossSpectrumAndAllPresets() {
        var sampleColors: [UInt32] = [
            0xFF000000, 0xFF808080, 0xFFFFFFFF,
            0xFFFF0000, 0xFF00FF00, 0xFF0000FF,
            0xFFFFFF00, 0xFF00FFFF, 0xFFFF00FF,
            0xFF6384FF, 0xFF2DD4BF, 0xFFF472B6,
        ]
        for preset in (ClawThemePresets.darkPresets + ClawThemePresets.lightPresets) {
            sampleColors.append(preset.previewArgb)
            for key in ThemeSectionKey.allCases {
                if let custom = preset.overrides[key] {
                    sampleColors.append(custom)
                }
            }
        }

        for original in sampleColors {
            let hsv = ClawColorMath.argbToHSV(original)
            XCTAssertGreaterThanOrEqual(hsv.hue, 0.0)
            XCTAssertLessThan(hsv.hue, 360.0)
            XCTAssertGreaterThanOrEqual(hsv.saturation, 0.0)
            XCTAssertLessThanOrEqual(hsv.saturation, 1.0)
            XCTAssertGreaterThanOrEqual(hsv.value, 0.0)
            XCTAssertLessThanOrEqual(hsv.value, 1.0)

            let reconstructed = ClawColorMath.hsvToARGB(
                hue: hsv.hue,
                saturation: hsv.saturation,
                value: hsv.value
            )
            let origR = Int((original >> 16) & 0xFF)
            let origG = Int((original >> 8) & 0xFF)
            let origB = Int(original & 0xFF)
            let recR = Int((reconstructed >> 16) & 0xFF)
            let recG = Int((reconstructed >> 8) & 0xFF)
            let recB = Int(reconstructed & 0xFF)

            XCTAssertLessThanOrEqual(abs(origR - recR), 1, "Red channel drift on \(ClawColorMath.formatHex(original))")
            XCTAssertLessThanOrEqual(abs(origG - recG), 1, "Green channel drift on \(ClawColorMath.formatHex(original))")
            XCTAssertLessThanOrEqual(abs(origB - recB), 1, "Blue channel drift on \(ClawColorMath.formatHex(original))")
        }

        // Verify 360-degree hue wrap-around identity
        let baseBlue: UInt32 = 0xFF4F6EF7
        XCTAssertEqual(ClawColorMath.shiftHue(baseBlue, deltaDegrees: 360.0), baseBlue)
        XCTAssertEqual(ClawColorMath.shiftHue(baseBlue, deltaDegrees: -360.0), baseBlue)
    }

    // MARK: 5. Sessions Center Project Folding & Single-Session Inline Invariant

    func testSessionListBuilderProjectFoldingAndSingleSessionInlineRule() {
        let nowMs: Int64 = 1_765_000_000_000
        let rawSessions = [
            UISessionSummary(id: "s-multi-1", source: "antigravity", title: "iOS UI", project: "ClawBridge", status: "running", updatedAt: nowMs - 1_000),
            UISessionSummary(id: "s-multi-2", source: "codex", title: "Proto Vectors", project: "ClawBridge", status: "done", updatedAt: nowMs - 5_000),
            UISessionSummary(id: "s-solo-1", source: "dsh", title: "Quick Script", project: "SoloTool", status: "done", updatedAt: nowMs - 2_000),
            UISessionSummary(id: "s-pinned", source: "antigravity", title: "Pinned Ops", project: "ClawBridge", status: "done", updatedAt: nowMs - 9_000),
        ]
        let models = rawSessions.map(UISessionListBuilder.buildDisplayModel)

        let expandedEntries = UISessionListBuilder.buildEntries(
            filtered: models,
            pinnedIds: ["s-pinned"],
            viewMode: .project,
            expandedProjects: ["ClawBridge": true],
            searchActive: false,
            nowMs: nowMs
        )

        // 1) Pinned section comes first
        XCTAssertEqual(expandedEntries.first?.id, "hdr-pinned")

        // 2) Multi-session unpinned project ("ClawBridge" has 2 unpinned sessions) creates a collapsible `.projectHeader`
        let clawHeaderExists = expandedEntries.contains { entry in
            if case let .projectHeader(_, name, count, hasActive, expanded) = entry {
                return name == "ClawBridge" && count == 2 && hasActive && expanded
            }
            return false
        }
        XCTAssertTrue(clawHeaderExists, "Multi-session project must emit a collapsible project header")

        // 3) Single-session project ("SoloTool" has only 1 session) MUST NOT emit a redundant `.projectHeader`
        let soloHeaderExists = expandedEntries.contains { entry in
            if case let .projectHeader(_, name, _, _, _) = entry {
                return name == "SoloTool"
            }
            return false
        }
        XCTAssertFalse(soloHeaderExists, "Single-session project must render inline without a redundant project group header")

        let soloInlineRowExists = expandedEntries.contains { entry in
            if case let .sessionRow(_, model, _, showProjectInline, _) = entry {
                return model.raw.id == "s-solo-1" && showProjectInline
            }
            return false
        }
        XCTAssertTrue(soloInlineRowExists)

        // 4) Android v2.3.5 workspace display, desktop client stats & per-project client sources parity
        XCTAssertEqual(UISessionListBuilder.formatWorkspaceRootDisplay("C:\\Users\\Dev\\Desktop"), "C盘桌面")
        XCTAssertEqual(UISessionListBuilder.formatWorkspaceRootDisplay("C:\\Users\\Dev\\Desktop\\mobile-workspace"), "C盘桌面 / mobile-workspace")
        let stats = UISessionListBuilder.computeDesktopSoftwareStats(from: rawSessions)
        XCTAssertEqual(stats.antigravity.total, 2)
        XCTAssertEqual(stats.antigravity.running, 1)
        XCTAssertEqual(stats.codex.total, 1)
        XCTAssertEqual(stats.dsh.total, 1)
        let projectSources = UISessionListBuilder.projectClientSources(from: models)
        XCTAssertEqual(projectSources["ClawBridge"], ["antigravity", "codex"])
        XCTAssertEqual(projectSources["SoloTool"], ["dsh"])
    }

    // MARK: 6. `ClawBridgeUIViewModel` + `ClawBridgeRuntimeBinder` Dual-Mode, PIN/FaceID Gate & `.apk` Block Transitions

    @MainActor
    func testRuntimeBinderDualModeHighRiskPinBaselineFaceIdFallbackAndApkExportModal() async throws {
        let suiteName = "com.clawbridge.uitests.\(UUID().uuidString)"
        let isolatedDefaults = UserDefaults(suiteName: suiteName)!
        defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClawBridgeUITests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let vault = KeychainVault(backend: InMemoryKeychainBackend())
        let logger = SanitizedLocalLogger(logDirectoryURL: tempDir.appendingPathComponent("logs", isDirectory: true))
        let pinManager = PinSecurityManager(vault: vault)
        let stubBio = StubUIBiometricContext(available: true, kind: .faceID, nextEvaluation: .failure(.cancelledOrUserChosePin))
        let bioService = BiometricAuthService(
            pinManager: pinManager,
            userDefaults: isolatedDefaults,
            contextFactory: { stubBio }
        )

        var dispatchedApprovals: [ApprovalRespondPayload] = []
        let resolvedStore = BoundedIdempotencyStore(fileURL: tempDir.appendingPathComponent("resolved.json"))
        let approvalCoordinator = ApprovalSecurityCoordinator(
            pinManager: pinManager,
            biometricService: bioService,
            resolvedStore: resolvedStore,
            logger: logger
        ) { payload in
            dispatchedApprovals.append(payload)
            return true
        }

        let connPrefs = ConnectionPreferencesStore(userDefaults: isolatedDefaults)
        let ledger = OutboundRequestLedger(fileURL: tempDir.appendingPathComponent("ledger.json"), reconcileCrashOnInit: false)
        let connCoordinator = DualModeConnectionCoordinator(
            preferences: connPrefs,
            vault: vault,
            ledger: ledger,
            logger: logger
        )
        let settingsStore = AppSettingsStore(userDefaults: isolatedDefaults)
        let sharedContainer = AppGroupSharedContainer(customDirectoryURL: tempDir, userDefaultsSuiteName: suiteName)
        let monitorStore = MonitorStore(
            transport: connCoordinator,
            settingsStore: settingsStore,
            approvalSink: approvalCoordinator,
            localStorageDirectoryURL: tempDir.appendingPathComponent("core", isDirectory: true),
            sharedContainerURL: tempDir
        )
        let permDiagnostics = IOSPermissionDiagnostics(sharedContainer: sharedContainer)
        let viewModel = ClawBridgeUIViewModel()

        let binder = ClawBridgeRuntimeBinder(
            uiViewModel: viewModel,
            connectionCoordinator: connCoordinator,
            monitorStore: monitorStore,
            settingsStore: settingsStore,
            vault: vault,
            pinManager: pinManager,
            biometricService: bioService,
            approvalCoordinator: approvalCoordinator,
            logger: logger,
            permissionDiagnostics: permDiagnostics,
            sharedContainer: sharedContainer
        )
        _ = binder

        // A. Dual-Mode Switch (`WAN` <-> `LAN`) & Smart Auto-Network Toggle
        viewModel.onSwitchModeHandler(.lan)
        XCTAssertEqual(settingsStore.settings.connectionMode, .lan)
        viewModel.onSetAutoNetworkEnabledHandler(false)
        XCTAssertFalse(settingsStore.settings.autoNetworkSwitch)

        // B. Security Iron Rule: When `hasPin == false`, Face ID toggle & high-risk biometric button MUST be hard-blocked!
        XCTAssertFalse(viewModel.appSettings.hasPin)
        XCTAssertFalse(viewModel.onSetBiometricUnlockHandler(true), "Enabling Face ID without a PIN baseline must be rejected")

        let highRiskOne = PendingApproval(
            approvalId: "ap-high-1",
            sessionId: "sess-1",
            source: "codex",
            project: "ClawBridge",
            title: "执行高危脚本",
            commandPreview: "rm -rf ./build_cache",
            riskLevel: .high,
            ts: 1_765_000_001_000
        )
        approvalCoordinator.ingestSingleApproval(highRiskOne)
        XCTAssertEqual(viewModel.pendingApprovals.count, 1)

        viewModel.onRequestApproveItemHandler(viewModel.pendingApprovals[0])
        let gateBeforePin = try XCTUnwrap(viewModel.activeSecurityGate)
        XCTAssertFalse(gateBeforePin.hasPinConfigured)
        XCTAssertFalse(gateBeforePin.canUseBiometricsNow, "Biometric unlock must never be offered before setting 4-6 digit PIN")

        // C. First-time 4-6 digit PIN setup inside `ApprovalGateSheet` immediately verifies & dispatches `pinVerified: true`
        viewModel.onSubmitPinInGateHandler("246810")
        XCTAssertTrue(viewModel.appSettings.hasPin)
        XCTAssertNil(viewModel.activeSecurityGate)
        XCTAssertEqual(dispatchedApprovals.count, 1)
        XCTAssertEqual(dispatchedApprovals.first?.approvalId, "ap-high-1")
        XCTAssertEqual(dispatchedApprovals.first?.decision, .approve)
        XCTAssertEqual(dispatchedApprovals.first?.pinVerified, true)

        // D. Now that `hasPin == true`, enable Face ID -> next high-risk approval offers Face ID & falls back seamlessly to PIN on cancel
        XCTAssertTrue(viewModel.onSetBiometricUnlockHandler(true))
        let highRiskTwo = PendingApproval(
            approvalId: "ap-high-2",
            sessionId: "sess-1",
            source: "antigravity",
            project: "ClawBridge",
            title: "修改生产配置",
            commandPreview: "git reset --hard HEAD~1",
            riskLevel: .high,
            ts: 1_765_000_002_000
        )
        approvalCoordinator.ingestSingleApproval(highRiskTwo)
        let uiHighTwo = try XCTUnwrap(viewModel.pendingApprovals.first(where: { $0.approvalId == "ap-high-2" }))
        viewModel.onRequestApproveItemHandler(uiHighTwo)

        let gateWithFaceId = try XCTUnwrap(viewModel.activeSecurityGate)
        XCTAssertTrue(gateWithFaceId.hasPinConfigured)
        XCTAssertTrue(gateWithFaceId.canUseBiometricsNow)

        // Simulate user cancelling Face ID -> seamlessly stays in sheet with fallback hint & PIN pad
        await viewModel.onTriggerBiometricInGateHandler()
        let gateAfterCancel = try XCTUnwrap(viewModel.activeSecurityGate)
        XCTAssertFalse(gateAfterCancel.canUseBiometricsNow)
        XCTAssertNotNil(gateAfterCancel.biometricFallbackHint)

        // E. Explicit `.apk` Install Restriction Alert vs Standard PDF QuickLook Modal (Alignment Spec 5.2 P5)
        let apkURL = tempDir.appendingPathComponent("clawbridge-release.apk")
        viewModel.onOpenDownloadedFileHandler(apkURL, "application/vnd.android.package-archive")
        let apkModal = try XCTUnwrap(viewModel.activeFileExportModal)
        XCTAssertTrue(apkModal.isBlockedExecutable, ".apk must trigger explicit iOS install restriction modal")
        XCTAssertFalse(apkModal.message.isEmpty)

        let pdfURL = tempDir.appendingPathComponent("spec.pdf")
        viewModel.onOpenDownloadedFileHandler(pdfURL, "application/pdf")
        let pdfModal = try XCTUnwrap(viewModel.activeFileExportModal)
        XCTAssertFalse(pdfModal.isBlockedExecutable)
        XCTAssertEqual(pdfModal.message, "quick_look")

        // F. `onCreateProjectHandler` 5-arg signature `(name, source, modelId, modelLabel, prompt)` & Windows reserved name guard
        viewModel.onCreateProjectHandler("CON", "codex", "gpt-5.4", "GPT-5.4", "Init repo")
        XCTAssertFalse(viewModel.projectCreation.creating)
        XCTAssertNotNil(viewModel.projectCreation.error, "Windows reserved folder name CON must be rejected")

        viewModel.onClearProjectErrorHandler()
        XCTAssertNil(viewModel.projectCreation.error)

        viewModel.onCreateProjectHandler("ClawBridgeDemo", "codex", "gpt-5.4", "GPT-5.4", "Create SwiftUI demo")
        XCTAssertFalse(viewModel.projectCreation.creating)
        XCTAssertNotNil(viewModel.projectCreation.error, "Offline transport must surface explicit desktop-disconnected error")
    }

    // MARK: 7. `ClawBridgeRuntimeBinder` Symbol Manifest Sync & Single Pre-Send PIN Gate

    @MainActor
    func testRuntimeBinderSymbolManifestBindingAndSingleSendPinGate() async throws {
        let suiteName = "com.clawbridge.uitests.symbol.\(UUID().uuidString)"
        let isolatedDefaults = UserDefaults(suiteName: suiteName)!
        defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClawBridgeUISymbolTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let vault = KeychainVault(backend: InMemoryKeychainBackend())
        let logger = SanitizedLocalLogger(logDirectoryURL: tempDir.appendingPathComponent("logs", isDirectory: true))
        let pinManager = PinSecurityManager(vault: vault)
        _ = try pinManager.setupInitialPin("246810")
        let bioService = BiometricAuthService(
            pinManager: pinManager,
            userDefaults: isolatedDefaults,
            contextFactory: { StubUIBiometricContext(available: false, kind: .none) }
        )
        let resolvedStore = BoundedIdempotencyStore(fileURL: tempDir.appendingPathComponent("resolved.json"))
        let approvalCoordinator = ApprovalSecurityCoordinator(
            pinManager: pinManager,
            biometricService: bioService,
            resolvedStore: resolvedStore,
            logger: logger
        ) { _ in true }

        let connPrefs = ConnectionPreferencesStore(userDefaults: isolatedDefaults)
        let ledger = OutboundRequestLedger(fileURL: tempDir.appendingPathComponent("ledger.json"), reconcileCrashOnInit: false)
        let connCoordinator = DualModeConnectionCoordinator(
            preferences: connPrefs,
            vault: vault,
            ledger: ledger,
            logger: logger
        )
        let settingsStore = AppSettingsStore(userDefaults: isolatedDefaults)
        let sharedContainer = AppGroupSharedContainer(customDirectoryURL: tempDir, userDefaultsSuiteName: suiteName)
        let monitorStore = MonitorStore(
            transport: connCoordinator,
            settingsStore: settingsStore,
            approvalSink: approvalCoordinator,
            localStorageDirectoryURL: tempDir.appendingPathComponent("core", isDirectory: true),
            sharedContainerURL: tempDir
        )
        let permDiagnostics = IOSPermissionDiagnostics(sharedContainer: sharedContainer)
        let viewModel = ClawBridgeUIViewModel()

        let binder = ClawBridgeRuntimeBinder(
            uiViewModel: viewModel,
            connectionCoordinator: connCoordinator,
            monitorStore: monitorStore,
            settingsStore: settingsStore,
            vault: vault,
            pinManager: pinManager,
            biometricService: bioService,
            approvalCoordinator: approvalCoordinator,
            logger: logger,
            permissionDiagnostics: permDiagnostics,
            sharedContainer: sharedContainer
        )
        _ = binder

        // A. `openSession` immediately hydrates offline built-in commands in `viewModel.symbolManifest`
        let uiSession = UISessionSummary(
            id: "sess-ui-sym-1",
            source: "dsh",
            title: "DSH 符号补全联调",
            project: "ClawBridge",
            workspacePath: "C:/work/clawbridge",
            status: "done",
            updatedAt: 1_800_000_000_000
        )
        viewModel.openSession(uiSession)
        XCTAssertEqual(viewModel.symbolManifest.sessionId, "sess-ui-sym-1")
        XCTAssertEqual(viewModel.symbolManifest.source, "dsh")
        XCTAssertTrue(viewModel.symbolManifest.isDefaultFallback)
        XCTAssertEqual(viewModel.symbolManifest.commands.count, SymbolManifestStore.defaultBuiltinCommands.count)

        // B. Live `symbol.manifest.data` frame flows reactively from `MonitorStore` -> `ClawBridgeUIViewModel`
        let livePayload = SymbolManifestDataPayload(
            ok: true,
            sessionId: "sess-ui-sym-1",
            source: "dsh",
            workspacePath: "C:/work/clawbridge",
            fetchedAt: 1_800_000_010_000,
            commands: [
                SymbolCandidateEntry(name: "swarm", description: "蜂群模式"),
                SymbolCandidateEntry(name: "goal", description: "目标模式"),
            ],
            skills: [
                SymbolCandidateEntry(name: "ui-ux-pro-max", description: "设计规范"),
            ],
            files: ["ios/Package.swift", "bridge/src/index.mjs"]
        )
        monitorStore.handleIncomingFrame(
            type: ProtocolMessageType.symbolManifestData.rawValue,
            reqId: "ui-sym-1",
            ts: 1_800_000_010_000,
            payloadData: try JSONEncoder().encode(livePayload)
        )
        XCTAssertFalse(viewModel.symbolManifest.isDefaultFallback)
        XCTAssertFalse(viewModel.symbolManifest.fromCache)
        XCTAssertEqual(viewModel.activeSymbolManifest, viewModel.symbolManifest)
        XCTAssertEqual(viewModel.symbolManifest.commands.map(\.name), ["swarm", "goal"])
        XCTAssertEqual(viewModel.symbolManifest.skills.map(\.name), ["ui-ux-pro-max"])
        XCTAssertEqual(viewModel.symbolManifest.files, ["ios/Package.swift", "bridge/src/index.mjs"])

        // Convenience refresh & request APIs delegate cleanly through `ClawBridgeRuntimeBinder`
        viewModel.requestSymbolManifest(sessionId: "sess-ui-sym-1", source: "dsh", workspacePath: "C:/work/clawbridge", force: true)
        viewModel.refreshCurrentSessionSymbolManifest()
        viewModel.refreshCurrentSessionSymbolManifest(force: false)

        // C. Single-gate contract when `requirePinForSend == true`: authorizing once MUST NOT reopen a second gate
        viewModel.onUpdatePrefsHandler(true, nil, nil, nil, nil, nil)
        XCTAssertTrue(viewModel.appSettings.requirePinForSend)

        var authorizedCallbackCount = 0
        viewModel.onGateWriteActionHandler("发送消息", "发送：/swarm /goal") {
            authorizedCallbackCount += 1
            viewModel.onSendChatHandler("/swarm /goal")
        }
        XCTAssertNotNil(viewModel.activeSecurityGate, "First gate must open when requirePinForSend is enabled")
        XCTAssertEqual(authorizedCallbackCount, 0)

        viewModel.onSubmitPinInGateHandler("246810")
        XCTAssertEqual(authorizedCallbackCount, 1)
        XCTAssertNil(viewModel.activeSecurityGate, "Single-gate contract: onSendChatHandler must NOT reopen a duplicate PIN sheet")
    }
}
