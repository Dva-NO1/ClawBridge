/**
 * Persistent Single-Concurrency Task Engine (`tasks.json`)
 *
 * Guarantees:
 *   1. All task dispatch (`task.send`) is strictly non-blocking — returns `taskId` immediately.
 *   2. Strict single concurrency (`maxConcurrent = 1`) in Antigravity; additional tasks queue FIFO.
 *   3. Full state, snapshots, replies, and changed-file manifests are persisted atomically to disk
 *      (`<dataDir>/tasks.json`) so status & outputs survive disconnects and host reboots.
 *   4. On service startup, reconciles any task that was `running` before restart against live
 *      Antigravity `GetConversation` + `transcript.jsonl`, then resumes draining queued tasks.
 */

import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { AgentError } from '../shared/errors.mjs';
import {
  snapshotWorkspace,
  serializeSnapshot,
  deserializeSnapshot,
  diffWorkspaceSnapshots,
} from './antigravity-driver.mjs';

const POLL_INTERVAL_MS = 1200;
const IDLE_CONFIRM_POLLS = 2; // require 2 consecutive idle+complete polls to avoid mid-step blips
const SILENT_IDLE_ABORT_POLLS = 6; // if idle with 0 model replies > ~8s after running/dispatch, fail truthfully

export function createTaskManager({
  dataDir,
  driver,
  projectManager,
  audit,
  maxTaskRuntimeMs = 2 * 60 * 60 * 1000,
}) {
  const tasksFilePath = path.join(dataDir, 'tasks.json');
  fs.mkdirSync(dataDir, { recursive: true });

  // taskId -> taskRecord
  const tasks = new Map();
  let tasksLoadedFromDisk = false;
  let activeTaskId = null;
  let pollTimer = null;
  let pumpRunning = false;

  function loadTasksFromDisk(forceOverwrite = false) {
    if (!fs.existsSync(tasksFilePath)) return;
    tasksLoadedFromDisk = true;
    try {
      const raw = JSON.parse(fs.readFileSync(tasksFilePath, 'utf-8'));
      const list = Array.isArray(raw?.tasks) ? raw.tasks : [];
      for (const t of list) {
        if (t && t.taskId && (forceOverwrite || !tasks.has(t.taskId))) {
          tasks.set(t.taskId, t);
        }
      }
    } catch (err) {
      audit?.error('Failed loading tasks.json; starting with empty map', { error: err.message });
    }
  }

  function ensureTasksLoaded() {
    if (!tasksLoadedFromDisk) {
      loadTasksFromDisk(false);
    }
  }

  function getCreatedTimestampMs(task) {
    if (Number.isFinite(task?.createdAtMs)) return task.createdAtMs;
    const parsed = task?.createdAt ? Date.parse(task.createdAt) : NaN;
    return Number.isFinite(parsed) ? parsed : 0;
  }

  function parseListLimit(limit) {
    if (limit === undefined) return 20;
    if (typeof limit !== 'number' && typeof limit !== 'string') {
      throw new AgentError('INVALID_ARGS', '--limit 必须是正整数 (>= 1)');
    }
    if (typeof limit === 'string' && limit.trim() === '') {
      throw new AgentError('INVALID_ARGS', '--limit 必须是正整数 (>= 1)');
    }
    const parsed = typeof limit === 'number' ? limit : Number(limit);
    if (!Number.isInteger(parsed) || parsed < 1) {
      throw new AgentError('INVALID_ARGS', '--limit 必须是正整数 (>= 1)');
    }
    return Math.min(parsed, 500);
  }

  function saveTasksToDisk() {
    try {
      const serialized = {
        version: 1,
        updatedAt: new Date().toISOString(),
        tasks: [...tasks.values()],
      };
      const tmp = `${tasksFilePath}.tmp`;
      fs.writeFileSync(tmp, JSON.stringify(serialized, null, 2), 'utf-8');
      fs.renameSync(tmp, tasksFilePath);
    } catch (err) {
      audit?.error('Failed persisting tasks.json', { error: err.message });
    }
  }

  function getQueuedTasksSorted() {
    return [...tasks.values()]
      .filter((t) => t.status === 'queued')
      .sort((a, b) => a.createdAtMs - b.createdAtMs);
  }

  function computeQueuePosition(taskId) {
    const q = getQueuedTasksSorted();
    const idx = q.findIndex((t) => t.taskId === taskId);
    return idx >= 0 ? idx + 1 : null;
  }

  function getActiveTaskForProjectPath(projectPath) {
    ensureTasksLoaded();
    const cmp = path.resolve(projectPath).toLowerCase();
    for (const t of tasks.values()) {
      if (
        (t.status === 'running' || t.status === 'queued' || t.status === 'waiting_approval') &&
        path.resolve(t.projectPath).toLowerCase() === cmp
      ) {
        return {
          taskId: t.taskId,
          status: t.status,
          updatedAt: t.updatedAt,
        };
      }
    }
    return null;
  }

  function harvestOutputsForTask(task, transcript = null) {
    const tr =
      transcript ||
      (task.conversationId ? driver.parseConversationTranscript(task.conversationId) : null);
    const beforeMap = deserializeSnapshot(task.preSnapshot || {});
    const afterMap = fs.existsSync(task.projectPath)
      ? snapshotWorkspace(task.projectPath)
      : new Map();
    const filesChanged = diffWorkspaceSnapshots(task.projectPath, beforeMap, afterMap);

    task.output = {
      replyText: tr?.replyText || '',
      messages: tr?.messages || [],
      toolActions: tr?.toolActions || [],
      filesChanged,
      harvestedAt: new Date().toISOString(),
    };
    // Drop heavy preSnapshot once terminal output is harvested to keep tasks.json compact
    if (task.status === 'completed' || task.status === 'failed' || task.status === 'cancelled') {
      delete task.preSnapshot;
    }
  }

  async function reconcileOnStartup() {
    loadTasksFromDisk(!activeTaskId && !pumpRunning);
    let resumedActive = null;

    for (const task of tasks.values()) {
      if (task.status === 'running' || task.status === 'waiting_approval') {
        if (!task.conversationId) {
          // Crashed before StartCascade completed -> mark failed truthfully
          task.status = 'failed';
          task.finishedAt = new Date().toISOString();
          task.updatedAt = task.finishedAt;
          task.error = {
            code: 'TASK_FAILED',
            message: '本机重启或服务中断时任务尚未完成投递',
          };
          saveTasksToDisk();
          continue;
        }

        // Check whether Antigravity finished or is still running this conversation!
        try {
          const insp = await driver.inspectTaskConversation(task.conversationId);
          if (insp.phase === 'completed_candidate') {
            task.status = 'completed';
            task.stepCount = insp.stepCount || task.stepCount || 0;
            task.finishedAt = new Date().toISOString();
            task.updatedAt = task.finishedAt;
            harvestOutputsForTask(task, insp.transcript);
            saveTasksToDisk();
            audit?.info('Reconciled pre-restart running task as completed', { taskId: task.taskId });
          } else if (insp.phase === 'error') {
            task.status = 'failed';
            task.finishedAt = new Date().toISOString();
            task.updatedAt = task.finishedAt;
            task.error = {
              code: insp.errorCode || 'ANTIGRAVITY_TASK_ERROR',
              message: insp.errorMessage || 'Antigravity 执行报错',
            };
            harvestOutputsForTask(task, insp.transcript);
            saveTasksToDisk();
          } else if (!resumedActive) {
            resumedActive = task;
          } else {
            task.status = 'failed';
            task.finishedAt = new Date().toISOString();
            task.updatedAt = task.finishedAt;
            task.error = {
              code: 'TASK_FAILED',
              message: '检测到异常并发历史任务，已终止',
            };
            saveTasksToDisk();
          }
        } catch (err) {
          task.status = 'failed';
          task.finishedAt = new Date().toISOString();
          task.updatedAt = task.finishedAt;
          task.error = {
            code: err instanceof AgentError ? err.code : 'TASK_FAILED',
            message: `服务重启恢复检查失败: ${err.message}`,
          };
          saveTasksToDisk();
        }
      }
    }

    if (resumedActive) {
      activeTaskId = resumedActive.taskId;
      audit?.info('Resumed monitoring in-flight Antigravity task after restart', {
        taskId: resumedActive.taskId,
        conversationId: resumedActive.conversationId,
      });
    }

    startPollLoop();
    void pumpQueue();
  }

  function startPollLoop() {
    if (pollTimer) return;
    pollTimer = setInterval(() => {
      void tickActiveTask();
    }, POLL_INTERVAL_MS);
    pollTimer.unref?.();
  }

  function stop() {
    ensureTasksLoaded();
    if (pollTimer) {
      clearInterval(pollTimer);
      pollTimer = null;
    }
    saveTasksToDisk();
  }

  async function pumpQueue() {
    if (pumpRunning || activeTaskId) return;
    const next = getQueuedTasksSorted()[0];
    if (!next) return;

    pumpRunning = true;
    activeTaskId = next.taskId;
    next.status = 'running';
    next.startedAt = new Date().toISOString();
    next.startedAtMs = Date.now();
    next.updatedAt = next.startedAt;
    next._idleConfirmCount = 0;
    next._silentIdleCount = 0;
    next._sawRunning = false;
    saveTasksToDisk();

    try {
      if (!fs.existsSync(next.projectPath)) {
        throw new AgentError('PROJECT_NOT_FOUND', `项目路径不存在: ${next.projectPath}`);
      }

      const snap = snapshotWorkspace(next.projectPath);
      next.preSnapshot = serializeSnapshot(snap);
      saveTasksToDisk();

      const started = await driver.startCascadeTask({
        projectId: next.projectId || '',
        projectName: next.projectName,
        projectPath: next.projectPath,
        title: next.title,
        prompt: next.prompt,
        model: next.model || '',
      });

      // Check if cancelled while StartCascade was in flight
      if (next.status === 'cancelled') {
        await driver.cancelCascadeTask(started.conversationId).catch(() => {});
        activeTaskId = null;
        pumpRunning = false;
        void pumpQueue();
        return;
      }

      next.conversationId = started.conversationId;
      next.updatedAt = new Date().toISOString();
      saveTasksToDisk();
      audit?.info('Dispatched task to Antigravity Hub', {
        taskId: next.taskId,
        project: next.projectName,
        conversationId: next.conversationId,
      });
    } catch (err) {
      const code = err instanceof AgentError ? err.code : 'TASK_FAILED';
      next.status = 'failed';
      next.finishedAt = new Date().toISOString();
      next.updatedAt = next.finishedAt;
      next.error = {
        code,
        message: err.message,
      };
      delete next.preSnapshot;
      activeTaskId = null;
      saveTasksToDisk();
      audit?.error('Task dispatch failed', {
        taskId: next.taskId,
        errorCode: code,
        error: err.message,
      });
      pumpRunning = false;
      void pumpQueue();
      return;
    }

    pumpRunning = false;
  }

  let ticking = false;
  async function tickActiveTask() {
    if (ticking) return;
    if (!activeTaskId) {
      void pumpQueue();
      return;
    }
    const task = tasks.get(activeTaskId);
    if (!task || (task.status !== 'running' && task.status !== 'waiting_approval')) {
      activeTaskId = null;
      void pumpQueue();
      return;
    }
    if (!task.conversationId) {
      // Still inside pumpQueue StartCascade RPC
      return;
    }

    ticking = true;
    try {
      const elapsedMs = Date.now() - (task.startedAtMs || Date.now());
      if (elapsedMs > maxTaskRuntimeMs) {
        await driver.cancelCascadeTask(task.conversationId).catch(() => {});
        task.status = 'failed';
        task.finishedAt = new Date().toISOString();
        task.updatedAt = task.finishedAt;
        task.error = {
          code: 'REQUEST_TIMEOUT',
          message: `任务执行超过最大时长限制 (${Math.round(maxTaskRuntimeMs / 60000)} 分钟)，已自动中止`,
        };
        harvestOutputsForTask(task);
        activeTaskId = null;
        saveTasksToDisk();
        return;
      }

      const insp = await driver.inspectTaskConversation(task.conversationId);
      task.stepCount = insp.stepCount ?? task.stepCount ?? 0;
      task.updatedAt = new Date().toISOString();

      if (insp.phase === 'error') {
        task.status = 'failed';
        task.finishedAt = new Date().toISOString();
        task.updatedAt = task.finishedAt;
        task.error = {
          code: insp.errorCode || 'ANTIGRAVITY_TASK_ERROR',
          message: insp.errorMessage || 'Antigravity 执行出错',
        };
        harvestOutputsForTask(task, insp.transcript);
        activeTaskId = null;
        saveTasksToDisk();
        audit?.warn('Task finished with error', { taskId: task.taskId, error: task.error });
        return;
      }

      if (insp.phase === 'waiting_approval') {
        if (task.status !== 'waiting_approval') {
          task.status = 'waiting_approval';
          task.warning = {
            code: 'ANTIGRAVITY_MODAL_BLOCKED',
            message: insp.errorMessage,
          };
          saveTasksToDisk();
          audit?.warn('Task blocked waiting for user approval/modal in Antigravity', {
            taskId: task.taskId,
          });
        }
        return;
      }

      if (insp.phase === 'completed_candidate') {
        task._idleConfirmCount = (task._idleConfirmCount || 0) + 1;
        if (task._idleConfirmCount >= IDLE_CONFIRM_POLLS) {
          task.status = 'completed';
          task.warning = null;
          task.finishedAt = new Date().toISOString();
          task.updatedAt = task.finishedAt;
          delete task._idleConfirmCount;
          delete task._silentIdleCount;
          delete task._sawRunning;
          harvestOutputsForTask(task, insp.transcript);
          activeTaskId = null;
          saveTasksToDisk();
          audit?.info('Task completed cleanly', {
            taskId: task.taskId,
            filesChanged: task.output?.filesChanged?.length || 0,
          });
        }
        return;
      }

      // phase === 'running'
      task._idleConfirmCount = 0;
      if (task.status === 'waiting_approval') {
        task.status = 'running';
        task.warning = null;
      }

      if (insp.rpcRunState === 'RUN_STATE_RUNNING' || insp.dbStatus === 'CASCADE_RUN_STATUS_RUNNING') {
        task._sawRunning = true;
        task._silentIdleCount = 0;
      } else if (
        insp.rpcRunState === 'RUN_STATE_IDLE' &&
        (task._sawRunning || elapsedMs > 12_000) &&
        (insp.transcript?.modelStepCount || 0) === 0
      ) {
        task._silentIdleCount = (task._silentIdleCount || 0) + 1;
        if (task._silentIdleCount >= SILENT_IDLE_ABORT_POLLS) {
          task.status = 'failed';
          task.finishedAt = new Date().toISOString();
          task.updatedAt = task.finishedAt;
          task.error = {
            code: 'ANTIGRAVITY_TASK_ERROR',
            message: 'Antigravity 会话已回到空闲状态，但未产生任何有效回复（可能被弹窗、配额或安全策略拦截）',
          };
          harvestOutputsForTask(task, insp.transcript);
          activeTaskId = null;
          saveTasksToDisk();
          audit?.warn('Task aborted after silent idle without model reply', { taskId: task.taskId });
        }
      }
    } catch (err) {
      audit?.warn('Transient error while polling active task', {
        taskId: task.taskId,
        error: err.message,
      });
    } finally {
      ticking = false;
      if (!activeTaskId) {
        void pumpQueue();
      }
    }
  }

  // ─── External Operations (`send`, `status`, `output`, `cancel`, `summary`) ─

  async function sendTask({ project, prompt, title = '', model = '' }, caller = {}) {
    ensureTasksLoaded();
    const cleanPrompt = String(prompt || '').trim();
    if (!cleanPrompt) {
      throw new AgentError('INVALID_ARGS', '任务提示词 (--prompt) 不能为空');
    }

    const proj = projectManager.findProjectByName(project);
    if (!proj) {
      throw new AgentError('PROJECT_NOT_FOUND', `未找到名为 "${project}" 的反重力项目`);
    }
    if (!proj.existsOnDisk || !fs.existsSync(proj.path)) {
      throw new AgentError('PROJECT_NOT_FOUND', `项目目录不存在: ${proj.path}`);
    }

    // Fail-fast preflight check if Antigravity is currently unreachable/logged-out when idle:
    // Ensures auth/login errors are surfaced immediately on `task send` as well as during execution!
    if (!activeTaskId) {
      await driver.ensureReady();
    }

    const nowMs = Date.now();
    const nowIso = new Date(nowMs).toISOString();
    const taskId = `task_${nowMs.toString(36)}_${crypto.randomBytes(4).toString('hex')}`;
    const cleanTitle =
      String(title || '').trim() ||
      `[Agent] ${cleanPrompt.replace(/\s+/g, ' ').slice(0, 48)}`;

    const record = {
      taskId,
      projectId: proj.projectId || null,
      projectName: proj.name,
      projectPath: proj.path,
      title: cleanTitle,
      prompt: cleanPrompt,
      model: String(model || '').trim(),
      callerId: caller.callerId || 'agent_caller',
      status: 'queued',
      conversationId: null,
      stepCount: 0,
      createdAt: nowIso,
      createdAtMs: nowMs,
      startedAt: null,
      finishedAt: null,
      updatedAt: nowIso,
      error: null,
      warning: null,
      output: null,
    };

    tasks.set(taskId, record);
    saveTasksToDisk();

    // Kick queue asynchronously without blocking the caller!
    setImmediate(() => {
      void pumpQueue();
    });

    const queuePosition = computeQueuePosition(taskId);
    return {
      taskId,
      project: record.projectName,
      projectPath: record.projectPath,
      status: record.status,
      queuePosition: queuePosition ?? 0,
      activeTaskId,
      createdAt: record.createdAt,
    };
  }

  /**
   * Lists persisted tasks sorted newest-first, optionally filtered by project name.
   */
  function listTasks(rawParams = {}) {
    ensureTasksLoaded();
    const { project = '', limit } =
      rawParams && typeof rawParams === 'object' ? rawParams : {};

    if (project !== undefined && project !== null && typeof project !== 'string') {
      throw new AgentError('INVALID_ARGS', '参数 --project 必须是字符串');
    }

    const effectiveLimit = parseListLimit(limit);
    const projectFilter = typeof project === 'string' ? project.trim() : '';
    const projectCmp = projectFilter.toLowerCase();

    const matched = [...tasks.values()].filter((t) => {
      if (!projectCmp) return true;
      return String(t.projectName || '').toLowerCase() === projectCmp;
    });

    matched.sort((a, b) => getCreatedTimestampMs(b) - getCreatedTimestampMs(a));

    const items = matched.slice(0, effectiveLimit).map((t) => ({
      taskId: t.taskId,
      id: t.taskId,
      project: t.projectName,
      projectPath: t.projectPath,
      title: t.title || '',
      status: t.status,
      createdAt: t.createdAt,
      startedAt: t.startedAt || null,
      finishedAt: t.finishedAt || null,
      updatedAt: t.updatedAt || t.createdAt,
    }));

    return {
      total: items.length,
      totalMatched: matched.length,
      limit: effectiveLimit,
      project: projectFilter || null,
      tasks: items,
    };
  }

  function getTaskStatus({ id }) {
    ensureTasksLoaded();
    const taskId = String(id || '').trim();
    if (!taskId) {
      throw new AgentError('INVALID_ARGS', '必须提供任务 ID (--id)');
    }
    const task = tasks.get(taskId);
    if (!task) {
      throw new AgentError('TASK_NOT_FOUND', `未找到任务: ${taskId}`);
    }

    let liveReplyPreview = '';
    if ((task.status === 'running' || task.status === 'waiting_approval') && task.conversationId) {
      const tr = driver.parseConversationTranscript(task.conversationId);
      task.stepCount = tr.totalSteps || task.stepCount || 0;
      liveReplyPreview = tr.replyText ? tr.replyText.slice(-300) : '';
    } else if (task.output?.replyText) {
      liveReplyPreview = task.output.replyText.slice(-300);
    }

    return {
      taskId: task.taskId,
      project: task.projectName,
      projectPath: task.projectPath,
      conversationId: task.conversationId,
      status: task.status,
      queuePosition: task.status === 'queued' ? computeQueuePosition(task.taskId) : null,
      stepCount: task.stepCount || 0,
      replyPreview: liveReplyPreview,
      createdAt: task.createdAt,
      startedAt: task.startedAt,
      finishedAt: task.finishedAt,
      updatedAt: task.updatedAt,
      warning: task.warning || null,
      error: task.error || null,
    };
  }

  function getTaskOutput({ id }) {
    ensureTasksLoaded();
    const taskId = String(id || '').trim();
    if (!taskId) {
      throw new AgentError('INVALID_ARGS', '必须提供任务 ID (--id)');
    }
    const task = tasks.get(taskId);
    if (!task) {
      throw new AgentError('TASK_NOT_FOUND', `未找到任务: ${taskId}`);
    }

    // If still running, return live partial transcript + live workspace diff without mutating terminal output
    if (task.status === 'running' || task.status === 'waiting_approval') {
      const tr = task.conversationId
        ? driver.parseConversationTranscript(task.conversationId)
        : null;
      const beforeMap = deserializeSnapshot(task.preSnapshot || {});
      const afterMap = fs.existsSync(task.projectPath)
        ? snapshotWorkspace(task.projectPath)
        : new Map();
      const liveDiff = diffWorkspaceSnapshots(task.projectPath, beforeMap, afterMap);

      return {
        taskId: task.taskId,
        project: task.projectName,
        projectPath: task.projectPath,
        conversationId: task.conversationId,
        status: task.status,
        isFinal: false,
        replyText: tr?.replyText || '',
        messages: tr?.messages || [],
        toolActions: tr?.toolActions || [],
        filesChanged: liveDiff,
        error: task.error || null,
      };
    }

    const out = task.output || {
      replyText: '',
      messages: [],
      toolActions: [],
      filesChanged: [],
      harvestedAt: null,
    };

    return {
      taskId: task.taskId,
      project: task.projectName,
      projectPath: task.projectPath,
      conversationId: task.conversationId,
      status: task.status,
      isFinal: task.status !== 'queued',
      replyText: out.replyText,
      messages: out.messages,
      toolActions: out.toolActions || [],
      filesChanged: out.filesChanged,
      harvestedAt: out.harvestedAt,
      error: task.error || null,
    };
  }

  async function cancelTask({ id }, caller = {}) {
    ensureTasksLoaded();
    const taskId = String(id || '').trim();
    if (!taskId) {
      throw new AgentError('INVALID_ARGS', '必须提供任务 ID (--id)');
    }
    const task = tasks.get(taskId);
    if (!task) {
      throw new AgentError('TASK_NOT_FOUND', `未找到任务: ${taskId}`);
    }

    if (task.status === 'completed' || task.status === 'failed' || task.status === 'cancelled') {
      return {
        taskId: task.taskId,
        previousStatus: task.status,
        status: task.status,
        cancelled: false,
        note: `任务已处于终态 (${task.status})，无需取消`,
      };
    }

    const previousStatus = task.status;
    let cancelRpcResult = null;
    if (task.conversationId) {
      cancelRpcResult = await driver.cancelCascadeTask(task.conversationId);
    }

    task.status = 'cancelled';
    task.finishedAt = new Date().toISOString();
    task.updatedAt = task.finishedAt;
    task.error = {
      code: 'TASK_CANCELLED',
      message: `任务已被调用方 (${caller.callerId || 'caller'}) 取消`,
    };
    if (previousStatus === 'running' || previousStatus === 'waiting_approval') {
      harvestOutputsForTask(task);
    } else {
      delete task.preSnapshot;
    }

    if (activeTaskId === task.taskId) {
      activeTaskId = null;
    }
    saveTasksToDisk();
    setImmediate(() => {
      void pumpQueue();
    });

    return {
      taskId: task.taskId,
      previousStatus,
      status: 'cancelled',
      cancelled: true,
      cancelledAt: task.finishedAt,
      cancelRpcResult,
    };
  }

  function getQueueSummary() {
    ensureTasksLoaded();
    const queued = getQueuedTasksSorted();
    let completedCount = 0;
    let failedCount = 0;
    let cancelledCount = 0;
    for (const t of tasks.values()) {
      if (t.status === 'completed') completedCount += 1;
      else if (t.status === 'failed') failedCount += 1;
      else if (t.status === 'cancelled') cancelledCount += 1;
    }
    return {
      activeTaskId,
      queuedCount: queued.length,
      queuedTaskIds: queued.map((t) => t.taskId),
      totalPersistedTasks: tasks.size,
      completedCount,
      failedCount,
      cancelledCount,
    };
  }

  return {
    reconcileOnStartup,
    stop,
    getActiveTaskForProjectPath,
    sendTask,
    listTasks,
    getTaskStatus,
    getTaskOutput,
    cancelTask,
    getQueueSummary,
  };
}
