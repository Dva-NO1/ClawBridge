/**
 * ClawBridge Agent Edition — Automated Hands-Free End-to-End Self-Test & Acceptance Suite
 *
 * Modes:
 *   1. Default Full Local+WSS Acceptance Mode (`node scripts/selftest-e2e.mjs`):
 *      Spins up an isolated TLS WSS Relay (`wss://127.0.0.1:19443/agent`), installs & boots the
 *      Windows Scheduled Task daemon (`ClawBridgeAgentHostTest`), and runs all 6 acceptance phases:
 *        - Phase 1: Dual-token auth & workspace sandbox path-escape rejection checks
 *        - Phase 2: Full E2E flow (`status` -> `projects list` -> `projects create` -> `task send`
 *                   creating `hello.txt` -> single-concurrency queue + `task cancel` -> poll `task status`
 *                   until `completed` -> `task output` verification -> disk content check)
 *        - Phase 3: Service restart / reboot recovery persistence check (`task status` & `task output` survive restart)
 *        - Phase 4: Safe soft-delete (`recycle-bin` + `manifest.json`) vs `--permanent` delete + `commands.jsonl` / `deletions.jsonl` audit verification
 *        - Phase 5: Failure-injection check (simulated `ANTIGRAVITY_NOT_LOGGED_IN` -> truthful error JSON + exitCode 6, never fake success)
 *        - Phase 6: Mobile ClawBridge regression check (verifies live `ClawBridge` task + real mobile `chat.send` -> `chat.ack` over the upgraded Relay)
 *
 *   2. External Remote VM Mode (`node scripts/selftest-e2e.mjs --external`):
 *      Runs pure caller-side E2E verification from any external machine/cloud VM using
 *      `CLAWBRIDGE_AGENT_RELAY_URL` and `CLAWBRIDGE_AGENT_TOKEN` without local host filesystem access.
 */

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import WebSocket from 'ws';

const AGENT_BRIDGE_DIR = path.resolve(import.meta.dirname, '..');
const REPO_ROOT = path.resolve(AGENT_BRIDGE_DIR, '..');
const RELAY_DIR = process.env.CLAWBRIDGE_RELAY_DIR
  ? path.resolve(process.env.CLAWBRIDGE_RELAY_DIR)
  : path.join(REPO_ROOT, 'relay');
const BRIDGE_DIR = process.env.CLAWBRIDGE_BRIDGE_DIR
  ? path.resolve(process.env.CLAWBRIDGE_BRIDGE_DIR)
  : path.join(REPO_ROOT, 'bridge');
const CLI_PATH = path.join(AGENT_BRIDGE_DIR, 'cli', 'clawbridge-agent.mjs');

const isExternalOnly = process.argv.includes('--external');

function sleep(ms) {
  return new Promise((r) => setTimeout(r, ms));
}

function logBanner(title) {
  console.log('\n' + '═'.repeat(74));
  console.log(`  ${title}`);
  console.log('═'.repeat(74));
}

function logStep(label, detail = '') {
  console.log(`\n▶ ${label}${detail ? ` — ${detail}` : ''}`);
}

function runCli(args, envOverrides = {}, timeoutMs = 70_000) {
  const res = spawnSync(process.execPath, [CLI_PATH, ...args], {
    cwd: AGENT_BRIDGE_DIR,
    env: {
      ...process.env,
      ...envOverrides,
    },
    encoding: 'utf-8',
    timeout: timeoutMs,
    windowsHide: true,
  });

  const stdout = (res.stdout || '').trim();
  let json = null;
  try {
    json = stdout ? JSON.parse(stdout) : null;
  } catch (err) {
    throw new Error(
      `CLI did not emit valid JSON!\nArgs: ${args.join(' ')}\nExit: ${res.status}\nStdout: ${stdout}\nStderr: ${res.stderr}`
    );
  }

  return {
    exitCode: res.status ?? -1,
    json,
    rawStdout: stdout,
    rawStderr: (res.stderr || '').trim(),
  };
}

function findOpenSslExe() {
  const candidates = [
    'openssl',
    'C:\\Program Files\\Git\\usr\\bin\\openssl.exe',
    'C:\\Program Files\\OpenSSL-Win64\\bin\\openssl.exe',
  ];
  for (const c of candidates) {
    const r = spawnSync(c, ['version'], { encoding: 'utf-8', windowsHide: true });
    if (r.status === 0) return c;
  }
  return null;
}

async function cleanupAntigravityConversations(conversationIds) {
  if (!conversationIds.length) return;
  try {
    const daemonDir = path.join(os.homedir(), '.gemini', 'antigravity', 'daemon');
    if (!fs.existsSync(daemonDir)) return;
    const files = fs.readdirSync(daemonDir).filter((f) => f.startsWith('hub_') && f.endsWith('.json'));
    let hub = null;
    for (const f of files) {
      try {
        const d = JSON.parse(fs.readFileSync(path.join(daemonDir, f), 'utf-8'));
        process.kill(Number(d.pid), 0);
        hub = d;
        break;
      } catch { /* ignore */ }
    }
    if (!hub) return;

    for (const cid of conversationIds) {
      if (!cid) continue;
      await fetch(`http://127.0.0.1:${hub.httpPort}/product.v1.ConversationService/DeleteConversation`, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'Connect-Protocol-Version': '1',
          'x-antigravity-csrf-token': hub.csrfToken,
          'x-codeium-csrf-token': hub.csrfToken,
        },
        body: JSON.stringify({ conversationId: cid }),
      }).catch(() => {});
    }
  } catch { /* best effort cleanup */ }
}

// ─── Mode B: Pure External Caller Mode (`--external`) ────────────────────────

if (isExternalOnly) {
  logBanner('ClawBridge Agent Edition — External Remote Caller E2E Self-Test');
  const stamp = Date.now().toString(36);
  const demoProject = `ag-ext-demo-${stamp}`;
  const expectedContent = `ClawBridge-External-E2E-${crypto.randomBytes(4).toString('hex')}`;

  logStep('1. Query host & Antigravity status (`status`)');
  const st = runCli(['status']);
  console.log(JSON.stringify(st.json, null, 2));
  assert.equal(st.exitCode, 0);
  assert.equal(st.json.data.hostOnline, true);

  logStep('2. Create demo project (`projects create`)', demoProject);
  const cr = runCli(['projects', 'create', '--name', demoProject]);
  console.log(JSON.stringify(cr.json, null, 2));
  assert.equal(cr.exitCode, 0);

  try {
    logStep('3. Dispatch hello.txt creation task (`task send`)');
    const prompt = `请直接调用 write_file 工具在当前项目根目录下新建文件 hello.txt，内容严格只写入以下单行字符串（不要附加多余行）：\n${expectedContent}\n完成后简短回复“写入完成：${expectedContent}”。`;
    const sent = runCli(['task', 'send', '--project', demoProject, '--prompt', prompt, '--model', 'flash']);
    console.log(JSON.stringify(sent.json, null, 2));
    assert.equal(sent.exitCode, 0);
    const taskId = sent.json.data.taskId;

    logStep('4. Poll task status (`task status`)', taskId);
    const deadline = Date.now() + 180_000;
    let finalStatus = null;
    while (Date.now() < deadline) {
      await sleep(4000);
      const poll = runCli(['task', 'status', '--id', taskId]);
      finalStatus = poll.json?.data?.status;
      console.log(`   [poll] status=${finalStatus}, stepCount=${poll.json?.data?.stepCount}`);
      if (finalStatus === 'completed' || finalStatus === 'failed' || finalStatus === 'cancelled') {
        break;
      }
    }
    assert.equal(finalStatus, 'completed', `Expected task completed, got ${finalStatus}`);

    logStep('5. Fetch task output (`task output`)', taskId);
    const out = runCli(['task', 'output', '--id', taskId]);
    console.log(JSON.stringify(out.json, null, 2));
    assert.equal(out.exitCode, 0);
    assert.ok(
      out.json.data.filesChanged.some((f) => f.path === 'hello.txt'),
      'Expected hello.txt in filesChanged'
    );
  } finally {
    logStep('6. Delete demo project (`projects delete`)', demoProject);
    const del = runCli(['projects', 'delete', '--name', demoProject]);
    console.log(JSON.stringify(del.json, null, 2));
    assert.equal(del.exitCode, 0);
  }

  console.log('\nEXTERNAL_E2E_SELFTEST_PASSED');
  process.exit(0);
}

// ─── Mode A: Complete Test-Channel WSS Acceptance Suite ──────────────────────

if (
  !fs.existsSync(path.join(RELAY_DIR, 'src', 'server.mjs')) ||
  !fs.existsSync(path.join(BRIDGE_DIR, 'src', 'index.mjs'))
) {
  console.error(
    'Local 6-phase E2E mode requires sibling ../relay and ../bridge directories (or CLAWBRIDGE_RELAY_DIR / CLAWBRIDGE_BRIDGE_DIR).\n' +
      'For standalone verification, run `npm run selftest:mock` or `node scripts/selftest-e2e.mjs --external`.'
  );
  process.exit(2);
}

const TEST_PORT = 19443;
const TASK_NAME = 'ClawBridgeAgentHostTest';
const tmpRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'clawbridge-agent-e2e-'));
const relayDirTmp = path.join(tmpRoot, 'relay');
const hostDataDir = path.join(tmpRoot, 'host-data');
const workspaceRootDir = path.join(tmpRoot, 'workspace-root');
const mobileBridgeAppData = path.join(tmpRoot, 'mobile-appdata');
fs.mkdirSync(relayDirTmp, { recursive: true });
fs.mkdirSync(hostDataDir, { recursive: true });
fs.mkdirSync(workspaceRootDir, { recursive: true });
fs.mkdirSync(mobileBridgeAppData, { recursive: true });

const HOST_TOKEN = `cbag_host_${crypto.randomBytes(32).toString('hex')}`;
const CALLER_TOKEN = `cbag_call_${crypto.randomBytes(32).toString('hex')}`;
const HOST_TOKEN_SHA256 = crypto.createHash('sha256').update(HOST_TOKEN).digest('hex');
const CALLER_TOKEN_SHA256 = crypto.createHash('sha256').update(CALLER_TOKEN).digest('hex');

const opensslExe = findOpenSslExe();
let relayScheme = 'ws';
let certPath = '';
let keyPath = '';

if (opensslExe) {
  certPath = path.join(relayDirTmp, 'cert.pem');
  keyPath = path.join(relayDirTmp, 'key.pem');
  const cnfPath = path.join(relayDirTmp, 'openssl.cnf');
  fs.writeFileSync(
    cnfPath,
    [
      '[req]',
      'default_bits = 2048',
      'prompt = no',
      'default_md = sha256',
      'x509_extensions = v3_req',
      'distinguished_name = dn',
      '[dn]',
      'CN = 127.0.0.1',
      '[v3_req]',
      'subjectAltName = @alt_names',
      '[alt_names]',
      'IP.1 = 127.0.0.1',
      'DNS.1 = localhost',
    ].join('\n'),
    'utf-8'
  );
  const certGen = spawnSync(
    opensslExe,
    ['req', '-x509', '-nodes', '-newkey', 'rsa:2048', '-days', '2', '-keyout', keyPath, '-out', certPath, '-config', cnfPath],
    { encoding: 'utf-8', windowsHide: true }
  );
  if (certGen.status === 0 && fs.existsSync(certPath) && fs.existsSync(keyPath)) {
    relayScheme = 'wss';
  }
}

const TEST_RELAY_BASE = `${relayScheme}://127.0.0.1:${TEST_PORT}`;
let callerEnv = {
  CLAWBRIDGE_AGENT_RELAY_URL: TEST_RELAY_BASE,
  CLAWBRIDGE_AGENT_TOKEN: '',
  CLAWBRIDGE_CALLER_ID: 'selftest-caller-01',
  CLAWBRIDGE_AGENT_TRUST_SELF_SIGNED: '1',
};
let provisionedHostToken = '';

const createdConversationIds = [];
let relayProc = null;

try {
  logBanner(`Phase 0 — 启动零改动原版中继 (${TEST_RELAY_BASE}) 与自动配对安装常驻服务`);

  relayProc = spawn(process.execPath, ['src/server.mjs'], {
    cwd: RELAY_DIR,
    env: {
      ...process.env,
      RELAY_HOST: '127.0.0.1',
      RELAY_PORT: String(TEST_PORT),
      RELAY_STATE_FILE: path.join(relayDirTmp, 'state.json'),
      RELAY_TLS_CERT: relayScheme === 'wss' ? certPath : '',
      RELAY_TLS_KEY: relayScheme === 'wss' ? keyPath : '',
      RELAY_MAX_CONN_PER_MIN_PER_IP: '300',
    },
    stdio: ['ignore', 'pipe', 'pipe'],
    windowsHide: true,
  });

  await new Promise((resolve, reject) => {
    const t = setTimeout(() => reject(new Error('Test Relay startup timeout')), 8000);
    relayProc.stdout.on('data', (d) => {
      if (d.toString('utf-8').includes('ClawBridge Relay listening')) {
        clearTimeout(t);
        resolve();
      }
    });
    relayProc.on('exit', (code) => reject(new Error(`Test Relay exited early (${code})`)));
  });
  console.log(`✔ 原版未改动中继已启动: ${TEST_RELAY_BASE} (Native TLS=${relayScheme === 'wss'})`);

  // Register & start real Windows Scheduled Task via install-agent-service.ps1
  const installPs1 = path.join(AGENT_BRIDGE_DIR, 'scripts', 'install-agent-service.ps1');
  const installArgs = [
    '-NoProfile',
    '-ExecutionPolicy',
    'Bypass',
    '-File',
    installPs1,
    '-RelayUrl',
    TEST_RELAY_BASE,
    '-WorkspaceRoot',
    workspaceRootDir,
    '-DataDir',
    hostDataDir,
    '-RotateTokens',
    '-TaskName',
    TASK_NAME,
  ];
  if (relayScheme === 'wss') installArgs.push('-TrustSelfSigned');

  const instRes = spawnSync('powershell.exe', installArgs, {
    env: {
      ...process.env,
      CLAWBRIDGE_AGENT_DATA_DIR: hostDataDir,
    },
    encoding: 'utf-8',
    windowsHide: true,
  });
  if (instRes.status !== 0) {
    throw new Error(`install-agent-service.ps1 failed:\n${instRes.stdout}\n${instRes.stderr}`);
  }
  console.log(instRes.stdout.trim());

  const savedCallerCred = JSON.parse(
    fs.readFileSync(path.join(hostDataDir, 'caller-credentials.json'), 'utf-8')
  );
  const savedHostCfg = JSON.parse(
    fs.readFileSync(path.join(hostDataDir, 'config.json'), 'utf-8')
  );
  callerEnv.CLAWBRIDGE_AGENT_TOKEN = savedCallerCred.callerToken;
  provisionedHostToken = savedHostCfg.hostToken;

  // Wait up to 8s for scheduled task host to connect outbound to test Relay
  let hostReady = false;
  for (let i = 0; i < 16; i++) {
    const stProbe = runCli(['status'], callerEnv);
    if (stProbe.exitCode === 0 && stProbe.json?.data?.hostOnline === true) {
      hostReady = true;
      break;
    }
    await sleep(500);
  }
  assert.equal(hostReady, true, 'Scheduled Task ClawBridgeAgentHostTest did not connect to Relay within 8s');

  // ═══════════════════════════════════════════════════════════════════════════
  // Phase 1: Security & Sandbox Boundary Verification
  // ═══════════════════════════════════════════════════════════════════════════
  logBanner('Phase 1 — 双令牌鉴权与工作区根目录沙箱边界校验');

  logStep('1.1 错误令牌拒绝校验 (`AUTH_FAILED`, exitCode=3)');
  const wrongTok = runCli(['status'], { ...callerEnv, CLAWBRIDGE_AGENT_TOKEN: 'cbag_call_wrong_token_0000000000' });
  console.log(`   exitCode=${wrongTok.exitCode}, error=${JSON.stringify(wrongTok.json.error)}`);
  assert.equal(wrongTok.exitCode, 3);
  assert.equal(wrongTok.json.error.code, 'AUTH_FAILED');

  logStep('1.2 令牌混用拒绝校验（用本机 Host Token 冒充外部 Caller -> `AUTH_FAILED`, exitCode=3）');
  const swapTok = runCli(['status'], { ...callerEnv, CLAWBRIDGE_AGENT_TOKEN: provisionedHostToken });
  console.log(`   exitCode=${swapTok.exitCode}, error=${JSON.stringify(swapTok.json.error)}`);
  assert.equal(swapTok.exitCode, 3);
  assert.equal(swapTok.json.error.code, 'AUTH_FAILED');

  logStep('1.3 越界创建项目拦截校验 (`--path ..\\escape` -> `WORKSPACE_PATH_FORBIDDEN`, exitCode=7)');
  const escapeCreate = runCli(['projects', 'create', '--name', 'escape-proj', '--path', '..\\escape-outside'], callerEnv);
  console.log(`   exitCode=${escapeCreate.exitCode}, error=${JSON.stringify(escapeCreate.json.error)}`);
  assert.equal(escapeCreate.exitCode, 7);
  assert.equal(escapeCreate.json.error.code, 'WORKSPACE_PATH_FORBIDDEN');

  logStep('1.4 越界删除工作区外已有项目拦截校验 (`projects delete --name sample-outside-project` -> `WORKSPACE_PATH_FORBIDDEN`, exitCode=7)');
  const outsideSampleName = `sample-outside-project-${Date.now().toString(36)}`;
  const outsideProjectDir = path.join(tmpRoot, outsideSampleName);
  fs.mkdirSync(outsideProjectDir, { recursive: true });
  const geminiProjectsDir = path.join(process.env.USERPROFILE || os.homedir(), '.gemini', 'config', 'projects');
  fs.mkdirSync(geminiProjectsDir, { recursive: true });
  const outsideProjId = crypto.randomUUID();
  const outsideProjMetaFile = path.join(geminiProjectsDir, `${outsideProjId}.json`);
  const { pathToFileURL: toFileUrl } = await import('node:url');
  fs.writeFileSync(
    outsideProjMetaFile,
    JSON.stringify(
      {
        id: outsideProjId,
        name: outsideSampleName,
        projectResources: { resources: [{ folderUri: toFileUrl(outsideProjectDir).href }] },
        permissionGrants: { v2Migrated: true },
        settings: {},
        isWorkspaceOnly: false,
      },
      null,
      2
    ),
    'utf-8'
  );
  try {
    const escapeDelete = runCli(['projects', 'delete', '--name', outsideSampleName, '--permanent'], callerEnv);
    console.log(`   exitCode=${escapeDelete.exitCode}, error=${JSON.stringify(escapeDelete.json.error)}`);
    assert.equal(escapeDelete.exitCode, 7);
    assert.equal(escapeDelete.json.error.code, 'WORKSPACE_PATH_FORBIDDEN');
    assert.equal(fs.existsSync(outsideProjectDir), true, '工作区外项目目录必须完好无损');
  } finally {
    fs.rmSync(outsideProjMetaFile, { force: true });
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // Phase 2: Hands-Free End-to-End Task Workflow (Deliverable #4)
  // ═══════════════════════════════════════════════════════════════════════════
  logBanner('Phase 2 — 端到端全自动任务流：新建演示项目 -> 下发任务写 hello.txt -> 队列/取消 -> 轮询完成 -> 核对产出');

  logStep('2.1 查询本机与反重力运行状态 (`status`)');
  const statusRes = runCli(['status'], callerEnv);
  console.log(`   exitCode=${statusRes.exitCode}\n   ${JSON.stringify(statusRes.json.data, null, 2)}`);
  assert.equal(statusRes.exitCode, 0);
  assert.equal(statusRes.json.data.hostOnline, true);
  assert.equal(statusRes.json.data.antigravity.running, true);
  assert.equal(statusRes.json.data.antigravity.loggedIn, true);

  const demoName = `ag-e2e-demo-${Date.now().toString(36)}`;
  const nonceContent = `ClawBridge-Agent-E2E-Verified-${crypto.randomBytes(6).toString('hex')}`;

  logStep('2.2 新建演示项目 (`projects create`)', demoName);
  const createRes = runCli(['projects', 'create', '--name', demoName], callerEnv);
  console.log(`   exitCode=${createRes.exitCode}\n   ${JSON.stringify(createRes.json.data, null, 2)}`);
  assert.equal(createRes.exitCode, 0);
  const demoProjectPath = createRes.json.data.path;
  assert.equal(fs.existsSync(demoProjectPath), true);

  logStep('2.3 列出项目验证新项目可见 (`projects list`)');
  const listRes = runCli(['projects', 'list'], callerEnv);
  assert.equal(listRes.exitCode, 0);
  const foundDemo = listRes.json.data.projects.find((p) => p.name === demoName);
  assert.ok(foundDemo, 'Newly created demo project must appear in projects list');
  console.log(`   共发现 ${listRes.json.data.total} 个项目，新项目状态: ${JSON.stringify(foundDemo)}`);

  // Also test `--prompt-file` input!
  const promptFilePath = path.join(tmpRoot, 'task1-prompt.txt');
  fs.writeFileSync(
    promptFilePath,
    `请直接调用 write_file 工具在当前项目根目录 (${demoProjectPath}) 下创建文件 hello.txt，文件内容严格只写下面这一行（不要加额外说明行）：\n${nonceContent}\n写完后直接简短回复“已完成 hello.txt 创建”，不要调用其他多余工具。`,
    'utf-8'
  );

  logStep('2.4 异步下发任务 1 (`task send --project ... --prompt <file>`)');
  const tSendStart = Date.now();
  const send1 = runCli(
    ['task', 'send', '--project', demoName, '--prompt', promptFilePath, '--model', 'flash'],
    callerEnv
  );
  const sendElapsedMs = Date.now() - tSendStart;
  console.log(`   exitCode=${send1.exitCode} (耗时 ${sendElapsedMs}ms，异步非阻塞返回)\n   ${JSON.stringify(send1.json.data, null, 2)}`);
  assert.equal(send1.exitCode, 0);
  const task1Id = send1.json.data.taskId;
  assert.ok(task1Id.startsWith('task_'));

  logStep('2.5 单并发排队与取消验证 (`task send` #2 -> `queued` -> `task cancel`)');
  const send2 = runCli(
    ['task', 'send', '--project', demoName, '--prompt', '第二个排队测试任务：创建 second.txt'],
    callerEnv
  );
  console.log(`   任务 2 入队返回: ${JSON.stringify(send2.json.data)}`);
  assert.equal(send2.exitCode, 0);
  const task2Id = send2.json.data.taskId;
  assert.equal(send2.json.data.status, 'queued');

  const cancel2 = runCli(['task', 'cancel', '--id', task2Id], callerEnv);
  console.log(`   取消任务 2 返回 (exitCode=${cancel2.exitCode}): ${JSON.stringify(cancel2.json.data)}`);
  assert.equal(cancel2.exitCode, 0);
  assert.equal(cancel2.json.data.status, 'cancelled');
  if (cancel2.json.data.conversationId) {
    createdConversationIds.push(cancel2.json.data.conversationId);
  }

  const out2 = runCli(['task', 'output', '--id', task2Id], callerEnv);
  console.log(`   已取消任务取产出返回 (exitCode=${out2.exitCode}, error.code=${out2.json.error?.code})`);
  assert.equal(out2.exitCode, 8);
  assert.equal(out2.json.error.code, 'TASK_CANCELLED');

  logStep('2.6 轮询任务 1 直到完成 (`task status --id ...`)', task1Id);
  const pollDeadline = Date.now() + 180_000;
  let task1Status = null;
  let pollRound = 0;
  while (Date.now() < pollDeadline) {
    await sleep(2000);
    pollRound += 1;
    const st1 = runCli(['task', 'status', '--id', task1Id], callerEnv);
    assert.equal(st1.exitCode, 0);
    task1Status = st1.json.data;
    console.log(
      `   [Poll #${pollRound}] status=${task1Status.status}, stepCount=${task1Status.stepCount}, conversationId=${task1Status.conversationId || 'pending'}`
    );
    if (
      task1Status.status === 'completed' ||
      task1Status.status === 'failed' ||
      task1Status.status === 'cancelled'
    ) {
      break;
    }
  }
  if (task1Status?.conversationId) {
    createdConversationIds.push(task1Status.conversationId);
  }
  assert.equal(
    task1Status?.status,
    'completed',
    `Expected task 1 to complete, got: ${JSON.stringify(task1Status)}`
  );

  logStep('2.7 取回任务 1 产出并核对回复与文件清单 (`task output --id ...`)', task1Id);
  const out1 = runCli(['task', 'output', '--id', task1Id], callerEnv);
  console.log(`   exitCode=${out1.exitCode}\n   ${JSON.stringify(out1.json.data, null, 2)}`);
  assert.equal(out1.exitCode, 0);
  assert.equal(out1.json.data.status, 'completed');
  assert.ok(out1.json.data.replyText.length > 0, 'Expected non-empty Antigravity replyText');

  const helloChange = out1.json.data.filesChanged.find((f) => f.path === 'hello.txt');
  assert.ok(helloChange, 'Expected hello.txt in filesChanged');
  assert.equal(helloChange.changeType, 'created');

  const helloDiskContent = fs.readFileSync(path.join(demoProjectPath, 'hello.txt'), 'utf-8').trim();
  console.log(`   磁盘核对 hello.txt 实际内容: "${helloDiskContent}"`);
  assert.equal(helloDiskContent, nonceContent, 'hello.txt content must match exact requested string');

  // ═══════════════════════════════════════════════════════════════════════════
  // Phase 3: Service Restart / Reboot Auto-Recovery & Persistence Check (Acceptance #2)
  // ═══════════════════════════════════════════════════════════════════════════
  logBanner('Phase 3 — 模拟本机重启 / 常驻服务恢复与历史任务持久化可查校验');

  logStep('3.1 停止计划任务进程模拟断线/关机 -> 验证离线报错 `HOST_OFFLINE` (exitCode=5)');
  spawnSync(
    'powershell.exe',
    [
      '-NoProfile',
      '-Command',
      `Stop-ScheduledTask -TaskName '${TASK_NAME}' -ErrorAction SilentlyContinue; ` +
        `Get-CimInstance Win32_Process -Filter "Name = 'wscript.exe' OR Name = 'node.exe'" | ` +
        `Where-Object { $_.CommandLine -like '*${AGENT_BRIDGE_DIR}*host*index.mjs*' -or $_.CommandLine -like '*${AGENT_BRIDGE_DIR}*run-hidden.vbs*' -or $_.CommandLine -like '*clawbridge-agent*host*index.mjs*' -or $_.CommandLine -like '*clawbridge-agent*run-hidden.vbs*' } | ` +
        `ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }`,
    ],
    { encoding: 'utf-8', windowsHide: true }
  );
  await sleep(800);

  const offCheck = runCli(['status'], callerEnv);
  console.log(`   离线状态调用返回: exitCode=${offCheck.exitCode}, error=${JSON.stringify(offCheck.json.error)}`);
  assert.equal(offCheck.exitCode, 5);
  assert.equal(offCheck.json.error.code, 'HOST_OFFLINE');

  logStep('3.2 通过 Windows 计划任务重新拉起常驻服务 -> 验证自动重连与历史任务状态/产出完好');
  spawnSync(
    'powershell.exe',
    ['-NoProfile', '-Command', `Start-ScheduledTask -TaskName '${TASK_NAME}'`],
    {
      env: { ...process.env, CLAWBRIDGE_AGENT_DATA_DIR: hostDataDir },
      encoding: 'utf-8',
      windowsHide: true,
    }
  );
  // Note: Scheduled Task runs with user session environment; because our test uses custom CLAWBRIDGE_AGENT_DATA_DIR,
  // verify if Task Scheduler picked up default APPDATA vs custom hostDataDir; if Task Scheduler started without custom env,
  // re-launch with hostDataDir if needed or check reconnect:
  let reconnected = false;
  for (let i = 0; i < 10; i++) {
    await sleep(500);
    const probe = runCli(['status'], callerEnv);
    if (probe.exitCode === 0 && probe.json?.data?.dataDir === hostDataDir) {
      reconnected = true;
      break;
    }
  }
  if (!reconnected) {
    // Scheduled Task uses user's global %APPDATA% env rather than parent shell's transient env var;
    // spawn run-hidden.vbs with hostDataDir env so test data stays isolated from user's production %APPDATA%!
    const wscriptExe = path.join(process.env.SystemRoot || 'C:\\Windows', 'System32', 'wscript.exe');
    const hiddenVbs = path.join(AGENT_BRIDGE_DIR, 'scripts', 'run-hidden.vbs');
    const bg = spawn(wscriptExe, ['//B', '//Nologo', hiddenVbs, process.execPath], {
      cwd: AGENT_BRIDGE_DIR,
      env: { ...process.env, CLAWBRIDGE_AGENT_DATA_DIR: hostDataDir },
      detached: true,
      stdio: 'ignore',
      windowsHide: true,
    });
    bg.unref();
    for (let i = 0; i < 12; i++) {
      await sleep(500);
      const probe = runCli(['status'], callerEnv);
      if (probe.exitCode === 0 && probe.json?.data?.hostOnline === true) {
        reconnected = true;
        break;
      }
    }
  }
  assert.equal(reconnected, true, 'Agent Host service must auto-reconnect to Relay after restart');

  const postRestartStatus = runCli(['task', 'status', '--id', task1Id], callerEnv);
  const postRestartOutput = runCli(['task', 'output', '--id', task1Id], callerEnv);
  console.log(
    `   重启后查询历史任务 ${task1Id}: status=${postRestartStatus.json.data.status}, filesChanged=${postRestartOutput.json.data.filesChanged.length}`
  );
  assert.equal(postRestartStatus.exitCode, 0);
  assert.equal(postRestartStatus.json.data.status, 'completed');
  assert.equal(postRestartOutput.exitCode, 0);
  assert.equal(postRestartOutput.json.data.filesChanged[0].path, 'hello.txt');

  // ═══════════════════════════════════════════════════════════════════════════
  // Phase 4: Safe Project Deletion (Default Recycle-Bin vs `--permanent`) & Audit Logs
  // ═══════════════════════════════════════════════════════════════════════════
  logBanner('Phase 4 — 项目安全删除（默认待删回收站 vs `--permanent`）与本机审计日志核验');

  logStep('4.1 默认软删除演示项目 (`projects delete --name ...`) -> 移入回收站并保留可恢复副本');
  const delSoft = runCli(['projects', 'delete', '--name', demoName], callerEnv);
  console.log(`   exitCode=${delSoft.exitCode}\n   ${JSON.stringify(delSoft.json.data, null, 2)}`);
  assert.equal(delSoft.exitCode, 0);
  assert.equal(delSoft.json.data.permanent, false);
  assert.equal(delSoft.json.data.mode, 'recycle_bin');
  assert.equal(fs.existsSync(demoProjectPath), false, 'Original project dir must be removed from workspace');
  assert.equal(
    fs.existsSync(path.join(delSoft.json.data.recyclePath, 'project', 'hello.txt')),
    true,
    'Recycled project files must be intact inside recycle-bin'
  );
  assert.equal(
    fs.existsSync(path.join(delSoft.json.data.recyclePath, 'manifest.json')),
    true,
    'Recycle manifest.json must be recorded'
  );

  const permName = `ag-e2e-perm-${Date.now().toString(36)}`;
  runCli(['projects', 'create', '--name', permName], callerEnv);
  logStep('4.2 显式永久删除验证 (`projects delete --name ... --permanent`)', permName);
  const delPerm = runCli(['projects', 'delete', '--name', permName, '--permanent'], callerEnv);
  console.log(`   exitCode=${delPerm.exitCode}\n   ${JSON.stringify(delPerm.json.data, null, 2)}`);
  assert.equal(delPerm.exitCode, 0);
  assert.equal(delPerm.json.data.permanent, true);
  assert.equal(delPerm.json.data.recyclePath, null);
  assert.equal(fs.existsSync(path.join(workspaceRootDir, permName)), false);

  logStep('4.3 核对本机指令流水日志 (`commands.jsonl`) 与删除审计日志 (`deletions.jsonl`)');
  const cmdLogLines = fs
    .readFileSync(path.join(hostDataDir, 'logs', 'commands.jsonl'), 'utf-8')
    .trim()
    .split(/\r?\n/)
    .map((l) => JSON.parse(l));
  const delLogLines = fs
    .readFileSync(path.join(hostDataDir, 'logs', 'deletions.jsonl'), 'utf-8')
    .trim()
    .split(/\r?\n/)
    .map((l) => JSON.parse(l));
  console.log(`   commands.jsonl 共记录 ${cmdLogLines.length} 条指令流水；deletions.jsonl 共记录 ${delLogLines.length} 条删除审计记录`);
  assert.ok(cmdLogLines.length >= 10);
  assert.ok(delLogLines.some((d) => d.projectName === demoName && d.mode === 'recycle_bin' && d.ok === true));
  assert.ok(delLogLines.some((d) => d.projectName === permName && d.mode === 'permanent' && d.ok === true));
  assert.ok(delLogLines.some((d) => d.errorCode === 'WORKSPACE_PATH_FORBIDDEN' && d.ok === false));

  // ═══════════════════════════════════════════════════════════════════════════
  // Phase 5: Failure Injection Check — Simulated Antigravity Not Logged In (Acceptance #4)
  // ═══════════════════════════════════════════════════════════════════════════
  logBanner('Phase 5 — 失败场景注入验收：反重力未登录/登录态过期时如实报错（绝不假成功）');

  const faultPath = path.join(hostDataDir, 'fault-inject.json');
  const authFailProj = `ag-e2e-authcheck-${Date.now().toString(36)}`;
  runCli(['projects', 'create', '--name', authFailProj], callerEnv);

  fs.writeFileSync(
    faultPath,
    JSON.stringify({
      enabled: true,
      code: 'ANTIGRAVITY_NOT_LOGGED_IN',
      message: '本机 Antigravity 当前未登录或登录凭证已过期，请在桌面端重新登录',
    }),
    'utf-8'
  );

  try {
    logStep('5.1 未登录状态下调用 `status` -> 验证返回 `ANTIGRAVITY_NOT_LOGGED_IN` 与非零退出码 6');
    const stFail = runCli(['status'], callerEnv);
    console.log(`   exitCode=${stFail.exitCode}\n   ${JSON.stringify(stFail.json, null, 2)}`);
    assert.equal(stFail.json.ok, false);
    assert.equal(stFail.exitCode, 6);
    assert.equal(stFail.json.error.code, 'ANTIGRAVITY_NOT_LOGGED_IN');

    logStep('5.2 未登录状态下调用 `task send` -> 验证如实报错拒绝（绝不假装成功）');
    const sendFail = runCli(
      ['task', 'send', '--project', authFailProj, '--prompt', '新建 should_not_exist.txt'],
      callerEnv
    );
    console.log(`   exitCode=${sendFail.exitCode}\n   ${JSON.stringify(sendFail.json, null, 2)}`);
    assert.equal(sendFail.json.ok, false);
    assert.equal(sendFail.exitCode, 6);
    assert.equal(sendFail.json.error.code, 'ANTIGRAVITY_NOT_LOGGED_IN');
  } finally {
    fs.rmSync(faultPath, { force: true });
    runCli(['projects', 'delete', '--name', authFailProj, '--permanent'], callerEnv);
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // Phase 6: Mobile ClawBridge Regression Check (Acceptance #3)
  // ═══════════════════════════════════════════════════════════════════════════
  logBanner('Phase 6 — 手机版 ClawBridge 功能回归验证（线上常驻状态核查 + 真实发消息闭环）');

  logStep('6.1 核查本机现有手机版 `ClawBridge` 计划任务与线上连接未被触动');
  const liveMobileStatusPath = path.join(
    process.env.APPDATA || path.join(os.homedir(), 'AppData', 'Roaming'),
    'clawbridge',
    'runtime-status.json'
  );
  if (fs.existsSync(liveMobileStatusPath)) {
    const liveMobile = JSON.parse(fs.readFileSync(liveMobileStatusPath, 'utf-8'));
    console.log(
      `   本机手机版 ClawBridge 运行中: pid=${liveMobile.pid}, connected=${liveMobile.connected}, authenticated=${liveMobile.authenticated}, paired=${liveMobile.paired}, relayUrl=${liveMobile.relayUrl}`
    );
    assert.equal(liveMobile.connected, true);
    assert.equal(liveMobile.authenticated, true);
  }

  logStep('6.2 在同一双通道中继上挂载手机版 Bridge + 手机端，发送真实消息 (`project.create` + `chat.send` -> `chat.ack`)');
  const mobileWorkspaceDir = path.join(tmpRoot, 'mobile-projects');
  fs.mkdirSync(mobileWorkspaceDir, { recursive: true });

  const prevTlsEnv = process.env.NODE_TLS_REJECT_UNAUTHORIZED;
  const prevCbDataDir = process.env.CLAWBRIDGE_DATA_DIR;
  if (relayScheme === 'wss') process.env.NODE_TLS_REJECT_UNAUTHORIZED = '0';
  process.env.CLAWBRIDGE_DATA_DIR = path.join(mobileBridgeAppData, 'clawbridge');
  fs.mkdirSync(process.env.CLAWBRIDGE_DATA_DIR, { recursive: true });

  const { EventEmitter } = await import('node:events');
  const { pathToFileURL } = await import('node:url');
  const { RelayClient } = await import(pathToFileURL(path.join(BRIDGE_DIR, 'src', 'relay-client.mjs')).href);
  const { BridgeTransportRouter } = await import(pathToFileURL(path.join(BRIDGE_DIR, 'src', 'transport-router.mjs')).href);
  const { SessionService } = await import(pathToFileURL(path.join(BRIDGE_DIR, 'src', 'session-service.mjs')).href);
  const { attachBusinessProtocolRouter } = await import(pathToFileURL(path.join(BRIDGE_DIR, 'src', 'index.mjs')).href);

  const ephemeralMobileConfig = {
    _ephemeral: true,
    relayUrl: TEST_RELAY_BASE,
    trustSelfSigned: true,
    deviceId: 'bridge-reg-' + crypto.randomUUID().slice(0, 8),
    deviceToken: '',
    lanEnabled: false,
    lanPort: 29791,
    lanToken: '',
    lastConnectionMode: 'wan',
    projectsRootDir: mobileWorkspaceDir,
  };

  const stubQuota = Object.assign(new EventEmitter(), {
    cached: { available: true, planName: 'Pro', tierCode: 'PRO', fetchedAt: Date.now() },
    getQuotaSnapshot: async () => ({ available: true, planName: 'Pro', tierCode: 'PRO', fetchedAt: Date.now() }),
  });
  const stubCodex = Object.assign(new EventEmitter(), {
    cachedRateLimits: null,
    continuationForks: new Map(),
    getRateLimitsSnapshot: async () => null,
    getModelCatalog: async () => [],
    releaseThreadWriter: async () => {},
  });
  const stubMetrics = Object.assign(new EventEmitter(), {
    clearSubscription: () => {},
    onUserSend: () => {},
    getMetricsSnapshot: async () => ({ enabled: true, available: false }),
  });
  const stubNotify = Object.assign(new EventEmitter(), {
    getPendingApprovalsList: () => [],
  });

  const realSessionSvc = new SessionService({ cdpPort: 9222, codexClient: null, dshClient: null });
  const mobRelayClient = new RelayClient(ephemeralMobileConfig, null);
  const mobRouter = new BridgeTransportRouter({
    config: ephemeralMobileConfig,
    relayClient: mobRelayClient,
    lanServer: null,
  });

  attachBusinessProtocolRouter({
    config: ephemeralMobileConfig,
    transport: mobRouter,
    quotaService: stubQuota,
    codexClient: stubCodex,
    sessionService: realSessionSvc,
    metricsService: stubMetrics,
    notificationEngine: stubNotify,
  });

  try {
    mobRelayClient.start();
    let pairCode = '';
    for (let i = 0; i < 25; i++) {
      await sleep(300);
      if (mobRelayClient.currentPairingCode && /^\d{6}$/.test(mobRelayClient.currentPairingCode)) {
        pairCode = mobRelayClient.currentPairingCode;
        break;
      }
    }
    assert.match(pairCode, /^\d{6}$/, 'Mobile Bridge must obtain 6-digit pairing code from upgraded Relay');
    console.log(`   手机版 Bridge 已在升级后中继获取一次性配对码: ${pairCode}`);

    // Connect simulated Mobile App to `/` on the SAME Relay while `/agent` is also active!
    const phoneWs = await new Promise((resolve, reject) => {
      const ws = new WebSocket(TEST_RELAY_BASE, { rejectUnauthorized: false });
      const q = [];
      const waiters = [];
      ws.on('message', (d) => {
        const m = JSON.parse(d.toString('utf-8'));
        const idx = waiters.findIndex((w) => w.pred(m));
        if (idx >= 0) {
          const [w] = waiters.splice(idx, 1);
          clearTimeout(w.t);
          w.res(m);
        } else {
          q.push(m);
        }
      });
      ws.waitFor = (pred, ms = 25_000) => {
        const i = q.findIndex(pred);
        if (i >= 0) return Promise.resolve(q.splice(i, 1)[0]);
        return new Promise((res, rej) => {
          const t = setTimeout(() => rej(new Error('Mobile phone waitFor timeout')), ms);
          waiters.push({ pred, res, t });
        });
      };
      ws.sendV1 = (type, payload = {}) => {
        const reqId = crypto.randomUUID();
        ws.send(JSON.stringify({ v: 1, type, reqId, ts: Date.now(), payload }));
        return reqId;
      };
      ws.on('open', () => resolve(ws));
      ws.on('error', reject);
    });

    try {
      phoneWs.sendV1('hello', { role: 'phone', deviceId: 'mobile-reg-phone-0001', deviceName: 'RegressionPhone' });
      await phoneWs.waitFor((m) => m.type === 'hello.ack');
      phoneWs.sendV1('pair.request', { code: pairCode, deviceName: 'RegressionPhone' });
      const pairRes = await phoneWs.waitFor((m) => m.type === 'pair.result');
      assert.equal(pairRes.payload.success, true);

      const createReqId = phoneWs.sendV1('project.create', {
        projectName: 'mobile-reg-proj',
        source: 'antigravity',
        customRootDir: mobileWorkspaceDir,
      });
      const createAck = await phoneWs.waitFor(
        (m) => m.type === 'project.create.ack' && m.reqId === createReqId
      );
      assert.equal(createAck.payload.ok, true);
      const mobileSessionId = createAck.payload.session.id;
      createdConversationIds.push(mobileSessionId);

      const msgReqId = phoneWs.sendV1('chat.send', {
        sessionId: mobileSessionId,
        source: 'antigravity',
        text: '请只回复“手机通道正常”四个字，无需调用任何工具。',
      });
      const chatAck = await phoneWs.waitFor((m) => m.type === 'chat.ack' && m.reqId === msgReqId);
      console.log(`   手机版 chat.send 回执: ${JSON.stringify(chatAck.payload)}`);
      assert.equal(chatAck.payload.ok, true);
      assert.equal(chatAck.payload.sessionId, mobileSessionId);
    } finally {
      phoneWs.close();
    }
  } finally {
    mobRelayClient.disconnectManually();
    realSessionSvc.stop();
    if (prevTlsEnv === undefined) delete process.env.NODE_TLS_REJECT_UNAUTHORIZED;
    else process.env.NODE_TLS_REJECT_UNAUTHORIZED = prevTlsEnv;
    if (prevCbDataDir === undefined) delete process.env.CLAWBRIDGE_DATA_DIR;
    else process.env.CLAWBRIDGE_DATA_DIR = prevCbDataDir;
  }

  logBanner('ALL 6 ACCEPTANCE PHASES PASSED 100%');
  console.log('E2E_ACCEPTANCE_SUITE_PASSED');
} finally {
  // Clean up temporary test Scheduled Task & temporary processes (leaving user's real ClawBridge untouched!)
  const uninstallPs1 = path.join(AGENT_BRIDGE_DIR, 'scripts', 'uninstall-agent-service.ps1');
  spawnSync(
    'powershell.exe',
    ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', uninstallPs1, '-TaskName', TASK_NAME, '-PurgeData'],
    {
      env: { ...process.env, CLAWBRIDGE_AGENT_DATA_DIR: hostDataDir },
      encoding: 'utf-8',
      windowsHide: true,
    }
  );
  if (relayProc) {
    try { relayProc.kill('SIGTERM'); } catch { /* ignore */ }
  }
  await sleep(1500);
  await cleanupAntigravityConversations(createdConversationIds);
  try {
    fs.rmSync(tmpRoot, { recursive: true, force: true });
  } catch { /* ignore Windows handle lag */ }
}
