// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ClawBridgeIOS",
    defaultLocalization: "zh-Hans",
    platforms: [
        .iOS(.v16),
        .macOS(.v13),
    ],
    products: [
        .library(name: "ClawBridgeProtocol", targets: ["ClawBridgeProtocol"]),
        .library(name: "ClawBridgeSecurity", targets: ["ClawBridgeSecurity"]),
        .library(name: "ClawBridgeNet", targets: ["ClawBridgeNet"]),
        .library(name: "ClawBridgeCore", targets: ["ClawBridgeCore"]),
        .library(name: "ClawBridgePlatform", targets: ["ClawBridgePlatform"]),
        .library(name: "ClawBridgeUI", targets: ["ClawBridgeUI"]),
    ],
    targets: [
        // Module A: Protocol v1 Envelope, 36+1 message codecs, URL/LAN/Project validators
        .target(
            name: "ClawBridgeProtocol",
            dependencies: [],
            path: "Sources/ClawBridgeProtocol"
        ),

        // Module D: KeychainVault (WAN/LAN isolated), SHA-256 PIN baseline, Face ID gate, Approval idempotency & Sanitized logger
        .target(
            name: "ClawBridgeSecurity",
            dependencies: [
                "ClawBridgeProtocol",
            ],
            path: "Sources/ClawBridgeSecurity"
        ),

        // Module B: WAN WSS Relay + LAN Direct (UDP 18792 + /healthz + Wi-Fi binding) + Smart Auto-Network + Background/Resume recovery
        .target(
            name: "ClawBridgeNet",
            dependencies: [
                "ClawBridgeProtocol",
                "ClawBridgeSecurity",
            ],
            path: "Sources/ClawBridgeNet"
        ),

        // Module C: MonitorStore (4-pool quotas, 3-engine sessions, optimistic bubbles, 2-tier cache, 26+ metrics, 256KB chunk I/O)
        .target(
            name: "ClawBridgeCore",
            dependencies: [
                "ClawBridgeProtocol",
                "ClawBridgeSecurity",
                "ClawBridgeNet",
            ],
            path: "Sources/ClawBridgeCore"
        ),

        // Module F: iOS Platform Alternatives (BGTaskCoordinator, NotificationActionCoordinator, Share staging, QuickLook/Share, AppIntents)
        .target(
            name: "ClawBridgePlatform",
            dependencies: [
                "ClawBridgeProtocol",
                "ClawBridgeSecurity",
            ],
            path: "Sources/ClawBridgePlatform"
        ),

        // Module E: Native SwiftUI Full UI, Dark/Light + 10 Presets + 6-Section 2D HSV Color Picker
        .target(
            name: "ClawBridgeUI",
            dependencies: [
                "ClawBridgeProtocol",
                "ClawBridgeSecurity",
                "ClawBridgeNet",
                "ClawBridgeCore",
                "ClawBridgePlatform",
            ],
            path: "Sources/ClawBridgeUI"
        ),

        // Unit & Contract Test Targets
        .testTarget(
            name: "ClawBridgeProtocolTests",
            dependencies: ["ClawBridgeProtocol"],
            path: "Tests/ClawBridgeProtocolTests"
        ),
        .testTarget(
            name: "ClawBridgeSecurityTests",
            dependencies: [
                "ClawBridgeSecurity",
                "ClawBridgeProtocol",
            ],
            path: "Tests/ClawBridgeSecurityTests"
        ),
        .testTarget(
            name: "ClawBridgeNetTests",
            dependencies: [
                "ClawBridgeNet",
                "ClawBridgeProtocol",
                "ClawBridgeSecurity",
            ],
            path: "Tests/ClawBridgeNetTests"
        ),
        .testTarget(
            name: "ClawBridgeCoreTests",
            dependencies: [
                "ClawBridgeCore",
                "ClawBridgeNet",
                "ClawBridgeSecurity",
                "ClawBridgeProtocol",
            ],
            path: "Tests/ClawBridgeCoreTests"
        ),
        .testTarget(
            name: "ClawBridgePlatformTests",
            dependencies: [
                "ClawBridgePlatform",
                "ClawBridgeProtocol",
                "ClawBridgeSecurity",
            ],
            path: "Tests/ClawBridgePlatformTests"
        ),
        .testTarget(
            name: "ClawBridgeUITests",
            dependencies: [
                "ClawBridgeUI",
                "ClawBridgeCore",
                "ClawBridgeNet",
                "ClawBridgeSecurity",
                "ClawBridgePlatform",
                "ClawBridgeProtocol",
            ],
            path: "Tests/ClawBridgeUITests"
        ),
    ]
)
