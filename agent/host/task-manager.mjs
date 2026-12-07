/**
 * Persistent Single-Concurrency Task Engine (`tasks.json`)
 *
 * Guarantees:
 *   1. All task dispatch (`task.send`) is strictly non-blocking — returns `taskId` immediately.
 *   2. Strict single concurrency (`maxConcurrent = 1`) in Antigravity; additional tasks queue FIFO.
 *   3. Full state, snapshots, replies, pending `ask_question` prompts, answer audit history, and
 *      changed-file manifests are persisted atomically to disk (`<dataDir>/tasks.json`) so status
 *      & outputs survive disconnects and host reboots.
 *   4. On service startup, reconciles any task that was `running`, `waiting_input`, or
 *      `waiting_approval` before restart against live Antigravity Hub RPCs + `transcript.jsonl`,
 *      then resumes monitoring or draining queued tasks without disrupting in-flight work.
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
  validateLeadingSlashCommands,
  buildStructuredCascadeItems,
} from './antigravity-driver.mjs';

const POLL_INTERVAL_MS = 1200;
const IDLE_CONFIRM_POLLS = 2; // require 2 consecutive idle+complete polls to avoid mid-step blips
const SILENT_IDLE_ABORT_POLLS = 6; // if idle with 0 model replies > ~8s after running/dispatch, fail truthfully
const TM_GUARD_HOLD_ESCAPE_POLLS = 20; // safety fallback when mock/custom driver omits guardEscapeTriggered

const TERMINAL_TASK_STATUSES = new Set(['completed', 'failed', 'cancelled']);
const ACTIVE_MONITORED_STATUSES = new Set(['running', 'waiting_approval', 'waiting_input']);

export function createTaskManager({
  dataDir,
  driver,
  projectManager,
  audit,
  maxTaskRuntimeMs = 2 * 60 * 60 * 1000,
  getAutoAnswerRecommendedMinutes = () => 0,
  pollIntervalMs = POLL_INTERVAL_MS,
}) {
  const tasksFilePath = path.join(dataDir, 'tasks.json');
  fs.mkdirSync(dataDir, { recursive: true });

  const effectivePollIntervalMs =
    Number.isFinite(Number(pollIntervalMs)) && Number(pollIntervalMs) >= 20
      ? Number(pollIntervalMs)
      : POLL_INTERVAL_MS;

  // taskId -> taskRecord
  const tasks = new Map();
  // Per-task mutex preventing races between timeout auto-answer and manual `task.answer`
  const answeringTaskIds = new Set();
  let tasksLoadedFromDisk = false;
  let activeTaskId = null;
  let pollTimer = null;
  let pumpRunning = false;

  function resolveConfiguredAutoAnswerMinutes() {
    try {
      const raw =
        typeof getAutoAnswerRecommendedMinutes === 'function'
          ? getAutoAnswerRecommendedMinutes()
          : getAutoAnswerRecommendedMinutes;
      const num = Number(raw);
      return Number.isFinite(num) && num >= 0 ? num : 0;
    } catch {
      return 0;
    }
  }

  function getEffectiveAutoAnswerMinutes(task) {
    if (
      task &&
      task.autoAnswerMinutes !== null &&
      task.autoAnswerMinutes !== undefined &&
      typeof task.autoAnswerMinutes !== 'boolean'
    ) {
      const num = Number(task.autoAnswerMinutes);
      if (Number.isFinite(num) && num >= 0) {
        return num;
      }
    }
    return resolveConfiguredAutoAnswerMinutes();
  }

  function parseOptionalAutoAnswerMinutes(rawValue) {
    if (rawValue === undefined || rawValue === null) {
      return null;
    }
    if (typeof rawValue === 'boolean') {
      throw new AgentError(
        'INVALID_ARGS',
        '--auto-answer-minutes 必须是大于等于 0 的有限数字'
      );
    }
    if (typeof rawValue === 'string' && rawValue.trim() === '') {
      throw new AgentError(
        'INVALID_ARGS',
        '--auto-answer-minutes 必须是大于等于 0 的有限数字'
      );
    }
    const parsed = typeof rawValue === 'number' ? rawValue : Number(rawValue);
    if (!Number.isFinite(parsed) || parsed < 0) {
      throw new AgentError(
        'INVALID_ARGS',
        '--auto-answer-minutes 必须是大于等于 0 的有限数字'
      );
    }
    return parsed;
  }

  function normalizeTaskAnswerMeta(task, existingOutput = null) {
    const rawHistory = Array.isArray(task?.answerHistory)
      ? task.answerHistory
      : Array.isArray(existingOutput?.answerHistory)
        ? existingOutput.answerHistory
        : [];
    const answerHistory = [...rawHistory];
    const autoAnsweredCount =
      answerHistory.length > 0
        ? answerHistory.filter((entry) => Boolean(entry?.autoAnswered)).length
        : Number.isInteger(existingOutput?.autoAnsweredCount) && existingOutput.autoAnsweredCount >= 0
          ? existingOutput.autoAnsweredCount
          : 0;
    const autoAnswered = autoAnsweredCount > 0 || Boolean(existingOutput?.autoAnswered);
    return {
      autoAnswered,
      autoAnsweredCount,
      answerHistory,
    };
  }

  function mergeActivatedCommands(...commandLists) {
    const merged = [];
    const seenCanonical = new Set();
    for (const list of commandLists) {
      if (!Array.isArray(list)) continue;
      for (const rawItem of list) {
        if (typeof rawItem !== 'string') continue;
        const tok = rawItem.trim();
        if (!tok) continue;
        const canonical = tok.replace(/^[/\$]+/, '').toLowerCase();
        if (!canonical || seenCanonical.has(canonical)) continue;
        seenCanonical.add(canonical);
        merged.push(tok);
      }
    }
    return merged;
  }

  function resolveTaskActivatedCommands(task, existingOutput = null, transcript = null) {
    return mergeActivatedCommands(
      task?.activatedCommands,
      existingOutput?.activatedCommands,
      transcript?.activatedCommands
    );
  }

  function resolveTaskSwarmState(task, existingOutput = null, liveSwarmState = undefined) {
    if (liveSwarmState && typeof liveSwarmState === 'object') {
      return liveSwarmState;
    }
    if (task?.conversationId && typeof driver?.inspectSwarmArtifacts === 'function') {
      try {
        const inspected = driver.inspectSwarmArtifacts(task.conversationId);
        if (inspected && typeof inspected === 'object') {
          return inspected;
        }
      } catch {
        /* ignore transient read race */
      }
    }
    if (task?.swarmState && typeof task.swarmState === 'object') {
      return task.swarmState;
    }
    if (existingOutput?.swarmState && typeof existingOutput.swarmState === 'object') {
      return existingOutput.swarmState;
    }
    return null;
  }

  function resolveTaskGoalState(
    task,
    existingOutput = null,
    transcript = null,
    liveGoalState = undefined
  ) {
    if (liveGoalState && typeof liveGoalState === 'object') {
      return liveGoalState;
    }
    const trGoal = transcript?.goalState && typeof transcript.goalState === 'object'
      ? transcript.goalState
      : null;
    const taskGoal = task?.goalState && typeof task.goalState === 'object'
      ? task.goalState
      : null;
    if (trGoal && (trGoal.completed || trGoal.cancelled)) {
      return trGoal;
    }
    if (taskGoal && (taskGoal.completed || taskGoal.cancelled)) {
      return taskGoal;
    }
    if (trGoal) {
      return trGoal;
    }
    if (taskGoal) {
      return taskGoal;
    }
    if (existingOutput?.goalState && typeof existingOutput.goalState === 'object') {
      return existingOutput.goalState;
    }
    return null;
  }

  function syncTaskStructuredStateFromInspection(task, insp) {
    if (!task || !insp || typeof insp !== 'object') return;
    const tr = insp.transcript || null;
    task.activatedCommands = mergeActivatedCommands(
      task.activatedCommands,
      tr?.activatedCommands
    );
    if (insp.swarmState && typeof insp.swarmState === 'object') {
      task.swarmState = insp.swarmState;
    } else if (task.swarmState === undefined) {
      task.swarmState = null;
    }
    if (insp.goalState && typeof insp.goalState === 'object') {
      task.goalState = insp.goalState;
    } else if (tr?.goalState && typeof tr.goalState === 'object') {
      task.goalState = tr.goalState;
    } else if (task.goalState === undefined) {
      task.goalState = null;
    }
  }

  function isStructuredRunStillGuarded(task, insp) {
    if (!insp || insp.guardEscapeTriggered) {
      if (task) {
        delete task._tmGuardHoldCount;
        delete task._tmGuardFingerprint;
      }
      return false;
    }
    const sw = insp.swarmState ?? task?.swarmState ?? null;
    const gl = insp.goalState ?? insp.transcript?.goalState ?? task?.goalState ?? null;
    const hasWakeup = Boolean(insp.transcript?.hasPendingSystemWakeup);

    const swarmBusy = Boolean(
      sw &&
        typeof sw === 'object' &&
        (sw.isBusy ||
          (sw.active && !sw.hasDonePost && Number(sw.activeWorkerCount || 0) > 0) ||
          sw.coordinatorUnreadWakeup)
    );
    const goalBusy = Boolean(
      gl &&
        typeof gl === 'object' &&
        gl.active &&
        !gl.completed &&
        !gl.cancelled
    );

    if (!swarmBusy && !goalBusy && !hasWakeup) {
      if (task) {
        delete task._tmGuardHoldCount;
        delete task._tmGuardFingerprint;
      }
      return false;
    }

    if (!task) return true;

    const fp = [
      insp.stepCount ?? task.stepCount ?? 0,
      sw?.latestBoardSeq ?? 0,
      sw?.activeWorkerCount ?? 0,
      sw?.totalWorkerTranscriptLines ?? 0,
      gl?.continuationCount ?? 0,
    ].join(':');

    if (task._tmGuardFingerprint === fp) {
      task._tmGuardHoldCount = (task._tmGuardHoldCount || 0) + 1;
    } else {
      task._tmGuardFingerprint = fp;
      task._tmGuardHoldCount = 1;
    }

    return task._tmGuardHoldCount < TM_GUARD_HOLD_ESCAPE_POLLS;
  }

  function mergeChangedFileManifests(previousChanges, nextChanges) {
    const byPath = new Map();
    for (const item of Array.isArray(previousChanges) ? previousChanges : []) {
      if (item && typeof item.path === 'string') {
        byPath.set(item.path, item);
      }
    }
    for (const item of Array.isArray(nextChanges) ? nextChanges : []) {
      if (item && typeof item.path === 'string') {
        byPath.set(item.path, item);
      }
    }
    return [...byPath.values()].sort((a, b) => a.path.localeCompare(b.path));
  }

  function enrichPendingQuestion(pendingQuestion, sinceMs, sinceIso, effMin) {
    if (!pendingQuestion || typeof pendingQuestion !== 'object') return null;

    const rawQuestions = Array.isArray(pendingQuestion.questions) ? pendingQuestion.questions : [];
    const questions = rawQuestions.map((q, qIdx) => {
      const rawOptions = Array.isArray(q?.options) ? q.options : [];
      const options = rawOptions.map((opt, oIdx) => {
        if (typeof opt === 'string') {
          const isRecommended =
            /^\s*\(recommended\)|\(recommended\)\s*$/i.test(opt) || /\(recommended\)/i.test(opt);
          const cleanLabel =
            opt
              .replace(/^\s*\(recommended\)\s*[:\-–—]?\s*/i, '')
              .replace(/\s*\(recommended\)\s*$/i, '')
              .trim() || opt.trim();
          return {
            index: oIdx + 1,
            id: String(oIdx + 1),
            title: cleanLabel,
            description: '',
            label: cleanLabel,
            rawText: opt,
            isRecommended,
          };
        }

        const oneBased = Number.isInteger(opt?.index)
          ? opt.index
          : Number.isInteger(opt?.number)
            ? opt.number
            : oIdx + 1;
        const rawText = String(
          opt?.rawText ?? opt?.rawValue ?? opt?.text ?? opt?.label ?? opt?.title ?? ''
        );
        const label = String(opt?.label ?? opt?.title ?? rawText);
        const title = String(opt?.title ?? label);
        const description = String(opt?.description ?? '');
        const isRecommended = Boolean(
          opt?.isRecommended ??
            (/^\s*\(recommended\)|\(recommended\)\s*$/i.test(rawText) ||
              /\(recommended\)/i.test(rawText))
        );

        return {
          ...opt,
          index: oneBased,
          id: String(opt?.id ?? oneBased),
          title,
          description,
          label,
          rawText,
          isRecommended,
        };
      });

      const recFromOptions = options.find((o) => o.isRecommended)?.index ?? null;
      const recommendedOption =
        q?.recommendedOption !== undefined && q?.recommendedOption !== null
          ? Number(q.recommendedOption)
          : recFromOptions;

      return {
        ...q,
        questionIndex: Number.isInteger(q?.questionIndex) ? q.questionIndex : qIdx,
        question: String(q?.question ?? ''),
        isMultiSelect: Boolean(q?.isMultiSelect),
        allowFreeText: q?.allowFreeText !== undefined ? Boolean(q.allowFreeText) : true,
        recommendedOption:
          Number.isInteger(recommendedOption) &&
          recommendedOption >= 1 &&
          recommendedOption <= options.length
            ? recommendedOption
            : recFromOptions,
        options,
      };
    });

    const fallbackQuestionId =
      pendingQuestion.questionId ||
      `traj_${pendingQuestion.trajectoryId || 'unknown'}_step_${pendingQuestion.stepIndex ?? 0}`;

    return {
      ...pendingQuestion,
      questionId: String(fallbackQuestionId),
      trajectoryId:
        pendingQuestion.trajectoryId !== undefined && pendingQuestion.trajectoryId !== null
          ? String(pendingQuestion.trajectoryId)
          : '',
      stepIndex: Number.isInteger(pendingQuestion.stepIndex) ? pendingQuestion.stepIndex : 0,
      toolCallId: pendingQuestion.toolCallId ? String(pendingQuestion.toolCallId) : null,
      allowFreeText:
        pendingQuestion.allowFreeText !== undefined
          ? Boolean(pendingQuestion.allowFreeText)
          : true,
      questions,
      detectedAt: sinceIso,
      autoAnswerMinutes: effMin,
      autoAnswerAt: effMin > 0 ? new Date(sinceMs + effMin * 60_000).toISOString() : null,
    };
  }

  function clearTaskWaitingInputFields(task) {
    if (!task) return;
    task.pendingQuestion = null;
    task.waitingInputSince = null;
    task.waitingInputSinceMs = null;
  }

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
        (t.status === 'running' ||
          t.status === 'queued' ||
          t.status === 'waiting_approval' ||
          t.status === 'waiting_input') &&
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

  function harvestOutputsForTask(task, transcript = null, inspMeta = null) {
    const tr =
      transcript ||
      (task.conversationId ? driver.parseConversationTranscript(task.conversationId) : null);
    const beforeMap = deserializeSnapshot(task.preSnapshot || {});
    const afterMap = fs.existsSync(task.projectPath)
      ? snapshotWorkspace(task.projectPath)
      : new Map();
    const currentDiff = diffWorkspaceSnapshots(task.projectPath, beforeMap, afterMap);
    const filesChanged = Array.isArray(task._priorFilesChanged)
      ? mergeChangedFileManifests(task._priorFilesChanged, currentDiff)
      : currentDiff;
    const answerMeta = normalizeTaskAnswerMeta(task, task.output);
    const activatedCommands = resolveTaskActivatedCommands(task, task.output, tr);
    const swarmState = resolveTaskSwarmState(task, task.output, inspMeta?.swarmState);
    const goalState = resolveTaskGoalState(task, task.output, tr, inspMeta?.goalState);

    task.activatedCommands = activatedCommands;
    task.swarmState = swarmState;
    task.goalState = goalState;

    task.output = {
      replyText: tr?.replyText || '',
      messages: tr?.messages || [],
      toolActions: tr?.toolActions || [],
      filesChanged,
      harvestedAt: new Date().toISOString(),
      activatedCommands,
      swarmState,
      goalState,
      autoAnswered: answerMeta.autoAnswered,
      autoAnsweredCount: answerMeta.autoAnsweredCount,
      answerHistory: answerMeta.answerHistory,
    };
    // Drop heavy preSnapshot and clear transient waiting_input fields once terminal output is harvested
    if (TERMINAL_TASK_STATUSES.has(task.status)) {
      clearTaskWaitingInputFields(task);
      delete task.preSnapshot;
      delete task._priorFilesChanged;
      delete task._tmGuardHoldCount;
      delete task._tmGuardFingerprint;
    }
  }

  async function reconcileOnStartup() {
    loadTasksFromDisk(!activeTaskId && !pumpRunning);
    let resumedActive = null;

    for (const task of tasks.values()) {
      if (ACTIVE_MONITORED_STATUSES.has(task.status)) {
        if (!task.conversationId) {
          // Crashed before StartCascade completed -> mark failed truthfully
          task.status = 'failed';
          clearTaskWaitingInputFields(task);
          task.finishedAt = new Date().toISOString();
          task.updatedAt = task.finishedAt;
          task.error = {
            code: 'TASK_FAILED',
            message: '本机重启或服务中断时任务尚未完成投递',
          };
          saveTasksToDisk();
          continue;
        }

        // Check whether Antigravity finished, is waiting for input/approval, or is still running!
        try {
          const insp = await driver.inspectTaskConversation(task.conversationId);
          syncTaskStructuredStateFromInspection(task, insp);
          if (insp.phase === 'completed_candidate' && !isStructuredRunStillGuarded(task, insp)) {
            task.status = 'completed';
            task.warning = null;
            clearTaskWaitingInputFields(task);
            task.stepCount = insp.stepCount || task.stepCount || 0;
            task.finishedAt = new Date().toISOString();
            task.updatedAt = task.finishedAt;
            harvestOutputsForTask(task, insp.transcript, insp);
            saveTasksToDisk();
            audit?.info('Reconciled pre-restart active task as completed', { taskId: task.taskId });
          } else if (insp.phase === 'error') {
            task.status = 'failed';
            clearTaskWaitingInputFields(task);
            task.finishedAt = new Date().toISOString();
            task.updatedAt = task.finishedAt;
            task.error = {
              code: insp.errorCode || 'ANTIGRAVITY_TASK_ERROR',
              message: insp.errorMessage || 'Antigravity 执行报错',
            };
            harvestOutputsForTask(task, insp.transcript, insp);
            saveTasksToDisk();
          } else if (!resumedActive) {
            const nowMs = Date.now();
            const nowIso = new Date(nowMs).toISOString();
            if (insp.phase === 'waiting_input' && insp.pendingQuestion) {
              const effMin = getEffectiveAutoAnswerMinutes(task);
              const normalizedPreview = enrichPendingQuestion(
                insp.pendingQuestion,
                nowMs,
                nowIso,
                effMin
              );
              const isSameQuestion =
                Boolean(task.pendingQuestion?.questionId) &&
                task.pendingQuestion.questionId === normalizedPreview.questionId;
              const sinceMs =
                isSameQuestion && Number.isFinite(task.waitingInputSinceMs)
                  ? task.waitingInputSinceMs
                  : nowMs;
              const sinceIso =
                isSameQuestion && task.waitingInputSince
                  ? task.waitingInputSince
                  : new Date(sinceMs).toISOString();
              task.status = 'waiting_input';
              task.stepCount = insp.stepCount ?? task.stepCount ?? 0;
              task.waitingInputSinceMs = sinceMs;
              task.waitingInputSince = sinceIso;
              task.pendingQuestion = enrichPendingQuestion(
                insp.pendingQuestion,
                sinceMs,
                sinceIso,
                effMin
              );
              if (!isSameQuestion) {
                task.warning = null;
              }
              task.updatedAt = nowIso;
              saveTasksToDisk();
            } else if (insp.phase === 'waiting_approval') {
              task.status = 'waiting_approval';
              task.stepCount = insp.stepCount ?? task.stepCount ?? 0;
              clearTaskWaitingInputFields(task);
              task.warning = {
                code: 'ANTIGRAVITY_MODAL_BLOCKED',
                message: insp.errorMessage,
              };
              task.updatedAt = nowIso;
              saveTasksToDisk();
            } else if (task.status !== 'running' || task.pendingQuestion) {
              task.status = 'running';
              task.stepCount = insp.stepCount ?? task.stepCount ?? 0;
              clearTaskWaitingInputFields(task);
              task.warning = null;
              task.updatedAt = nowIso;
              saveTasksToDisk();
            }
            resumedActive = task;
          } else {
            task.status = 'failed';
            clearTaskWaitingInputFields(task);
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
          clearTaskWaitingInputFields(task);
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
        status: resumedActive.status,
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
    }, effectivePollIntervalMs);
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
      next.activatedCommands = mergeActivatedCommands(
        next.activatedCommands,
        started.activatedCommands
      );
      if (started.hasSwarm) {
        next._hasSwarm = true;
      }
      if (started.hasGoal) {
        next._hasGoal = true;
        if (!next.goalState) {
          next.goalState = {
            active: true,
            state: 'STATE_ACTIVE',
            completed: false,
            cancelled: false,
            markerFound: false,
            marker: null,
            continuationCount: 0,
          };
        }
      }
      next.updatedAt = new Date().toISOString();
      saveTasksToDisk();
      startPollLoop();
      audit?.info('Dispatched task to Antigravity Hub', {
        taskId: next.taskId,
        project: next.projectName,
        conversationId: next.conversationId,
      });
    } catch (err) {
      const code = err instanceof AgentError ? err.code : 'TASK_FAILED';
      next.status = 'failed';
      clearTaskWaitingInputFields(next);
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

  // ─── `ask_question` Validation & Submission Helpers ────────────────────────

  function parseQuestionIndexParam(rawQIdx, totalQuestions) {
    if (rawQIdx === undefined || rawQIdx === null) {
      return 0;
    }
    if (typeof rawQIdx === 'boolean' || (typeof rawQIdx === 'string' && rawQIdx.trim() === '')) {
      throw new AgentError(
        'INVALID_ARGS',
        `questionIndex 必须是 0..${Math.max(0, totalQuestions - 1)} 的整数`
      );
    }
    const qIdx = typeof rawQIdx === 'number' ? rawQIdx : Number(rawQIdx);
    if (!Number.isInteger(qIdx) || qIdx < 0 || qIdx >= totalQuestions) {
      throw new AgentError(
        'INVALID_ARGS',
        `questionIndex (${rawQIdx}) 超出有效范围 (0..${Math.max(0, totalQuestions - 1)})`
      );
    }
    return qIdx;
  }

  function parseOptionNumbersList(rawOption, q, qIdx) {
    const qOptions = Array.isArray(q?.options) ? q.options : [];
    if (qOptions.length === 0) {
      throw new AgentError(
        'INVALID_ARGS',
        `问题 #${qIdx} 没有可选预设选项，请使用 --text 提交自由文本回答`
      );
    }

    let rawItems;
    if (typeof rawOption === 'number') {
      rawItems = [rawOption];
    } else if (typeof rawOption === 'string') {
      const trimmed = rawOption.trim();
      if (!trimmed) {
        throw new AgentError('INVALID_ARGS', '--option 不能为空');
      }
      rawItems = trimmed.split(',').map((part) => part.trim());
    } else if (Array.isArray(rawOption)) {
      if (rawOption.length === 0) {
        throw new AgentError('INVALID_ARGS', '--option 选项列表不能为空');
      }
      rawItems = rawOption;
    } else {
      throw new AgentError(
        'INVALID_ARGS',
        `--option 必须是 1..${qOptions.length} 的正整数序号`
      );
    }

    const uniqueNumbers = [];
    for (const item of rawItems) {
      if (
        item === null ||
        item === undefined ||
        typeof item === 'boolean' ||
        (typeof item === 'string' && !/^-?\d+$/.test(item))
      ) {
        throw new AgentError(
          'INVALID_ARGS',
          `选项序号 "${item}" 无效，必须是 1..${qOptions.length} 的正整数`
        );
      }
      const num = typeof item === 'number' ? item : Number(item);
      if (!Number.isInteger(num) || num < 1 || num > qOptions.length) {
        throw new AgentError(
          'INVALID_ARGS',
          `选项序号 ${item} 超出有效范围 (1..${qOptions.length})`
        );
      }
      if (!uniqueNumbers.includes(num)) {
        uniqueNumbers.push(num);
      }
    }

    if (!q.isMultiSelect && uniqueNumbers.length > 1) {
      throw new AgentError(
        'INVALID_ARGS',
        `问题 #${qIdx} 为单选问题 (isMultiSelect=false)，不能同时选择多个选项`
      );
    }

    return uniqueNumbers;
  }

  function parseSelectedOptionIdsToNumbers(selectedOptionIds, q, qIdx) {
    if (!Array.isArray(selectedOptionIds) || selectedOptionIds.length === 0) {
      throw new AgentError('INVALID_ARGS', `问题 #${qIdx} 的 selectedOptionIds 必须是非空数组`);
    }
    const qOptions = Array.isArray(q?.options) ? q.options : [];
    const uniqueNumbers = [];
    for (const rawId of selectedOptionIds) {
      const idStr = String(rawId ?? '').trim();
      if (!idStr) {
        throw new AgentError('INVALID_ARGS', `问题 #${qIdx} 的 selectedOptionIds 包含空值`);
      }
      const matched = qOptions.find((o) => String(o.id) === idStr);
      if (!matched) {
        throw new AgentError(
          'INVALID_ARGS',
          `问题 #${qIdx} 不存在选项 ID "${idStr}" (可选范围: 1..${qOptions.length})`
        );
      }
      if (!uniqueNumbers.includes(matched.index)) {
        uniqueNumbers.push(matched.index);
      }
    }
    if (!q.isMultiSelect && uniqueNumbers.length > 1) {
      throw new AgentError(
        'INVALID_ARGS',
        `问题 #${qIdx} 为单选问题 (isMultiSelect=false)，不能同时选择多个选项`
      );
    }
    return uniqueNumbers;
  }

  function validateSingleQuestionEntry(q, qIdx, entry, { allowMultiSelectOptionWithText = false } = {}) {
    const rawSelectedIds = entry.selectedOptionIds;
    const rawOpt =
      entry.option !== undefined
        ? entry.option
        : entry.optionNumbers !== undefined
          ? entry.optionNumbers
          : entry.selectedOptionNumbers !== undefined
            ? entry.selectedOptionNumbers
            : entry.optionIndices !== undefined
              ? entry.optionIndices
              : entry.options;
    const rawText =
      entry.text !== undefined
        ? entry.text
        : entry.freeText !== undefined
          ? entry.freeText
          : entry.writeInResponse;

    const hasSelectedIds = rawSelectedIds !== undefined && rawSelectedIds !== null;
    const hasOption = (rawOpt !== undefined && rawOpt !== null) || hasSelectedIds;
    const hasText = rawText !== undefined && rawText !== null;

    if (!hasOption && !hasText) {
      throw new AgentError(
        'INVALID_ARGS',
        `问题 #${qIdx} 必须提供 --option <序号> 或 --text <自由文本>`
      );
    }

    const canCombineOptionAndText = Boolean(allowMultiSelectOptionWithText && q.isMultiSelect);
    if (hasOption && hasText && !canCombineOptionAndText) {
      throw new AgentError(
        'INVALID_ARGS',
        `问题 #${qIdx} 不能同时提供 --option 和 --text，请二选一`
      );
    }

    let selectedOptionNumbers = [];
    if (hasOption) {
      selectedOptionNumbers = hasSelectedIds
        ? parseSelectedOptionIdsToNumbers(rawSelectedIds, q, qIdx)
        : parseOptionNumbersList(rawOpt, q, qIdx);
    }

    let cleanText = '';
    if (hasText) {
      if (typeof rawText !== 'string') {
        throw new AgentError('INVALID_ARGS', `问题 #${qIdx} 的自由文本回答 (--text) 必须是字符串`);
      }
      cleanText = rawText.trim();
      if (!cleanText && !hasOption) {
        throw new AgentError('INVALID_ARGS', `问题 #${qIdx} 的自由文本回答 (--text) 不能为空`);
      }
      if (!cleanText && hasOption && entry.text !== undefined) {
        throw new AgentError('INVALID_ARGS', `问题 #${qIdx} 的自由文本回答 (--text) 不能为空`);
      }
      if (cleanText && q.allowFreeText === false) {
        throw new AgentError('INVALID_ARGS', `问题 #${qIdx} 不允许自由文本回答`);
      }
    }

    const qOptions = Array.isArray(q?.options) ? q.options : [];
    const chosenOptions = selectedOptionNumbers.map((num) => qOptions[num - 1]).filter(Boolean);
    const selectedOptionIds = chosenOptions.map((o) => String(o.id));
    const selectedOptionTitles = chosenOptions.map((o) => String(o.title || o.label || o.rawText));
    const selectedOptionLabels = chosenOptions.map((o) => String(o.label || o.title || o.rawText));

    const mode =
      selectedOptionNumbers.length > 0 && cleanText
        ? 'option_and_text'
        : selectedOptionNumbers.length > 0
          ? 'option'
          : 'text';

    const driverAnswer = {
      questionIndex: qIdx,
      mode,
      skipped: false,
      selectedOptionIds,
    };
    if (selectedOptionNumbers.length > 0) {
      driverAnswer.option =
        selectedOptionNumbers.length === 1 ? selectedOptionNumbers[0] : selectedOptionNumbers;
      driverAnswer.optionNumbers = selectedOptionNumbers;
    }
    if (cleanText) {
      driverAnswer.text = cleanText;
      driverAnswer.writeInResponse = cleanText;
    }

    return {
      driverAnswer,
      summary: {
        questionIndex: qIdx,
        question: String(q.question || ''),
        mode,
        selectedOptionNumbers,
        selectedOptionIds,
        selectedOptionTitles,
        selectedOptionLabels,
        freeText: cleanText || null,
      },
    };
  }

  function validateAndResolveAnswers(pendingQuestion, params) {
    const questions = Array.isArray(pendingQuestion?.questions) ? pendingQuestion.questions : [];
    if (questions.length === 0) {
      throw new AgentError('ANTIGRAVITY_RPC_ERROR', '待回答的 pendingQuestion 中不包含任何问题');
    }

    const hasAnswersArray = params.answers !== undefined && params.answers !== null;
    if (hasAnswersArray) {
      if (!Array.isArray(params.answers) || params.answers.length === 0) {
        throw new AgentError('INVALID_ARGS', '参数 answers 必须是非空数组');
      }
      if (
        params.option !== undefined ||
        params.optionNumbers !== undefined ||
        params.text !== undefined ||
        params.freeText !== undefined
      ) {
        throw new AgentError(
          'INVALID_ARGS',
          '提供 answers 数组时，不能同时传顶层 --option 或 --text 参数'
        );
      }

      const byIndex = new Map();
      params.answers.forEach((entry, idx) => {
        if (!entry || typeof entry !== 'object' || Array.isArray(entry)) {
          throw new AgentError('INVALID_ARGS', `answers[${idx}] 必须是对象`);
        }
        const rawQIdx =
          entry.questionIndex !== undefined
            ? entry.questionIndex
            : entry.question !== undefined
              ? entry.question
              : entry.index !== undefined
                ? entry.index
                : idx;
        const qIdx = parseQuestionIndexParam(rawQIdx, questions.length);
        if (byIndex.has(qIdx)) {
          throw new AgentError('INVALID_ARGS', `answers 数组中存在重复的 questionIndex: ${qIdx}`);
        }
        byIndex.set(qIdx, entry);
      });

      const driverAnswers = [];
      const nonSkippedSummaries = [];
      for (let qIdx = 0; qIdx < questions.length; qIdx++) {
        const entry = byIndex.get(qIdx);
        if (!entry || entry.skipped === true) {
          driverAnswers.push({ questionIndex: qIdx, skipped: true });
          continue;
        }
        const resolved = validateSingleQuestionEntry(questions[qIdx], qIdx, entry, {
          allowMultiSelectOptionWithText: true,
        });
        driverAnswers.push(resolved.driverAnswer);
        nonSkippedSummaries.push(resolved.summary);
      }

      if (nonSkippedSummaries.length === 0) {
        throw new AgentError('INVALID_ARGS', '至少需要回答一个问题，不能全部设为 skipped');
      }

      return { driverAnswers, nonSkippedSummaries };
    }

    // Single-question / top-level `--option` or `--text` (with optional `--question <idx>`, default 0)
    const rawQIdx =
      params.questionIndex !== undefined ? params.questionIndex : params.question;
    const targetQIdx = parseQuestionIndexParam(rawQIdx, questions.length);
    const resolved = validateSingleQuestionEntry(questions[targetQIdx], targetQIdx, params, {
      allowMultiSelectOptionWithText: false,
    });

    const driverAnswers = questions.map((_, idx) =>
      idx === targetQIdx ? resolved.driverAnswer : { questionIndex: idx, skipped: true }
    );

    return {
      driverAnswers,
      nonSkippedSummaries: [resolved.summary],
    };
  }

  function buildRecommendedAutoAnswerPlan(pendingQuestion) {
    const questions = Array.isArray(pendingQuestion?.questions) ? pendingQuestion.questions : [];
    if (questions.length === 0) return null;

    const driverAnswers = [];
    const nonSkippedSummaries = [];

    for (let qIdx = 0; qIdx < questions.length; qIdx++) {
      const q = questions[qIdx];
      const qOptions = Array.isArray(q?.options) ? q.options : [];
      if (qOptions.length === 0) {
        return null;
      }

      let selectedNumbers = [];
      if (q.isMultiSelect) {
        const recOpts = qOptions.filter((o) => Boolean(o.isRecommended));
        if (recOpts.length > 0) {
          selectedNumbers = recOpts.map((o) => o.index);
        } else if (
          Number.isInteger(q.recommendedOption) &&
          q.recommendedOption >= 1 &&
          q.recommendedOption <= qOptions.length
        ) {
          selectedNumbers = [q.recommendedOption];
        }
      } else {
        const recIndex =
          Number.isInteger(q.recommendedOption) &&
          q.recommendedOption >= 1 &&
          q.recommendedOption <= qOptions.length
            ? q.recommendedOption
            : (qOptions.find((o) => Boolean(o.isRecommended))?.index ?? null);
        if (recIndex !== null) {
          selectedNumbers = [recIndex];
        }
      }

      if (selectedNumbers.length === 0) {
        // Explicit safety rule: NEVER silently guess an unrecommended option!
        return null;
      }

      const chosenOptions = selectedNumbers.map((num) => qOptions[num - 1]).filter(Boolean);
      const selectedOptionIds = chosenOptions.map((o) => String(o.id));
      const selectedOptionTitles = chosenOptions.map((o) =>
        String(o.title || o.label || o.rawText)
      );
      const selectedOptionLabels = chosenOptions.map((o) =>
        String(o.label || o.title || o.rawText)
      );

      driverAnswers.push({
        questionIndex: qIdx,
        mode: 'option',
        option: selectedNumbers.length === 1 ? selectedNumbers[0] : selectedNumbers,
        optionNumbers: selectedNumbers,
        selectedOptionIds,
        skipped: false,
      });

      nonSkippedSummaries.push({
        questionIndex: qIdx,
        question: String(q.question || ''),
        mode: 'option',
        selectedOptionNumbers: selectedNumbers,
        selectedOptionIds,
        selectedOptionTitles,
        selectedOptionLabels,
        freeText: null,
      });
    }

    return { driverAnswers, nonSkippedSummaries };
  }

  function buildAnswerHistoryRecord({
    pendingQuestion,
    nonSkippedSummaries,
    answeredAt,
    waitedMs,
    configuredAutoAnswerMinutes,
    autoAnswered,
    answeredBy,
    selectionRule,
  }) {
    const primary = nonSkippedSummaries[0];
    return {
      answeredAt,
      questionId: pendingQuestion.questionId,
      trajectoryId: pendingQuestion.trajectoryId || null,
      stepIndex: pendingQuestion.stepIndex ?? null,
      questionIndex: primary.questionIndex,
      question: primary.question,
      mode: primary.mode,
      selectedOptionNumbers: primary.selectedOptionNumbers,
      selectedOptionIds: primary.selectedOptionIds,
      selectedOptionTitles: primary.selectedOptionTitles,
      selectedOptionLabels: primary.selectedOptionLabels,
      freeText: primary.freeText,
      autoAnswered: Boolean(autoAnswered),
      selectionRule,
      waitedMs,
      configuredAutoAnswerMinutes,
      answeredBy,
      answers: nonSkippedSummaries,
    };
  }

  // ─── Polling & Timeout Auto-Answer Loop ────────────────────────────────────

  let ticking = false;
  async function tickActiveTask() {
    if (ticking) return;
    if (!activeTaskId) {
      void pumpQueue();
      return;
    }
    const task = tasks.get(activeTaskId);
    if (!task || !ACTIVE_MONITORED_STATUSES.has(task.status)) {
      activeTaskId = null;
      void pumpQueue();
      return;
    }
    if (!task.conversationId || answeringTaskIds.has(task.taskId)) {
      // Still inside pumpQueue StartCascade RPC or actively submitting an answer
      return;
    }

    ticking = true;
    try {
      const elapsedMs = Date.now() - (task.startedAtMs || Date.now());
      if (elapsedMs > maxTaskRuntimeMs) {
        await driver.cancelCascadeTask(task.conversationId).catch(() => {});
        task.status = 'failed';
        clearTaskWaitingInputFields(task);
        task.warning = null;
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
      if (answeringTaskIds.has(task.taskId) || TERMINAL_TASK_STATUSES.has(task.status)) {
        return;
      }

      syncTaskStructuredStateFromInspection(task, insp);
      task.stepCount = insp.stepCount ?? task.stepCount ?? 0;
      task.updatedAt = new Date().toISOString();

      if (insp.phase === 'error') {
        task.status = 'failed';
        clearTaskWaitingInputFields(task);
        task.warning = null;
        task.finishedAt = new Date().toISOString();
        task.updatedAt = task.finishedAt;
        task.error = {
          code: insp.errorCode || 'ANTIGRAVITY_TASK_ERROR',
          message: insp.errorMessage || 'Antigravity 执行出错',
        };
        harvestOutputsForTask(task, insp.transcript, insp);
        activeTaskId = null;
        saveTasksToDisk();
        audit?.warn('Task finished with error', { taskId: task.taskId, error: task.error });
        return;
      }

      if (insp.phase === 'waiting_input' && insp.pendingQuestion) {
        task._idleConfirmCount = 0;
        task._silentIdleCount = 0;

        const nowMs = Date.now();
        const nowIso = new Date(nowMs).toISOString();
        const effMin = getEffectiveAutoAnswerMinutes(task);
        const incomingPreview = enrichPendingQuestion(
          insp.pendingQuestion,
          nowMs,
          nowIso,
          effMin
        );
        const isNewOrChangedQuestion =
          task.status !== 'waiting_input' ||
          !task.pendingQuestion ||
          task.pendingQuestion.questionId !== incomingPreview.questionId;

        if (isNewOrChangedQuestion) {
          task.status = 'waiting_input';
          task.warning = null;
          task.waitingInputSinceMs = nowMs;
          task.waitingInputSince = nowIso;
          task.pendingQuestion = incomingPreview;
          saveTasksToDisk();
          audit?.info('Task paused waiting for ask_question input', {
            taskId: task.taskId,
            questionId: incomingPreview.questionId,
            autoAnswerMinutes: effMin,
          });
          return;
        }

        // Same pending question remains active: keep enriched metadata up to date
        const sinceMs = Number.isFinite(task.waitingInputSinceMs)
          ? task.waitingInputSinceMs
          : nowMs;
        const sinceIso = task.waitingInputSince || new Date(sinceMs).toISOString();
        task.waitingInputSinceMs = sinceMs;
        task.waitingInputSince = sinceIso;
        task.pendingQuestion = enrichPendingQuestion(
          insp.pendingQuestion,
          sinceMs,
          sinceIso,
          effMin
        );

        if (effMin > 0 && nowMs - sinceMs >= effMin * 60_000 && !answeringTaskIds.has(task.taskId)) {
          const autoPlan = buildRecommendedAutoAnswerPlan(task.pendingQuestion);
          if (!autoPlan) {
            if (task.warning !== 'AUTO_ANSWER_SKIPPED_NO_RECOMMENDED_OPTION') {
              task.warning = 'AUTO_ANSWER_SKIPPED_NO_RECOMMENDED_OPTION';
              saveTasksToDisk();
              audit?.warn(
                'Auto-answer timeout reached, but pending question has no Recommended option; keeping waiting_input',
                {
                  taskId: task.taskId,
                  questionId: task.pendingQuestion.questionId,
                  configuredAutoAnswerMinutes: effMin,
                }
              );
            }
            return;
          }

          answeringTaskIds.add(task.taskId);
          try {
            const questionSnapshot = task.pendingQuestion;
            await driver.answerCascadeQuestion({
              conversationId: task.conversationId,
              pendingQuestion: questionSnapshot,
              answers: autoPlan.driverAnswers,
            });

            const doneMs = Date.now();
            const doneIso = new Date(doneMs).toISOString();
            const answerRecord = buildAnswerHistoryRecord({
              pendingQuestion: questionSnapshot,
              nonSkippedSummaries: autoPlan.nonSkippedSummaries,
              answeredAt: doneIso,
              waitedMs: Math.max(0, doneMs - sinceMs),
              configuredAutoAnswerMinutes: effMin,
              autoAnswered: true,
              answeredBy: 'host:auto_timeout_policy',
              selectionRule: 'recommended_option',
            });

            if (!Array.isArray(task.answerHistory)) {
              task.answerHistory = [];
            }
            task.answerHistory.push(answerRecord);
            task.status = 'running';
            clearTaskWaitingInputFields(task);
            task.warning = null;
            task._idleConfirmCount = 0;
            task._silentIdleCount = 0;
            task.updatedAt = doneIso;
            saveTasksToDisk();
            audit?.info('Auto-answered ask_question with Recommended option after timeout', {
              taskId: task.taskId,
              questionId: answerRecord.questionId,
              selectedOptionNumbers: answerRecord.selectedOptionNumbers,
              waitedMs: answerRecord.waitedMs,
            });
          } catch (autoErr) {
            audit?.warn('Auto-answer submission failed; will re-evaluate on next poll', {
              taskId: task.taskId,
              error: autoErr.message,
            });
          } finally {
            answeringTaskIds.delete(task.taskId);
          }
        }
        return;
      }

      if (insp.phase === 'waiting_approval') {
        if (task.status !== 'waiting_approval') {
          task.status = 'waiting_approval';
          clearTaskWaitingInputFields(task);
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

      const guardHoldingActive = isStructuredRunStillGuarded(task, insp);

      if (insp.phase === 'completed_candidate' && !guardHoldingActive) {
        if (task.status === 'waiting_input' || task.status === 'waiting_approval') {
          task.status = 'running';
          clearTaskWaitingInputFields(task);
          task.warning = null;
          saveTasksToDisk();
        }
        task._idleConfirmCount = (task._idleConfirmCount || 0) + 1;
        if (task._idleConfirmCount >= IDLE_CONFIRM_POLLS) {
          task.status = 'completed';
          task.warning = null;
          clearTaskWaitingInputFields(task);
          task.finishedAt = new Date().toISOString();
          task.updatedAt = task.finishedAt;
          delete task._idleConfirmCount;
          delete task._silentIdleCount;
          delete task._sawRunning;
          delete task._tmGuardHoldCount;
          delete task._tmGuardFingerprint;
          harvestOutputsForTask(task, insp.transcript, insp);
          activeTaskId = null;
          saveTasksToDisk();
          audit?.info('Task completed cleanly', {
            taskId: task.taskId,
            filesChanged: task.output?.filesChanged?.length || 0,
            activatedCommands: task.activatedCommands || [],
          });
        }
        return;
      }

      // phase === 'running' (or held open by active /swarm or /goal guard)
      task._idleConfirmCount = 0;
      if (task.status === 'waiting_approval' || task.status === 'waiting_input') {
        const prevStatus = task.status;
        task.status = 'running';
        clearTaskWaitingInputFields(task);
        task.warning = null;
        saveTasksToDisk();
        if (prevStatus === 'waiting_input') {
          audit?.info('Task resumed running after ask_question was resolved externally', {
            taskId: task.taskId,
          });
        }
      }

      if (
        insp.rpcRunState === 'RUN_STATE_RUNNING' ||
        insp.dbStatus === 'CASCADE_RUN_STATUS_RUNNING'
      ) {
        task._sawRunning = true;
        task._silentIdleCount = 0;
      } else if (guardHoldingActive) {
        task._silentIdleCount = 0;
      } else if (
        insp.rpcRunState === 'RUN_STATE_IDLE' &&
        (task._sawRunning || elapsedMs > 12_000) &&
        (insp.transcript?.modelStepCount || 0) === 0
      ) {
        task._silentIdleCount = (task._silentIdleCount || 0) + 1;
        if (task._silentIdleCount >= SILENT_IDLE_ABORT_POLLS) {
          task.status = 'failed';
          clearTaskWaitingInputFields(task);
          task.finishedAt = new Date().toISOString();
          task.updatedAt = task.finishedAt;
          task.error = {
            code: 'ANTIGRAVITY_TASK_ERROR',
            message:
              'Antigravity 会话已回到空闲状态，但未产生任何有效回复（可能被弹窗、配额或安全策略拦截）',
          };
          harvestOutputsForTask(task, insp.transcript, insp);
          activeTaskId = null;
          saveTasksToDisk();
          audit?.warn('Task aborted after silent idle without model reply', {
            taskId: task.taskId,
          });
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

  // ─── External Operations (`send`, `list`, `status`, `output`, `answer`, `cancel`, `summary`) ─

  async function sendTask(
    { project, prompt, title = '', model = '', autoAnswerMinutes } = {},
    caller = {}
  ) {
    ensureTasksLoaded();
    const rawPrompt = String(prompt ?? '');
    if (!rawPrompt.trim()) {
      throw new AgentError('INVALID_ARGS', '任务提示词 (--prompt) 不能为空');
    }
    const cleanPrompt = rawPrompt.replace(/^[ \t]+|\s+$/g, '');

    const validateSlashFn =
      typeof driver?.validateLeadingSlashCommands === 'function'
        ? driver.validateLeadingSlashCommands.bind(driver)
        : validateLeadingSlashCommands;
    validateSlashFn(cleanPrompt);

    const parsedAutoAnswerMinutes = parseOptionalAutoAnswerMinutes(autoAnswerMinutes);
    const cleanModel = String(model || '').trim();

    const proj = projectManager.findProjectByName(project);
    if (!proj) {
      throw new AgentError('PROJECT_NOT_FOUND', `未找到名为 "${project}" 的反重力项目`);
    }
    if (!proj.existsOnDisk || !fs.existsSync(proj.path)) {
      throw new AgentError('PROJECT_NOT_FOUND', `项目目录不存在: ${proj.path}`);
    }

    // Fail-fast preflight check if Antigravity is currently unreachable/logged-out when idle:
    // Ensures auth/login errors are surfaced immediately on `task send` as well as during execution!
    let previewCatalog = null;
    if (!activeTaskId) {
      await driver.ensureReady();
      if (typeof driver?.fetchSlashCommandCatalog === 'function') {
        previewCatalog = await driver
          .fetchSlashCommandCatalog({
            workspacePath: proj.path,
            projectId: proj.projectId || '',
            model: cleanModel,
          })
          .catch(() => null);
      }
    }

    const buildItemsFn =
      typeof driver?.buildStructuredCascadeItems === 'function'
        ? driver.buildStructuredCascadeItems.bind(driver)
        : buildStructuredCascadeItems;
    const structuredPreview = buildItemsFn({
      promptText: cleanPrompt,
      workspacePath: proj.path,
      catalog: previewCatalog,
    });

    const initialActivatedCommands = mergeActivatedCommands(structuredPreview.activatedCommands);
    const initialGoalState = structuredPreview.hasGoal
      ? {
          active: true,
          state: 'STATE_ACTIVE',
          completed: false,
          cancelled: false,
          markerFound: false,
          marker: null,
          continuationCount: 0,
        }
      : null;

    const nowMs = Date.now();
    const nowIso = new Date(nowMs).toISOString();
    const taskId = `task_${nowMs.toString(36)}_${crypto.randomBytes(4).toString('hex')}`;
    const cleanTitle =
      String(title || '').trim() || `[Agent] ${cleanPrompt.replace(/\s+/g, ' ').slice(0, 48)}`;

    const record = {
      taskId,
      projectId: proj.projectId || null,
      projectName: proj.name,
      projectPath: proj.path,
      title: cleanTitle,
      prompt: cleanPrompt,
      model: cleanModel,
      autoAnswerMinutes: parsedAutoAnswerMinutes,
      callerId: caller.callerId || 'agent_caller',
      status: 'queued',
      conversationId: null,
      stepCount: 0,
      activatedCommands: initialActivatedCommands,
      swarmState: null,
      goalState: initialGoalState,
      _hasSwarm: Boolean(structuredPreview.hasSwarm),
      _hasGoal: Boolean(structuredPreview.hasGoal),
      createdAt: nowIso,
      createdAtMs: nowMs,
      startedAt: null,
      finishedAt: null,
      updatedAt: nowIso,
      pendingQuestion: null,
      waitingInputSince: null,
      waitingInputSinceMs: null,
      answerHistory: [],
      messageHistory: [],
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
      autoAnswerMinutes: getEffectiveAutoAnswerMinutes(record),
      activatedCommands: record.activatedCommands,
      swarmState: record.swarmState,
      goalState: record.goalState,
      createdAt: record.createdAt,
    };
  }

  async function sendTaskMessage(rawParams = {}, caller = {}) {
    ensureTasksLoaded();
    const params =
      rawParams && typeof rawParams === 'object' && !Array.isArray(rawParams) ? rawParams : {};

    if (params.id === undefined || params.id === null || typeof params.id === 'boolean') {
      throw new AgentError('INVALID_ARGS', '必须提供任务 ID (--id)');
    }
    if (typeof params.id !== 'string') {
      throw new AgentError('INVALID_ARGS', '参数 --id 必须是字符串');
    }
    const taskId = params.id.trim();
    if (!taskId) {
      throw new AgentError('INVALID_ARGS', '必须提供任务 ID (--id)');
    }

    if (params.prompt === undefined || params.prompt === null || typeof params.prompt === 'boolean') {
      throw new AgentError('INVALID_ARGS', '续发消息提示词 (--prompt) 不能为空');
    }
    if (typeof params.prompt !== 'string') {
      throw new AgentError('INVALID_ARGS', '参数 --prompt 必须是字符串');
    }
    if (!params.prompt.trim()) {
      throw new AgentError('INVALID_ARGS', '续发消息提示词 (--prompt) 不能为空');
    }
    const cleanPrompt = params.prompt.replace(/^[ \t]+|\s+$/g, '');

    if (params.model !== undefined && params.model !== null && typeof params.model !== 'string') {
      throw new AgentError('INVALID_ARGS', '参数 --model 必须是字符串');
    }
    const cleanModel = typeof params.model === 'string' ? params.model.trim() : '';

    // Reject Desktop-UI/TUI-only leading slash commands immediately with exit code 2
    const validateSlashFn =
      typeof driver?.validateLeadingSlashCommands === 'function'
        ? driver.validateLeadingSlashCommands.bind(driver)
        : validateLeadingSlashCommands;
    validateSlashFn(cleanPrompt);

    const task = tasks.get(taskId);
    if (!task) {
      throw new AgentError('TASK_NOT_FOUND', `未找到任务: ${taskId}`);
    }

    if (task.status === 'waiting_input') {
      throw new AgentError(
        'TASK_WAITING_INPUT',
        `任务 ${task.taskId} 当前处于等待问题回答状态 (waiting_input)，请先使用 "clawbridge-agent task answer --id ${task.taskId} ..." 回答当前问题`,
        {
          taskId: task.taskId,
          status: 'waiting_input',
          questionId: task.pendingQuestion?.questionId || null,
        }
      );
    }

    if (task.status === 'queued') {
      throw new AgentError(
        'PROJECT_BUSY',
        `任务 ${task.taskId} 仍在排队中 (queued)，尚未创建会话，暂时无法续发消息`,
        { taskId: task.taskId, status: task.status }
      );
    }

    if (!task.conversationId) {
      throw new AgentError(
        'ANTIGRAVITY_TASK_ERROR',
        `任务 ${task.taskId} 没有关联的 Antigravity 会话 ID，无法续发消息`,
        { taskId: task.taskId, status: task.status }
      );
    }

    // Check single-concurrency execution slot before re-activating or injecting
    if ((activeTaskId && activeTaskId !== task.taskId) || (pumpRunning && activeTaskId !== task.taskId)) {
      throw new AgentError(
        'PROJECT_BUSY',
        `当前已有活动任务 (${activeTaskId || 'dispatching'}) 占用单并发执行槽位，请等待其完成后再向任务 ${task.taskId} 续发消息`,
        {
          taskId: task.taskId,
          activeTaskId,
        }
      );
    }

    // Live check to catch an unpolled `ask_question` (`waiting_input`) before injecting a user message
    if (ACTIVE_MONITORED_STATUSES.has(task.status) && typeof driver?.inspectTaskConversation === 'function') {
      const liveInsp = await driver.inspectTaskConversation(task.conversationId);
      syncTaskStructuredStateFromInspection(task, liveInsp);
      if (liveInsp.phase === 'waiting_input' && liveInsp.pendingQuestion) {
        const nowMs = Date.now();
        const nowIso = new Date(nowMs).toISOString();
        const effMin = getEffectiveAutoAnswerMinutes(task);
        task.status = 'waiting_input';
        task.waitingInputSinceMs = task.waitingInputSinceMs || nowMs;
        task.waitingInputSince = task.waitingInputSince || nowIso;
        task.pendingQuestion = enrichPendingQuestion(
          liveInsp.pendingQuestion,
          task.waitingInputSinceMs,
          task.waitingInputSince,
          effMin
        );
        task.updatedAt = nowIso;
        saveTasksToDisk();
        throw new AgentError(
          'TASK_WAITING_INPUT',
          `任务 ${task.taskId} 当前处于等待问题回答状态 (waiting_input)，请先使用 "clawbridge-agent task answer --id ${task.taskId} ..." 回答当前问题`,
          {
            taskId: task.taskId,
            status: 'waiting_input',
            questionId: task.pendingQuestion?.questionId || null,
          }
        );
      }
    }

    if (typeof driver?.sendCascadeMessage !== 'function') {
      throw new AgentError('INTERNAL_ERROR', '当前 Driver 不支持续发会话消息 (sendCascadeMessage)');
    }

    const wasTerminal = TERMINAL_TASK_STATUSES.has(task.status);
    if (wasTerminal && !task.preSnapshot && fs.existsSync(task.projectPath)) {
      if (Array.isArray(task.output?.filesChanged) && task.output.filesChanged.length > 0) {
        task._priorFilesChanged = [...task.output.filesChanged];
      }
      const snap = snapshotWorkspace(task.projectPath);
      task.preSnapshot = serializeSnapshot(snap);
    }

    const sent = await driver.sendCascadeMessage({
      conversationId: task.conversationId,
      workspacePath: task.projectPath,
      projectPath: task.projectPath,
      projectId: task.projectId || '',
      prompt: cleanPrompt,
      model: cleanModel,
    });

    const previousStatus = task.status;
    const nowMs = Date.now();
    const nowIso = new Date(nowMs).toISOString();

    task.activatedCommands = mergeActivatedCommands(
      task.activatedCommands,
      task.output?.activatedCommands,
      sent?.activatedCommands
    );
    if (sent?.hasSwarm) {
      task._hasSwarm = true;
    }
    if (sent?.hasGoal) {
      task._hasGoal = true;
      task.goalState = {
        active: true,
        state: 'STATE_ACTIVE',
        completed: false,
        cancelled: false,
        markerFound: false,
        marker: null,
        continuationCount: task.goalState?.continuationCount || 0,
      };
    }
    if (cleanModel) {
      task.model = cleanModel;
    }

    if (!Array.isArray(task.messageHistory)) {
      task.messageHistory = [];
    }
    task.messageHistory.push({
      sentAt: nowIso,
      callerId: caller?.callerId || 'agent_caller',
      prompt: cleanPrompt,
      model: cleanModel || null,
      activatedCommands: Array.isArray(sent?.activatedCommands) ? sent.activatedCommands : [],
      attachedPaths: Array.isArray(sent?.attachedPaths) ? sent.attachedPaths : [],
    });

    task.status = 'running';
    activeTaskId = task.taskId;
    clearTaskWaitingInputFields(task);
    task.warning = null;
    task.error = null;
    task.finishedAt = null;
    task.startedAt = task.startedAt || nowIso;
    task.startedAtMs = nowMs;
    task.updatedAt = nowIso;
    task._idleConfirmCount = 0;
    task._silentIdleCount = 0;
    task._sawRunning = false;
    delete task._tmGuardHoldCount;
    delete task._tmGuardFingerprint;

    saveTasksToDisk();
    startPollLoop();

    audit?.info('Delivered structured follow-up message to Antigravity conversation', {
      taskId: task.taskId,
      conversationId: task.conversationId,
      previousStatus,
      turnActivatedCommands: sent?.activatedCommands || [],
    });

    const swarmState = resolveTaskSwarmState(task, task.output);
    const goalState = resolveTaskGoalState(task, task.output);

    return {
      taskId: task.taskId,
      project: task.projectName,
      projectPath: task.projectPath,
      conversationId: task.conversationId,
      previousStatus,
      status: task.status,
      delivered: true,
      deliveryStrategy: 'MESSAGE_DELIVERY_STRATEGY_NEXT_INVOCATION',
      activatedCommands: task.activatedCommands,
      turnActivatedCommands: Array.isArray(sent?.activatedCommands) ? sent.activatedCommands : [],
      activatedSkills: Array.isArray(sent?.activatedSkills) ? sent.activatedSkills : [],
      attachedPaths: Array.isArray(sent?.attachedPaths) ? sent.attachedPaths : [],
      swarmState,
      goalState,
      updatedAt: nowIso,
    };
  }

  /**
   * Lists persisted tasks sorted newest-first, optionally filtered by project name.
   */
  function listTasks(rawParams = {}) {
    ensureTasksLoaded();
    const { project = '', limit } = rawParams && typeof rawParams === 'object' ? rawParams : {};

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

  function getTaskStatus({ id } = {}) {
    ensureTasksLoaded();
    if (id !== undefined && id !== null && typeof id !== 'string') {
      throw new AgentError('INVALID_ARGS', '参数 --id 必须是字符串');
    }
    const taskId = String(id || '').trim();
    if (!taskId) {
      throw new AgentError('INVALID_ARGS', '必须提供任务 ID (--id)');
    }
    const task = tasks.get(taskId);
    if (!task) {
      throw new AgentError('TASK_NOT_FOUND', `未找到任务: ${taskId}`);
    }

    let liveReplyPreview = '';
    let liveTr = null;
    if (ACTIVE_MONITORED_STATUSES.has(task.status) && task.conversationId) {
      liveTr = driver.parseConversationTranscript(task.conversationId);
      task.stepCount = Math.max(liveTr?.totalSteps || 0, task.stepCount || 0);
      liveReplyPreview = liveTr?.replyText ? liveTr.replyText.slice(-300) : '';
    } else if (task.output?.replyText) {
      liveReplyPreview = task.output.replyText.slice(-300);
    }

    const answerMeta = normalizeTaskAnswerMeta(task, task.output);
    const activatedCommands = resolveTaskActivatedCommands(task, task.output, liveTr);
    const swarmState = resolveTaskSwarmState(task, task.output);
    const goalState = resolveTaskGoalState(task, task.output, liveTr);

    return {
      taskId: task.taskId,
      project: task.projectName,
      projectPath: task.projectPath,
      conversationId: task.conversationId,
      status: task.status,
      queuePosition: task.status === 'queued' ? computeQueuePosition(task.taskId) : null,
      stepCount: task.stepCount || 0,
      replyPreview: liveReplyPreview,
      activatedCommands,
      swarmState,
      goalState,
      pendingQuestion: task.status === 'waiting_input' ? task.pendingQuestion || null : null,
      waitingInputSince: task.status === 'waiting_input' ? task.waitingInputSince || null : null,
      autoAnswerMinutes: getEffectiveAutoAnswerMinutes(task),
      autoAnswered: answerMeta.autoAnswered,
      autoAnsweredCount: answerMeta.autoAnsweredCount,
      createdAt: task.createdAt,
      startedAt: task.startedAt,
      finishedAt: task.finishedAt,
      updatedAt: task.updatedAt,
      warning: task.warning || null,
      error: task.error || null,
    };
  }

  function getTaskOutput({ id } = {}) {
    ensureTasksLoaded();
    if (id !== undefined && id !== null && typeof id !== 'string') {
      throw new AgentError('INVALID_ARGS', '参数 --id 必须是字符串');
    }
    const taskId = String(id || '').trim();
    if (!taskId) {
      throw new AgentError('INVALID_ARGS', '必须提供任务 ID (--id)');
    }
    const task = tasks.get(taskId);
    if (!task) {
      throw new AgentError('TASK_NOT_FOUND', `未找到任务: ${taskId}`);
    }

    // If still active (running / waiting_input / waiting_approval), return live partial transcript + live workspace diff
    if (ACTIVE_MONITORED_STATUSES.has(task.status)) {
      const tr = task.conversationId
        ? driver.parseConversationTranscript(task.conversationId)
        : null;
      const beforeMap = deserializeSnapshot(task.preSnapshot || {});
      const afterMap = fs.existsSync(task.projectPath)
        ? snapshotWorkspace(task.projectPath)
        : new Map();
      const currentDiff = diffWorkspaceSnapshots(task.projectPath, beforeMap, afterMap);
      const liveDiff = Array.isArray(task._priorFilesChanged)
        ? mergeChangedFileManifests(task._priorFilesChanged, currentDiff)
        : currentDiff;
      const answerMeta = normalizeTaskAnswerMeta(task, task.output);
      const activatedCommands = resolveTaskActivatedCommands(task, task.output, tr);
      const swarmState = resolveTaskSwarmState(task, task.output);
      const goalState = resolveTaskGoalState(task, task.output, tr);

      return {
        taskId: task.taskId,
        project: task.projectName,
        projectPath: task.projectPath,
        conversationId: task.conversationId,
        status: task.status,
        isFinal: false,
        activatedCommands,
        swarmState,
        goalState,
        pendingQuestion: task.status === 'waiting_input' ? task.pendingQuestion || null : null,
        waitingInputSince: task.status === 'waiting_input' ? task.waitingInputSince || null : null,
        replyText: tr?.replyText || '',
        messages: tr?.messages || [],
        toolActions: tr?.toolActions || [],
        filesChanged: liveDiff,
        autoAnswered: answerMeta.autoAnswered,
        autoAnsweredCount: answerMeta.autoAnsweredCount,
        answerHistory: answerMeta.answerHistory,
        warning: task.warning || null,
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
    const answerMeta = normalizeTaskAnswerMeta(task, out);
    const activatedCommands = resolveTaskActivatedCommands(task, out);
    const swarmState = resolveTaskSwarmState(task, out);
    const goalState = resolveTaskGoalState(task, out);

    return {
      taskId: task.taskId,
      project: task.projectName,
      projectPath: task.projectPath,
      conversationId: task.conversationId,
      status: task.status,
      isFinal: task.status !== 'queued',
      activatedCommands,
      swarmState,
      goalState,
      pendingQuestion: null,
      waitingInputSince: null,
      replyText: out.replyText,
      messages: out.messages,
      toolActions: out.toolActions || [],
      filesChanged: out.filesChanged,
      harvestedAt: out.harvestedAt,
      autoAnswered: answerMeta.autoAnswered,
      autoAnsweredCount: answerMeta.autoAnsweredCount,
      answerHistory: answerMeta.answerHistory,
      warning: task.warning || null,
      error: task.error || null,
    };
  }

  async function answerTask(rawParams = {}, caller = {}) {
    ensureTasksLoaded();
    const params =
      rawParams && typeof rawParams === 'object' && !Array.isArray(rawParams) ? rawParams : {};

    if (params.id === undefined || params.id === null || typeof params.id === 'boolean') {
      throw new AgentError('INVALID_ARGS', '必须提供任务 ID (--id)');
    }
    if (typeof params.id !== 'string') {
      throw new AgentError('INVALID_ARGS', '参数 --id 必须是字符串');
    }
    const taskId = params.id.trim();
    if (!taskId) {
      throw new AgentError('INVALID_ARGS', '必须提供任务 ID (--id)');
    }

    const task = tasks.get(taskId);
    if (!task) {
      throw new AgentError('TASK_NOT_FOUND', `未找到任务: ${taskId}`);
    }

    if (TERMINAL_TASK_STATUSES.has(task.status)) {
      throw new AgentError(
        'TASK_ALREADY_FINISHED',
        `任务 ${task.taskId} 已处于终态 (${task.status})，无法再提交回答`,
        { taskId: task.taskId, status: task.status }
      );
    }

    if (task.status === 'queued' || !task.conversationId) {
      throw new AgentError(
        'TASK_NOT_WAITING_INPUT',
        `任务 ${task.taskId} 当前未处于等待回答状态 (status=${task.status})`,
        { taskId: task.taskId, status: task.status }
      );
    }

    if (answeringTaskIds.has(task.taskId)) {
      throw new AgentError(
        'TASK_NOT_WAITING_INPUT',
        `任务 ${task.taskId} 正在处理另一条回答提交，请勿重复提交`,
        { taskId: task.taskId, status: task.status }
      );
    }

    answeringTaskIds.add(task.taskId);
    try {
      const hadCachedPending = task.status === 'waiting_input' && Boolean(task.pendingQuestion);
      const cachedQuestionId = hadCachedPending ? task.pendingQuestion.questionId : null;

      // Live re-verification (also catches `ask_question` arriving between 1.2s poll ticks!)
      const liveInsp = await driver.inspectTaskConversation(task.conversationId);
      syncTaskStructuredStateFromInspection(task, liveInsp);

      // Re-check terminal status in case `cancelTask` ran concurrently
      if (TERMINAL_TASK_STATUSES.has(task.status)) {
        throw new AgentError(
          'TASK_ALREADY_FINISHED',
          `任务 ${task.taskId} 已处于终态 (${task.status})，无法再提交回答`,
          { taskId: task.taskId, status: task.status }
        );
      }

      if (liveInsp.phase === 'completed_candidate' && !isStructuredRunStillGuarded(task, liveInsp)) {
        const doneIso = new Date().toISOString();
        task.status = 'completed';
        task.warning = null;
        clearTaskWaitingInputFields(task);
        task.stepCount = liveInsp.stepCount ?? task.stepCount ?? 0;
        task.finishedAt = doneIso;
        task.updatedAt = doneIso;
        delete task._idleConfirmCount;
        delete task._silentIdleCount;
        delete task._sawRunning;
        delete task._tmGuardHoldCount;
        delete task._tmGuardFingerprint;
        harvestOutputsForTask(task, liveInsp.transcript, liveInsp);
        if (activeTaskId === task.taskId) {
          activeTaskId = null;
          setImmediate(() => {
            void pumpQueue();
          });
        }
        saveTasksToDisk();
        throw new AgentError(
          'TASK_ALREADY_FINISHED',
          `任务 ${task.taskId} 已执行完成 (completed)，无需再回答`,
          { taskId: task.taskId, status: 'completed' }
        );
      }

      if (liveInsp.phase === 'error') {
        const failIso = new Date().toISOString();
        task.status = 'failed';
        task.warning = null;
        clearTaskWaitingInputFields(task);
        task.stepCount = liveInsp.stepCount ?? task.stepCount ?? 0;
        task.finishedAt = failIso;
        task.updatedAt = failIso;
        task.error = {
          code: liveInsp.errorCode || 'ANTIGRAVITY_TASK_ERROR',
          message: liveInsp.errorMessage || 'Antigravity 执行出错',
        };
        harvestOutputsForTask(task, liveInsp.transcript, liveInsp);
        if (activeTaskId === task.taskId) {
          activeTaskId = null;
          setImmediate(() => {
            void pumpQueue();
          });
        }
        saveTasksToDisk();
        throw new AgentError(
          'TASK_ALREADY_FINISHED',
          `任务 ${task.taskId} 已失败结束 (failed)，无法提交回答`,
          { taskId: task.taskId, status: 'failed' }
        );
      }

      if (liveInsp.phase !== 'waiting_input' || !liveInsp.pendingQuestion) {
        const syncIso = new Date().toISOString();
        task.stepCount = liveInsp.stepCount ?? task.stepCount ?? 0;
        task.updatedAt = syncIso;
        if (liveInsp.phase === 'waiting_approval') {
          task.status = 'waiting_approval';
          clearTaskWaitingInputFields(task);
          task.warning = {
            code: 'ANTIGRAVITY_MODAL_BLOCKED',
            message: liveInsp.errorMessage,
          };
          saveTasksToDisk();
        } else if (task.status === 'waiting_input') {
          // Answered externally on Desktop UI and resumed running
          task.status = 'running';
          clearTaskWaitingInputFields(task);
          task.warning = null;
          saveTasksToDisk();
        }
        throw new AgentError(
          'TASK_NOT_WAITING_INPUT',
          `任务 ${task.taskId} 当前未处于等待回答状态 (status=${task.status})`,
          { taskId: task.taskId, status: task.status }
        );
      }

      const nowMs = Date.now();
      const nowIso = new Date(nowMs).toISOString();
      const effMin = getEffectiveAutoAnswerMinutes(task);
      const livePreview = enrichPendingQuestion(liveInsp.pendingQuestion, nowMs, nowIso, effMin);

      // Guard against answering a brand-new question when the previous pendingQuestion was just answered externally
      if (hadCachedPending && cachedQuestionId && cachedQuestionId !== livePreview.questionId) {
        task.status = 'waiting_input';
        task.warning = null;
        task.waitingInputSinceMs = nowMs;
        task.waitingInputSince = nowIso;
        task.pendingQuestion = livePreview;
        task.stepCount = liveInsp.stepCount ?? task.stepCount ?? 0;
        task.updatedAt = nowIso;
        saveTasksToDisk();
        throw new AgentError(
          'TASK_NOT_WAITING_INPUT',
          `原待回答问题 (${cachedQuestionId}) 已在外部处理，会话已进入新问题 (${livePreview.questionId})，请先重新获取最新问题后再回答`,
          {
            taskId: task.taskId,
            status: 'waiting_input',
            previousQuestionId: cachedQuestionId,
            currentQuestionId: livePreview.questionId,
          }
        );
      }

      if (
        params.questionId !== undefined &&
        params.questionId !== null &&
        String(params.questionId).trim() !== '' &&
        String(params.questionId).trim() !== livePreview.questionId
      ) {
        throw new AgentError(
          'TASK_NOT_WAITING_INPUT',
          `指定的 questionId (${params.questionId}) 与当前待回答问题 (${livePreview.questionId}) 不一致`,
          {
            taskId: task.taskId,
            status: 'waiting_input',
            requestedQuestionId: String(params.questionId).trim(),
            currentQuestionId: livePreview.questionId,
          }
        );
      }

      const sinceMs =
        hadCachedPending && Number.isFinite(task.waitingInputSinceMs)
          ? task.waitingInputSinceMs
          : nowMs;
      const sinceIso =
        hadCachedPending && task.waitingInputSince
          ? task.waitingInputSince
          : new Date(sinceMs).toISOString();
      const livePending = enrichPendingQuestion(
        liveInsp.pendingQuestion,
        sinceMs,
        sinceIso,
        effMin
      );

      // Sync into `waiting_input` first if `ask_question` was caught between poll ticks
      if (task.status !== 'waiting_input' || !task.pendingQuestion) {
        task.status = 'waiting_input';
        task.waitingInputSinceMs = sinceMs;
        task.waitingInputSince = sinceIso;
        task.pendingQuestion = livePending;
        task.stepCount = liveInsp.stepCount ?? task.stepCount ?? 0;
        task.updatedAt = nowIso;
        saveTasksToDisk();
      } else {
        task.pendingQuestion = livePending;
      }

      // Validate caller answer input against `livePending`
      const resolved = validateAndResolveAnswers(livePending, params);

      // Submit interaction answer via ConnectRPC Hub
      await driver.answerCascadeQuestion({
        conversationId: task.conversationId,
        pendingQuestion: livePending,
        answers: resolved.driverAnswers,
      });

      const answeredMs = Date.now();
      const answeredIso = new Date(answeredMs).toISOString();
      const answerRecord = buildAnswerHistoryRecord({
        pendingQuestion: livePending,
        nonSkippedSummaries: resolved.nonSkippedSummaries,
        answeredAt: answeredIso,
        waitedMs: Math.max(0, answeredMs - sinceMs),
        configuredAutoAnswerMinutes: effMin,
        autoAnswered: false,
        answeredBy: caller?.callerId || 'agent_caller',
        selectionRule: 'manual',
      });

      if (!Array.isArray(task.answerHistory)) {
        task.answerHistory = [];
      }
      task.answerHistory.push(answerRecord);
      task.status = 'running';
      clearTaskWaitingInputFields(task);
      task.warning = null;
      task._idleConfirmCount = 0;
      task._silentIdleCount = 0;
      task.updatedAt = answeredIso;
      saveTasksToDisk();

      audit?.info('Submitted answer to pending ask_question', {
        taskId: task.taskId,
        conversationId: task.conversationId,
        questionId: answerRecord.questionId,
        mode: answerRecord.mode,
        answeredBy: answerRecord.answeredBy,
      });

      return {
        taskId: task.taskId,
        conversationId: task.conversationId,
        previousStatus: 'waiting_input',
        status: 'running',
        answered: true,
        answerRecord,
      };
    } finally {
      answeringTaskIds.delete(task.taskId);
    }
  }

  async function cancelTask({ id } = {}, caller = {}) {
    ensureTasksLoaded();
    if (id !== undefined && id !== null && typeof id !== 'string') {
      throw new AgentError('INVALID_ARGS', '参数 --id 必须是字符串');
    }
    const taskId = String(id || '').trim();
    if (!taskId) {
      throw new AgentError('INVALID_ARGS', '必须提供任务 ID (--id)');
    }
    const task = tasks.get(taskId);
    if (!task) {
      throw new AgentError('TASK_NOT_FOUND', `未找到任务: ${taskId}`);
    }

    if (TERMINAL_TASK_STATUSES.has(task.status)) {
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
    clearTaskWaitingInputFields(task);
    task.warning = null;
    task.finishedAt = new Date().toISOString();
    task.updatedAt = task.finishedAt;
    task.error = {
      code: 'TASK_CANCELLED',
      message: `任务已被调用方 (${caller.callerId || 'caller'}) 取消`,
    };
    if (ACTIVE_MONITORED_STATUSES.has(previousStatus)) {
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
    let waitingInputCount = 0;
    let completedCount = 0;
    let failedCount = 0;
    let cancelledCount = 0;
    for (const t of tasks.values()) {
      if (t.status === 'waiting_input') waitingInputCount += 1;
      else if (t.status === 'completed') completedCount += 1;
      else if (t.status === 'failed') failedCount += 1;
      else if (t.status === 'cancelled') cancelledCount += 1;
    }
    return {
      activeTaskId,
      queuedCount: queued.length,
      queuedTaskIds: queued.map((t) => t.taskId),
      waitingInputCount,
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
    sendTaskMessage,
    listTasks,
    getTaskStatus,
    getTaskOutput,
    answerTask,
    cancelTask,
    getQueueSummary,
  };
}
