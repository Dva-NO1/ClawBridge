/**
 * Independent Verifier Torture Vectors for Protocol v1 (`verifier-proto`)
 *
 * Covers all 53 Protocol v1 wire types (51 v2.3.2 baseline + `symbol.manifest.get` / `symbol.manifest.data`)
 * + all 8 v1.1 dual-signed clarifications:
 *   1. `artifact.data` `canDownloadFile` (and legacy `canDownload`) + error sparse frame
 *   2. Top-level companion `approval.pending` frame
 *   3. `approval.list` `createdAt` (missing `ts`) + fail-closed `riskLevel`
 *   4. `quick.command` omitted `text`, `chat.ack` error omitted `source`, `session.stream` error omitted `mode`/`session`
 *   5. `auth.ack` with `paired`/`peerOnline`, `auth.error` with `unauthorized`
 *   6. `DshQuota` string balances, sparse `metrics.data` (`enabled:false` & `available:false`), `event.notify` `assistant.persona` & explicit `null` fields
 *   7. URL normalizer, bare IPv4 detection, LAN host parser, SHA-256(saltHex:pin), project name sanitizer, smart network state machine
 *   8. Dynamic Symbol Manifest (`symbol.manifest.get` -> `symbol.manifest.data`): full, empty, unicode paths, and missing optional fields
 */

export const EXPECTED_53_MESSAGE_TYPES = [
  // 3.1 Connection, Auth, Pairing & Presence (15)
  'hello',
  'hello.ack',
  'hello.error',
  'auth',
  'auth.ack',
  'auth.error',
  'pair.request',
  'pair.result',
  'pair.unpair',
  'pair.unpaired',
  'presence',
  'desktop_offline',
  'client.mode',
  'ping',
  'pong',
  // 3.2 Sessions, Symbol Manifest, Chat, Models & Project Creation (16)
  'session.list.get',
  'session.list',
  'session.open',
  'session.stream',
  'session.close',
  'symbol.manifest.get',
  'symbol.manifest.data',
  'model.list.get',
  'model.list',
  'session.model.set',
  'session.model.ack',
  'chat.send',
  'quick.command',
  'chat.ack',
  'project.create',
  'project.create.ack',
  // 3.3 Workspace, Quota, Metrics, Artifacts, Uploads, Notifications & Approvals (22)
  'projects.config.get',
  'projects.config.set',
  'projects.config.data',
  'quota.get',
  'quota.data',
  'metrics.get',
  'metrics.data',
  'artifact.get',
  'file.download',
  'artifact.data',
  'artifact.chunk',
  'upload.chunk',
  'upload.complete',
  'upload.ack',
  'event.notify',
  'approval.pending',
  'approval.list.get',
  'approval.list',
  'approval.respond',
  'approval.ack',
  'ack',
  'protocol.error',
];

/**
 * Exact allowed outbound JSON keys for Phone -> Relay/Bridge frames (Android v2.3.2).
 * ANY extra key emitted by iOS is a hard redline violation ("严禁新增安卓版没有的协议字段").
 */
export const OUTBOUND_ALLOWED_KEYS = {
  hello: {
    required: ['role', 'deviceId', 'deviceToken', 'deviceName', 'appVersion'],
    optional: [],
  },
  auth: {
    required: ['deviceId', 'lanToken', 'deviceName', 'mode'],
    optional: [],
  },
  'pair.request': {
    required: ['code', 'deviceName'],
    optional: ['deviceId'],
  },
  'pair.unpair': { required: [], optional: [] },
  'client.mode': { required: ['mode'], optional: [] },
  ping: { required: [], optional: [] },
  'session.list.get': { required: [], optional: [] },
  'session.open': { required: ['sessionId', 'source'], optional: [] },
  'session.close': { required: [], optional: [] },
  'symbol.manifest.get': {
    required: ['sessionId', 'source'],
    optional: ['workspacePath'],
  },
  'model.list.get': { required: ['force'], optional: [] },
  'session.model.set': {
    required: ['sessionId', 'source', 'modelId', 'modelLabel'],
    optional: [],
  },
  'chat.send': {
    required: ['sessionId', 'source', 'text'],
    optional: ['modelId'],
  },
  'quick.command': {
    required: ['sessionId', 'source', 'commandKey'],
    optional: ['text', 'modelId'],
  },
  'project.create': {
    required: ['projectName', 'source'],
    optional: ['modelId', 'modelLabel', 'initialPrompt', 'customRootDir'],
  },
  'projects.config.get': { required: [], optional: [] },
  'projects.config.set': {
    required: ['projectsRootDir'],
    optional: ['resetDefault'],
  },
  'quota.get': { required: ['force'], optional: [] },
  'metrics.get': { required: ['sessionId', 'source'], optional: [] },
  'artifact.get': {
    required: ['sessionId', 'artifactId', 'mode'],
    optional: [],
  },
  'file.download': { required: ['sessionId', 'filePath'], optional: [] },
  'upload.chunk': {
    required: [
      'uploadId',
      'sessionId',
      'source',
      'fileName',
      'mimeType',
      'chunkIndex',
      'totalChunks',
      'base64Chunk',
    ],
    optional: [],
  },
  'upload.complete': {
    required: ['uploadId', 'sessionId', 'source', 'deliverToChat', 'promptText'],
    optional: ['modelId'],
  },
  'approval.list.get': { required: [], optional: [] },
  'approval.respond': {
    required: ['approvalId', 'sessionId', 'decision', 'pinVerified'],
    optional: [],
  },
  'protocol.error': {
    required: ['code', 'message'],
    optional: ['expectedVersion', 'receivedVersion'],
  },
};

export const VERIFIER_TORTURE_ENVELOPES = [
  // 1. Outbound frames (Phone -> Relay/Bridge)
  {
    id: 'torture-out-hello-unpaired',
    direction: 'outbound',
    envelope: {
      v: 1,
      type: 'hello',
      reqId: '11111111-1111-4111-8111-111111111101',
      ts: 1796375600001,
      payload: {
        role: 'phone',
        deviceId: 'test-ios-phone-00000001',
        deviceToken: '',
        deviceName: 'iPhone 16 Pro',
        appVersion: '2.3.2',
      },
    },
  },
  {
    id: 'torture-out-auth-lan',
    direction: 'outbound',
    envelope: {
      v: 1,
      type: 'auth',
      reqId: '11111111-1111-4111-8111-111111111102',
      ts: 1796375600002,
      payload: {
        deviceId: 'test-ios-phone-00000001',
        lanToken: 'a'.repeat(64),
        deviceName: 'iPhone 16 Pro',
        mode: 'lan',
      },
    },
  },
  {
    id: 'torture-out-pair-wan',
    direction: 'outbound',
    envelope: {
      v: 1,
      type: 'pair.request',
      reqId: '11111111-1111-4111-8111-111111111103',
      ts: 1796375600003,
      payload: { code: '482910', deviceName: 'iPhone 16 Pro' },
    },
  },
  {
    id: 'torture-out-pair-lan',
    direction: 'outbound',
    envelope: {
      v: 1,
      type: 'pair.request',
      reqId: '11111111-1111-4111-8111-111111111104',
      ts: 1796375600004,
      payload: {
        code: '482910',
        deviceId: 'test-ios-phone-00000001',
        deviceName: 'iPhone 16 Pro',
      },
    },
  },
  {
    id: 'torture-out-quick-command-no-text',
    direction: 'outbound',
    envelope: {
      v: 1,
      type: 'quick.command',
      reqId: '11111111-1111-4111-8111-111111111105',
      ts: 1796375600005,
      payload: {
        sessionId: 'sess-agy-01',
        source: 'antigravity',
        commandKey: 'continue',
      },
    },
  },
  {
    id: 'torture-out-symbol-manifest-get-basic',
    direction: 'outbound',
    envelope: {
      v: 1,
      type: 'symbol.manifest.get',
      reqId: '11111111-1111-4111-8111-111111111106',
      ts: 1796375600006,
      payload: {
        sessionId: 'sess-agy-01',
        source: 'antigravity',
      },
    },
  },
  {
    id: 'torture-out-symbol-manifest-get-unicode-workspace',
    direction: 'outbound',
    envelope: {
      v: 1,
      type: 'symbol.manifest.get',
      reqId: '11111111-1111-4111-8111-111111111107',
      ts: 1796375600007,
      payload: {
        sessionId: 'sess-codex-01',
        source: 'codex',
        workspacePath: 'C:/Users/DevUser/Desktop/mobile-workspace',
      },
    },
  },
  // 2. Inbound sparse & wire-exact edge frames (Bridge/Relay -> Phone)
  {
    id: 'torture-in-hello-ack-unpaired',
    direction: 'inbound',
    envelope: {
      v: 1,
      type: 'hello.ack',
      reqId: '22222222-2222-4222-8222-222222222201',
      ts: 1796375600101,
      payload: {
        role: 'phone',
        deviceId: 'test-ios-phone-00000001',
        paired: false,
        peerOnline: false,
      },
    },
  },
  {
    id: 'torture-in-auth-ack-full-bridge',
    direction: 'inbound',
    envelope: {
      v: 1,
      type: 'auth.ack',
      reqId: '22222222-2222-4222-8222-222222222202',
      ts: 1796375600102,
      payload: {
        ok: true,
        paired: true,
        peerOnline: true,
        bridgeDeviceId: 'test-ios-bridge-00000001',
        bridgeDeviceName: 'ClawBridge-PC',
      },
    },
  },
  {
    id: 'torture-in-auth-error-unauthorized',
    direction: 'inbound',
    envelope: {
      v: 1,
      type: 'auth.error',
      reqId: '22222222-2222-4222-8222-222222222203',
      ts: 1796375600103,
      payload: {
        ok: false,
        code: 'unauthorized',
        message: '未鉴权连接：首帧必须发送 auth 或 pair.request',
      },
    },
  },
  {
    id: 'torture-in-session-stream-missing-sessionid-error',
    direction: 'inbound',
    envelope: {
      v: 1,
      type: 'session.stream',
      reqId: '22222222-2222-4222-8222-222222222204',
      ts: 1796375600104,
      payload: {
        ok: false,
        error: 'Missing sessionId',
      },
    },
  },
  {
    id: 'torture-in-chat-ack-missing-source-error',
    direction: 'inbound',
    envelope: {
      v: 1,
      type: 'chat.ack',
      reqId: '22222222-2222-4222-8222-222222222205',
      ts: 1796375600105,
      payload: {
        ok: false,
        sessionId: '',
        error: '会话 ID 或消息内容为空',
      },
    },
  },
  {
    id: 'torture-in-quota-data-four-pools-dsh-strings',
    direction: 'inbound',
    envelope: {
      v: 1,
      type: 'quota.data',
      reqId: '22222222-2222-4222-8222-222222222206',
      ts: 1796375600106,
      payload: {
        available: true,
        planName: 'Google AI Ultra',
        tierCode: 'ULTRA',
        fetchedAt: 1796375600000,
        fromCache: false,
        isStale: false,
        source: 'antigravity_hub',
        gemini: {
          title: 'Gemini Models',
          description: '5h & 7d windows',
          window5h: {
            bucketId: 'gemini_5h',
            window: '5h',
            remainingPercent: 84,
            usedPercent: 16,
            remainingFraction: 0.84,
            resetAt: 1796390000000,
            resetTimeIso: '2026-12-04T13:13:20.000Z',
          },
          window7d: null,
        },
        claudeGpt: null,
        codexOpenAi: {
          available: true,
          planName: 'ChatGPT Pro',
          planType: 'pro',
          fetchedAt: 1796375600000,
          resetCreditsCount: 2,
          window5h: {
            bucketId: 'codex_openai_5h',
            window: '5h',
            usedPercent: 12,
            remainingPercent: 88,
            remainingFraction: 0.88,
            resetAt: 1796390000000,
          },
          window7d: null,
        },
        dshQuota: {
          available: true,
          pausedBySafetyGate: false,
          planName: 'DeepSeek Harness v1.2.0',
          accountLabel: '+86 138****8888',
          cnyBalance: '128.50',
          usdBalance: '15.00',
          bonusBalance: '¥20.00',
          fetchedAt: 1796375600000,
        },
      },
    },
  },
  {
    id: 'torture-in-metrics-data-sparse-disabled',
    direction: 'inbound',
    envelope: {
      v: 1,
      type: 'metrics.data',
      reqId: '22222222-2222-4222-8222-222222222207',
      ts: 1796375600107,
      payload: {
        ok: true,
        enabled: false,
        sessionId: 'sess-agy-01',
        source: 'antigravity',
        ts: 1796375600107,
      },
    },
  },
  {
    id: 'torture-in-metrics-data-sparse-unavailable',
    direction: 'inbound',
    envelope: {
      v: 1,
      type: 'metrics.data',
      reqId: '22222222-2222-4222-8222-222222222208',
      ts: 1796375600108,
      payload: {
        ok: true,
        enabled: true,
        available: false,
        sessionId: 'sess-agy-01',
        source: 'antigravity',
        state: 'idle',
        ts: 1796375600108,
      },
    },
  },
  {
    id: 'torture-in-artifact-data-diff-canDownloadFile-false',
    direction: 'inbound',
    envelope: {
      v: 1,
      type: 'artifact.data',
      reqId: '22222222-2222-4222-8222-222222222209',
      ts: 1796375600109,
      payload: {
        ok: true,
        mode: 'preview',
        sessionId: 'sess-agy-01',
        artifactId: 'diff-123456789abc',
        name: 'App.swift',
        kind: 'diff',
        mimeType: 'text/x-diff',
        filePath: 'C:/repo/App.swift',
        addLines: 12,
        delLines: 3,
        textContent: '--- a/App.swift\n+++ b/App.swift\n@@ -1,3 +1,12 @@',
        canDownloadFile: false,
      },
    },
  },
  {
    id: 'torture-in-event-notify-persona-nulls',
    direction: 'inbound',
    envelope: {
      v: 1,
      type: 'event.notify',
      reqId: '22222222-2222-4222-8222-222222222210',
      ts: 1796375600110,
      payload: {
        notifyId: 'notif-persona-01',
        seq: 7,
        category: 'assistant.persona',
        title: '早间简报',
        body: '今日待办已就绪',
        sessionId: 'sess-agy-01',
        source: 'antigravity',
        project: 'mobile-workspace',
        riskLevel: null,
        approvalId: null,
        commandPreview: null,
        ts: 1796375600110,
      },
    },
  },
  {
    id: 'torture-in-approval-pending-companion',
    direction: 'inbound',
    envelope: {
      v: 1,
      type: 'approval.pending',
      reqId: '22222222-2222-4222-8222-222222222211',
      ts: 1796375600111,
      payload: {
        approvalId: 'appr-high-01',
        sessionId: 'sess-codex-01',
        source: 'codex',
        project: 'mobile-workspace',
        title: '⚠️ Codex 高风险审批 · mobile-workspace',
        commandPreview: 'powershell -File deploy.ps1 && rm -rf ./dist',
        riskLevel: 'high',
        ts: 1796375600111,
      },
    },
  },
  {
    id: 'torture-in-approval-list-createdAt-no-ts-missing-risk',
    direction: 'inbound',
    envelope: {
      v: 1,
      type: 'approval.list',
      reqId: '22222222-2222-4222-8222-222222222212',
      ts: 1796375600112,
      payload: {
        approvals: [
          {
            approvalId: 'codex-a1b2c3d4',
            codexApprovalKey: 'codex-rpc-9-1796375600000',
            sessionId: 'sess-codex-01',
            source: 'codex',
            title: 'Codex 会话',
            project: 'mobile-workspace',
            commandPreview: 'git status',
            riskLevel: 'low',
            createdAt: 1796375600050,
            resolved: false,
          },
          {
            approvalId: 'cdp-unknown-risk',
            sessionId: 'sess-agy-01',
            source: 'antigravity',
            title: '未知风险审批',
            project: 'mobile-workspace',
            commandPreview: '',
            createdAt: 1796375600060,
            resolved: false,
          },
        ],
      },
    },
  },
  {
    id: 'torture-in-approval-ack-pin-required',
    direction: 'inbound',
    envelope: {
      v: 1,
      type: 'approval.ack',
      reqId: '22222222-2222-4222-8222-222222222213',
      ts: 1796375600113,
      payload: {
        ok: false,
        approvalId: 'appr-high-01',
        code: 'pin_required',
        message: '高风险操作必须在 App 内完成 PIN 校验后方可批准',
      },
    },
  },
  {
    id: 'torture-in-symbol-manifest-data-full',
    direction: 'inbound',
    envelope: {
      v: 1,
      type: 'symbol.manifest.data',
      reqId: '22222222-2222-4222-8222-222222222214',
      ts: 1796375600114,
      payload: {
        ok: true,
        sessionId: 'sess-agy-01',
        source: 'antigravity',
        workspacePath: 'C:/Users/DevUser/Desktop/mobile-workspace',
        fetchedAt: 1796375600114,
        commands: [
          { name: 'swarm', description: '以多智能体蜂群模式并行拆解推进复杂任务' },
          { name: 'goal', description: '将后续内容设为本次目标，持续执行验收直至达成' },
        ],
        skills: [
          { name: 'ui-ux-pro-max', description: 'UI/UX design intelligence for web, mobile, and desktop.' },
        ],
        files: [
          'bridge/src/index.mjs',
          'bridge/src/symbol-manifest.mjs',
          'ios/Package.swift',
        ],
      },
    },
  },
  {
    id: 'torture-in-symbol-manifest-data-empty',
    direction: 'inbound',
    envelope: {
      v: 1,
      type: 'symbol.manifest.data',
      reqId: '22222222-2222-4222-8222-222222222215',
      ts: 1796375600115,
      payload: {
        ok: true,
        sessionId: 'sess-dsh-01',
        source: 'dsh',
        workspacePath: '',
        fetchedAt: 1796375600115,
        commands: [],
        skills: [],
        files: [],
      },
    },
  },
  {
    id: 'torture-in-symbol-manifest-data-unicode-paths',
    direction: 'inbound',
    envelope: {
      v: 1,
      type: 'symbol.manifest.data',
      reqId: '22222222-2222-4222-8222-222222222216',
      ts: 1796375600116,
      payload: {
        ok: true,
        sessionId: 'sess-unicode-01',
        source: 'antigravity',
        workspacePath: 'D:/工作空间/项目_αβγ/移动端 🚀/ClawBridge',
        fetchedAt: 1796375600116,
        commands: [
          { name: '部署-预发', description: '构建并发布到中文路径工作区 🚀' },
        ],
        skills: [
          { name: 'geo-sleuth', description: '照片地理定位与时间推测分析' },
        ],
        files: [
          '文档/设计规范 (v2.3.5).md',
          '源码/模块_α/配置.json',
          'assets/图标 🚀/logo.svg',
        ],
      },
    },
  },
  {
    id: 'torture-in-symbol-manifest-data-missing-optionals',
    direction: 'inbound',
    envelope: {
      v: 1,
      type: 'symbol.manifest.data',
      reqId: '22222222-2222-4222-8222-222222222217',
      ts: 1796375600117,
      payload: {
        ok: true,
        commands: [
          { name: 'swarm' },
        ],
      },
    },
  },
];

export const VERIFIER_PURE_FUNCTION_VECTORS = {
  relayUrl: [
    { raw: '', normalized: 'wss://relay.example.com', isIpv4: false, wanAllowed: true },
    { raw: 'wss://relay.clawbridge.test/', normalized: 'wss://relay.clawbridge.test', isIpv4: false, wanAllowed: true },
    { raw: 'https://relay.clawbridge.test:8443/', normalized: 'wss://relay.clawbridge.test:8443', isIpv4: false, wanAllowed: true },
    { raw: '203.0.113.10:8443', normalized: 'wss://203.0.113.10:8443', isIpv4: true, wanAllowed: true },
    { raw: 'https://198.51.100.7/', normalized: 'wss://198.51.100.7', isIpv4: true, wanAllowed: true },
    { raw: 'http://127.0.0.1:8787/', normalized: 'ws://127.0.0.1:8787', isIpv4: false, wanAllowed: true },
    { raw: 'ws://localhost:8787', normalized: 'ws://localhost:8787', isIpv4: false, wanAllowed: true },
    { raw: 'http://203.0.113.10:8787', normalized: 'ws://203.0.113.10:8787', isIpv4: true, wanAllowed: false },
    { raw: 'ws://relay.clawbridge.test', normalized: 'ws://relay.clawbridge.test', isIpv4: false, wanAllowed: false },
  ],
  lanHost: [
    { raw: '192.168.1.50', expected: { host: '192.168.1.50', port: 18791 } },
    { raw: '192.168.1.8:18799', expected: { host: '192.168.1.8', port: 18799 } },
    { raw: 'ws://192.168.1.8:18791/', expected: { host: '192.168.1.8', port: 18791 } },
    { raw: 'http://172.16.0.5:29891/healthz', expected: { host: '172.16.0.5', port: 29891 } },
    { raw: '', expected: null },
    { raw: '192.168.1.8:99999', expected: null },
    { raw: '192.168.1.8:0', expected: null },
    { raw: 'bad host:18791', expected: null },
  ],
  pinHash: [
    {
      pin: '1234',
      saltHex: '00112233445566778899aabbccddeeff',
      // SHA-256("00112233445566778899aabbccddeeff:1234")
      expectedSha256Hex: '8ea092a8015b7f4e96d99819caed8bb5ddcd0f636cf2d11aff9a5a3c51cc2ff8',
    },
    {
      pin: '908172',
      saltHex: 'fedcba9876543210fedcba9876543210',
      // SHA-256("fedcba9876543210fedcba9876543210:908172")
      expectedSha256Hex: '3e3ed06d111234b6ce7d4cced7fc9345d334e007a4a204e8bd0e5b311da91c10',
    },
  ],
  projectName: [
    { raw: '校园跑腿小程序', ok: true, sanitized: '校园跑腿小程序' },
    { raw: '  ios-demo...  ', ok: true, sanitized: 'ios-demo' },
    { raw: '', ok: false },
    { raw: '..', ok: false },
    { raw: 'CON', ok: false },
    { raw: 'lpt1', ok: false },
    { raw: 'bad/name', ok: false },
    { raw: 'a*b?c', ok: false },
    { raw: 'x'.repeat(81), ok: false },
  ],
  autoNetworkSwitch: [
    {
      name: 'wifi_from_wan_switches_to_lan_autoprobe',
      kind: 'WIFI',
      networkKey: 'wifi:101',
      currentMode: 'wan',
      autoEnabled: true,
      wanConfiguredOrPaired: true,
      manualOverrideKey: null,
      probeFailedKey: null,
      expectedAction: 'SwitchToLanAutoProbe',
    },
    {
      name: 'wifi_already_failed_probe_stays_on_wan',
      kind: 'WIFI',
      networkKey: 'wifi:101',
      currentMode: 'wan',
      autoEnabled: true,
      wanConfiguredOrPaired: true,
      manualOverrideKey: null,
      probeFailedKey: 'wifi:101',
      expectedAction: 'KeepCurrent',
    },
    {
      name: 'cellular_from_lan_switches_to_wan_when_configured',
      kind: 'CELLULAR',
      networkKey: 'cell:202',
      currentMode: 'lan',
      autoEnabled: true,
      wanConfiguredOrPaired: true,
      manualOverrideKey: null,
      probeFailedKey: null,
      expectedAction: 'SwitchToWan',
    },
    {
      name: 'manual_override_on_same_net_pauses_autoswitch',
      kind: 'WIFI',
      networkKey: 'wifi:101',
      currentMode: 'wan',
      autoEnabled: true,
      wanConfiguredOrPaired: true,
      manualOverrideKey: 'wifi:101',
      probeFailedKey: null,
      expectedAction: 'KeepCurrent',
    },
  ],
};
