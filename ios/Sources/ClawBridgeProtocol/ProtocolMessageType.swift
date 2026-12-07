import Foundation

/// Direction of a Protocol v1 message frame.
public enum ProtocolDirection: String, Codable, Sendable, Equatable {
    case phoneToServer = "phone_to_server"
    case serverToPhone = "server_to_phone"
    case bidirectional = "bidirectional"
}

/// Allowed transport channels for a Protocol v1 message frame.
public enum ProtocolChannelScope: String, Codable, Sendable, Equatable {
    case wanOnly = "wan"
    case lanOnly = "lan"
    case dualChannel = "wan_or_lan"
}

/// Exhaustive enumeration of all Protocol v1 wire `type` identifiers.
/// Covers all 36 numbered groups + #28c/#28d `symbol.manifest.get`/`symbol.manifest.data` + #28e/#28f
/// `session.question.answer`/`session.question.ack` + #37 `approval.pending` companion frame + generic
/// `ack` / `protocol.error` (55 wire types total).
public enum ProtocolMessageType: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    // MARK: - 3.1 Connection, Auth, Pairing & Presence (#1–#15)
    case hello = "hello"                               // #1  Phone -> Relay (WAN)
    case helloAck = "hello.ack"                        // #2  Relay -> Phone (WAN)
    case helloError = "hello.error"                    // #3  Relay -> Phone (WAN)
    case auth = "auth"                                 // #4  Phone -> Bridge (LAN)
    case authAck = "auth.ack"                          // #5  Bridge -> Phone (LAN)
    case authError = "auth.error"                      // #6  Bridge -> Phone (LAN)
    case pairRequest = "pair.request"                  // #7  Phone -> Relay/Bridge (WAN/LAN)
    case pairResult = "pair.result"                    // #8  Relay/Bridge -> Phone (WAN/LAN)
    case pairUnpair = "pair.unpair"                    // #9  Phone -> Relay/Bridge (WAN/LAN)
    case pairUnpaired = "pair.unpaired"                // #10 Relay/Bridge -> Phone (WAN/LAN)
    case presence = "presence"                         // #11 Relay -> Phone (WAN)
    case desktopOffline = "desktop_offline"            // #12 Relay -> Phone (WAN)
    case clientMode = "client.mode"                    // #13 Phone -> Bridge (WAN/LAN)
    case ping = "ping"                                 // #14 Phone -> Relay/Bridge (WAN/LAN)
    case pong = "pong"                                 // #15 Relay/Bridge -> Phone (WAN/LAN)

    // MARK: - 3.2 Sessions, Messaging, Models & Project Creation (#16–#28)
    case sessionListGet = "session.list.get"           // #16 Phone -> Bridge
    case sessionList = "session.list"                  // #17 Bridge -> Phone
    case sessionOpen = "session.open"                  // #18 Phone -> Bridge
    case sessionStream = "session.stream"              // #19 Bridge -> Phone
    case sessionClose = "session.close"                // #20 Phone -> Bridge
    case modelListGet = "model.list.get"               // #21 Phone -> Bridge
    case modelList = "model.list"                      // #22 Bridge -> Phone
    case sessionModelSet = "session.model.set"         // #23 Phone -> Bridge
    case sessionModelAck = "session.model.ack"         // #24 Bridge -> Phone
    case chatSend = "chat.send"                        // #25 Phone -> Bridge
    case quickCommand = "quick.command"                // #26 Phone -> Bridge
    case chatAck = "chat.ack"                          // #27 Bridge -> Phone
    case projectCreate = "project.create"              // #28a Phone -> Bridge
    case projectCreateAck = "project.create.ack"       // #28b Bridge -> Phone
    case symbolManifestGet = "symbol.manifest.get"     // #28c Phone -> Bridge
    case symbolManifestData = "symbol.manifest.data"   // #28d Bridge -> Phone
    case sessionQuestionAnswer = "session.question.answer" // #28e Phone -> Bridge
    case sessionQuestionAck = "session.question.ack"   // #28f Bridge -> Phone

    // MARK: - 3.3 Workspace, Quota, Metrics, Artifacts, Uploads & Approvals (#29–#37 + Generic)
    case projectsConfigGet = "projects.config.get"     // #29a Phone -> Bridge
    case projectsConfigSet = "projects.config.set"     // #29b Phone -> Bridge
    case projectsConfigData = "projects.config.data"   // #29c Bridge -> Phone
    case quotaGet = "quota.get"                        // #30a Phone -> Bridge
    case quotaData = "quota.data"                      // #30b Bridge -> Phone
    case metricsGet = "metrics.get"                    // #31a Phone -> Bridge
    case metricsData = "metrics.data"                  // #31b Bridge -> Phone
    case artifactGet = "artifact.get"                  // #32a Phone -> Bridge
    case fileDownload = "file.download"                // #32b Phone -> Bridge
    case artifactData = "artifact.data"                // #32c Bridge -> Phone
    case artifactChunk = "artifact.chunk"              // #32d Bridge -> Phone
    case uploadChunk = "upload.chunk"                  // #33a Phone -> Bridge
    case uploadComplete = "upload.complete"            // #33b Phone -> Bridge
    case uploadAck = "upload.ack"                      // #33c Bridge -> Phone
    case eventNotify = "event.notify"                  // #34  Bridge -> Phone
    case approvalListGet = "approval.list.get"         // #35a Phone -> Bridge
    case approvalList = "approval.list"                // #35b Bridge -> Phone
    case approvalRespond = "approval.respond"          // #36a Phone -> Bridge
    case approvalAck = "approval.ack"                  // #36b Bridge -> Phone
    case approvalPending = "approval.pending"          // #37  Bridge -> Phone standalone push frame
    case ack = "ack"                                   // Generic acknowledgement
    case protocolError = "protocol.error"              // Explicit protocol/version error

    /// Direction metadata for routing and audit validation.
    public var direction: ProtocolDirection {
        switch self {
        case .hello, .auth, .pairRequest, .pairUnpair, .clientMode, .ping,
             .sessionListGet, .sessionOpen, .sessionClose, .modelListGet,
             .sessionModelSet, .chatSend, .quickCommand, .projectCreate,
             .symbolManifestGet, .sessionQuestionAnswer, .projectsConfigGet, .projectsConfigSet,
             .quotaGet, .metricsGet, .artifactGet, .fileDownload,
             .uploadChunk, .uploadComplete, .approvalListGet, .approvalRespond:
            return .phoneToServer
        case .protocolError:
            return .bidirectional
        case .helloAck, .helloError, .authAck, .authError, .pairResult, .pairUnpaired,
             .presence, .desktopOffline, .pong, .sessionList, .sessionStream,
             .modelList, .sessionModelAck, .chatAck, .projectCreateAck,
             .symbolManifestData, .sessionQuestionAck, .projectsConfigData, .quotaData, .metricsData,
             .artifactData, .artifactChunk, .uploadAck, .eventNotify,
             .approvalList, .approvalAck, .approvalPending, .ack:
            return .serverToPhone
        }
    }

    /// Allowed transport channel scope per Section 3.1.
    public var channelScope: ProtocolChannelScope {
        switch self {
        case .hello, .helloAck, .helloError, .presence, .desktopOffline:
            return .wanOnly
        case .auth, .authAck, .authError:
            return .lanOnly
        default:
            return .dualChannel
        }
    }

    /// True if this outbound message is safe to send automatically on reconnect/resume
    /// (Alignment Spec v1.1 Section 3.4 #7).
    public var isReadOnlySyncQuery: Bool {
        switch self {
        case .ping, .clientMode, .quotaGet, .sessionListGet, .modelListGet,
             .approvalListGet, .projectsConfigGet, .sessionOpen, .metricsGet,
             .symbolManifestGet:
            return true
        default:
            return false
        }
    }

    /// True if this outbound message mutates desktop/pairing state and MUST NEVER be auto-replayed
    /// on kill-app, network-drop, or mode-switch recovery (Alignment Spec v1.1 Section 3.4 #7).
    public var isNonReplayableMutation: Bool {
        switch self {
        case .approvalRespond, .chatSend, .quickCommand, .projectCreate,
             .sessionQuestionAnswer, .uploadChunk, .uploadComplete, .projectsConfigSet, .sessionModelSet,
             .pairRequest, .pairUnpair:
            return true
        default:
            return false
        }
    }
}
