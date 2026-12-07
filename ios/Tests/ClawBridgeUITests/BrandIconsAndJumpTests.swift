import CoreGraphics
import Foundation
import SwiftUI
import XCTest
import ClawBridgeCore
@testable import ClawBridgeUI

// MARK: - Client Brand Shapes, Source Mapping, Jump-to-Current-Conversation & Symbol UI XCTest Suite

@MainActor
final class BrandIconsAndJumpTests: XCTestCase {

    // MARK: - Path Inspection Helper (Headless Simulator / macOS Safe)

    private struct PathMetrics {
        var elementCount: Int = 0
        var moveCount: Int = 0
        var curveCount: Int = 0
        var closeCount: Int = 0
    }

    private func inspectPath(_ path: Path) -> PathMetrics {
        var metrics = PathMetrics()
        path.forEach { element in
            metrics.elementCount += 1
            switch element {
            case .move:
                metrics.moveCount += 1
            case .curve:
                metrics.curveCount += 1
            case .closeSubpath:
                metrics.closeCount += 1
            case .line, .quadCurve:
                break
            }
        }
        return metrics
    }

    // MARK: 1. Client Brand Shapes (`AntigravityMarkShape`, `CodexMarkShape`, `DshSharkMarkShape`)

    func testAllThreeClientBrandShapesProduceNonEmptyScaledPathsIn24x24Rect() {
        let rect24 = CGRect(x: 0, y: 0, width: 24, height: 24)
        let rect48 = CGRect(x: 0, y: 0, width: 48, height: 48)
        let wideRect = CGRect(x: 0, y: 0, width: 48, height: 24)

        let antigravityShape = AntigravityMarkShape()
        let codexShape = CodexMarkShape()
        let dshSharkShape = DshSharkMarkShape()
        let fallbackShape = ClientFallbackMarkShape()

        let antigravityPath = antigravityShape.path(in: rect24)
        let codexPath = codexShape.path(in: rect24)
        let dshPath = dshSharkShape.path(in: rect24)
        let fallbackPath = fallbackShape.path(in: rect24)

        // All shapes MUST produce non-empty paths with positive bounds inside 24x24
        let namedPaths: [(String, Path)] = [
            ("AntigravityMarkShape", antigravityPath),
            ("CodexMarkShape", codexPath),
            ("DshSharkMarkShape", dshPath),
            ("ClientFallbackMarkShape", fallbackPath),
        ]

        for (name, path) in namedPaths {
            XCTAssertFalse(path.isEmpty, "\(name) must produce a non-empty Path in 24x24 rect")
            let bounds = path.boundingRect
            XCTAssertGreaterThan(bounds.width, 12.0, "\(name) width should fill the 24x24 optical viewport")
            XCTAssertGreaterThan(bounds.height, 12.0, "\(name) height should fill the 24x24 optical viewport")
            XCTAssertGreaterThanOrEqual(bounds.minX, 0.0, "\(name) minX must stay inside 24x24 rect")
            XCTAssertGreaterThanOrEqual(bounds.minY, 0.0, "\(name) minY must stay inside 24x24 rect")
            XCTAssertLessThanOrEqual(bounds.maxX, 24.0, "\(name) maxX must stay inside 24x24 rect")
            XCTAssertLessThanOrEqual(bounds.maxY, 24.0, "\(name) maxY must stay inside 24x24 rect")
        }

        // Verify faithful 1:1 vector topology (not simplified placeholders or generic polygons)
        let agyMetrics = inspectPath(antigravityPath)
        XCTAssertEqual(agyMetrics.closeCount, 1, "Antigravity levitating arch should be a single closed contour")
        XCTAssertGreaterThanOrEqual(agyMetrics.curveCount, 6, "Antigravity arch must retain smooth cubic curves")

        let codexMetrics = inspectPath(codexPath)
        XCTAssertEqual(codexMetrics.closeCount, 8, "Codex blossom must contain outer knot + 7 EvenOdd negative-space cutouts")
        XCTAssertGreaterThanOrEqual(codexMetrics.curveCount, 30, "Codex blossom must retain curved petals")

        let dshMetrics = inspectPath(dshPath)
        XCTAssertEqual(dshMetrics.closeCount, 4, "DSH Shark must contain outer shark + belly + eye glint + eye crescent cutouts")
        XCTAssertGreaterThanOrEqual(dshMetrics.curveCount, 50, "DSH Shark must use official whale-shark silhouette curves, not a pentagon")

        let fallbackMetrics = inspectPath(fallbackPath)
        XCTAssertGreaterThanOrEqual(fallbackMetrics.moveCount, 4, "Fallback 2x2 tile glyph must contain 4 rounded tiles")

        // Verify zero-sized rect returns empty path safely without NaN/crash
        XCTAssertTrue(antigravityShape.path(in: .zero).isEmpty)
        XCTAssertTrue(codexShape.path(in: .zero).isEmpty)
        XCTAssertTrue(dshSharkShape.path(in: .zero).isEmpty)
        XCTAssertTrue(fallbackShape.path(in: .zero).isEmpty)

        // Verify proportional 2x scaling in 48x48 rect
        let dsh48Bounds = dshSharkShape.path(in: rect48).boundingRect
        let dsh24Bounds = dshPath.boundingRect
        XCTAssertEqual(dsh48Bounds.width, dsh24Bounds.width * 2.0, accuracy: 0.05)
        XCTAssertEqual(dsh48Bounds.height, dsh24Bounds.height * 2.0, accuracy: 0.05)

        // Verify aspect-ratio-preserving horizontal centering in non-square 48x24 rect
        let codexWideBounds = codexShape.path(in: wideRect).boundingRect
        let codex24Bounds = codexPath.boundingRect
        XCTAssertEqual(codexWideBounds.width, codex24Bounds.width, accuracy: 0.05)
        XCTAssertEqual(codexWideBounds.minX, codex24Bounds.minX + 12.0, accuracy: 0.05)
    }

    // MARK: 2. `ClientBrandKind(source:)` Mapping, Aliases, Palette & View Construction

    func testClientBrandKindSourceMappingMetadataAndIconViewInitialization() {
        // Canonical wire keys
        XCTAssertEqual(ClientBrandKind(source: "dsh"), .dsh)
        XCTAssertEqual(ClientBrandKind(source: "codex"), .codex)
        XCTAssertEqual(ClientBrandKind(source: "antigravity"), .antigravity)

        // Aliases, mixed case & surrounding whitespace
        XCTAssertEqual(ClientBrandKind(source: " DSH "), .dsh)
        XCTAssertEqual(ClientBrandKind(source: "deepseek"), .dsh)
        XCTAssertEqual(ClientBrandKind(source: "DeepSeek"), .dsh)
        XCTAssertEqual(ClientBrandKind(source: "Codex\n"), .codex)
        XCTAssertEqual(ClientBrandKind(source: "openai"), .codex)
        XCTAssertEqual(ClientBrandKind(source: "OpenAI"), .codex)
        XCTAssertEqual(ClientBrandKind(source: "ANTIGRAVITY"), .antigravity)
        XCTAssertEqual(ClientBrandKind(source: "agy"), .antigravity)

        // Aggregate / empty / unknown sources return nil so fallback glyph renders
        XCTAssertNil(ClientBrandKind(source: "all"))
        XCTAssertNil(ClientBrandKind(source: "ALL"))
        XCTAssertNil(ClientBrandKind(source: ""))
        XCTAssertNil(ClientBrandKind(source: "   "))
        XCTAssertNil(ClientBrandKind(source: "unknown-client"))

        // Display names, localized labels, badges & canonical helpers
        XCTAssertEqual(ClientBrandKind.allCases, [.antigravity, .codex, .dsh])
        XCTAssertEqual(ClientBrandKind.antigravity.displayName, "Antigravity")
        XCTAssertEqual(ClientBrandKind.codex.displayName, "Codex")
        XCTAssertEqual(ClientBrandKind.dsh.displayName, "DSH")

        XCTAssertEqual(ClientBrandKind.antigravity.localizedName, "反重力")
        XCTAssertEqual(ClientBrandKind.codex.localizedName, "Codex")
        XCTAssertEqual(ClientBrandKind.dsh.localizedName, "DSH")

        XCTAssertEqual(ClientBrandKind.antigravity.badgeLabel, "AGY")
        XCTAssertEqual(ClientBrandKind.codex.badgeLabel, "Codex")
        XCTAssertEqual(ClientBrandKind.dsh.badgeLabel, "DSH")

        XCTAssertEqual(ClientBrandKind.canonicalName(for: "dsh"), "DSH")
        XCTAssertEqual(ClientBrandKind.canonicalName(for: "codex"), "Codex")
        XCTAssertEqual(ClientBrandKind.canonicalName(for: "antigravity"), "Antigravity")
        XCTAssertEqual(ClientBrandKind.canonicalName(for: "all"), "全部")
        XCTAssertEqual(ClientBrandKind.canonicalName(for: ""), "全部")
        XCTAssertEqual(ClientBrandKind.canonicalName(for: " CustomCLI "), "CustomCLI")

        XCTAssertEqual(ClientBrandKind.normalizedKey(for: "deepseek"), "dsh")
        XCTAssertEqual(ClientBrandKind.normalizedKey(for: "openai"), "codex")
        XCTAssertEqual(ClientBrandKind.normalizedKey(for: "unknown"), "antigravity")

        // Official DeepSeek whale-shark light/dark hex parity with Android ClientBrandIcons.kt
        XCTAssertEqual(ClientBrandPalette.dshOfficialBlueLightArgb, 0xFF4D6BFE)
        XCTAssertEqual(ClientBrandPalette.dshOfficialBlueDarkArgb, 0xFF6C8EFF)

        // Headless view construction sanity check across both initializers & dark/light palettes
        let darkPalette = ClawPalette.build(from: ClawThemeConfig(isDarkMode: true))
        let lightPalette = ClawPalette.build(from: ClawThemeConfig(isDarkMode: false))
        for kind in ClientBrandKind.allCases {
            _ = kind.badgeBackground(in: darkPalette)
            _ = kind.badgeBorder(in: lightPalette)
            _ = kind.badgeText(in: darkPalette)
            _ = kind.brandTint(in: lightPalette)

            let iconBySource = ClientBrandIconView(source: kind.rawValue, size: 18, showContainer: true)
            XCTAssertEqual(iconBySource.source, kind.rawValue)
            XCTAssertEqual(iconBySource.size, 18)
            XCTAssertTrue(iconBySource.showContainer)

            let iconByKind = ClientBrandIconView(kind: kind, size: 24, colorOverride: .white, showContainer: false)
            XCTAssertEqual(iconByKind.source, kind.rawValue)
            XCTAssertEqual(iconByKind.size, 24)
            XCTAssertFalse(iconByKind.showContainer)
        }
        let fallbackIcon = ClientBrandIconView(source: "all", size: 16)
        XCTAssertEqual(fallbackIcon.source, "all")
    }

    // MARK: 3. Jump-to-Current-Conversation (`JumpToCurrentVisibilityModel`) State Transitions

    func testJumpToCurrentVisibilityShowsWhenScrolledUpAndHidesAtBottomOrAfterJumpTap() {
        XCTAssertEqual(JumpToCurrentVisibilityModel.bottomAnchorID, "chat_stream_bottom_anchor")

        // 1. Empty message stream never displays jump button
        var model = JumpToCurrentVisibilityModel(
            isMessageStreamTabActive: true,
            messageCount: 0,
            isBottomAnchorAppeared: false,
            initialScrollRestored: true
        )
        XCTAssertTrue(model.isAtBottom)
        XCTAssertFalse(model.isScrolledAway)
        XCTAssertFalse(model.shouldShowJumpButton)

        // 2. Populated conversation parked at bottom hides jump button
        model.resetForSession(messageCount: 12, restoredAtBottom: true)
        model.updateScrollGeometry(bottomAnchorMaxY: 590.0, viewportHeight: 600.0)
        XCTAssertTrue(model.isAtBottom)
        XCTAssertFalse(model.isScrolledAway)
        XCTAssertFalse(model.shouldShowJumpButton)
        XCTAssertFalse(model.hasUnreadNewMessages)

        // Within default 28pt tolerance (`626 <= 600 + 28`) still counts as at-bottom
        model.updateScrollGeometry(bottomAnchorMaxY: 626.0, viewportHeight: 600.0)
        XCTAssertTrue(model.isAtBottom)
        XCTAssertFalse(model.shouldShowJumpButton)

        // 3. Scrolled up via geometry fallback (e.g., single tall message pushes bottom anchor below viewport fold)
        model.updateScrollGeometry(bottomAnchorMaxY: 740.0, viewportHeight: 600.0)
        XCTAssertFalse(model.isAtBottom)
        XCTAssertTrue(model.isScrolledAway)
        XCTAssertTrue(model.shouldShowJumpButton, "Button must appear when bottom anchor falls below viewport + tolerance")

        // 4. Scrolled far up so LazyVStack unmounts the bottom anchor
        model.updateBottomAnchorVisibility(appeared: false)
        XCTAssertNil(model.bottomAnchorMaxY)
        XCTAssertFalse(model.isAtBottom)
        XCTAssertTrue(model.shouldShowJumpButton, "Button must remain visible when bottom anchor is off-screen")

        // 5. New incoming message & streaming updates mark unread badge while scrolled up
        model.handleMessageCountChanged(to: 13)
        XCTAssertTrue(model.hasUnreadNewMessages)
        XCTAssertTrue(model.shouldShowJumpButton)

        model.handleStreamingContentUpdated()
        XCTAssertTrue(model.hasUnreadNewMessages)

        // 6. Tapping the Jump-to-Current-Conversation button immediately hides button & clears unread dot
        model.handleJumpToBottomTapped()
        XCTAssertTrue(model.isAtBottom)
        XCTAssertFalse(model.isScrolledAway)
        XCTAssertFalse(model.shouldShowJumpButton, "Button must hide immediately after jump tap")
        XCTAssertFalse(model.hasUnreadNewMessages)
        XCTAssertEqual(model.bottomAnchorMaxY, 600.0)

        // 7. Manual scroll back to bottom without tapping jump also hides button & clears unread dot
        model.updateBottomAnchorVisibility(appeared: false)
        model.handleStreamingContentUpdated()
        XCTAssertTrue(model.shouldShowJumpButton)
        XCTAssertTrue(model.hasUnreadNewMessages)

        model.updateBottomAnchorVisibility(appeared: true)
        model.updateScrollGeometry(bottomAnchorMaxY: 605.0, viewportHeight: 600.0)
        XCTAssertTrue(model.isAtBottom)
        XCTAssertFalse(model.shouldShowJumpButton)
        XCTAssertFalse(model.hasUnreadNewMessages)
    }

    func testJumpToCurrentVisibilitySubTabsInitialRestoreGuardAndSessionSwitchReset() {
        var model = JumpToCurrentVisibilityModel(
            isMessageStreamTabActive: true,
            messageCount: 8,
            isBottomAnchorAppeared: false,
            initialScrollRestored: false
        )

        // Before initial scroll restoration finishes, jump button must NOT flicker visible
        XCTAssertTrue(model.isScrolledAway)
        XCTAssertFalse(model.shouldShowJumpButton)

        model.initialScrollRestored = true
        XCTAssertTrue(model.shouldShowJumpButton)

        // Switching to Subagents or Artifacts tab hides the chat jump button
        model.handleSubTabChanged(isMessageStream: false)
        XCTAssertFalse(model.shouldShowJumpButton)

        // Switching back to message stream while still scrolled up restores visibility
        model.handleSubTabChanged(isMessageStream: true)
        XCTAssertTrue(model.shouldShowJumpButton)

        // Switching to another session parked mid-history resets unread flag and shows jump pill
        model.handleMessageCountChanged(to: 9)
        XCTAssertTrue(model.hasUnreadNewMessages)
        model.resetForSession(messageCount: 20, restoredAtBottom: false)
        XCTAssertFalse(model.hasUnreadNewMessages)
        XCTAssertTrue(model.initialScrollRestored)
        XCTAssertTrue(model.shouldShowJumpButton)

        // Switching to a fresh session restored at bottom hides jump pill
        model.resetForSession(messageCount: 20, restoredAtBottom: true)
        XCTAssertTrue(model.isAtBottom)
        XCTAssertFalse(model.shouldShowJumpButton)

        // Clearing messages returns to safe bottom state
        model.updateBottomAnchorVisibility(appeared: false)
        model.handleMessageCountChanged(to: 0)
        XCTAssertTrue(model.isAtBottom)
        XCTAssertFalse(model.shouldShowJumpButton)
        XCTAssertFalse(model.hasUnreadNewMessages)
    }

    // MARK: 4. `SymbolAutocompleteDisplayHelper` & `SymbolAutocompletePopupView` UI Contract

    func testSymbolAutocompleteDisplayHelperAndPopupViewInitialization() throws {
        XCTAssertEqual(SymbolAutocompleteDisplayHelper.emptyMatchText, "无匹配")
        XCTAssertEqual(SymbolAutocompleteDisplayHelper.defaultMaxListHeight, 220)

        // Provenance hint priority: 默认兜底 > 离线缓存 > 本地缓存 > nil (live online)
        XCTAssertEqual(
            SymbolAutocompleteDisplayHelper.sourceStatusHint(fromCache: true, isDefaultFallback: true, desktopOnline: false),
            "默认兜底"
        )
        XCTAssertEqual(
            SymbolAutocompleteDisplayHelper.sourceStatusHint(fromCache: true, isDefaultFallback: false, desktopOnline: false),
            "离线缓存"
        )
        XCTAssertEqual(
            SymbolAutocompleteDisplayHelper.sourceStatusHint(fromCache: true, isDefaultFallback: false, desktopOnline: true),
            "本地缓存"
        )
        XCTAssertNil(
            SymbolAutocompleteDisplayHelper.sourceStatusHint(fromCache: false, isDefaultFallback: false, desktopOnline: true)
        )

        XCTAssertEqual(SymbolAutocompleteDisplayHelper.matchCountLabel(0), "0 项")
        XCTAssertEqual(SymbolAutocompleteDisplayHelper.matchCountLabel(15), "15 项")
        XCTAssertEqual(SymbolAutocompleteDisplayHelper.matchCountLabel(-4), "0 项")

        let fileCandidate = SymbolCandidate(
            kind: .file,
            token: "@bridge/src/index.mjs",
            displayName: "@bridge/src/index.mjs",
            description: "",
            insertText: "@bridge/src/index.mjs"
        )
        XCTAssertEqual(SymbolAutocompleteDisplayHelper.cleanFileDisplayPath(for: fileCandidate), "bridge/src/index.mjs")
        XCTAssertEqual(
            SymbolAutocompleteDisplayHelper.accessibilityTokenIdentifier(for: fileCandidate),
            "symbol_candidate_@bridge/src/index.mjs"
        )

        // Trigger metadata parity
        XCTAssertEqual(SymbolTriggerKind.command.badgeLabel, "/ 命令")
        XCTAssertEqual(SymbolTriggerKind.skill.badgeLabel, "$ Skill")
        XCTAssertEqual(SymbolTriggerKind.file.badgeLabel, "@ 文件")
        XCTAssertEqual(SymbolTriggerKind.command.sfSymbolName, "terminal")
        XCTAssertEqual(SymbolTriggerKind.skill.sfSymbolName, "sparkles")
        XCTAssertEqual(SymbolTriggerKind.file.sfSymbolName, "doc.text")

        // Headless popup view construction for both populated and empty ("无匹配") states
        let activeQuery = try XCTUnwrap(SymbolManifestStore.detectActiveSymbolTrigger(in: "/sw"))
        let manifest = SymbolManifestState()
        let candidates = SymbolManifestStore.filterCandidates(for: activeQuery, manifest: manifest)
        XCTAssertEqual(candidates.map(\.token), ["/swarm"])

        let populatedPopup = SymbolAutocompletePopupView(
            activeQuery: activeQuery,
            candidates: candidates,
            manifest: manifest,
            desktopOnline: true,
            onSelect: { _ in },
            onRefresh: {},
            onDismiss: {}
        )
        XCTAssertEqual(populatedPopup.candidates.count, 1)
        XCTAssertTrue(populatedPopup.isDefaultFallback)

        let emptyPopup = SymbolAutocompletePopupView(
            activeQuery: ActiveSymbolQuery(kind: .command, query: "zzz", startOffset: 0, endOffset: 4),
            candidates: [],
            fromCache: false,
            isDefaultFallback: false,
            desktopOnline: true,
            onSelect: { _ in },
            onDismiss: {}
        )
        XCTAssertTrue(emptyPopup.candidates.isEmpty)
        XCTAssertEqual(emptyPopup.maxListHeight, 220)
    }
}
