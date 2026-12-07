/**
 * ClawBridge Antigravity Interactive Question (`ask_question`) Self-Test
 *
 * End-to-end verification (zero real user data or desktop UI touched):
 *   1. Mock local ConnectRPC Hub (`GetAllCascadeTrajectories` + `HandleCascadeUserInteraction`)
 *      verifying both `x-codeium-csrf-token` & `x-antigravity-csrf-token` headers + ~400ms cache dedup
 *   2. `SessionService` priority check: `pendingQuestions.has(id)` overrides SQLite `not_fully_idle = 1`
 *      so `SessionSummary.status === 'waiting_input'` + `transcript_full.jsonl` `ask_question` hydration
 *   3. `NotificationEngine`: `question.pending` notification (deduped by `questionId`) AND
 *      `waiting_input -> done` transition firing `task.done`
 *   4. `attachBusinessProtocolRouter` over real loopback WebSockets (`Phone A` + `Phone B`):
 *      - `session.open` / `session.stream` snapshot carrying normalized `pendingQuestion`
 *      - `session.question.answer` with 1-based `optionIndex` & synchronous multi-phone idempotency (`already_answered`)
 *      - `session.question.answer` with custom free `text` (`writeInResponse`)
 *      - `session.question.answer` with multi-question `answers[]` & multi-select `optionIndices`
 *      - Explicit `no_pending_question` error when question was already cleared on desktop
 */

import assert from 'node:assert/strict';
import http from 'node:http';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { EventEmitter } from 'node:events';
import { DatabaseSync } from 'node:sqlite';
import WebSocket from 'ws';

const tempAgHome = fs.mkdtempSync(path.join(os.tmpdir(), 'clawbridge-qtest-'));
process.env.CLAWBRIDGE_TEST_ANTIGRAVITY_HOME = tempAgHome;

const {
  setAntigravityHubOverrideForTest,
  invalidateAntigravityPendingQuestionsCache,
  fetchAllAntigravityPendingQuestions,
  fetchAntigravityPendingQuestion,
} = await import('./antigravity-executor.mjs');
const { SessionService } = await import('./session-service.mjs');
const { NotificationEngine } = await import('./notification-engine.mjs');
const { LanServer } = await import('./lan-server.mjs');
const { RelayClient } = await import('./relay-client.mjs');
const { BridgeTransportRouter, serializeEnvelope } = await import('./transport-router.mjs');
const { attachBusinessProtocolRouter } = await import('./index.mjs');

function waitWsOpen(ws) {
  return new Promise((resolve, reject) => {
    ws.once('open', resolve);
    ws.once('error', reject);
  });
}

function waitWsClose(ws, timeoutMs = 4000) {
  return new Promise((resolve, reject) => {
    if (ws.readyState === WebSocket.CLOSED) {
      resolve();
      return;
    }
    const timer = setTimeout(() => reject(new Error('Timed out waiting for WS close')), timeoutMs);
    ws.once('close', () => {
      clearTimeout(timer);
      resolve();
    });
  });
}

function createFrameCollector(ws) {
  const queue = [];
  const waiters = [];
  ws.on('message', (data) => {
    const frame = JSON.parse(data.toString('utf-8'));
    for (let i = 0; i < waiters.length; i++) {
      if (waiters[i].pred(frame)) {
        const [w] = waiters.splice(i, 1);
        clearTimeout(w.timer);
        w.resolve(frame);
        return;
      }
    }
    queue.push(frame);
  });

  return {
    queue,
    waitFor(pred, label = 'frame', timeoutMs = 4500) {
      for (let i = 0; i < queue.length; i++) {
        if (pred(queue[i])) {
          const [hit] = queue.splice(i, 1);
          return Promise.resolve(hit);
        }
      }
      return new Promise((resolve, reject) => {
        const waiter = {
          pred,
          resolve,
          timer: setTimeout(() => {
            const idx = waiters.indexOf(waiter);
            if (idx >= 0) waiters.splice(idx, 1);
            reject(new Error(`Timed out waiting for ${label}`));
          }, timeoutMs),
        };
        waiters.push(waiter);
      });
    },
  };
}

async function main() {
  const SESSION_ID = '001dee2b-1aed-46fd-9930-7ee5080140d6';
  const TRAJECTORY_ID = '6126f2d5-638e-4d9e-a12a-7446ef67a875';
  const MOCK_CSRF = 'csrf_mock_' + crypto.randomUUID().replace(/-/g, '');

  // 1. Seed isolated SQLite conversation_summaries.db + brain transcript files
  const dbPath = path.join(tempAgHome, 'conversation_summaries.db');
  const brainLogsDir = path.join(tempAgHome, 'brain', SESSION_ID, '.system_generated', 'logs');
  fs.mkdirSync(brainLogsDir, { recursive: true });

  const initDb = new DatabaseSync(dbPath);
  initDb.exec(`
    CREATE TABLE conversation_summaries (
      conversation_id TEXT PRIMARY KEY,
      parent_conversation_id TEXT DEFAULT '',
      title TEXT DEFAULT '',
      preview TEXT DEFAULT '',
      agent_name TEXT DEFAULT '',
      step_count INTEGER DEFAULT 0,
      last_modified_time TEXT DEFAULT '',
      workspace_uris TEXT DEFAULT '[]',
      status TEXT DEFAULT '',
      not_fully_idle INTEGER DEFAULT 0,
      killed INTEGER DEFAULT 0
    );
  `);
  initDb
    .prepare(
      `INSERT INTO conversation_summaries
         (conversation_id, parent_conversation_id, title, preview, step_count, last_modified_time, workspace_uris, status, not_fully_idle, killed)
       VALUES (?, '', ?, ?, 3, ?, ?, 'CASCADE_RUN_STATUS_RUNNING', 1, 0)`
    )
    .run(
      SESSION_ID,
      '构建配置确认',
      '<USER_REQUEST>请帮我构建发布包</USER_REQUEST>',
      new Date().toISOString(),
      JSON.stringify(['file:///c:/Users/DevUser/Desktop/mobile-workspace'])
    );
  initDb.close();

  const updateSqliteStatus = (status, notFullyIdle) => {
    const db = new DatabaseSync(dbPath);
    db.prepare(
      `UPDATE conversation_summaries SET status = ?, not_fully_idle = ?, last_modified_time = ? WHERE conversation_id = ?`
    ).run(status, notFullyIdle, new Date().toISOString(), SESSION_ID);
    db.close();
  };

  // Compact transcript.jsonl has truncated tool_calls; transcript_full.jsonl has stringified JSON questions
  const compactStep0 = {
    step_index: 0,
    source: 'USER_EXPLICIT',
    type: 'USER_INPUT',
    content: '<USER_REQUEST>请帮我构建发布包</USER_REQUEST>',
    created_at: '2026-12-07T04:36:32.350Z',
  };
  const compactStep1 = {
    step_index: 1,
    source: 'MODEL',
    type: 'PLANNER_RESPONSE',
    model: 'gemini-4-neon-high',
    content: '在开始构建前，请确认构建配置：',
    tool_calls: [{ name: 'ask_question', args: { questions: '[truncated]' } }],
    truncated_fields: ['tool_calls'],
    status: 'DONE',
    created_at: '2026-12-07T04:36:35.100Z',
  };
  const fullStep1 = {
    ...compactStep1,
    truncated_fields: [],
    tool_calls: [
      {
        name: 'ask_question',
        args: {
          questions: JSON.stringify([
            {
              question: 'Which build profile should we use?',
              is_multi_select: false,
              options: ['(Recommended) Release optimized', 'Debug symbols', 'Minimal size'],
            },
          ]),
        },
      },
    ],
  };
  fs.writeFileSync(
    path.join(brainLogsDir, 'transcript.jsonl'),
    `${JSON.stringify(compactStep0)}\n${JSON.stringify(compactStep1)}\n`,
    'utf-8'
  );
  fs.writeFileSync(
    path.join(brainLogsDir, 'transcript_full.jsonl'),
    `${JSON.stringify(compactStep0)}\n${JSON.stringify(fullStep1)}\n`,
    'utf-8'
  );

  // 2. Start local mock ConnectRPC Hub server
  const hubState = {
    getAllCalls: 0,
    handleInteractionCalls: [],
    waitingSteps: [],
    runStatus: 'CASCADE_RUN_STATUS_RUNNING',
  };

  const makeSingleWaitingStep = (stepIndex, questionText, options, isMultiSelect = false) => ({
    stepIndex,
    step: {
      type: 'CORTEX_STEP_TYPE_GENERIC',
      status: 'CORTEX_STEP_STATUS_WAITING',
      metadata: {
        startedAt: '2026-12-07T04:36:35.198Z',
        toolCall: {
          id: `call_mock_${stepIndex}`,
          name: 'ask_question',
        },
        sourceTrajectoryStepInfo: {
          trajectoryId: TRAJECTORY_ID,
          stepIndex,
          cascadeId: SESSION_ID,
        },
      },
      requestedInteraction: {
        askQuestion: {
          questions: [
            {
              question: questionText,
              ...(isMultiSelect ? { isMultiSelect: true } : {}),
              options: options.map((text, i) => ({ id: String(i + 1), text })),
            },
          ],
        },
      },
      generic: {
        args: {
          questions: JSON.stringify([
            {
              question: questionText,
              is_multi_select: isMultiSelect,
              options,
            },
          ]),
        },
      },
    },
  });

  const hubServer = http.createServer((req, res) => {
    let rawBody = '';
    req.on('data', (chunk) => {
      rawBody += chunk.toString('utf-8');
    });
    req.on('end', () => {
      // Strictly enforce both CSRF headers + Connect-Protocol-Version on question RPCs
      if (
        req.url === '/exa.language_server_pb.LanguageServerService/GetAllCascadeTrajectories' ||
        req.url === '/exa.language_server_pb.LanguageServerService/HandleCascadeUserInteraction'
      ) {
        if (
          req.headers['x-codeium-csrf-token'] !== MOCK_CSRF ||
          req.headers['x-antigravity-csrf-token'] !== MOCK_CSRF ||
          req.headers['connect-protocol-version'] !== '1'
        ) {
          res.writeHead(403, { 'Content-Type': 'application/json' });
          res.end(JSON.stringify({ code: 'permission_denied', message: 'Missing or invalid CSRF headers' }));
          return;
        }
      }

      if (req.url === '/exa.language_server_pb.LanguageServerService/GetAllCascadeTrajectories') {
        hubState.getAllCalls += 1;
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(
          JSON.stringify({
            trajectorySummaries: {
              [SESSION_ID]: {
                summary: '构建配置确认',
                stepCount: 3,
                lastModifiedTime: '2026-12-07T04:36:35.198Z',
                trajectoryId: TRAJECTORY_ID,
                status: hubState.runStatus,
                waitingSteps: hubState.waitingSteps,
              },
            },
          })
        );
        return;
      }

      if (req.url === '/exa.language_server_pb.LanguageServerService/HandleCascadeUserInteraction') {
        const parsed = JSON.parse(rawBody || '{}');
        hubState.handleInteractionCalls.push(parsed);
        // Simulate ~25ms async Hub roundtrip so concurrent multi-phone requests overlap realistically
        setTimeout(() => {
          hubState.waitingSteps = [];
          res.writeHead(200, { 'Content-Type': 'application/json' });
          res.end(JSON.stringify({}));
        }, 25);
        return;
      }

      if (req.url === '/exa.language_server_pb.LanguageServerService/GetCascadeModelConfigData') {
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(
          JSON.stringify({
            clientModelConfigs: [
              { label: 'Gemini 4 Neon (High)', modelOrAlias: { model: 'MODEL_PLACEHOLDER_M530' } },
            ],
            defaultOverrideModelConfig: { modelOrAlias: { model: 'MODEL_PLACEHOLDER_M530' } },
          })
        );
        return;
      }

      res.writeHead(404, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ code: 'not_found' }));
    });
  });

  await new Promise((resolve) => hubServer.listen(0, '127.0.0.1', resolve));
  const hubPort = hubServer.address().port;

  setAntigravityHubOverrideForTest({
    ok: true,
    pid: process.pid,
    httpPort: hubPort,
    httpsPort: 0,
    lsVersion: '2.38.0-mock',
    csrfToken: MOCK_CSRF,
    hubFile: 'hub_mock.json',
  });

  const testLanPort = 29791;
  const testUdpPort = 29792;
  const testConfig = {
    _ephemeral: true,
    relayUrl: 'wss://127.0.0.1:59998',
    deviceId: 'bridge-qtest-' + crypto.randomUUID().slice(0, 8),
    deviceToken: 'wan_qtest_' + 'b'.repeat(48),
    lanEnabled: true,
    lanPort: testLanPort,
    lanToken: '',
    lastConnectionMode: 'lan',
    projectsRootDir: tempAgHome,
  };

  const fakeQuota = Object.assign(new EventEmitter(), {
    cached: { available: true, planName: 'Ultra', tierCode: 'ULTRA', fetchedAt: Date.now() },
    getQuotaSnapshot: async () => ({ available: true, planName: 'Ultra', tierCode: 'ULTRA', fetchedAt: Date.now() }),
  });
  const fakeCodex = Object.assign(new EventEmitter(), {
    cachedRateLimits: null,
    continuationForks: new Map(),
    getRateLimitsSnapshot: async () => null,
    getModelCatalog: async () => [],
    releaseThreadWriter: async () => {},
  });
  const fakeMetrics = Object.assign(new EventEmitter(), {
    clearSubscription: () => {},
    setSubscription: async () => {},
    getMetricsSnapshot: async () => ({ enabled: true, available: false }),
  });

  const sessionService = new SessionService({ cdpPort: 59997, codexClient: fakeCodex });
  const relayClient = new RelayClient(testConfig, null);
  relayClient.disconnectManually();
  const lanServer = new LanServer(testConfig, { discoveryPort: testUdpPort });
  const router = new BridgeTransportRouter({ config: testConfig, relayClient, lanServer });
  const notificationEngine = new NotificationEngine({
    sessionService,
    relay: router,
    codexClient: fakeCodex,
  });

  attachBusinessProtocolRouter({
    config: testConfig,
    transport: router,
    quotaService: fakeQuota,
    codexClient: fakeCodex,
    sessionService,
    metricsService: fakeMetrics,
    notificationEngine,
  });

  let wsPhoneA = null;
  let wsPhoneB = null;

  try {
    // Seed initial running state (before ask_question arrives)
    await sessionService._syncOnce({ forceRefresh: true });
    notificationEngine.start();
    await router.startInitial();
    relayClient.disconnectManually();

    // Pair Phone A and connect Phone B with issued lanToken
    const phoneAId = 'phone-A-' + crypto.randomUUID().slice(0, 6);
    const phoneBId = 'phone-B-' + crypto.randomUUID().slice(0, 6);

    wsPhoneA = new WebSocket(`ws://127.0.0.1:${testLanPort}`);
    const colA = createFrameCollector(wsPhoneA);
    await waitWsOpen(wsPhoneA);
    wsPhoneA.send(
      serializeEnvelope('pair.request', {
        code: lanServer.currentPairingCode,
        deviceId: phoneAId,
        deviceName: 'Phone A',
      })
    );
    const pairRes = await colA.waitFor((f) => f.type === 'pair.result', 'pair.result');
    assert.equal(pairRes.payload.success, true);
    await colA.waitFor((f) => f.type === 'session.list', 'initial session.list on Phone A');

    lanServer.regeneratePairingCode({ forceUnpair: false });
    wsPhoneB = new WebSocket(`ws://127.0.0.1:${testLanPort}`);
    const colB = createFrameCollector(wsPhoneB);
    await waitWsOpen(wsPhoneB);
    wsPhoneB.send(
      serializeEnvelope('pair.request', {
        code: lanServer.currentPairingCode,
        deviceId: phoneBId,
        deviceName: 'Phone B',
      })
    );
    const pairResB = await colB.waitFor((f) => f.type === 'pair.result', 'pair.result on Phone B');
    assert.equal(pairResB.payload.success, true);
    await colB.waitFor((f) => f.type === 'session.list', 'initial session.list on Phone B');

    console.log('=== [1/7] ~400ms Cache Deduplication & Dual CSRF Headers ===');
    hubState.waitingSteps = [
      makeSingleWaitingStep(
        2,
        'Which build profile should we use?',
        ['(Recommended) Release optimized — Fast LTO build', 'Debug symbols', 'Minimal size'],
        false
      ),
    ];
    invalidateAntigravityPendingQuestionsCache();
    const callsBefore = hubState.getAllCalls;
    const [m1, m2, singleQ] = await Promise.all([
      fetchAllAntigravityPendingQuestions(),
      fetchAllAntigravityPendingQuestions(),
      fetchAntigravityPendingQuestion(SESSION_ID),
    ]);
    assert.equal(hubState.getAllCalls - callsBefore, 1, 'Concurrent polls within 400ms must share 1 Hub HTTP call');
    assert.equal(m1.size, 1);
    assert.equal(m2.size, 1);
    assert.equal(singleQ?.questionId, `traj_${TRAJECTORY_ID}_step_2`);
    assert.equal(singleQ?.questions[0]?.recommendedOption, 1);
    assert.equal(singleQ?.questions[0]?.options[0]?.label, 'Release optimized');
    assert.equal(singleQ?.questions[0]?.options[0]?.description, 'Fast LTO build');
    assert.equal(singleQ?.questions[0]?.options[0]?.rawValue, '(Recommended) Release optimized — Fast LTO build');
    assert.equal(singleQ?.questions[0]?.options[0]?.isRecommended, true);

    console.log('=== [2/7] waiting_input Overrides SQLite not_fully_idle=1 + question.pending Notify ===');
    colA.queue.length = 0;
    await sessionService._syncOnce({ forceRefresh: true });
    const listAfterQ = sessionService.listSessions();
    const targetSummary = listAfterQ.sessions.find((s) => s.id === SESSION_ID);
    assert.ok(targetSummary, 'Target Antigravity session must exist in list');
    assert.equal(
      targetSummary.status,
      'waiting_input',
      'pendingQuestions.has(id) MUST override SQLite not_fully_idle === 1'
    );

    const qNotify = await colA.waitFor(
      (f) => f.type === 'event.notify' && f.payload?.category === 'question.pending',
      'event.notify question.pending'
    );
    assert.equal(qNotify.payload.title, '💬 等待您的回答 · mobile-workspace');
    assert.equal(qNotify.payload.body, '构建配置确认：Which build profile should we use?');
    assert.equal(qNotify.payload.sessionId, SESSION_ID);

    // Verify dedup: a second sync for the same questionId must NOT emit another question.pending
    let duplicateNotifyCount = 0;
    const onNotified = (p) => {
      if (p.category === 'question.pending') duplicateNotifyCount += 1;
    };
    notificationEngine.on('notified', onNotified);
    await sessionService._syncOnce({ forceRefresh: true });
    notificationEngine.off('notified', onNotified);
    assert.equal(duplicateNotifyCount, 0, 'Same questionId must not emit duplicate question.pending');

    console.log('=== [3/7] session.open -> session.stream Snapshot & Transcript Hydration ===');
    wsPhoneA.send(serializeEnvelope('session.open', { sessionId: SESSION_ID, source: 'antigravity' }, 'open-a'));
    wsPhoneB.send(serializeEnvelope('session.open', { sessionId: SESSION_ID, source: 'antigravity' }, 'open-b'));

    const streamSnapA = await colA.waitFor(
      (f) => f.type === 'session.stream' && f.reqId === 'open-a',
      'session.stream open-a'
    );
    await colB.waitFor((f) => f.type === 'session.stream' && f.reqId === 'open-b', 'session.stream open-b');

    assert.equal(streamSnapA.payload.ok, true);
    assert.equal(streamSnapA.payload.session.status, 'waiting_input');
    assert.ok(
      streamSnapA.payload.messages.some((m) =>
        (m.toolSteps || []).some((ts) => ts.includes('Which build profile should we use?'))
      ),
      'Hydrated transcript_full.jsonl must parse stringified ask_question tool args'
    );
    assert.equal(streamSnapA.payload.pendingQuestion?.questionId, `traj_${TRAJECTORY_ID}_step_2`);
    assert.equal(streamSnapA.payload.pendingQuestion?.allowFreeText, true);

    console.log('=== [4/7] 1-Based Option Answer + Synchronous Multi-Phone Idempotency ===');
    colA.queue.length = 0;
    colB.queue.length = 0;
    const qIdStep2 = `traj_${TRAJECTORY_ID}_step_2`;

    // Phone A and Phone B submit answers simultaneously for the exact same questionId
    wsPhoneA.send(
      serializeEnvelope(
        'session.question.answer',
        {
          sessionId: SESSION_ID,
          source: 'antigravity',
          questionId: qIdStep2,
          questionIndex: 0,
          optionIndex: 1,
        },
        'ans-a-1'
      )
    );
    wsPhoneB.send(
      serializeEnvelope(
        'session.question.answer',
        {
          sessionId: SESSION_ID,
          source: 'antigravity',
          questionId: qIdStep2,
          questionIndex: 0,
          optionIndex: 2,
        },
        'ans-b-1'
      )
    );

    const [ackA, ackB] = await Promise.all([
      colA.waitFor((f) => f.type === 'session.question.ack' && f.reqId === 'ans-a-1', 'ack-a-1'),
      colB.waitFor((f) => f.type === 'session.question.ack' && f.reqId === 'ans-b-1', 'ack-b-1'),
    ]);

    const acks = [ackA.payload, ackB.payload];
    const winners = acks.filter((a) => a.ok === true);
    const duplicates = acks.filter((a) => a.ok === false);
    assert.equal(winners.length, 1, 'Exactly one phone must win');
    assert.equal(duplicates.length, 1, 'Concurrent second phone must be rejected synchronously');
    assert.equal(duplicates[0].code, 'already_answered');
    assert.equal(duplicates[0].error, '该问题已被其他设备回答');
    assert.equal(hubState.handleInteractionCalls.length, 1, 'Hub RPC must be called only ONCE');

    const rpcCall1 = hubState.handleInteractionCalls[0];
    assert.equal(rpcCall1.cascadeId, SESSION_ID);
    assert.equal(rpcCall1.interaction.trajectoryId, TRAJECTORY_ID);
    assert.equal(rpcCall1.interaction.stepIndex, 2);
    assert.equal(rpcCall1.interaction.askQuestion.cancelled, false);
    assert.deepEqual(rpcCall1.interaction.askQuestion.responses[0].selectedOptionIds, ['1']);
    assert.equal(rpcCall1.interaction.askQuestion.responses[0].writeInResponse, '');
    assert.equal(rpcCall1.interaction.askQuestion.responses[0].skipped, false);
    assert.equal(
      rpcCall1.interaction.askQuestion.responses[0].options[0].text,
      '(Recommended) Release optimized — Fast LTO build'
    );

    // Both Phone A and Phone B must immediately receive cleared pendingQuestion snapshot + running session.list
    const clearedStreamA = await colA.waitFor(
      (f) => f.type === 'session.stream' && f.payload?.mode === 'snapshot' && f.payload?.pendingQuestion === null,
      'cleared session.stream on Phone A'
    );
    assert.equal(clearedStreamA.payload.session.status, 'running');
    const updatedListA = await colA.waitFor(
      (f) => f.type === 'session.list' && f.payload?.sessions?.some((s) => s.id === SESSION_ID && s.status === 'running'),
      'running session.list on Phone A'
    );
    assert.ok(updatedListA);

    console.log('=== [5/7] Custom Free-Text (`writeInResponse`) + Multi-Question / Multi-Select ===');
    // 5a. Custom free-text single question on step 4
    hubState.waitingSteps = [
      makeSingleWaitingStep(4, 'Specify custom target triple or pick preset:', ['x86_64-pc-windows-msvc', 'aarch64-linux-android']),
    ];
    await sessionService._pollSubscribedSession();
    const snapStep4 = await colA.waitFor(
      (f) =>
        f.type === 'session.stream' &&
        f.payload?.pendingQuestion?.questionId === `traj_${TRAJECTORY_ID}_step_4`,
      'session.stream arrival for step 4'
    );
    assert.equal(snapStep4.payload.pendingQuestion.stepIndex, 4);

    wsPhoneA.send(
      serializeEnvelope(
        'session.question.answer',
        {
          sessionId: SESSION_ID,
          source: 'antigravity',
          questionId: `traj_${TRAJECTORY_ID}_step_4`,
          questionIndex: 0,
          text: 'Custom profile: RelWithDebInfo + LTO',
        },
        'ans-freetext'
      )
    );
    const ackFreeText = await colA.waitFor(
      (f) => f.type === 'session.question.ack' && f.reqId === 'ans-freetext',
      'ack-freetext'
    );
    assert.equal(ackFreeText.payload.ok, true);
    const rpcCall2 = hubState.handleInteractionCalls[1];
    assert.deepEqual(rpcCall2.interaction.askQuestion.responses[0].selectedOptionIds, []);
    assert.equal(rpcCall2.interaction.askQuestion.responses[0].writeInResponse, 'Custom profile: RelWithDebInfo + LTO');

    // 5b. Multi-question questionnaire (Q0 multi-select options [1,3], Q1 custom text) on step 6
    hubState.waitingSteps = [
      {
        stepIndex: 6,
        step: {
          type: 'CORTEX_STEP_TYPE_ASK_QUESTION',
          status: 'CORTEX_STEP_STATUS_WAITING',
          metadata: {
            toolCall: { id: 'call_mock_6', name: 'ask_question' },
          },
          requestedInteraction: {
            askQuestion: {
              questions: [
                {
                  question: 'Select target platforms:',
                  isMultiSelect: true,
                  options: [
                    { id: '1', text: '(Recommended) Android' },
                    { id: '2', text: 'Desktop' },
                    { id: '3', text: 'iOS' },
                  ],
                },
                {
                  question: 'Release tag note:',
                  isMultiSelect: false,
                  options: [
                    { id: '1', text: 'v2.4.0-rc1' },
                    { id: '2', text: 'v2.4.0' },
                  ],
                },
              ],
            },
          },
        },
      },
    ];
    await sessionService._syncOnce({ forceRefresh: true });
    wsPhoneA.send(
      serializeEnvelope(
        'session.question.answer',
        {
          sessionId: SESSION_ID,
          source: 'antigravity',
          questionId: `traj_${TRAJECTORY_ID}_step_6`,
          answers: [
            { questionIndex: 0, optionIndices: [1, 3] },
            { questionIndex: 1, text: 'v2.4.0-hotfix' },
          ],
        },
        'ans-multi'
      )
    );
    const ackMulti = await colA.waitFor(
      (f) => f.type === 'session.question.ack' && f.reqId === 'ans-multi',
      'ack-multi'
    );
    assert.equal(ackMulti.payload.ok, true);
    const rpcCall3 = hubState.handleInteractionCalls[2];
    assert.equal(rpcCall3.interaction.askQuestion.responses.length, 2);
    assert.deepEqual(rpcCall3.interaction.askQuestion.responses[0].selectedOptionIds, ['1', '3']);
    assert.equal(rpcCall3.interaction.askQuestion.responses[1].writeInResponse, 'v2.4.0-hotfix');

    console.log('=== [6/7] Desktop-Already-Cleared Question Returns Explicit no_pending_question ===');
    // Hub has empty waitingSteps now; answering an unseen questionId must return no_pending_question
    wsPhoneA.send(
      serializeEnvelope(
        'session.question.answer',
        {
          sessionId: SESSION_ID,
          source: 'antigravity',
          questionId: `traj_${TRAJECTORY_ID}_step_99`,
          optionIndex: 1,
        },
        'ans-stale'
      )
    );
    const ackStale = await colA.waitFor(
      (f) => f.type === 'session.question.ack' && f.reqId === 'ans-stale',
      'ack-stale'
    );
    assert.equal(ackStale.payload.ok, false);
    assert.equal(ackStale.payload.code, 'no_pending_question');
    assert.equal(ackStale.payload.error, '当前会话没有待回答的问题或已在桌面端处理');

    console.log('=== [7/7] waiting_input -> done Transition Emits task.done Notification ===');
    // Put session into waiting_input on step 8, then transition directly to IDLE/done
    hubState.waitingSteps = [makeSingleWaitingStep(8, 'Final confirmation?', ['(Recommended) Ship it', 'Hold'])];
    await sessionService._syncOnce({ forceRefresh: true });
    assert.equal(sessionService.listSessions().sessions[0].status, 'waiting_input');

    colA.queue.length = 0;
    hubState.waitingSteps = [];
    hubState.runStatus = 'CASCADE_RUN_STATUS_IDLE';
    updateSqliteStatus('CASCADE_RUN_STATUS_IDLE', 0);
    await sessionService._syncOnce({ forceRefresh: true });
    assert.equal(sessionService.listSessions().sessions[0].status, 'done');

    const doneNotify = await colA.waitFor(
      (f) => f.type === 'event.notify' && f.payload?.category === 'task.done',
      'event.notify task.done after waiting_input -> done',
      4500
    );
    assert.equal(doneNotify.payload.sessionId, SESSION_ID);

    console.log('ALL 7 ANTIGRAVITY QUESTION BRIDGE SELF-TEST CHECKS PASSED!');
  } finally {
    if (wsPhoneA) {
      wsPhoneA.close();
      await waitWsClose(wsPhoneA).catch(() => {});
    }
    if (wsPhoneB) {
      wsPhoneB.close();
      await waitWsClose(wsPhoneB).catch(() => {});
    }
    notificationEngine.stop();
    sessionService.stop();
    await router.stopAll();
    setAntigravityHubOverrideForTest(null);
    await new Promise((resolve) => hubServer.close(resolve));
    try {
      fs.rmSync(tempAgHome, { recursive: true, force: true });
    } catch { /* ignore */ }
  }
}

main().catch((err) => {
  console.error('QUESTION SELFTEST FAILED:', err);
  process.exit(1);
});
