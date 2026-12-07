/**
 * ClawBridge Native Slash Commands, `$` Skills & `@` Mentions Self-Test
 *
 * End-to-end verification (100% isolated temp workspace + mock ConnectRPC Hub):
 *   1. `fetchAntigravitySlashCatalog`: resolves `MODEL_PLACEHOLDER_*` via 60s-cached
 *      `GetCascadeModelConfigData` so `GetSlashCommands` never hits HTTP 500, plus
 *      `GetAllWorkflows`, cached 15s per workspace.
 *   2. `createAntigravityProjectSession`: sends `workspaceUris: [wsUri]` (never `workspaces`
 *      and never paired with `projectEnvConfig`) + structured `SendUserCascadeMessage`.
 *   3. `buildStructuredAntigravityItems`:
 *      - Leading `/swarm /goal` & deduplicated `/goal /swarm /swarm /goal` -> exact `slashCommand` `items[]`
 *      - Mid-text `/swarm` & `/goal`, code spans, headings, quotes -> plain `{ text }` ONLY
 *      - Leading `$skill` + `@file` / `@dir` -> `slashCommand` + `PathScopeItem` (`item.file` / `item.directory`)
 *      - Unsupported Desktop-UI/TUI-only `/usage`, `/feedback`, `/btw`, `/help`, `/mcp`, `/skills` ->
 *        `{ ok: false, code: 'unsupported_slash_command' }` (both direct and via `chat.send` -> `chat.ack`)
 *      - Refuses plain-text `agentapi` degradation when structured scope items are present and RPC fails
 *   4. `session-service.mjs` (`_readAntigravitySessionDetail`):
 *      - Hydrates truncated `USER_INPUT` lines via `_readFullStepLine`
 *      - Extracts `commands: ["/swarm", "/goal", "/hello-wf"]` from `<ADDITIONAL_METADATA>` before stripping
 *      - Normalizes BOTH `@[relPath]` and in-workspace `@[absPath]` inside `<USER_REQUEST>` back to `@relPath`
 */

import assert from 'node:assert/strict';
import http from 'node:http';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { pathToFileURL } from 'node:url';
import { EventEmitter } from 'node:events';
import { DatabaseSync } from 'node:sqlite';

const tempRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'clawbridge-slash-selftest-'));
const tempAgHome = path.join(tempRoot, 'ag-home');
const tempAppData = path.join(tempRoot, 'appdata');
const tempWorkspace = path.join(tempRoot, 'workspace-proj');
fs.mkdirSync(tempAgHome, { recursive: true });
fs.mkdirSync(tempAppData, { recursive: true });
fs.mkdirSync(path.join(tempWorkspace, 'src'), { recursive: true });
fs.mkdirSync(path.join(tempWorkspace, 'docs'), { recursive: true });

process.env.CLAWBRIDGE_TEST_ANTIGRAVITY_HOME = tempAgHome;
process.env.APPDATA = tempAppData;

fs.writeFileSync(path.join(tempWorkspace, 'README.md'), '# Slash Command Test\n', 'utf-8');
fs.writeFileSync(path.join(tempWorkspace, 'src', 'app.mjs'), 'export const ready = true;\n', 'utf-8');
fs.writeFileSync(path.join(tempWorkspace, 'docs', 'guide.md'), '# Guide\n', 'utf-8');
fs.writeFileSync(path.join(tempWorkspace, 'secret.pem'), 'PRIVATE KEY', 'utf-8');

const localSkillDir = path.join(tempWorkspace, '.agents', 'skills', 'demo-local-skill');
fs.mkdirSync(localSkillDir, { recursive: true });
fs.writeFileSync(
  path.join(localSkillDir, 'SKILL.md'),
  '---\nname: demo-local-skill\ndescription: Local workspace test skill.\n---\n# Demo Skill\n',
  'utf-8'
);

const {
  setAntigravityHubOverrideForTest,
  invalidateAntigravitySlashCatalogCache,
  fetchAntigravitySlashCatalog,
  buildStructuredAntigravityItems,
  sendAntigravityMessage,
  createAntigravityProjectSession,
} = await import('./antigravity-executor.mjs');
const { SessionService } = await import('./session-service.mjs');
const { attachBusinessProtocolRouter } = await import('./index.mjs');

async function main() {
  const MOCK_CSRF = 'csrf_slash_' + crypto.randomUUID().replace(/-/g, '');
  const MOCK_MODEL_ENUM = 'MODEL_PLACEHOLDER_M527';
  const SESSION_ID = 'a52c4d93-a2b1-4d3a-b7dc-12b52965df10';
  const CREATED_CASCADE_ID = '8d3c02bf-eb5a-444d-9361-45fbc92814b5';
  const wsUri = pathToFileURL(tempWorkspace).href;

  const SWARM_INFO = {
    name: 'swarm',
    modelFacingText:
      '<SKILL>The user requested you read and use the "swarm" skill. The path to the skill file is:\nC:\\Users\\DevUser\\.gemini\\antigravity\\builtin\\skills\\native_swarm\\SKILL.md</SKILL>',
    type: 'SLASH_COMMAND_TYPE_SKILL',
    icon: 'hub',
    definitionPath:
      'C:\\Users\\DevUser\\.gemini\\antigravity\\builtin\\skills\\native_swarm\\SKILL.md',
    logo: 'file:///C:/Users/DevUser/.gemini/antigravity/builtin/skills/native_swarm/logo.svg',
  };
  const GOAL_INFO = {
    name: 'goal',
    modelFacingText:
      'The user has marked this task with /goal, indicating that this task is intended to run for a long time without user input, e.g. overnight. Once complete, include <!-- GOAL_COMPLETE --> in your response.',
    type: 'SLASH_COMMAND_TYPE_SYSTEM',
    icon: 'timer',
  };
  const PLAN_INFO = {
    name: 'plan',
    modelFacingText: '<PLAN>Plan carefully before executing.</PLAN>',
    type: 'SLASH_COMMAND_TYPE_SYSTEM',
    icon: 'ballot',
  };
  const COMPACT_INFO = {
    name: 'compact',
    type: 'SLASH_COMMAND_TYPE_SYSTEM',
    icon: 'collapse_all',
  };
  const FRONTEND_SKILL_INFO = {
    name: 'frontend-design',
    modelFacingText:
      '<SKILL>The user requested you read and use the "frontend-design" skill. The path to the skill file is:\nC:\\Users\\DevUser\\.gemini\\config\\skills\\frontend-design\\SKILL.md</SKILL>',
    type: 'SLASH_COMMAND_TYPE_SKILL',
    definitionPath: 'C:\\Users\\DevUser\\.gemini\\config\\skills\\frontend-design\\SKILL.md',
  };
  const WORKFLOW_PATH = path.join(tempWorkspace, '.agents', 'workflows', 'hello-wf.md');
  fs.mkdirSync(path.dirname(WORKFLOW_PATH), { recursive: true });
  fs.writeFileSync(WORKFLOW_PATH, 'When invoked, include WF_RECIPE_OK.\n', 'utf-8');

  // Seed SQLite DB so existing `SESSION_ID` resolves `tempWorkspace` + recursive subagents
  const dbPath = path.join(tempAgHome, 'conversation_summaries.db');
  const db = new DatabaseSync(dbPath);
  db.exec(`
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
  const nowIso = new Date().toISOString();
  db.prepare(
    `INSERT INTO conversation_summaries
       (conversation_id, parent_conversation_id, title, preview, step_count, last_modified_time, workspace_uris, status, not_fully_idle, killed)
     VALUES (?, '', ?, ?, 5, ?, ?, 'CASCADE_RUN_STATUS_IDLE', 0, 0)`
  ).run(
    SESSION_ID,
    'Swarm + Goal Session',
    '<USER_REQUEST>/swarm /goal @[README.md] Build cache</USER_REQUEST>',
    nowIso,
    JSON.stringify([wsUri])
  );
  // Seed 2-level swarm child + nested helper to verify recursive subagent discovery
  const WORKER_ID = 'd334608a-940f-4df8-bdec-46290378abf5';
  const HELPER_ID = '17035e37-3504-414a-821d-75f6be7c4668';
  db.prepare(
    `INSERT INTO conversation_summaries
       (conversation_id, parent_conversation_id, title, preview, agent_name, step_count, last_modified_time, status, not_fully_idle, killed)
     VALUES (?, ?, 'Swarm Worker (writer)', 'Writing files', 'worker', 7, ?, 'CASCADE_RUN_STATUS_IDLE', 0, 0)`
  ).run(WORKER_ID, SESSION_ID, nowIso);
  db.prepare(
    `INSERT INTO conversation_summaries
       (conversation_id, parent_conversation_id, title, preview, agent_name, step_count, last_modified_time, status, not_fully_idle, killed)
     VALUES (?, ?, 'Nested Helper (verifier)', 'Checking output', 'verifier', 4, ?, 'CASCADE_RUN_STATUS_RUNNING', 1, 0)`
  ).run(HELPER_ID, WORKER_ID, nowIso);
  db.close();

  const hubCalls = {
    modelConfigCalls: 0,
    getSlashCommandsCalls: [],
    getAllWorkflowsCalls: [],
    startCascadeCalls: [],
    updateConversationCalls: [],
    sendCascadeCalls: [],
    failSendCascadeStatus: 0,
  };

  const hubServer = http.createServer((req, res) => {
    let rawBody = '';
    req.on('data', (chunk) => {
      rawBody += chunk.toString('utf-8');
    });
    req.on('end', () => {
      if (
        req.headers['x-codeium-csrf-token'] !== MOCK_CSRF ||
        req.headers['connect-protocol-version'] !== '1'
      ) {
        res.writeHead(403, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ code: 'permission_denied', message: 'Invalid CSRF token' }));
        return;
      }

      const body = rawBody ? JSON.parse(rawBody) : {};

      if (req.url === '/exa.language_server_pb.LanguageServerService/GetCascadeModelConfigData') {
        hubCalls.modelConfigCalls += 1;
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(
          JSON.stringify({
            clientModelConfigs: [
              {
                label: 'Gemini 4 Neon (High)',
                modelOrAlias: { model: MOCK_MODEL_ENUM },
                quotaInfo: { remainingFraction: 0.9 },
              },
            ],
            defaultOverrideModelConfig: {
              modelOrAlias: { model: MOCK_MODEL_ENUM },
            },
          })
        );
        return;
      }

      if (req.url === '/exa.language_server_pb.LanguageServerService/GetSlashCommands') {
        hubCalls.getSlashCommandsCalls.push(body);
        const requestedModel = body?.cascadeConfig?.plannerConfig?.requestedModel?.model || '';
        // Enforce live Antigravity v2.38.0 catch #1: missing `MODEL_PLACEHOLDER_*` returns HTTP 500!
        if (!/^MODEL_/.test(requestedModel)) {
          res.writeHead(500, { 'Content-Type': 'application/json' });
          res.end(
            JSON.stringify({
              code: 'unknown',
              message: 'failed to resolve cascade config: plan model not specified; you must specify a valid model',
            })
          );
          return;
        }
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(
          JSON.stringify({
            commands: [
              { info: SWARM_INFO, title: 'swarm', description: 'Run native swarm' },
              { info: GOAL_INFO, title: 'goal', description: 'Run until goal complete' },
              { info: PLAN_INFO, title: 'plan', description: 'Plan carefully' },
              { info: COMPACT_INFO, title: 'compact', description: 'Compact context' },
              { info: FRONTEND_SKILL_INFO, title: 'frontend-design', description: 'Frontend skill' },
            ],
          })
        );
        return;
      }

      if (req.url === '/exa.language_server_pb.LanguageServerService/GetAllWorkflows') {
        hubCalls.getAllWorkflowsCalls.push(body);
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(
          JSON.stringify({
            workflows: [
              {
                path: WORKFLOW_PATH,
                name: 'hello-wf',
                description: 'Demo custom legacy workflow',
                content: 'When invoked, include WF_RECIPE_OK.',
              },
            ],
          })
        );
        return;
      }

      if (req.url === '/exa.language_server_pb.LanguageServerService/StartCascade') {
        hubCalls.startCascadeCalls.push(body);
        // Enforce live Antigravity v2.38.0 catch #2: reject legacy `workspaces` or mutual exclusion!
        if (body.workspaces || (body.workspaceUris && body.projectEnvConfig)) {
          res.writeHead(400, { 'Content-Type': 'application/json' });
          res.end(
            JSON.stringify({
              code: 'invalid_argument',
              message: 'invalid_argument: must pass workspaceUris without projectEnvConfig or workspaces',
            })
          );
          return;
        }
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ cascadeId: CREATED_CASCADE_ID }));
        return;
      }

      if (req.url === '/product.v1.ConversationService/UpdateConversation') {
        hubCalls.updateConversationCalls.push(body);
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({}));
        return;
      }

      if (req.url === '/exa.language_server_pb.LanguageServerService/SendUserCascadeMessage') {
        hubCalls.sendCascadeCalls.push(body);
        if (hubCalls.failSendCascadeStatus > 0) {
          res.writeHead(hubCalls.failSendCascadeStatus, { 'Content-Type': 'application/json' });
          res.end(JSON.stringify({ code: 'unavailable', message: 'Simulated upstream error' }));
          return;
        }
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({}));
        return;
      }

      if (req.url === '/exa.language_server_pb.LanguageServerService/GetAllCascadeTrajectories') {
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ trajectorySummaries: {} }));
        return;
      }

      res.writeHead(404, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ error: `Unhandled mock route: ${req.url}` }));
    });
  });

  await new Promise((resolve) => hubServer.listen(0, '127.0.0.1', resolve));
  const hubPort = hubServer.address().port;

  try {
    setAntigravityHubOverrideForTest({
      ok: true,
      pid: process.pid,
      httpPort: hubPort,
      csrfToken: MOCK_CSRF,
      lsVersion: '2.38.0-mock',
    });

    // ─── 1. Slash Catalog Discovery + 60s Model / 15s Catalog Caching ────────
    console.log('=== [1/5] Slash Catalog Discovery & Model Placeholder Resolution ===');
    const hubInfo = { ok: true, httpPort: hubPort, csrfToken: MOCK_CSRF };
    const cat1 = await fetchAntigravitySlashCatalog(hubInfo, wsUri, SESSION_ID);
    const cat2 = await fetchAntigravitySlashCatalog(hubInfo, wsUri, SESSION_ID);
    assert.equal(cat1.fromHub, true);
    assert.equal(cat1.modelEnum, MOCK_MODEL_ENUM);
    assert.equal(hubCalls.modelConfigCalls, 1, 'GetCascadeModelConfigData must be cached for 60s');
    assert.equal(hubCalls.getSlashCommandsCalls.length, 1, 'GetSlashCommands must be cached for 15s per workspace');
    assert.deepEqual(hubCalls.getSlashCommandsCalls[0].workspaceUris, [wsUri]);
    assert.equal(
      hubCalls.getSlashCommandsCalls[0].cascadeConfig.plannerConfig.requestedModel.model,
      MOCK_MODEL_ENUM
    );
    assert.equal(cat1, cat2, 'Second call within 15s must return cached catalog');

    // ─── 2. Strict Leading-Prefix Parsing (`buildStructuredAntigravityItems`) ─
    console.log('=== [2/5] Strict Leading-Prefix Command, Skill, Recipe & File Scope Parsing ===');

    // 2a. `/swarm /goal <task>`
    const parsedSwarmGoal = buildStructuredAntigravityItems({
      text: '/swarm /goal Build distributed cache',
      workspacePath: tempWorkspace,
      catalog: cat1,
    });
    assert.equal(parsedSwarmGoal.ok, true);
    assert.deepEqual(parsedSwarmGoal.commands, ['/swarm', '/goal']);
    assert.deepEqual(parsedSwarmGoal.items, [
      { item: { slashCommand: { info: SWARM_INFO } } },
      { text: ' ' },
      { item: { slashCommand: { info: GOAL_INFO } } },
      { text: ' Build distributed cache' },
    ]);

    // 2b. Deduplicated `/goal /swarm /swarm /goal <task>` in first-seen order
    const parsedDedup = buildStructuredAntigravityItems({
      text: '  /goal /swarm /swarm /goal   Build distributed cache  ',
      workspacePath: tempWorkspace,
      catalog: cat1,
    });
    assert.equal(parsedDedup.ok, true);
    assert.deepEqual(parsedDedup.commands, ['/goal', '/swarm']);
    assert.deepEqual(parsedDedup.items, [
      { item: { slashCommand: { info: GOAL_INFO } } },
      { text: ' ' },
      { item: { slashCommand: { info: SWARM_INFO } } },
      { text: ' Build distributed cache' },
    ]);

    // 2c. Standalone `/compact` & workflow `/hello-wf`
    const parsedCompact = buildStructuredAntigravityItems({
      text: '/compact',
      workspacePath: tempWorkspace,
      catalog: cat1,
    });
    assert.equal(parsedCompact.ok, true);
    assert.deepEqual(parsedCompact.commands, ['/compact']);
    assert.deepEqual(parsedCompact.items, [{ item: { slashCommand: { info: COMPACT_INFO } } }]);

    const parsedRecipe = buildStructuredAntigravityItems({
      text: '/plan /hello-wf Verify workflow',
      workspacePath: tempWorkspace,
      catalog: cat1,
    });
    assert.equal(parsedRecipe.ok, true);
    assert.deepEqual(parsedRecipe.commands, ['/plan', '/hello-wf']);
    assert.equal(parsedRecipe.items[0].item.slashCommand.info.name, 'plan');
    assert.deepEqual(parsedRecipe.items[1], { text: ' ' });
    assert.deepEqual(parsedRecipe.items[2], {
      item: {
        recipe: {
          recipeId: WORKFLOW_PATH,
          title: 'hello-wf',
          description: 'Demo custom legacy workflow',
          systemPrompt: 'When invoked, include WF_RECIPE_OK.',
          uri: pathToFileURL(WORKFLOW_PATH).href,
        },
      },
    });
    assert.deepEqual(parsedRecipe.items[3], { text: ' Verify workflow' });

    // 2d. Mid-text `/swarm` and `/goal` MUST remain untouched plain `{ text }` (zero false triggers!)
    for (const midPrompt of [
      'Please explain how /swarm and /goal work internally',
      'In docs, compare `/swarm` with `/goal`',
      '`/swarm` starts with inline code, not a command',
      '# /swarm architecture\nBody discussing /goal',
      '> /goal quoted text',
      '/etc/hosts is a Unix file path, not a slash command',
    ]) {
      const midRes = buildStructuredAntigravityItems({
        text: midPrompt,
        workspacePath: tempWorkspace,
        catalog: cat1,
      });
      assert.equal(midRes.ok, true);
      assert.deepEqual(midRes.commands, [], `Mid-text prompt must have 0 commands: ${midPrompt}`);
      assert.equal(midRes.hasStructuredScopeItems, false);
      assert.deepEqual(midRes.items, [{ text: midPrompt }]);
    }

    // 2e. `$skill` + local `$demo-local-skill` + `@file` + `@dir` + backtick/email/sensitive safety
    const parsedSkillAndFiles = buildStructuredAntigravityItems({
      text: '$frontend-design $demo-local-skill @README.md @docs Check `@src/app.mjs`, email dev@README.md, @missing.txt, and @secret.pem',
      workspacePath: tempWorkspace,
      catalog: cat1,
    });
    assert.equal(parsedSkillAndFiles.ok, true);
    assert.deepEqual(parsedSkillAndFiles.commands, ['/frontend-design', '/demo-local-skill']);
    assert.deepEqual(parsedSkillAndFiles.skills, ['$frontend-design', '$demo-local-skill']);
    assert.deepEqual(parsedSkillAndFiles.attachedPaths, ['README.md', 'docs']);
    assert.deepEqual(parsedSkillAndFiles.items, [
      { item: { slashCommand: { info: FRONTEND_SKILL_INFO } } },
      { text: ' ' },
      {
        item: {
          slashCommand: {
            info: {
              name: 'demo-local-skill',
              modelFacingText: `<SKILL>The user requested you read and use the "demo-local-skill" skill. The path to the skill file is:\n${path.join(localSkillDir, 'SKILL.md')}</SKILL>`,
              type: 'SLASH_COMMAND_TYPE_SKILL',
              definitionPath: path.join(localSkillDir, 'SKILL.md'),
            },
          },
        },
      },
      { text: ' ' },
      {
        item: {
          file: {
            absoluteUri: pathToFileURL(path.join(tempWorkspace, 'README.md')).href,
            workspaceUrisToRelativePaths: { [wsUri]: 'README.md' },
          },
        },
      },
      { text: ' ' },
      {
        item: {
          directory: {
            absoluteUri: pathToFileURL(path.join(tempWorkspace, 'docs')).href,
            workspaceUrisToRelativePaths: { [wsUri]: 'docs' },
          },
        },
      },
      { text: ' Check `@src/app.mjs`, email dev@README.md, @missing.txt, and @secret.pem' },
    ]);

    // ─── 3. Unsupported Desktop-UI / TUI-Only Slash Commands ─────────────────
    console.log('=== [3/5] Unsupported Desktop-UI / CLI Commands Rejected Cleanly ===');
    for (const unsupported of ['usage', 'feedback', 'btw', 'help', 'mcp', 'skills']) {
      const direct = buildStructuredAntigravityItems({
        text: `/${unsupported}`,
        workspacePath: tempWorkspace,
        catalog: cat1,
      });
      assert.equal(direct.ok, false);
      assert.equal(direct.code, 'unsupported_slash_command');
      assert.ok(
        direct.error.includes(`'/${unsupported}'`) && direct.error.includes('仅限桌面本地界面/CLI 使用'),
        `Unexpected error text: ${direct.error}`
      );
    }

    // Chained `/swarm /feedback` in leading prefix also fails fast instead of sending half-broken command
    const chainedUnsupported = buildStructuredAntigravityItems({
      text: '/swarm /feedback send report',
      workspacePath: tempWorkspace,
      catalog: cat1,
    });
    assert.equal(chainedUnsupported.ok, false);
    assert.equal(chainedUnsupported.code, 'unsupported_slash_command');

    // Mid-message `/usage` after a valid leading `/swarm` is normal prose, NOT rejected!
    const validSwarmDiscussingUsage = buildStructuredAntigravityItems({
      text: '/swarm Document why /usage is a CLI-only command',
      workspacePath: tempWorkspace,
      catalog: cat1,
    });
    assert.equal(validSwarmDiscussingUsage.ok, true);
    assert.deepEqual(validSwarmDiscussingUsage.commands, ['/swarm']);

    // Verify `attachBusinessProtocolRouter` (`chat.send` -> `chat.ack`) surfaces `unsupported_slash_command`
    class MockTransport extends EventEmitter {
      constructor() {
        super();
        this.peerOnline = true;
        this.sent = [];
      }
      sendToPhone(phoneId, type, payload, reqId) {
        this.sent.push({ phoneId, type, payload, reqId });
        return true;
      }
      broadcastEnvelope() {
        return true;
      }
      getPhoneSession(phoneId) {
        return { phoneId, deviceName: 'TestPhone' };
      }
    }

    const mockTransport = new MockTransport();
    const sessionSvc = new SessionService({ cdpPort: 59998 });
    attachBusinessProtocolRouter({
      config: { _ephemeral: true, projectsRootDir: tempRoot },
      transport: mockTransport,
      quotaService: Object.assign(new EventEmitter(), { getQuotaSnapshot: async () => ({}) }),
      codexClient: Object.assign(new EventEmitter(), {
        getRateLimitsSnapshot: async () => null,
        getModelCatalog: async () => [],
      }),
      sessionService: sessionSvc,
      metricsService: Object.assign(new EventEmitter(), { getMetricsSnapshot: async () => ({}) }),
      notificationEngine: Object.assign(new EventEmitter(), { getPendingApprovalsList: () => [] }),
    });

    mockTransport.emit('message', {
      type: 'chat.send',
      reqId: 'req-unsupported-1',
      phoneId: 'phone-1',
      payload: { sessionId: SESSION_ID, source: 'antigravity', text: '/usage' },
    });
    await new Promise((r) => setTimeout(r, 40));

    const ackUnsupported = mockTransport.sent.find((f) => f.reqId === 'req-unsupported-1');
    assert.ok(ackUnsupported, 'Expected chat.ack for /usage');
    assert.equal(ackUnsupported.type, 'chat.ack');
    assert.equal(ackUnsupported.payload.ok, false);
    assert.equal(ackUnsupported.payload.code, 'unsupported_slash_command');
    assert.equal(hubCalls.sendCascadeCalls.length, 0, 'Unsupported /usage must NEVER call SendUserCascadeMessage');

    // ─── 4. `createAntigravityProjectSession` & `sendAntigravityMessage` Wire Verification ─
    console.log('=== [4/5] StartCascade workspaceUris Fix & SendUserCascadeMessage NEXT_INVOCATION ===');
    const newProjDir = path.join(tempRoot, 'created-proj');
    const created = await createAntigravityProjectSession({
      workspaceDir: newProjDir,
      title: 'Created Slash Demo',
      initialPrompt: '/swarm /goal Ship v1',
    });
    assert.equal(created.id, CREATED_CASCADE_ID);
    assert.equal(hubCalls.startCascadeCalls.length, 1);
    assert.deepEqual(hubCalls.startCascadeCalls[0].workspaceUris, [pathToFileURL(newProjDir).href]);
    assert.equal('workspaces' in hubCalls.startCascadeCalls[0], false);
    assert.equal('projectEnvConfig' in hubCalls.startCascadeCalls[0], false);

    assert.equal(hubCalls.sendCascadeCalls.length, 1);
    const sentCreatePrompt = hubCalls.sendCascadeCalls[0];
    assert.equal(sentCreatePrompt.cascadeId, CREATED_CASCADE_ID);
    assert.equal(sentCreatePrompt.deliveryStrategy, 'MESSAGE_DELIVERY_STRATEGY_NEXT_INVOCATION');
    assert.equal(sentCreatePrompt.items[0].item.slashCommand.info.name, 'swarm');
    assert.equal(sentCreatePrompt.items[2].item.slashCommand.info.name, 'goal');
    assert.deepEqual(sentCreatePrompt.items[3], { text: ' Ship v1' });

    // Verify structured messages NEVER degrade to plain-text `agentapi` on RPC error!
    hubCalls.failSendCascadeStatus = 503;
    await assert.rejects(
      () => sendAntigravityMessage(SESSION_ID, '/swarm /goal Must not degrade'),
      (err) => err?.code === 'structured_rpc_failed' && err.message.includes('已阻止降级')
    );
    hubCalls.failSendCascadeStatus = 0;

    // ─── 5. `session-service.mjs` USER_INPUT Metadata & `@[...]` Normalization ─
    console.log('=== [5/5] SessionService USER_INPUT Slash Metadata & @[path] Normalization ===');
    const brainLogsDir = path.join(tempAgHome, 'brain', SESSION_ID, '.system_generated', 'logs');
    fs.mkdirSync(brainLogsDir, { recursive: true });

    const absGuidePath = path.join(tempWorkspace, 'docs', 'guide.md');
    const compactStep0 = {
      step_index: 0,
      source: 'USER_EXPLICIT',
      type: 'USER_INPUT',
      content: `<USER_REQUEST>\n/swarm /goal /hello-wf @[README.md] @[src\\app.mjs] @[${absGuidePath}] Keep \`@[README.md]\` and @[D:\\external\\other.txt]...\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\n[truncated]`,
      truncated_fields: ['content'],
      created_at: '2026-12-07T06:15:50Z',
    };
    const fullStep0 = {
      ...compactStep0,
      truncated_fields: [],
      content: `<USER_REQUEST>\n/swarm /goal /hello-wf @[README.md] @[src\\app.mjs] @[${absGuidePath}] Keep \`@[README.md]\` and @[D:\\external\\other.txt]\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\nThe current local time is: 2026-12-07T14:15:50+08:00.\n\n/swarm is a [Slash Command]:\n<SKILL>The user requested "swarm".\n/fake-inside-skill is a [Slash Command]:\nShould be ignored!</SKILL>\n/goal is a [Slash Command]:\nThe user has marked this task with /goal.\n/hello-wf is a [Workflow]:\n<SKILL>Workflow contents</SKILL>\n@[README.md] is a [File]:\n${path.join(tempWorkspace, 'README.md')}\n</ADDITIONAL_METADATA>`,
    };
    const step1Planner = {
      step_index: 1,
      source: 'MODEL',
      type: 'PLANNER_RESPONSE',
      model: 'gemini-4-neon-high',
      content: 'Working on swarm + goal task.',
      status: 'DONE',
      created_at: '2026-12-07T06:15:55Z',
    };
    // Plain-text `/swarm` without `[Slash Command]` in `<ADDITIONAL_METADATA>` -> `commands: []`
    const step2PlainTextUser = {
      step_index: 2,
      source: 'USER_EXPLICIT',
      type: 'USER_INPUT',
      content:
        '<USER_REQUEST>\nPlease explain what /swarm does\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\nThe current local time is: 2026-12-07T14:16:00+08:00.\n</ADDITIONAL_METADATA>',
      created_at: '2026-12-07T06:16:00Z',
    };
    // `/compact` followed by `CHECKPOINT` -> `commands: ["/compact"]`
    const step3CompactUser = {
      step_index: 3,
      source: 'USER_EXPLICIT',
      type: 'USER_INPUT',
      content:
        '<USER_REQUEST>\n/compact\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\nThe current local time is: 2026-12-07T14:16:10+08:00.\n</ADDITIONAL_METADATA>',
      created_at: '2026-12-07T06:16:10Z',
    };
    const step4Checkpoint = {
      step_index: 4,
      source: 'SYSTEM',
      type: 'CHECKPOINT',
      status: 'DONE',
      content: '# Resuming from a compaction',
      created_at: '2026-12-07T06:16:11Z',
    };

    fs.writeFileSync(
      path.join(brainLogsDir, 'transcript.jsonl'),
      [compactStep0, step1Planner, step2PlainTextUser, step3CompactUser, step4Checkpoint]
        .map((s) => JSON.stringify(s))
        .join('\n') + '\n',
      'utf-8'
    );
    fs.writeFileSync(
      path.join(brainLogsDir, 'transcript_full.jsonl'),
      [fullStep0, step1Planner, step2PlainTextUser, step3CompactUser, step4Checkpoint]
        .map((s) => JSON.stringify(s))
        .join('\n') + '\n',
      'utf-8'
    );

    const detail = sessionSvc.getSessionDetail(SESSION_ID, 'antigravity');
    const userMsgs = detail.messages.filter((m) => m.role === 'user');
    assert.equal(userMsgs.length, 3);

    // Step 0: hydrated from `transcript_full.jsonl`, parsed commands + normalized `@[...]`
    assert.deepEqual(userMsgs[0].commands, ['/swarm', '/goal', '/hello-wf']);
    assert.equal(
      userMsgs[0].text,
      '/swarm /goal /hello-wf @README.md @src/app.mjs @docs/guide.md Keep `@[README.md]` and @[D:\\external\\other.txt]'
    );

    // Step 2: mid-sentence plain text has `commands: []`
    assert.deepEqual(userMsgs[1].commands, []);
    assert.equal(userMsgs[1].text, 'Please explain what /swarm does');

    // Step 3: `/compact` before `CHECKPOINT` has `commands: ["/compact"]`
    assert.deepEqual(userMsgs[2].commands, ['/compact']);
    assert.equal(userMsgs[2].text, '/compact');

    // Session list preview also normalizes `@[README.md]` -> `@README.md` + recursive subagents
    const listSnap = sessionSvc.listSessions();
    const listedMain = listSnap.sessions.find((s) => s.id === SESSION_ID);
    assert.ok(listedMain);
    assert.equal(listedMain.preview, '/swarm /goal @README.md Build cache');
    assert.equal(listedMain.subagentCount, 2, 'Recursive CTE must count both worker and nested helper');
    assert.equal(listedMain.runningSubagentCount, 1);
    assert.equal(detail.subagents.length, 2, 'Detail subagents list must include nested swarm helper');

    console.log('BRIDGE_SLASH_COMMANDS_SELFTEST_PASSED (all 5 suites green)');
  } finally {
    setAntigravityHubOverrideForTest(null);
    invalidateAntigravitySlashCatalogCache();
    await new Promise((resolve) => hubServer.close(resolve));
    fs.rmSync(tempRoot, { recursive: true, force: true });
  }
}

main().catch((err) => {
  console.error('BRIDGE_SLASH_COMMANDS_SELFTEST_FAILED:', err);
  process.exit(1);
});
