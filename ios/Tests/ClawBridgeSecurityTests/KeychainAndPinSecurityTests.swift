import XCTest
@testable import ClawBridgeSecurity

final class KeychainAndPinSecurityTests: XCTestCase {

    // MARK: - 1. WAN / LAN Physical Keychain Isolation & Relay URL Rotation

    func testWanAndLanCredentialsArePhysicallyIsolated() throws {
        let backend = InMemoryKeychainBackend()
        let vault = KeychainVault(backend: backend)

        let initialDeviceId = try vault.ensureDeviceId()
        XCTAssertFalse(initialDeviceId.isEmpty)
        XCTAssertEqual(initialDeviceId, initialDeviceId.lowercased())

        let wanToken = String(repeating: "a", count: 64)
        let lanToken = String(repeating: "b", count: 64)

        try vault.saveWanPairing(deviceToken: wanToken, pairedBridgeId: "bridge-wan-01")
        try vault.saveLanToken(lanToken)

        XCTAssertTrue(vault.wanSnapshot().isPaired)
        XCTAssertEqual(vault.getWanDeviceToken(), wanToken)
        XCTAssertEqual(vault.getPairedBridgeId(), "bridge-wan-01")
        XCTAssertEqual(vault.getLanToken(), lanToken)

        // Clearing LAN token (`invalid_lan_token` or manual LAN unpair) MUST NOT touch WAN pairing
        try vault.clearLanToken()
        XCTAssertEqual(vault.getLanToken(), "")
        XCTAssertFalse(vault.hasLanToken)
        XCTAssertTrue(vault.wanSnapshot().isPaired)
        XCTAssertEqual(vault.getWanDeviceToken(), wanToken)
        XCTAssertEqual(vault.getPairedBridgeId(), "bridge-wan-01")

        // Re-save LAN token, then clear WAN with `rotateDeviceId: true` (changing `relayUrl`):
        // WAN credentials clear and `deviceId` rotates, while LAN `lanToken` remains intact!
        try vault.saveLanToken(lanToken)
        try vault.clearWanPairing(rotateDeviceId: true)

        XCTAssertFalse(vault.wanSnapshot().isPaired)
        XCTAssertEqual(vault.getWanDeviceToken(), "")
        XCTAssertEqual(vault.getPairedBridgeId(), "")
        XCTAssertNotEqual(vault.wanSnapshot().deviceId, initialDeviceId)
        XCTAssertEqual(vault.getLanToken(), lanToken)
    }

    // MARK: - 2. Android `SettingsStore.hashPin` 100% SHA-256 Vector Parity

    func testPinHashMatchesAndroidSha256SaltColonPinVectors() {
        XCTAssertEqual(
            PinSecurityManager.computePinHash(
                pin: "1234",
                saltHex: "00112233445566778899aabbccddeeff"
            ),
            "8ea092a8015b7f4e96d99819caed8bb5ddcd0f636cf2d11aff9a5a3c51cc2ff8"
        )

        XCTAssertEqual(
            PinSecurityManager.computePinHash(
                pin: "987654",
                saltHex: "DEADBEEFCAFEBABE0123456789ABCDEF" // Uppercase input normalized to lowercase
            ),
            "cf61101a00b7e9bd2217533d54a3abf9ad39835bd093f5998678023d82b5ec40"
        )

        XCTAssertEqual(
            PinSecurityManager.computePinHash(
                pin: "0000",
                saltHex: "ffffffffffffffffffffffffffffffff"
            ),
            "9764b3eda94a998cafe2d114bc615282e19461ac26215ab12ba2290bc0ffe33b"
        )

        // Shared cross-platform golden vectors (`ios/TestVectors/protocol_v1_vectors.json -> pinHashVectors`)
        let sharedGoldenVectors: [(salt: String, pin: String, expected: String)] = [
            ("0123456789abcdef0123456789abcdef", "1234", "f2cf210a9bf13ca5830ad8a3b2a6790fff9870ab6454e2885e8a02d2cdb34b3d"),
            ("fedcba9876543210fedcba9876543210", "805377", "82ed752485b14a282eb4b1248892f3d091950b21c8ebb0c505edfb54aa765865"),
            ("00112233445566778899aabbccddeeff", "0007", "68d4b55b2fe968f798b7e63ac063c8c33420113dbdeae7f693cc11562e14e0c1"),
            ("aabbccddeeff00112233445566778899", "54321", "c9710fe582c629fa9d404852485f56da563f0f191d6f31b988f063de4de27451"),
            ("11111111111111111111111111111111", "1234", "3e32d5f421e8b1d08a6f0a2db7a650e1bf8efd93dd655464e99d4b03c1f072ce")
        ]
        for vec in sharedGoldenVectors {
            XCTAssertEqual(PinSecurityManager.computePinHash(pin: vec.pin, saltHex: vec.salt), vec.expected)
        }

        // Verify pure-Swift FIPS 180-4 SHA-256 produces identical digest
        let msg = Array("00112233445566778899aabbccddeeff:1234".utf8)
        let pureDigestHex = PinSecurityManager.hexEncodeLowercase(PureSwiftSHA256.hash(msg))
        XCTAssertEqual(pureDigestHex, "8ea092a8015b7f4e96d99819caed8bb5ddcd0f636cf2d11aff9a5a3c51cc2ff8")
    }

    func testPinFormatValidation() {
        XCTAssertTrue(PinSecurityManager.isValidPinFormat("0000"))
        XCTAssertTrue(PinSecurityManager.isValidPinFormat("12345"))
        XCTAssertTrue(PinSecurityManager.isValidPinFormat("987654"))

        XCTAssertFalse(PinSecurityManager.isValidPinFormat(""))
        XCTAssertFalse(PinSecurityManager.isValidPinFormat("123"))
        XCTAssertFalse(PinSecurityManager.isValidPinFormat("1234567"))
        XCTAssertFalse(PinSecurityManager.isValidPinFormat("12a4"))
        XCTAssertFalse(PinSecurityManager.isValidPinFormat("12 34"))
    }

    // MARK: - 3. Anti-Brute-Force Exponential Cooldown & Persistence Across App Kill

    func testAntiBruteForceCooldownAndAppKillPersistence() throws {
        let sharedBackend = InMemoryKeychainBackend()
        let clockBox = MutableClock(nowMs: 1_700_000_000_000)

        let vault1 = KeychainVault(backend: sharedBackend)
        let pinManager1 = PinSecurityManager(
            vault: vault1,
            nowMsProvider: { clockBox.nowMs }
        )

        XCTAssertFalse(pinManager1.hasPin)
        let setupReceipt = try pinManager1.setupInitialPin("246810")
        XCTAssertEqual(setupReceipt.method, .initialPinSetup)
        XCTAssertTrue(pinManager1.hasPin)

        // Attempts 1..4 fail without cooldown
        for expectedRemaining in [4, 3, 2, 1] {
            let res = pinManager1.verifyPin("000000")
            XCTAssertEqual(res, .invalidPin(remainingBeforeCooldown: expectedRemaining))
        }

        // 5th consecutive failure -> 30s lockout
        let fifth = pinManager1.verifyPin("000000")
        XCTAssertEqual(fifth, .lockedOut(remainingSeconds: 30))

        // Simulate user force-killing and relaunching the App 10 seconds later: lockout MUST persist!
        clockBox.advance(seconds: 10)
        let vault2 = KeychainVault(backend: sharedBackend)
        let pinManager2 = PinSecurityManager(
            vault: vault2,
            nowMsProvider: { clockBox.nowMs }
        )

        // Even entering the CORRECT PIN while locked out must return `.lockedOut(20)`
        XCTAssertEqual(pinManager2.verifyPin("246810"), .lockedOut(remainingSeconds: 20))

        // Advance past 30s cooldown; wrong PIN on 6th attempt escalates to 60s
        clockBox.advance(seconds: 21)
        XCTAssertEqual(pinManager2.verifyPin("111111"), .lockedOut(remainingSeconds: 60))

        // Advance past 60s cooldown; entering the right PIN succeeds and resets failure counter!
        clockBox.advance(seconds: 61)
        let verified = pinManager2.verifyPin("246810")
        XCTAssertTrue(verified.isVerified)
        XCTAssertEqual(verified.receipt?.method, .pinVerified)
        XCTAssertEqual(pinManager2.lockoutStatus().failedAttempts, 0)
        XCTAssertEqual(pinManager2.remainingLockoutSeconds(), 0)
    }

    func testChangePinRequiresVerifyingCurrentPinFirst() throws {
        let vault = KeychainVault(backend: InMemoryKeychainBackend())
        let manager = PinSecurityManager(vault: vault)

        _ = try manager.setupInitialPin("1357")
        XCTAssertThrowsError(try manager.setupInitialPin("9999")) { err in
            XCTAssertEqual(err as? PinSecurityError, .pinAlreadyConfiguredUseChangePin)
        }

        // Wrong old PIN rejected
        let wrongChange = try manager.changePin(currentPin: "0000", newPin: "888888")
        XCTAssertFalse(wrongChange.isVerified)
        XCTAssertTrue(manager.verifyPin("1357").isVerified)

        // Correct old PIN updates to new PIN
        let okChange = try manager.changePin(currentPin: "1357", newPin: "888888")
        XCTAssertTrue(okChange.isVerified)
        XCTAssertFalse(manager.verifyPin("1357").isVerified)
        XCTAssertTrue(manager.verifyPin("888888").isVerified)
    }
}

private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var _nowMs: Int64

    init(nowMs: Int64) {
        self._nowMs = nowMs
    }

    var nowMs: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return _nowMs
    }

    func advance(seconds: Int64) {
        lock.lock()
        _nowMs += seconds * 1000
        lock.unlock()
    }
}
