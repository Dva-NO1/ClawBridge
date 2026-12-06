/**
 * Workspace-Jailed Project Manager for ClawBridge Agent Edition
 *
 * Enforces:
 *   - `projects.list`   : lists managed projects inside `workspaceRootDir` + existing Antigravity registered projects
 *   - `projects.create` : strictly confined inside `workspaceRootDir`
 *   - `projects.delete` : strictly confined inside `workspaceRootDir`; defaults to moving into
 *                         `<dataDir>/recycle-bin/` with `manifest.json`; only `--permanent` deletes permanently;
 *                         every deletion (or blocked attempt) is recorded in `deletions.jsonl`.
 *   - `projects.purge`  : lists or permanently purges soft-deleted copies inside `<dataDir>/recycle-bin/`
 *                         and records every permanent purge in `deletions.jsonl`.
 */

import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { AgentError } from '../shared/errors.mjs';
import {
  ensureWorkspaceRootExists,
  validateProjectName,
  resolveJailedProjectPath,
  isStrictlyInsideWorkspaceRoot,
} from './workspace-jail.mjs';

function normalizeComparePath(p) {
  const resolved = path.resolve(p);
  return process.platform === 'win32' ? resolved.toLowerCase() : resolved;
}

function extractFallbackProjectName(folderName) {
  const match = /^\d{4}-\d{2}-\d{2}T[\d-]+Z_(.+)_[a-f0-9]{6}$/i.exec(folderName);
  return match ? match[1] : folderName;
}

function readRecycleManifest(entryDir) {
  const manifestPath = path.join(entryDir, 'manifest.json');
  try {
    const stat = fs.lstatSync(manifestPath);
    if (stat.isSymbolicLink() || !stat.isFile()) return null;
    const parsed = JSON.parse(fs.readFileSync(manifestPath, 'utf-8'));
    return parsed && typeof parsed === 'object' && !Array.isArray(parsed) ? parsed : null;
  } catch {
    return null;
  }
}

function moveDirectoryCrossDeviceSafe(srcDir, destDir) {
  fs.mkdirSync(path.dirname(destDir), { recursive: true });
  try {
    fs.renameSync(srcDir, destDir);
  } catch (err) {
    if (err.code === 'EXDEV' || err.code === 'EPERM' || err.code === 'EACCES') {
      fs.cpSync(srcDir, destDir, { recursive: true });
      fs.rmSync(srcDir, { recursive: true, force: true });
    } else {
      throw err;
    }
  }
}

export function createProjectManager({
  dataDir,
  getWorkspaceRootDir,
  driver,
  audit,
  getActiveTaskForProjectPath = () => null,
}) {
  const recycleBinDir = path.join(dataDir, 'recycle-bin');
  fs.mkdirSync(recycleBinDir, { recursive: true });

  function listProjects() {
    const workspaceRoot = ensureWorkspaceRootExists(getWorkspaceRootDir());
    const registered = driver.readRegisteredProjectsFromDisk();
    const convStats = driver.readWorkspaceConversationStats();

    // Keyed by lowercase resolved path on Windows
    const byKey = new Map();

    for (const reg of registered) {
      const absPath = path.resolve(reg.path);
      const key = absPath.toLowerCase();
      const existsOnDisk = fs.existsSync(absPath);
      const stats = convStats.get(key) || null;
      const activeTask = getActiveTaskForProjectPath(absPath);

      byKey.set(key, {
        name: reg.name,
        path: absPath,
        projectId: reg.projectId,
        withinWorkspaceRoot: isStrictlyInsideWorkspaceRoot(workspaceRoot, absPath),
        existsOnDisk,
        recentStatus: activeTask ? activeTask.status : stats?.recentStatus || 'idle',
        activeTaskId: activeTask ? activeTask.taskId : null,
        conversationCount: stats?.conversationCount || 0,
        lastUpdatedAt: activeTask?.updatedAt || stats?.lastUpdatedAt || null,
      });
    }

    // Also include direct directories inside `workspaceRootDir` even if not yet in ~/.gemini/config/projects
    let entries = [];
    try {
      entries = fs.readdirSync(workspaceRoot, { withFileTypes: true });
    } catch {
      entries = [];
    }

    for (const ent of entries) {
      if (!ent.isDirectory() || ent.name.startsWith('.')) continue;
      const absPath = path.join(workspaceRoot, ent.name);
      const key = absPath.toLowerCase();
      if (byKey.has(key)) continue;

      let displayName = ent.name;
      let createdAt = null;
      const metaPath = path.join(absPath, '.clawbridge-project.json');
      if (fs.existsSync(metaPath)) {
        try {
          const meta = JSON.parse(fs.readFileSync(metaPath, 'utf-8'));
          if (meta?.name) displayName = String(meta.name);
          if (meta?.createdAt) createdAt = meta.createdAt;
        } catch { /* ignore */ }
      }
      const stats = convStats.get(key) || null;
      const activeTask = getActiveTaskForProjectPath(absPath);
      let mtimeIso = createdAt;
      if (!mtimeIso) {
        try { mtimeIso = new Date(fs.statSync(absPath).mtimeMs).toISOString(); } catch { /* ignore */ }
      }

      byKey.set(key, {
        name: displayName,
        path: absPath,
        projectId: null,
        withinWorkspaceRoot: true,
        existsOnDisk: true,
        recentStatus: activeTask ? activeTask.status : stats?.recentStatus || 'idle',
        activeTaskId: activeTask ? activeTask.taskId : null,
        conversationCount: stats?.conversationCount || 0,
        lastUpdatedAt: activeTask?.updatedAt || stats?.lastUpdatedAt || mtimeIso,
      });
    }

    const projects = [...byKey.values()].sort((a, b) => {
      if (a.withinWorkspaceRoot !== b.withinWorkspaceRoot) {
        return a.withinWorkspaceRoot ? -1 : 1;
      }
      return a.name.localeCompare(b.name, 'zh-CN');
    });

    return {
      workspaceRootDir: workspaceRoot,
      total: projects.length,
      projects,
    };
  }

  function findProjectByName(rawName) {
    const target = String(rawName || '').trim();
    if (!target) {
      throw new AgentError('INVALID_ARGS', '必须提供项目名 (--name / --project)');
    }
    const { projects } = listProjects();
    // Prefer exact match inside workspaceRootDir first, then case-insensitive inside workspaceRootDir, then outside
    const exactInRoot = projects.find((p) => p.withinWorkspaceRoot && p.name === target);
    if (exactInRoot) return exactInRoot;
    const ciInRoot = projects.find(
      (p) => p.withinWorkspaceRoot && p.name.toLowerCase() === target.toLowerCase()
    );
    if (ciInRoot) return ciInRoot;
    const exactAny = projects.find((p) => p.name === target);
    if (exactAny) return exactAny;
    const ciAny = projects.find((p) => p.name.toLowerCase() === target.toLowerCase());
    return ciAny || null;
  }

  async function createProject({ name: rawName, path: customPath = '' }, caller = {}) {
    const name = validateProjectName(rawName);
    const workspaceRoot = ensureWorkspaceRootExists(getWorkspaceRootDir());
    const targetDir = resolveJailedProjectPath(workspaceRoot, name, customPath);

    const existingByName = listProjects().projects.find(
      (p) => p.withinWorkspaceRoot && p.name.toLowerCase() === name.toLowerCase() && p.existsOnDisk
    );
    if (existingByName) {
      throw new AgentError(
        'PROJECT_ALREADY_EXISTS',
        `同名项目 "${name}" 已存在 (${existingByName.path})`,
        { existingPath: existingByName.path }
      );
    }

    if (fs.existsSync(targetDir)) {
      const existingFiles = fs.readdirSync(targetDir);
      if (existingFiles.length > 0) {
        throw new AgentError(
          'PROJECT_ALREADY_EXISTS',
          `目标路径已存在且非空: ${targetDir}`,
          { existingPath: targetDir }
        );
      }
    }

    fs.mkdirSync(targetDir, { recursive: true });
    const createdAt = new Date().toISOString();
    const projectId = await driver.registerProjectInAntigravity(name, targetDir);

    fs.writeFileSync(
      path.join(targetDir, '.clawbridge-project.json'),
      JSON.stringify(
        {
          name,
          projectId,
          createdAt,
          createdBy: caller.callerId || 'agent_caller',
        },
        null,
        2
      ),
      'utf-8'
    );

    audit?.info('Created Antigravity project', {
      name,
      path: targetDir,
      projectId,
      callerId: caller.callerId,
    });

    return {
      name,
      path: targetDir,
      projectId,
      withinWorkspaceRoot: true,
      createdAt,
    };
  }

  async function deleteProject({ name: rawName, permanent = false }, caller = {}, reqId = null) {
    const targetName = String(rawName || '').trim();
    if (!targetName) {
      throw new AgentError('INVALID_ARGS', '必须提供要删除的项目名称 (--name)');
    }

    const mode = permanent === true ? 'permanent' : 'recycle_bin';
    const workspaceRoot = ensureWorkspaceRootExists(getWorkspaceRootDir());
    const proj = findProjectByName(targetName);

    if (!proj) {
      audit?.recordDeletion({
        reqId,
        callerId: caller.callerId,
        callerIp: caller.ip,
        projectName: targetName,
        targetPath: null,
        mode,
        ok: false,
        errorCode: 'PROJECT_NOT_FOUND',
        message: `Project "${targetName}" not found`,
      });
      throw new AgentError('PROJECT_NOT_FOUND', `未找到名为 "${targetName}" 的项目`);
    }

    // Hard confinement check: NEVER allow deleting projects outside workspaceRootDir!
    if (!isStrictlyInsideWorkspaceRoot(workspaceRoot, proj.path)) {
      audit?.recordDeletion({
        reqId,
        callerId: caller.callerId,
        callerIp: caller.ip,
        projectName: proj.name,
        targetPath: proj.path,
        mode,
        ok: false,
        errorCode: 'WORKSPACE_PATH_FORBIDDEN',
        message: `Blocked deletion outside workspaceRootDir (${workspaceRoot})`,
      });
      throw new AgentError(
        'WORKSPACE_PATH_FORBIDDEN',
        `安全拒绝：项目 "${proj.name}" (${proj.path}) 不在约定的工作区根目录 (${workspaceRoot}) 之下，禁止删除`,
        { projectPath: proj.path, workspaceRootDir: workspaceRoot }
      );
    }

    const activeTask = getActiveTaskForProjectPath(proj.path);
    if (activeTask) {
      audit?.recordDeletion({
        reqId,
        callerId: caller.callerId,
        callerIp: caller.ip,
        projectName: proj.name,
        targetPath: proj.path,
        mode,
        ok: false,
        errorCode: 'PROJECT_BUSY',
        message: `Blocked deletion while task ${activeTask.taskId} is ${activeTask.status}`,
      });
      throw new AgentError(
        'PROJECT_BUSY',
        `项目 "${proj.name}" 当前有任务正在运行或排队 (${activeTask.taskId})，请先取消或等待完成`,
        { activeTaskId: activeTask.taskId }
      );
    }

    await driver.unregisterProjectInAntigravity(proj.projectId, proj.path);

    let recycleEntryDir = null;
    if (fs.existsSync(proj.path)) {
      if (permanent === true) {
        fs.rmSync(proj.path, { recursive: true, force: true });
      } else {
        const stamp = new Date().toISOString().replace(/[:.]/g, '-');
        const safeSlug = proj.name.replace(/[^a-zA-Z0-9_\u4e00-\u9fa5-]/g, '_').slice(0, 40);
        const shortId = crypto.randomBytes(3).toString('hex');
        recycleEntryDir = path.join(recycleBinDir, `${stamp}_${safeSlug}_${shortId}`);
        fs.mkdirSync(recycleEntryDir, { recursive: true });
        const payloadDir = path.join(recycleEntryDir, 'project');
        moveDirectoryCrossDeviceSafe(proj.path, payloadDir);
        fs.writeFileSync(
          path.join(recycleEntryDir, 'manifest.json'),
          JSON.stringify(
            {
              projectName: proj.name,
              projectId: proj.projectId,
              originalPath: proj.path,
              deletedAt: new Date().toISOString(),
              deletedBy: caller.callerId || 'agent_caller',
              callerIp: caller.ip || 'unknown',
            },
            null,
            2
          ),
          'utf-8'
        );
      }
    }

    audit?.recordDeletion({
      reqId,
      callerId: caller.callerId,
      callerIp: caller.ip,
      projectName: proj.name,
      targetPath: proj.path,
      mode,
      recyclePath: recycleEntryDir,
      ok: true,
      message: permanent === true ? 'Permanently deleted' : 'Moved to recycle-bin',
    });

    return {
      name: proj.name,
      originalPath: proj.path,
      deleted: true,
      permanent: Boolean(permanent === true),
      mode,
      recyclePath: recycleEntryDir,
      deletedAt: new Date().toISOString(),
    };
  }

  /**
   * Lists direct, non-symlink subdirectories strictly contained in `recycleBinDir`,
   * sorted newest `deletedAt` first.
   */
  function listRecycleBinEntries() {
    if (!fs.existsSync(recycleBinDir)) return [];

    let realRecycleRoot;
    try {
      realRecycleRoot = fs.realpathSync(recycleBinDir);
    } catch {
      return [];
    }
    const rootCmp = normalizeComparePath(realRecycleRoot);
    const rootPrefix = rootCmp.endsWith(path.sep) ? rootCmp : rootCmp + path.sep;

    let dirents = [];
    try {
      dirents = fs.readdirSync(recycleBinDir, { withFileTypes: true });
    } catch {
      return [];
    }

    const entries = [];
    for (const ent of dirents) {
      if (ent.isSymbolicLink() || !ent.isDirectory()) continue;

      const candidatePath = path.join(recycleBinDir, ent.name);
      let entryStat;
      let realEntryPath;
      try {
        entryStat = fs.lstatSync(candidatePath);
        if (entryStat.isSymbolicLink() || !entryStat.isDirectory()) continue;
        realEntryPath = fs.realpathSync(candidatePath);
      } catch {
        continue;
      }

      const realEntryCmp = normalizeComparePath(realEntryPath);
      if (realEntryCmp === rootCmp || !realEntryCmp.startsWith(rootPrefix)) {
        continue;
      }

      const manifest = readRecycleManifest(candidatePath);
      const fallbackIso = new Date(entryStat.mtimeMs || 0).toISOString();
      const deletedAt =
        manifest?.deletedAt && typeof manifest.deletedAt === 'string' && manifest.deletedAt.trim()
          ? manifest.deletedAt
          : fallbackIso;

      entries.push({
        entryId: ent.name,
        projectName: manifest?.projectName
          ? String(manifest.projectName)
          : extractFallbackProjectName(ent.name),
        projectId: manifest?.projectId ?? null,
        originalPath: manifest?.originalPath ?? null,
        deletedAt,
        deletedBy: manifest?.deletedBy ?? null,
        recyclePath: candidatePath,
      });
    }

    entries.sort((a, b) => (Date.parse(b.deletedAt) || 0) - (Date.parse(a.deletedAt) || 0));
    return entries;
  }

  function purgeSingleRecycleEntry(entry, caller = {}, reqId = null) {
    fs.rmSync(entry.recyclePath, { recursive: true, force: true });
    audit?.recordDeletion({
      reqId,
      callerId: caller.callerId,
      callerIp: caller.ip,
      projectName: entry.projectName,
      targetPath: entry.originalPath || entry.recyclePath,
      mode: 'permanent',
      recyclePath: entry.recyclePath,
      ok: true,
      message: 'Purged soft-deleted copy from recycle-bin',
    });
    return {
      entryId: entry.entryId,
      projectName: entry.projectName,
      projectId: entry.projectId,
      originalPath: entry.originalPath,
      recyclePath: entry.recyclePath,
      deletedAt: entry.deletedAt,
      purgedAt: new Date().toISOString(),
    };
  }

  /**
   * Lists or permanently purges soft-deleted project copies in `<dataDir>/recycle-bin/`.
   */
  async function purgeProjects(rawParams = {}, caller = {}, reqId = null) {
    const params = rawParams && typeof rawParams === 'object' ? rawParams : {};
    if (params.name !== undefined && params.name !== null && typeof params.name !== 'string') {
      throw new AgentError('INVALID_ARGS', '参数 --name 必须是字符串');
    }
    if (params.all !== undefined && typeof params.all !== 'boolean') {
      throw new AgentError('INVALID_ARGS', '参数 --all 必须是布尔值');
    }

    const targetName = typeof params.name === 'string' ? params.name.trim() : '';
    const purgeAll = params.all === true;

    if (targetName && purgeAll) {
      throw new AgentError('INVALID_ARGS', 'projects purge 不能同时指定 --name 和 --all');
    }

    const entries = listRecycleBinEntries();

    if (!targetName && !purgeAll) {
      return {
        action: 'list',
        recycleBinDir,
        total: entries.length,
        entries,
      };
    }

    if (purgeAll) {
      const purged = entries.map((entry) => purgeSingleRecycleEntry(entry, caller, reqId));
      return {
        action: 'purge_all',
        purgedCount: purged.length,
        purged,
      };
    }

    const targetLower = targetName.toLowerCase();
    const matched = entries.filter(
      (e) =>
        (e.projectName && e.projectName.toLowerCase() === targetLower) ||
        e.entryId === targetName
    );

    if (matched.length === 0) {
      audit?.recordDeletion({
        reqId,
        callerId: caller.callerId,
        callerIp: caller.ip,
        projectName: targetName,
        targetPath: null,
        mode: 'permanent',
        recyclePath: null,
        ok: false,
        errorCode: 'PROJECT_NOT_FOUND',
        message: `No soft-deleted copy found in recycle-bin for "${targetName}"`,
      });
      throw new AgentError(
        'PROJECT_NOT_FOUND',
        `回收站中未找到名为 "${targetName}" 的已软删除项目副本`
      );
    }

    const purged = matched.map((entry) => purgeSingleRecycleEntry(entry, caller, reqId));
    return {
      action: 'purge_name',
      name: targetName,
      purgedCount: purged.length,
      purged,
    };
  }

  return {
    recycleBinDir,
    listProjects,
    findProjectByName,
    createProject,
    deleteProject,
    listRecycleBinEntries,
    purgeProjects,
  };
}
