/**
 * Self-Test for Bridge Dynamic Symbol Manifest Endpoint (`symbol.manifest.get` -> `symbol.manifest.data`)
 *
 * Verifies:
 *   1. Protocol v1 request/response returns live desktop `commands`, `skills` (name + 1-line description), and relative `files`.
 *   2. Hot-reload without app re-release: adding a new skill (`SKILL.md`) and a new file to a workspace
 *      immediately surfaces in the next `symbol.manifest.get` refresh.
 *   3. Multi-phone isolation: Phone A's `symbol.manifest.get` replies strictly to Phone A (`senderPhoneId`), never leaking to Phone B.
 */

import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { EventEmitter } from 'node:events';
import { attachBusinessProtocolRouter } from './index.mjs';

async function runSelftest() {
  const tmpHome = fs.mkdtempSync(path.join(os.tmpdir(), 'clawbridge-oss-home-'));
  const tmpWorkspace = fs.mkdtempSync(path.join(os.tmpdir(), 'clawbridge-oss-ws-'));
  try {
    // Seed a global skill so test passes deterministically on any CI / fresh machine
    const globalSkillDir = path.join(tmpHome, '.gemini', 'config', 'skills', 'frontend-design');
    fs.mkdirSync(globalSkillDir, { recursive: true });
    fs.writeFileSync(
      path.join(globalSkillDir, 'SKILL.md'),
      '---\nname: frontend-design\ndescription: Professional Web Aesthetic & Frontend Design Skill.\n---\n# Skill\n',
      'utf-8'
    );

    fs.mkdirSync(path.join(tmpWorkspace, 'src'), { recursive: true });
    fs.writeFileSync(path.join(tmpWorkspace, 'README.md'), '# Symbol Manifest Test\n', 'utf-8');
    fs.writeFileSync(path.join(tmpWorkspace, 'src', 'app.mjs'), 'export const ok = true;\n', 'utf-8');
    fs.mkdirSync(path.join(tmpWorkspace, 'node_modules', 'pkg'), { recursive: true });
    fs.writeFileSync(path.join(tmpWorkspace, 'node_modules', 'pkg', 'index.js'), '', 'utf-8');
    fs.writeFileSync(path.join(tmpWorkspace, 'secret.keystore'), 'secret', 'utf-8');

    const prevUserProfile = process.env.USERPROFILE;
    const prevHome = process.env.HOME;
    process.env.USERPROFILE = tmpHome;
    process.env.HOME = tmpHome;

    try {
      class MockTransport extends EventEmitter {
        constructor() {
          super();
          this.peerOnline = true;
          this.sentByPhone = new Map();
        }
        sendToPhone(phoneId, type, payload, reqId) {
          if (!this.sentByPhone.has(phoneId)) this.sentByPhone.set(phoneId, []);
          this.sentByPhone.get(phoneId).push({ type, payload, reqId });
          return true;
        }
        broadcastEnvelope() {
          return true;
        }
        getPhoneSession(phoneId) {
          return { phoneId, deviceName: `Phone-${phoneId}` };
        }
      }

      const transport = new MockTransport();
      const fakeSessionService = new EventEmitter();
      fakeSessionService.listSessions = () => ({
        sessions: [{ id: 'sess-ws-1', source: 'antigravity', workspacePath: tmpWorkspace }],
      });
      fakeSessionService.getSessionDetail = (sid) =>
        sid === 'sess-ws-1'
          ? { session: { id: 'sess-ws-1', source: 'antigravity', workspacePath: tmpWorkspace } }
          : null;

      attachBusinessProtocolRouter({
        config: { _ephemeral: true, projectsRootDir: tmpWorkspace },
        transport,
        quotaService: Object.assign(new EventEmitter(), { getQuotaSnapshot: async () => ({}) }),
        codexClient: Object.assign(new EventEmitter(), {
          getRateLimitsSnapshot: async () => null,
          getModelCatalog: async () => [],
        }),
        sessionService: fakeSessionService,
        metricsService: Object.assign(new EventEmitter(), { getMetricsSnapshot: async () => ({}) }),
        notificationEngine: Object.assign(new EventEmitter(), { getPendingApprovalsList: () => [] }),
      });

      transport.emit('message', {
        type: 'symbol.manifest.get',
        reqId: 'req-manifest-1',
        phoneId: 'phone-A',
        payload: { sessionId: 'sess-ws-1', source: 'antigravity' },
      });
      await new Promise((r) => setTimeout(r, 40));

      const repliesA = transport.sentByPhone.get('phone-A') || [];
      const repliesB = transport.sentByPhone.get('phone-B') || [];
      assert.equal(repliesA.length, 1);
      assert.equal(repliesB.length, 0);

      const m1 = repliesA[0];
      assert.equal(m1.type, 'symbol.manifest.data');
      assert.equal(m1.reqId, 'req-manifest-1');
      assert.equal(m1.payload.ok, true);

      const cmdNames = new Set(m1.payload.commands.map((c) => c.name));
      for (const reqCmd of ['swarm', 'goal', 'usage', 'mcp', 'skills', 'plugin', 'learn']) {
        assert.ok(cmdNames.has(reqCmd), `Expected command /${reqCmd} in manifest`);
      }
      assert.ok(m1.payload.skills.some((s) => s.name === 'frontend-design'));
      assert.deepEqual(m1.payload.files, ['README.md', 'src/app.mjs']);

      // Dynamically add a workspace skill -> refresh -> immediately visible
      const dynamicSkillDir = path.join(tmpWorkspace, '.agents', 'skills', 'dynamic-refresh-demo');
      fs.mkdirSync(dynamicSkillDir, { recursive: true });
      fs.writeFileSync(
        path.join(dynamicSkillDir, 'SKILL.md'),
        '---\nname: dynamic-refresh-demo\ndescription: 桌面端新增技能热刷新验证说明。\n---\n# Demo\n',
        'utf-8'
      );

      transport.emit('message', {
        type: 'symbol.manifest.get',
        reqId: 'req-manifest-2',
        phoneId: 'phone-A',
        payload: { sessionId: 'sess-ws-1', source: 'antigravity' },
      });
      await new Promise((r) => setTimeout(r, 40));

      const m2 = transport.sentByPhone.get('phone-A')[1];
      const addedSkill = m2.payload.skills.find((s) => s.name === 'dynamic-refresh-demo');
      assert.ok(addedSkill, 'Newly added desktop skill must appear immediately on refresh');
      assert.equal(addedSkill.description, '桌面端新增技能热刷新验证说明。');
      assert.ok(m2.payload.files.includes('.agents/skills/dynamic-refresh-demo/SKILL.md'));

      console.log(
        `BRIDGE_SYMBOL_MANIFEST_SELFTEST_PASSED (commands=${m2.payload.commands.length}, skills=${m2.payload.skills.length}, files=${m2.payload.files.length})`
      );
    } finally {
      if (prevUserProfile === undefined) delete process.env.USERPROFILE;
      else process.env.USERPROFILE = prevUserProfile;
      if (prevHome === undefined) delete process.env.HOME;
      else process.env.HOME = prevHome;
    }
  } finally {
    fs.rmSync(tmpWorkspace, { recursive: true, force: true });
    fs.rmSync(tmpHome, { recursive: true, force: true });
  }
}

runSelftest().catch((err) => {
  console.error('BRIDGE_SYMBOL_MANIFEST_SELFTEST_FAILED:', err);
  process.exit(1);
});
