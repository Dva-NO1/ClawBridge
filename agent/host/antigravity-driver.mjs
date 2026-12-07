/**
 * Official Local ConnectRPC Driver for Antigravity (`language_server.exe` Hub)
 *
 * Capabilities:
 *   1. Active Hub discovery (`~/.gemini/antigravity/daemon/hub_*.json` + PID liveness)
 *   2. Auto-launch `Antigravity.exe` when not running & poll until Hub + RPC are ready
 *   3. Truthful authentication check (`GetAuthStatus` + `GetUserStatus`) — never fakes success
 *   4. Project registry sync (`ListProjects`, `ReadProject`, `CreateProject`, `DeleteProject`)
 *   5. Async Cascade creation, prompt dispatch, live progress & transcript/output extraction, and cancellation
 */

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { spawn } from 'node:child_process';
import { pathToFileURL, fileURLToPath } from 'node:url';
import { DatabaseSync } from 'node:sqlite';
import { AgentError } from '../shared/errors.mjs';

const IGNORED_DIRS = new Set(['.git', 'node_modules', '.gradle', 'build', '.next', '__pycache__']);
const IGNORED_FILES = new Set(['.clawbridge-project.json']);
const MAX_SNAPSHOT_FILES = 5000;
const MAX_HASH_BYTES = 32 * 1024 * 1024;

function sleep(ms) {
  return new Promise((r) => setTimeout(r, ms));
}

function getGeminiRootDir() {
  const home = process.env.USERPROFILE || os.homedir();
  return path.join(home, '.gemini');
}

function getAntigravityDataDir() {
  if (process.env.CLAWBRIDGE_ANTIGRAVITY_DATA_DIR) {
    return path.resolve(process.env.CLAWBRIDGE_ANTIGRAVITY_DATA_DIR);
  }
  return path.join(getGeminiRootDir(), 'antigravity');
}

function isPidAlive(pid) {
  if (!pid || typeof pid !== 'number') return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch (err) {
    return err.code === 'EPERM';
  }
}

export function fileUriToLocalPath(uri) {
  const raw = String(uri || '').trim();
  if (!raw) return '';
  try {
    if (/^file:\/\//i.test(raw)) {
      return path.resolve(fileURLToPath(raw));
    }
  } catch {
    let s = raw.replace(/^file:\/\/\/?/i, '');
    try { s = decodeURIComponent(s); } catch { /* ignore */ }
    if (/^\/[A-Za-z]:\//.test(s)) s = s.slice(1);
    return path.resolve(s);
  }
  return path.resolve(raw);
}

export function snapshotWorkspace(rootDir) {
  const map = new Map();
  if (!fs.existsSync(rootDir)) return map;
  const absRoot = path.resolve(rootDir);

  function walk(curDir) {
    if (map.size >= MAX_SNAPSHOT_FILES) return;
    let entries = [];
    try {
      entries = fs.readdirSync(curDir, { withFileTypes: true });
    } catch {
      return;
    }
    for (const ent of entries) {
      if (map.size >= MAX_SNAPSHOT_FILES) return;
      if (ent.isDirectory()) {
        if (IGNORED_DIRS.has(ent.name)) continue;
        walk(path.join(curDir, ent.name));
      } else if (ent.isFile()) {
        if (IGNORED_FILES.has(ent.name)) continue;
        const full = path.join(curDir, ent.name);
        const rel = path.relative(absRoot, full).replace(/\\/g, '/');
        try {
          const st = fs.statSync(full);
          let sha256 = null;
          if (st.size <= MAX_HASH_BYTES) {
            const buf = fs.readFileSync(full);
            sha256 = crypto.createHash('sha256').update(buf).digest('hex');
          }
          map.set(rel, {
            sizeBytes: st.size,
            mtimeMs: st.mtimeMs,
            sha256,
          });
        } catch { /* ignore transient file race */ }
      }
    }
  }

  walk(absRoot);
  return map;
}

export function serializeSnapshot(snapshotMap) {
  return Object.fromEntries(snapshotMap.entries());
}

export function deserializeSnapshot(plainObj) {
  const map = new Map();
  if (plainObj && typeof plainObj === 'object') {
    for (const [k, v] of Object.entries(plainObj)) {
      map.set(k, v);
    }
  }
  return map;
}

export function diffWorkspaceSnapshots(projectRoot, beforeMap, afterMap) {
  const changes = [];
  const absRoot = path.resolve(projectRoot);

  for (const [rel, afterInfo] of afterMap.entries()) {
    const beforeInfo = beforeMap.get(rel);
    const absPath = path.join(absRoot, ...rel.split('/'));
    if (!beforeInfo) {
      changes.push({
        path: rel,
        absolutePath: absPath,
        changeType: 'created',
        sizeBytes: afterInfo.sizeBytes,
        sha256: afterInfo.sha256,
      });
    } else {
      const changed =
        beforeInfo.sha256 && afterInfo.sha256
          ? beforeInfo.sha256 !== afterInfo.sha256
          : beforeInfo.sizeBytes !== afterInfo.sizeBytes ||
            Math.abs(afterInfo.mtimeMs - beforeInfo.mtimeMs) > 1;
      if (changed) {
        changes.push({
          path: rel,
          absolutePath: absPath,
          changeType: 'modified',
          sizeBytes: afterInfo.sizeBytes,
          sha256: afterInfo.sha256,
        });
      }
    }
  }

  for (const [rel, beforeInfo] of beforeMap.entries()) {
    if (!afterMap.has(rel)) {
      changes.push({
        path: rel,
        absolutePath: path.join(absRoot, ...rel.split('/')),
        changeType: 'deleted',
        sizeBytes: beforeInfo.sizeBytes,
        sha256: null,
      });
    }
  }

  return changes.sort((a, b) => a.path.localeCompare(b.path));
}

// ─── `ask_question` Normalization & ConnectRPC Interaction Builders ──────────

export function parseAskQuestionOptionText(rawInput) {
  const rawText = String(rawInput ?? '');
  const trimmed = rawText.trim();
  const isRecommended = /\(\s*recommended\s*\)|\[\s*recommended\s*\]/i.test(trimmed);

  let cleanLabel = trimmed
    .replace(/^\s*(?:\(\s*recommended\s*\)|\[\s*recommended\s*\])\s*[:\-–—]?\s*/i, '')
    .replace(/\s*(?:\(\s*recommended\s*\)|\[\s*recommended\s*\])\s*$/i, '')
    .replace(/\s*(?:\(\s*recommended\s*\)|\[\s*recommended\s*\])(?=\s*(?:—|–|\s-\s|:\s))/i, '')
    .trim();

  if (!cleanLabel) {
    cleanLabel = trimmed;
  }

  let title = cleanLabel;
  let description = '';

  const sepMatch = /(?:\s+—\s+|\s*—\s+|\s+—\s*|\s+–\s+|\s+-\s+|:\s+)/.exec(cleanLabel);
  if (sepMatch && sepMatch.index > 0) {
    const left = cleanLabel.slice(0, sepMatch.index).trim();
    const right = cleanLabel.slice(sepMatch.index + sepMatch[0].length).trim();
    if (left && right) {
      title = left;
      description = right;
    }
  }

  return {
    rawText,
    label: cleanLabel,
    title,
    description,
    isRecommended,
  };
}

export function parseRawAskQuestions(raw) {
  if (Array.isArray(raw)) return raw;
  if (typeof raw === 'string') {
    const trimmed = raw.trim();
    if (!trimmed) return null;
    try {
      const parsed = JSON.parse(trimmed);
      if (Array.isArray(parsed)) return parsed;
      if (parsed && typeof parsed === 'object' && parsed.questions !== undefined) {
        return parseRawAskQuestions(parsed.questions);
      }
    } catch {
      return null;
    }
  }
  if (raw && typeof raw === 'object' && raw.questions !== undefined) {
    return parseRawAskQuestions(raw.questions);
  }
  return null;
}

export function isWaitingAskQuestionStep(step) {
  if (!step || typeof step !== 'object') return false;
  if (step.status !== 'CORTEX_STEP_STATUS_WAITING') return false;
  return Boolean(
    step.requestedInteraction?.askQuestion ||
      step.askQuestion ||
      step.metadata?.toolCall?.name === 'ask_question'
  );
}

export function normalizePendingAskQuestion({
  conversationId = '',
  trajectoryId = '',
  stepIndex,
  toolCallId = null,
  rawQuestions = [],
  fallbackQuestions = null,
}) {
  const numericStepIndex = Number(stepIndex);
  if (!Number.isInteger(numericStepIndex) || numericStepIndex < 0) {
    return null;
  }

  const primaryList = parseRawAskQuestions(rawQuestions) || [];
  const secondaryList = parseRawAskQuestions(fallbackQuestions) || [];
  const sourceQuestions = primaryList.length > 0 ? primaryList : secondaryList;
  if (sourceQuestions.length === 0) {
    return null;
  }

  const cleanTrajectoryId = String(trajectoryId || '').trim();
  const questionId = cleanTrajectoryId
    ? `traj_${cleanTrajectoryId}_step_${numericStepIndex}`
    : `traj_${String(conversationId || 'unknown').trim()}_step_${numericStepIndex}`;

  const questions = sourceQuestions.map((q, qIdx) => {
    const fbQ = secondaryList[qIdx] && typeof secondaryList[qIdx] === 'object' ? secondaryList[qIdx] : null;
    const questionText = String(
      q?.question ?? q?.Question ?? fbQ?.question ?? fbQ?.Question ?? ''
    );
    const isMultiSelect = Boolean(
      q?.isMultiSelect ?? q?.is_multi_select ?? fbQ?.isMultiSelect ?? fbQ?.is_multi_select ?? false
    );

    const rawOpts = Array.isArray(q?.options)
      ? q.options
      : Array.isArray(fbQ?.options)
        ? fbQ.options
        : [];

    let recommendedOption = null;
    const options = rawOpts.map((opt, oIdx) => {
      const oneBasedIndex = oIdx + 1;
      const optId =
        opt && typeof opt === 'object' && (opt.id ?? opt.Id) !== undefined && String(opt.id ?? opt.Id).trim() !== ''
          ? String(opt.id ?? opt.Id).trim()
          : String(oneBasedIndex);
      const optRawText =
        typeof opt === 'string'
          ? opt
          : String(opt?.rawText ?? opt?.text ?? opt?.Text ?? opt?.label ?? '');
      const parsedOpt = parseAskQuestionOptionText(optRawText);

      if (parsedOpt.isRecommended && recommendedOption === null) {
        recommendedOption = oneBasedIndex;
      }

      return {
        index: oneBasedIndex,
        id: optId,
        title: parsedOpt.title,
        description: parsedOpt.description,
        label: parsedOpt.label,
        rawText: parsedOpt.rawText,
        isRecommended: parsedOpt.isRecommended,
      };
    });

    return {
      questionIndex: qIdx,
      question: questionText,
      isMultiSelect,
      allowFreeText: true,
      recommendedOption,
      options,
    };
  });

  return {
    questionId,
    trajectoryId: cleanTrajectoryId,
    stepIndex: numericStepIndex,
    toolCallId: toolCallId ? String(toolCallId) : null,
    allowFreeText: true,
    questions,
  };
}

export function buildAskQuestionInteractionPayload({
  conversationId,
  pendingQuestion,
  answers,
}) {
  const cascadeId = String(conversationId || '').trim();
  if (!cascadeId) {
    throw new AgentError('INVALID_ARGS', '提交问题回答时缺少有效的 conversationId');
  }
  if (!pendingQuestion || typeof pendingQuestion !== 'object') {
    throw new AgentError('TASK_NOT_WAITING_INPUT', '当前会话不存在待回答的 pendingQuestion');
  }

  const trajectoryId = String(pendingQuestion.trajectoryId || '').trim();
  if (!trajectoryId) {
    throw new AgentError('ANTIGRAVITY_RPC_ERROR', '待回答问题缺少 trajectoryId，无法提交交互响应');
  }

  const stepIndex = Number(pendingQuestion.stepIndex);
  if (!Number.isInteger(stepIndex) || stepIndex < 0) {
    throw new AgentError('ANTIGRAVITY_RPC_ERROR', '待回答问题缺少有效的 waiting stepIndex');
  }

  const questions = Array.isArray(pendingQuestion.questions) ? pendingQuestion.questions : [];
  if (questions.length === 0) {
    throw new AgentError('ANTIGRAVITY_RPC_ERROR', 'pendingQuestion 中不包含任何问题条目');
  }

  let answersList;
  if (Array.isArray(answers)) {
    answersList = answers;
  } else if (answers && typeof answers === 'object') {
    answersList = [answers];
  } else {
    throw new AgentError('INVALID_ARGS', '必须提供回答内容 (answers)');
  }

  if (answersList.length === 0) {
    throw new AgentError('INVALID_ARGS', '回答列表 (answers) 不能为空');
  }

  const byQuestionIndex = new Map();
  answersList.forEach((ans, idx) => {
    if (!ans || typeof ans !== 'object') {
      throw new AgentError('INVALID_ARGS', `回答项 #${idx} 格式无效`);
    }
    const rawQIdx = ans.questionIndex ?? ans.index;
    const qIdx = rawQIdx !== undefined && rawQIdx !== null ? Number(rawQIdx) : idx;
    if (!Number.isInteger(qIdx) || qIdx < 0 || qIdx >= questions.length) {
      throw new AgentError(
        'INVALID_ARGS',
        `questionIndex (${rawQIdx ?? idx}) 超出有效范围 (0..${questions.length - 1})`
      );
    }
    byQuestionIndex.set(qIdx, ans);
  });

  let answeredCount = 0;
  const responses = questions.map((q, qIdx) => {
    const qOptions = Array.isArray(q.options) ? q.options : [];
    const echoedOptions = qOptions.map((opt, oIdx) => ({
      id: String(opt?.id ?? oIdx + 1),
      text: String(opt?.rawText ?? opt?.text ?? opt?.label ?? ''),
    }));
    const isMultiSelect = Boolean(q.isMultiSelect);
    const ans = byQuestionIndex.get(qIdx);

    if (!ans || ans.skipped === true) {
      return {
        question: String(q.question || ''),
        options: echoedOptions,
        isMultiSelect,
        selectedOptionIds: [],
        writeInResponse: '',
        skipped: true,
      };
    }

    const selectedOptionIds = [];
    const pushUniqueId = (idStr) => {
      const s = String(idStr).trim();
      if (s && !selectedOptionIds.includes(s)) {
        selectedOptionIds.push(s);
      }
    };

    if (Array.isArray(ans.selectedOptionIds) && ans.selectedOptionIds.length > 0) {
      for (const rawId of ans.selectedOptionIds) {
        const idStr = String(rawId ?? '').trim();
        if (!idStr) {
          throw new AgentError('INVALID_ARGS', `问题 #${qIdx} 的 selectedOptionIds 包含空值`);
        }
        const matched = qOptions.find((o) => String(o.id) === idStr);
        if (!matched) {
          throw new AgentError(
            'INVALID_ARGS',
            `问题 #${qIdx} 不存在选项 ID "${idStr}" (可选数量: ${qOptions.length})`
          );
        }
        pushUniqueId(matched.id);
      }
    } else {
      const rawNums =
        ans.optionNumbers ??
        ans.selectedOptionNumbers ??
        ans.optionIndices ??
        ans.options ??
        ans.option ??
        ans.optionNumber ??
        ans.optionIndex;

      if (rawNums !== undefined && rawNums !== null) {
        const numList = Array.isArray(rawNums) ? rawNums : [rawNums];
        for (const item of numList) {
          if (typeof item === 'boolean' || (typeof item === 'string' && item.trim() === '')) {
            throw new AgentError('INVALID_ARGS', `问题 #${qIdx} 的选项序号必须是 1..${qOptions.length} 的正整数`);
          }
          const num = Number(item);
          if (!Number.isInteger(num) || num < 1 || num > qOptions.length) {
            throw new AgentError(
              'INVALID_ARGS',
              `问题 #${qIdx} 的选项序号 ${item} 超出有效范围 (1..${qOptions.length})`
            );
          }
          const matched = qOptions[num - 1];
          pushUniqueId(matched.id);
        }
      } else if (ans.optionId !== undefined && ans.optionId !== null && String(ans.optionId).trim() !== '') {
        const idStr = String(ans.optionId).trim();
        const matched = qOptions.find((o) => String(o.id) === idStr);
        if (!matched) {
          throw new AgentError('INVALID_ARGS', `问题 #${qIdx} 不存在选项 ID "${idStr}"`);
        }
        pushUniqueId(matched.id);
      }
    }

    if (!isMultiSelect && selectedOptionIds.length > 1) {
      throw new AgentError('INVALID_ARGS', `问题 #${qIdx} 为单选问题，不能同时选择多个选项`);
    }

    const rawFreeText = ans.writeInResponse ?? ans.text ?? ans.freeText;
    let writeInResponse = '';
    if (rawFreeText !== undefined && rawFreeText !== null) {
      if (typeof rawFreeText !== 'string') {
        throw new AgentError('INVALID_ARGS', `问题 #${qIdx} 的自由文本回答必须是字符串`);
      }
      writeInResponse = rawFreeText.trim();
    }

    if (!isMultiSelect && selectedOptionIds.length > 0 && writeInResponse.length > 0) {
      throw new AgentError(
        'INVALID_ARGS',
        `问题 #${qIdx} 为单选问题，不能同时提供选项 (--option) 和自由文本 (--text)`
      );
    }

    if (selectedOptionIds.length === 0 && writeInResponse.length === 0) {
      throw new AgentError('INVALID_ARGS', `问题 #${qIdx} 必须提供有效选项或非空自由文本回答`);
    }

    answeredCount += 1;
    return {
      question: String(q.question || ''),
      options: echoedOptions,
      isMultiSelect,
      selectedOptionIds,
      writeInResponse,
      skipped: false,
    };
  });

  if (answeredCount === 0) {
    throw new AgentError('INVALID_ARGS', '至少需要回答一个问题，不能全部跳过');
  }

  return {
    cascadeId,
    interaction: {
      trajectoryId,
      stepIndex,
      askQuestion: {
        responses,
        cancelled: false,
      },
    },
  };
}

// ─── Native Slash Commands, `$` Skills, `@` Mentions & Swarm Inspection ─────

export const UNSUPPORTED_UI_ONLY_SLASH_COMMANDS = Object.freeze({
  feedback: {
    category: 'desktop_ui_only',
    reason: 'Desktop UI client modal action (provideFeedback); never sent via SendUserCascadeMessage',
  },
  btw: {
    category: 'desktop_ui_only',
    reason: 'Desktop UI ephemeral side-question overlay panel (runSideQuestion); not a main conversation command',
  },
  help: {
    category: 'desktop_ui_only',
    reason: 'Desktop UI troubleshooting side-question overlay panel; not a headless Hub slash command',
  },
  usage: {
    category: 'tui_cli_only',
    reason: 'Terminal agy TUI CLI / Desktop Settings quota view only; not a Hub conversation slash command',
  },
  mcp: {
    category: 'tui_cli_only',
    reason: 'Terminal agy TUI CLI / Desktop Customizations GUI view only; not a Hub slash command (use @mcp mention if needed)',
  },
  skills: {
    category: 'tui_cli_only',
    reason: 'Terminal agy TUI CLI / Desktop Customizations GUI view only; not a Hub conversation slash command',
  },
});

const BUILTIN_FALLBACK_SYSTEM_COMMANDS = Object.freeze({
  goal: {
    name: 'goal',
    modelFacingText:
      'The user has marked this task with /goal, indicating that this task is intended to run for a long time without user input, e.g. overnight. You should be extra thorough and only stop when you are confident the goal has been completely fulfilled. The system will force you to continue execution, prompting you to audit your work until completion. Once complete, include <!-- GOAL_COMPLETE --> in your response. If the user explicitly asked to stop or cancel this goal, include <!-- GOAL_CANCELLED --> in your response to cancel the goal.',
    type: 'SLASH_COMMAND_TYPE_SYSTEM',
    icon: 'timer',
  },
  compact: {
    name: 'compact',
    type: 'SLASH_COMMAND_TYPE_SYSTEM',
    icon: 'collapse_all',
  },
  schedule: {
    name: 'schedule',
    modelFacingText: 'Please use the schedule tool to create a schedule as specified by the user',
    type: 'SLASH_COMMAND_TYPE_SYSTEM',
    icon: 'schedule',
  },
  browser: {
    name: 'browser',
    modelFacingText:
      '<SUBAGENT>The user has explicitly added the `browser` subagent. You must use this subagent via the `invoke_subagent` tool to process their request.</SUBAGENT>',
    type: 'SLASH_COMMAND_TYPE_SYSTEM',
    icon: 'language',
  },
  plan: {
    name: 'plan',
    modelFacingText:
      '<PLAN>The user is requesting that you think and plan carefully before executing the upcoming task.</PLAN>',
    type: 'SLASH_COMMAND_TYPE_SYSTEM',
    icon: 'ballot',
  },
  'grill-me': {
    name: 'grill-me',
    modelFacingText:
      '<GRILL_ME>\nThe user has requested that you interview them about every aspect of their task until you\'ve reach a shared understanding.\n</GRILL_ME>',
    type: 'SLASH_COMMAND_TYPE_SYSTEM',
    icon: 'forum',
  },
  teamwork: {
    name: 'teamwork',
    modelFacingText:
      '<TEAMWORK>\nThe user wants the teamwork multi-agent team to take on their request.\n</TEAMWORK>',
    type: 'SLASH_COMMAND_TYPE_SYSTEM',
    icon: 'graph_2',
  },
  learn: {
    name: 'learn',
    modelFacingText:
      '<LEARN>\nThe user invoked /learn to persist reusable behaviors from recent interactions, corrections, or successes.\n</LEARN>',
    type: 'SLASH_COMMAND_TYPE_SYSTEM',
    icon: 'lightbulb_2',
  },
  boost: {
    name: 'boost',
    modelFacingText:
      '<ORCHESTRATOR>\nFor every incoming request, you must first decide which routine to follow: Solo or Delegation.\n</ORCHESTRATOR>',
    type: 'SLASH_COMMAND_TYPE_SYSTEM',
    icon: 'bolt',
  },
});

const LEADING_SLASH_TOKEN_RE = /^\/([A-Za-z0-9][A-Za-z0-9_-]*(?::[A-Za-z0-9_-]+)*)$/;
const LEADING_SKILL_TOKEN_RE = /^\$([A-Za-z0-9][A-Za-z0-9_-]*)$/;

export function isDaemonSwarmMemberName(name, role = '') {
  const cleanName = String(name || '').trim();
  const cleanRole = String(role || '').trim();
  if (/^(?:monitor|narrator)(?:[-_]\d+)?$/i.test(cleanName)) return true;
  if (/\((?:monitor|narrator)\)/i.test(cleanRole)) return true;
  return false;
}

function throwUnsupportedSlashCommandError(lowerName) {
  const meta = UNSUPPORTED_UI_ONLY_SLASH_COMMANDS[lowerName];
  const label = meta?.category === 'desktop_ui_only' ? '桌面本地 UI 弹窗/侧边栏专属指令' : '终端 TUI / 本地设置面板专属指令';
  throw new AgentError(
    'UNSUPPORTED_SLASH_COMMAND',
    `斜杠命令 "/${lowerName}" 属于${label} (${meta?.reason || 'UI/TUI-only'})，不支持远程无头会话结构化下发`,
    {
      command: `/${lowerName}`,
      category: meta?.category || 'ui_only',
      reason: meta?.reason || 'Unsupported Desktop-UI/TUI-only command',
    }
  );
}

function parseMarkdownFrontmatter(rawContent) {
  const txt = String(rawContent || '');
  const m = /^---\r?\n([\s\S]*?)\r?\n---(?:\r?\n|$)/.exec(txt);
  if (!m) return { attrs: {}, body: txt };
  const attrs = {};
  for (const line of m[1].split(/\r?\n/)) {
    const kv = /^\s*([A-Za-z0-9_-]+)\s*:\s*(.*?)\s*$/.exec(line);
    if (kv) {
      let val = kv[2];
      if ((val.startsWith('"') && val.endsWith('"')) || (val.startsWith("'") && val.endsWith("'"))) {
        val = val.slice(1, -1);
      }
      attrs[kv[1]] = val;
    }
  }
  return { attrs, body: txt.slice(m[0].length) };
}

function discoverLocalSkillsOnDisk(workspacePath = '', antigravityDataDir = '') {
  const skillsByName = new Map();
  const agDir = antigravityDataDir ? path.resolve(antigravityDataDir) : getAntigravityDataDir();
  const geminiRoot = path.dirname(agDir);

  const candidateRoots = [];
  // Order from lowest to highest precedence so workspace overrides global/builtin
  candidateRoots.push(path.join(agDir, 'builtin', 'skills'));
  const pluginsDir = path.join(geminiRoot, 'config', 'plugins');
  if (fs.existsSync(pluginsDir)) {
    try {
      for (const pEnt of fs.readdirSync(pluginsDir, { withFileTypes: true })) {
        if (pEnt.isDirectory()) {
          candidateRoots.push(path.join(pluginsDir, pEnt.name, 'skills'));
        }
      }
    } catch { /* ignore */ }
  }
  candidateRoots.push(path.join(agDir, 'skills'));
  candidateRoots.push(path.join(geminiRoot, 'config', 'skills'));
  if (workspacePath) {
    const absWs = path.resolve(workspacePath);
    candidateRoots.push(path.join(absWs, '.gemini', 'skills'));
    candidateRoots.push(path.join(absWs, '.agents', 'skills'));
  }

  for (const root of candidateRoots) {
    if (!fs.existsSync(root)) continue;
    let entries = [];
    try {
      entries = fs.readdirSync(root, { withFileTypes: true });
    } catch {
      continue;
    }
    for (const ent of entries) {
      if (!ent.isDirectory()) continue;
      const skillMdPath = path.join(root, ent.name, 'SKILL.md');
      if (!fs.existsSync(skillMdPath)) continue;
      try {
        const raw = fs.readFileSync(skillMdPath, 'utf-8');
        const { attrs } = parseMarkdownFrontmatter(raw);
        const canonicalName = String(attrs.name || ent.name).trim();
        if (!canonicalName) continue;
        const absSkillPath = path.resolve(skillMdPath);
        const info = {
          name: canonicalName,
          modelFacingText: `<SKILL>The user requested you read and use the "${canonicalName}" skill. The path to the skill file is:\n${absSkillPath}</SKILL>`,
          type: 'SLASH_COMMAND_TYPE_SKILL',
          definitionPath: absSkillPath,
        };
        const logoSvg = path.join(root, ent.name, 'logo.svg');
        if (fs.existsSync(logoSvg)) {
          info.logo = pathToFileURL(path.resolve(logoSvg)).href;
        }
        if (canonicalName === 'swarm') {
          info.icon = 'hub';
        }
        skillsByName.set(canonicalName.toLowerCase(), info);
      } catch { /* skip unreadable skill */ }
    }
  }

  return skillsByName;
}

function discoverLocalWorkflowsOnDisk(workspacePath = '') {
  const workflowsByName = new Map();
  if (!workspacePath) return workflowsByName;
  const wfDir = path.join(path.resolve(workspacePath), '.agents', 'workflows');
  if (!fs.existsSync(wfDir)) return workflowsByName;
  let entries = [];
  try {
    entries = fs.readdirSync(wfDir, { withFileTypes: true });
  } catch {
    return workflowsByName;
  }
  for (const ent of entries) {
    if (!ent.isFile() || !ent.name.toLowerCase().endsWith('.md')) continue;
    const fullPath = path.resolve(wfDir, ent.name);
    try {
      const raw = fs.readFileSync(fullPath, 'utf-8');
      const { attrs, body } = parseMarkdownFrontmatter(raw);
      const baseName = path.basename(ent.name, path.extname(ent.name));
      const wfName = String(attrs.name || baseName).trim();
      if (!wfName) continue;
      workflowsByName.set(wfName.toLowerCase(), {
        path: fullPath,
        name: wfName,
        description: String(attrs.description || '').trim(),
        content: body.trim() || raw.trim(),
        uri: pathToFileURL(fullPath).href,
      });
    } catch { /* ignore */ }
  }
  return workflowsByName;
}

function normalizeSlashCatalogInput(catalog = null, workspacePath = '', antigravityDataDir = '') {
  const commandsByName = new Map();
  const workflowsByName = new Map();
  let localSkillsByName = new Map();

  const ingestCommandDef = (keyHint, entry) => {
    if (!entry || typeof entry !== 'object') return;
    const info = entry.info && typeof entry.info === 'object' ? entry.info : entry;
    const name = String(info.name || keyHint || '').trim();
    if (!name) return;
    commandsByName.set(name.toLowerCase(), { ...info, name });
  };

  const ingestWorkflowDef = (keyHint, wf) => {
    if (!wf || typeof wf !== 'object') return;
    const wfPath = String(wf.path || wf.recipeId || '').trim();
    const fallbackName = wfPath ? path.basename(wfPath, path.extname(wfPath)) : '';
    const name = String(wf.name || wf.title || keyHint || fallbackName).trim();
    if (!name) return;
    const uri =
      wf.uri ||
      (wfPath
        ? (() => {
            try {
              return pathToFileURL(path.resolve(wfPath)).href;
            } catch {
              return '';
            }
          })()
        : '');
    workflowsByName.set(name.toLowerCase(), {
      path: wfPath || name,
      name,
      description: String(wf.description || ''),
      content: String(wf.content ?? wf.systemPrompt ?? ''),
      uri,
    });
  };

  if (catalog && typeof catalog === 'object') {
    if (catalog.commandsByName instanceof Map) {
      for (const [k, v] of catalog.commandsByName.entries()) ingestCommandDef(k, v);
    } else if (catalog.commandsByName && typeof catalog.commandsByName === 'object') {
      for (const [k, v] of Object.entries(catalog.commandsByName)) ingestCommandDef(k, v);
    }
    if (Array.isArray(catalog.commands)) {
      for (const cmd of catalog.commands) ingestCommandDef('', cmd);
    }

    if (catalog.workflowsByName instanceof Map) {
      for (const [k, v] of catalog.workflowsByName.entries()) ingestWorkflowDef(k, v);
    } else if (catalog.workflowsByName && typeof catalog.workflowsByName === 'object') {
      for (const [k, v] of Object.entries(catalog.workflowsByName)) ingestWorkflowDef(k, v);
    }
    if (Array.isArray(catalog.workflows)) {
      for (const wf of catalog.workflows) ingestWorkflowDef('', wf);
    }

    if (catalog.localSkillsByName instanceof Map) {
      localSkillsByName = new Map(catalog.localSkillsByName);
    } else if (catalog.localSkillsByName && typeof catalog.localSkillsByName === 'object') {
      for (const [k, v] of Object.entries(catalog.localSkillsByName)) {
        if (v && typeof v === 'object') {
          localSkillsByName.set(String(k).toLowerCase(), v);
        }
      }
    }
  }

  // Always discover local disk skills/workflows as supplementary fallback for `$skill` or offline calls
  if (localSkillsByName.size === 0) {
    localSkillsByName = discoverLocalSkillsOnDisk(workspacePath, antigravityDataDir);
  }
  if (workflowsByName.size === 0 && workspacePath) {
    for (const [k, v] of discoverLocalWorkflowsOnDisk(workspacePath).entries()) {
      workflowsByName.set(k, v);
    }
  }

  // If no Hub catalog commands were supplied at all (offline/unit fallback), seed builtin system commands + local skills
  if (commandsByName.size === 0 && (!catalog || (!catalog.commandsByName && !Array.isArray(catalog.commands)))) {
    for (const [k, info] of Object.entries(BUILTIN_FALLBACK_SYSTEM_COMMANDS)) {
      commandsByName.set(k, { ...info });
    }
    for (const [k, info] of localSkillsByName.entries()) {
      if (!commandsByName.has(k)) {
        commandsByName.set(k, { ...info });
      }
    }
  }

  return {
    commandsByName,
    workflowsByName,
    localSkillsByName,
  };
}

/**
 * Fast synchronous preflight check rejecting unsupported Desktop-UI/TUI-only leading slash commands
 * (`/feedback`, `/btw`, `/help`, `/usage`, `/mcp`, `/skills`) before conversation creation or queueing.
 */
export function validateLeadingSlashCommands(promptText, catalog = null, workspacePath = '') {
  const raw = String(promptText ?? '');
  if (!raw) return { ok: true };

  // Do not skip leading newlines — commands must start on line 1 at index 0 (after optional spaces/tabs)
  const leadingSpacesMatch = /^[ \t]*/.exec(raw);
  let pos = leadingSpacesMatch ? leadingSpacesMatch[0].length : 0;
  if (pos >= raw.length || raw[pos] === '\r' || raw[pos] === '\n') {
    return { ok: true };
  }

  const normCatalog = catalog ? normalizeSlashCatalogInput(catalog, workspacePath) : null;

  while (pos < raw.length) {
    const rest = raw.slice(pos);
    const tokMatch = /^([^\s]+)/.exec(rest);
    if (!tokMatch) break;
    const token = tokMatch[1];

    const slashMatch = LEADING_SLASH_TOKEN_RE.exec(token);
    if (slashMatch) {
      const lower = slashMatch[1].toLowerCase();
      if (Object.prototype.hasOwnProperty.call(UNSUPPORTED_UI_ONLY_SLASH_COMMANDS, lower)) {
        throwUnsupportedSlashCommandError(lower);
      }
      if (normCatalog) {
        const known =
          normCatalog.commandsByName.has(lower) ||
          normCatalog.workflowsByName.has(lower) ||
          normCatalog.localSkillsByName.has(lower);
        if (!known) break;
      } else if (
        !Object.prototype.hasOwnProperty.call(BUILTIN_FALLBACK_SYSTEM_COMMANDS, lower) &&
        lower !== 'swarm' &&
        lower !== 'automation' &&
        lower !== 'plugin'
      ) {
        // Without a live catalog, stop scanning after an unknown `/foo` token so prose like `/unknown /usage` won't false-trigger
        break;
      }
      pos += token.length;
      const wsMatch = /^\s+/.exec(raw.slice(pos));
      if (!wsMatch) break;
      pos += wsMatch[0].length;
      continue;
    }

    const skillMatch = LEADING_SKILL_TOKEN_RE.exec(token);
    if (skillMatch) {
      const lower = skillMatch[1].toLowerCase();
      if (normCatalog) {
        const cmdInfo = normCatalog.commandsByName.get(lower);
        const isKnownSkill =
          (cmdInfo && cmdInfo.type === 'SLASH_COMMAND_TYPE_SKILL') ||
          normCatalog.localSkillsByName.has(lower);
        if (!isKnownSkill) break;
      }
      pos += token.length;
      const wsMatch = /^\s+/.exec(raw.slice(pos));
      if (!wsMatch) break;
      pos += wsMatch[0].length;
      continue;
    }

    break;
  }

  return { ok: true };
}

function splitCodeAndPlainTextSegments(text) {
  const segments = [];
  const codePattern = /(```[\s\S]*?(?:```|$)|`[^`\r\n]*`)/g;
  let lastIndex = 0;
  let match;
  while ((match = codePattern.exec(text)) !== null) {
    if (match.index > lastIndex) {
      segments.push({ isCode: false, value: text.slice(lastIndex, match.index) });
    }
    segments.push({ isCode: true, value: match[0] });
    lastIndex = match.index + match[0].length;
  }
  if (lastIndex < text.length) {
    segments.push({ isCode: false, value: text.slice(lastIndex) });
  }
  return segments;
}

function resolveContainedWorkspaceMention(rawCandidate, absWorkspace, absWorkspaceReal, wsUri) {
  const cleanCandidate = String(rawCandidate || '').trim();
  if (!cleanCandidate || !absWorkspace) return null;

  const resolved = path.isAbsolute(cleanCandidate)
    ? path.resolve(cleanCandidate)
    : path.resolve(absWorkspace, cleanCandidate);

  const rel = path.relative(absWorkspace, resolved);
  if (!rel || rel.startsWith('..') || path.isAbsolute(rel)) {
    return null;
  }
  if (!fs.existsSync(resolved)) {
    return null;
  }

  let st;
  try {
    st = fs.statSync(resolved);
    if (!st.isFile() && !st.isDirectory()) return null;
    if (absWorkspaceReal) {
      const realTarget = fs.realpathSync(resolved);
      const realRel = path.relative(absWorkspaceReal, realTarget);
      if (!realRel || realRel.startsWith('..') || path.isAbsolute(realRel)) {
        return null;
      }
    }
  } catch {
    return null;
  }

  const relPosixPath = rel.split(path.sep).join('/');
  const absoluteUri = pathToFileURL(resolved).href;
  const scopeKey = st.isDirectory() ? 'directory' : 'file';

  return {
    relPosixPath,
    scopeKey,
    item: {
      item: {
        [scopeKey]: {
          absoluteUri,
          workspaceUrisToRelativePaths: {
            [wsUri]: relPosixPath,
          },
        },
      },
    },
  };
}

function buildBodyItemsWithWorkspaceMentions(bodyText, workspacePath = '') {
  const items = [];
  const attachedPaths = [];
  const seenPaths = new Set();

  if (!bodyText) {
    return { items, attachedPaths };
  }

  let absWorkspace = '';
  let absWorkspaceReal = '';
  let wsUri = '';
  if (workspacePath) {
    absWorkspace = path.resolve(workspacePath);
    if (fs.existsSync(absWorkspace)) {
      wsUri = pathToFileURL(absWorkspace).href;
      try {
        absWorkspaceReal = fs.realpathSync(absWorkspace);
      } catch {
        absWorkspaceReal = absWorkspace;
      }
    } else {
      absWorkspace = '';
    }
  }

  if (!absWorkspace) {
    return { items: [{ text: bodyText }], attachedPaths };
  }

  let textBuf = '';
  const flushText = () => {
    if (textBuf.length > 0) {
      const prev = items[items.length - 1];
      if (prev && typeof prev.text === 'string' && !prev.item) {
        prev.text += textBuf;
      } else {
        items.push({ text: textBuf });
      }
      textBuf = '';
    }
  };

  const segments = splitCodeAndPlainTextSegments(bodyText);
  const mentionPattern = /@\[([^\]]+)\]|@([^\s`"'<>]+)/g;

  for (const seg of segments) {
    if (seg.isCode) {
      textBuf += seg.value;
      continue;
    }

    const plain = seg.value;
    let lastIdx = 0;
    mentionPattern.lastIndex = 0;
    let m;
    while ((m = mentionPattern.exec(plain)) !== null) {
      const matchStart = m.index;
      const fullMatch = m[0];
      const prevChar = matchStart > 0 ? plain[matchStart - 1] : '';

      // Avoid matching mid-word / email addresses like `user@example.com`
      if (matchStart > 0 && !/[\s([{"'“‘]/.test(prevChar)) {
        continue;
      }

      let resolvedMention = null;
      let trailingSuffix = '';

      if (m[1] !== undefined) {
        // Explicit bracket syntax `@[path]`
        resolvedMention = resolveContainedWorkspaceMention(
          m[1],
          absWorkspace,
          absWorkspaceReal,
          wsUri
        );
      } else if (m[2] !== undefined) {
        const rawPathToken = m[2];
        resolvedMention = resolveContainedWorkspaceMention(
          rawPathToken,
          absWorkspace,
          absWorkspaceReal,
          wsUri
        );
        if (!resolvedMention) {
          const stripped = rawPathToken.replace(/[,.;:!?)}\]'"”’]+$/, '');
          if (stripped && stripped.length < rawPathToken.length) {
            const retry = resolveContainedWorkspaceMention(
              stripped,
              absWorkspace,
              absWorkspaceReal,
              wsUri
            );
            if (retry) {
              resolvedMention = retry;
              trailingSuffix = rawPathToken.slice(stripped.length);
            }
          }
        }
      }

      if (!resolvedMention) {
        continue;
      }

      if (matchStart > lastIdx) {
        textBuf += plain.slice(lastIdx, matchStart);
      }
      flushText();
      items.push(resolvedMention.item);
      if (!seenPaths.has(resolvedMention.relPosixPath)) {
        seenPaths.add(resolvedMention.relPosixPath);
        attachedPaths.push(resolvedMention.relPosixPath);
      }
      if (trailingSuffix) {
        textBuf += trailingSuffix;
      }
      lastIdx = matchStart + fullMatch.length;
    }

    if (lastIdx < plain.length) {
      textBuf += plain.slice(lastIdx);
    }
  }

  flushText();
  return { items, attachedPaths };
}

/**
 * Strict Leading-Prefix Structured Item Builder (`TextOrScopeItem[]`) for `SendUserCascadeMessage`.
 *
 * STRICT RULE:
 *   - ONLY `/command` and `$skill` tokens in the leading whitespace-delimited prefix starting at
 *     index 0 of `promptText` (before any normal word, punctuation, markdown `#`/`>`, or code fence)
 *     are parsed as commands/skills!
 *   - Any `/swarm`, `/goal`, etc. appearing after normal text begins remains untouched literal `{ text }`.
 *   - Repeated leading commands are deduplicated in first-seen order.
 *   - Leading Desktop-UI/TUI-only commands (`feedback`, `btw`, `help`, `usage`, `mcp`, `skills`)
 *     throw `AgentError('UNSUPPORTED_SLASH_COMMAND', ...)` (exit code 2).
 *   - Outside inline/fenced backticks, in-workspace `@relPath` / `@[path]` tokens that exist on disk
 *     convert into `PathScopeItem` (`item.file` or `item.directory`).
 */
export function buildStructuredCascadeItems({
  promptText,
  prompt,
  text,
  workspacePath = '',
  catalog = null,
  antigravityDataDir = '',
} = {}) {
  const rawPrompt = String(promptText ?? prompt ?? text ?? '');
  const normCatalog = normalizeSlashCatalogInput(catalog, workspacePath, antigravityDataDir);

  const leadingScopeItems = [];
  const seenLeadingKeys = new Set();
  const activatedCommands = [];
  const activatedSkills = [];
  const seenSkills = new Set();
  let hasSwarm = false;
  let hasGoal = false;

  // Allow optional horizontal whitespace on line 1 before the first leading command token;
  // never skip leading newlines, headings, quotes, code fences, or prose words.
  const initWs = /^[ \t]*/.exec(rawPrompt);
  const initPos = initWs ? initWs[0].length : 0;
  let cursor = 0;

  if (initPos < rawPrompt.length && rawPrompt[initPos] !== '\r' && rawPrompt[initPos] !== '\n') {
    let scanPos = initPos;
    let consumedAnyLeading = false;

    while (scanPos < rawPrompt.length) {
      const rest = rawPrompt.slice(scanPos);
      const tokMatch = /^([^\s]+)/.exec(rest);
      if (!tokMatch) break;
      const token = tokMatch[1];

      const slashMatch = LEADING_SLASH_TOKEN_RE.exec(token);
      if (slashMatch) {
        const lower = slashMatch[1].toLowerCase();
        if (Object.prototype.hasOwnProperty.call(UNSUPPORTED_UI_ONLY_SLASH_COMMANDS, lower)) {
          throwUnsupportedSlashCommandError(lower);
        }

        const cmdInfo =
          normCatalog.commandsByName.get(lower) || normCatalog.localSkillsByName.get(lower) || null;
        if (cmdInfo) {
          const canonicalName = String(cmdInfo.name || slashMatch[1]);
          const dedupKey = `slash:${canonicalName.toLowerCase()}`;
          if (!seenLeadingKeys.has(dedupKey)) {
            seenLeadingKeys.add(dedupKey);
            leadingScopeItems.push({
              item: {
                slashCommand: {
                  info: { ...cmdInfo },
                },
              },
            });
            activatedCommands.push(`/${canonicalName}`);
            if (canonicalName.toLowerCase() === 'swarm') {
              hasSwarm = true;
            } else if (canonicalName.toLowerCase() === 'goal') {
              hasGoal = true;
            } else if (
              cmdInfo.type === 'SLASH_COMMAND_TYPE_SKILL' &&
              !seenSkills.has(canonicalName.toLowerCase())
            ) {
              seenSkills.add(canonicalName.toLowerCase());
              activatedSkills.push(canonicalName);
            }
          }
          consumedAnyLeading = true;
          cursor = scanPos + token.length;
          const nextWs = /^\s+/.exec(rawPrompt.slice(cursor));
          if (!nextWs) break;
          scanPos = cursor + nextWs[0].length;
          continue;
        }

        const wf = normCatalog.workflowsByName.get(lower) || null;
        if (wf) {
          const canonicalWfName = String(wf.name || slashMatch[1]);
          const dedupKey = `recipe:${canonicalWfName.toLowerCase()}`;
          if (!seenLeadingKeys.has(dedupKey)) {
            seenLeadingKeys.add(dedupKey);
            const recipePayload = {
              recipeId: String(wf.path || canonicalWfName),
              title: canonicalWfName,
              description: String(wf.description || ''),
              systemPrompt: String(wf.content || ''),
            };
            if (wf.uri) {
              recipePayload.uri = String(wf.uri);
            }
            leadingScopeItems.push({
              item: {
                recipe: recipePayload,
              },
            });
            activatedCommands.push(`/${canonicalWfName}`);
          }
          consumedAnyLeading = true;
          cursor = scanPos + token.length;
          const nextWs = /^\s+/.exec(rawPrompt.slice(cursor));
          if (!nextWs) break;
          scanPos = cursor + nextWs[0].length;
          continue;
        }

        // Unknown `/foo` token (e.g. `/etc/hosts` or unrecognized slash word): treat as start of normal text!
        break;
      }

      const skillMatch = LEADING_SKILL_TOKEN_RE.exec(token);
      if (skillMatch) {
        const lower = skillMatch[1].toLowerCase();
        const fromCommands = normCatalog.commandsByName.get(lower);
        const skillInfo =
          (fromCommands && fromCommands.type === 'SLASH_COMMAND_TYPE_SKILL' ? fromCommands : null) ||
          normCatalog.localSkillsByName.get(lower) ||
          null;

        if (skillInfo) {
          const canonicalName = String(skillInfo.name || skillMatch[1]);
          const dedupKey = `slash:${canonicalName.toLowerCase()}`;
          if (!seenLeadingKeys.has(dedupKey)) {
            seenLeadingKeys.add(dedupKey);
            leadingScopeItems.push({
              item: {
                slashCommand: {
                  info: { ...skillInfo },
                },
              },
            });
            activatedCommands.push(`$${canonicalName}`);
            if (canonicalName.toLowerCase() === 'swarm') {
              hasSwarm = true;
            }
            if (!seenSkills.has(canonicalName.toLowerCase())) {
              seenSkills.add(canonicalName.toLowerCase());
              activatedSkills.push(canonicalName);
            }
          }
          consumedAnyLeading = true;
          cursor = scanPos + token.length;
          const nextWs = /^\s+/.exec(rawPrompt.slice(cursor));
          if (!nextWs) break;
          scanPos = cursor + nextWs[0].length;
          continue;
        }

        // Unknown `$foo` (e.g. `$100` or `$PATH`): treat as start of normal text!
        break;
      }

      // First normal word, `@file`, punctuation, markdown `#`/`>`, or code fence -> stop leading command scan!
      break;
    }

    if (!consumedAnyLeading) {
      cursor = 0;
    }
  }

  const items = [];
  leadingScopeItems.forEach((scopeItem, idx) => {
    if (idx > 0) {
      items.push({ text: ' ' });
    }
    items.push(scopeItem);
  });

  let remainingBody = rawPrompt.slice(cursor);
  if (leadingScopeItems.length > 0) {
    if (remainingBody.trim() === '') {
      remainingBody = '';
    } else if (/^[ \t]+/.test(remainingBody)) {
      // Collapse multi-space separator between last leading command and body to a single leading space
      // matching native Desktop `SendUserCascadeMessage` wire output (`{ text: " <task text>" }`)
      remainingBody = ` ${remainingBody.replace(/^[ \t]+/, '')}`;
    } else if (!/^\s/.test(remainingBody)) {
      remainingBody = ` ${remainingBody}`;
    }
  }

  const { items: bodyItems, attachedPaths } = buildBodyItemsWithWorkspaceMentions(
    remainingBody,
    workspacePath
  );
  for (const bi of bodyItems) {
    items.push(bi);
  }

  if (items.length === 0) {
    items.push({ text: rawPrompt });
  }

  return {
    items,
    activatedCommands,
    activatedSkills,
    attachedPaths,
    hasSwarm,
    hasGoal,
  };
}

function countNonEmptyLinesSafe(filePath) {
  if (!fs.existsSync(filePath)) return 0;
  try {
    const raw = fs.readFileSync(filePath, 'utf-8');
    if (!raw) return 0;
    let count = 0;
    for (const line of raw.split(/\r?\n/)) {
      if (line.trim()) count += 1;
    }
    return count;
  } catch {
    return 0;
  }
}

/**
 * Reads native Antigravity swarm artifacts under `<brain>/<cid>/.system_generated/swarm/`
 * (`{ swarm.json, members.json, board.jsonl, plan.json }`) and computes ground-truth
 * `swarmState` (excluding daemon `monitor*` / `narrator*` watchers from active worker counts).
 */
export function inspectSwarmArtifacts(conversationId, options = {}) {
  const cid = String(conversationId || '').trim();
  if (!cid) return null;

  const agDir = options?.antigravityDataDir
    ? path.resolve(options.antigravityDataDir)
    : getAntigravityDataDir();
  const swarmDir = path.join(agDir, 'brain', cid, '.system_generated', 'swarm');
  if (!fs.existsSync(swarmDir)) return null;

  const swarmJsonPath = path.join(swarmDir, 'swarm.json');
  const membersJsonPath = path.join(swarmDir, 'members.json');
  const boardJsonlPath = path.join(swarmDir, 'board.jsonl');
  const planJsonPath = path.join(swarmDir, 'plan.json');

  const hasSwarmJson = fs.existsSync(swarmJsonPath);
  const hasMembersJson = fs.existsSync(membersJsonPath);
  const hasBoardJsonl = fs.existsSync(boardJsonlPath);
  if (!hasSwarmJson && !hasMembersJson && !hasBoardJsonl) {
    return null;
  }

  let swarmJson = null;
  let membersJson = null;
  let planJson = null;
  let latestMtimeMs = 0;

  for (const p of [swarmJsonPath, membersJsonPath, boardJsonlPath, planJsonPath]) {
    if (!fs.existsSync(p)) continue;
    try {
      const st = fs.statSync(p);
      if (st.mtimeMs > latestMtimeMs) latestMtimeMs = st.mtimeMs;
    } catch { /* ignore */ }
  }

  if (hasSwarmJson) {
    try {
      swarmJson = JSON.parse(fs.readFileSync(swarmJsonPath, 'utf-8'));
    } catch {
      swarmJson = null;
    }
  }
  if (hasMembersJson) {
    try {
      membersJson = JSON.parse(fs.readFileSync(membersJsonPath, 'utf-8'));
    } catch {
      membersJson = null;
    }
  }
  if (fs.existsSync(planJsonPath)) {
    try {
      planJson = JSON.parse(fs.readFileSync(planJsonPath, 'utf-8'));
    } catch {
      planJson = null;
    }
  }

  const boardMessages = [];
  let latestBoardSeq = 0;
  let coordinatorDonePost = false;
  const workerDoneAgents = new Set();

  if (hasBoardJsonl) {
    try {
      const rawLines = fs.readFileSync(boardJsonlPath, 'utf-8').split(/\r?\n/).filter(Boolean);
      for (const line of rawLines) {
        try {
          const msg = JSON.parse(line);
          if (!msg || typeof msg !== 'object') continue;
          boardMessages.push(msg);
          const seq = Number(msg.seq || 0);
          if (seq > latestBoardSeq) latestBoardSeq = seq;
          const agentName = String(msg.agent || '').trim();
          const msgText = String(msg.text || '').trim();
          const isDoneTagged = /^\s*(?:@\S+\s+)*\[done\](?:\s|$)/i.test(msgText);
          if (isDoneTagged) {
            if (agentName === 'coordinator') {
              coordinatorDonePost = true;
            } else if (agentName) {
              workerDoneAgents.add(agentName.toLowerCase());
            }
          }
        } catch { /* skip malformed jsonl line */ }
      }
    } catch { /* ignore */ }
  }

  const rawMembersObj =
    membersJson?.members && typeof membersJson.members === 'object' ? membersJson.members : {};
  const memberEntries = Object.entries(rawMembersObj);
  const memberCount = memberEntries.length;

  const dbDescendantsById =
    options?.dbDescendantsById instanceof Map ? options.dbDescendantsById : null;

  let coordinatorEntry = null;
  const nonCoordinatorMembers = [];
  const daemonMemberIds = [];
  let activeWorkerCount = 0;
  let unkilledWorkerCount = 0;
  let totalWorkerTranscriptLines = 0;

  for (const [memberName, rawM] of memberEntries) {
    const m = rawM && typeof rawM === 'object' ? rawM : {};
    const memberCid = String(m.conversation_id || '').trim();
    const role = String(m.role || (memberName === 'coordinator' ? 'coordinator' : 'worker'));
    const phase = String(m.phase || '');
    const desiredState = String(m.desired_state || '');
    const wakeMode = String(m.wake_mode || '');
    const killed =
      Boolean(m.killed) ||
      phase === 'KILLED' ||
      desiredState === 'KILLED';
    const lastReadSeq = Number(m.last_read_seq || 0);
    const lastNudgedSeq = Number(m.last_nudged_seq || 0);

    if (memberName === 'coordinator' || role === 'coordinator') {
      coordinatorEntry = {
        name: memberName,
        conversationId: memberCid,
        role,
        phase,
        desiredState,
        wakeMode,
        killed,
        lastReadSeq,
        lastNudgedSeq,
      };
      continue;
    }

    const isDaemon = isDaemonSwarmMemberName(memberName, role);
    if (isDaemon && memberCid) {
      daemonMemberIds.push(memberCid);
    }

    let workerTrLines = 0;
    if (memberCid && !isDaemon) {
      const workerTrPath = path.join(
        agDir,
        'brain',
        memberCid,
        '.system_generated',
        'logs',
        'transcript.jsonl'
      );
      workerTrLines = countNonEmptyLinesSafe(workerTrPath);
      totalWorkerTranscriptLines += workerTrLines;
    }

    const dbChild = memberCid && dbDescendantsById ? dbDescendantsById.get(memberCid) || null : null;
    const dbChildKilled = Number(dbChild?.killed || 0) === 1;
    const effectivelyKilled = killed || dbChildKilled;

    let isWorkerActive = false;
    if (!effectivelyKilled && !isDaemon) {
      unkilledWorkerCount += 1;
      const dbChildRunning =
        Boolean(dbChild) &&
        (dbChild.status === 'CASCADE_RUN_STATUS_RUNNING' || Number(dbChild.not_fully_idle || 0) === 1);
      const dbStepCount = dbChild ? Number(dbChild.step_count || 0) : 0;
      const newlySpawnedZeroSteps = dbStepCount === 0 && workerTrLines === 0;
      const hasUnreadBoardNudge = lastNudgedSeq > lastReadSeq;
      const workerPostedDone = workerDoneAgents.has(memberName.toLowerCase());

      // Before coordinator `[done]` (and before worker is killed), any unkilled non-daemon worker
      // that is running, newly spawned (0 steps), has unread nudges, is waiting on peers, or hasn't posted [done]
      // is still active in the swarm!
      if (
        dbChildRunning ||
        newlySpawnedZeroSteps ||
        hasUnreadBoardNudge ||
        (!coordinatorDonePost && !workerPostedDone)
      ) {
        isWorkerActive = true;
        activeWorkerCount += 1;
      }
    }

    nonCoordinatorMembers.push({
      name: memberName,
      conversationId: memberCid,
      role,
      phase,
      desiredState,
      wakeMode,
      killed: effectivelyKilled,
      isDaemon,
      isActive: isWorkerActive,
      lastReadSeq,
      lastNudgedSeq,
      transcriptLines: workerTrLines,
    });
  }

  const coordinatorUnreadWakeup = Boolean(
    coordinatorEntry &&
      !coordinatorEntry.killed &&
      coordinatorEntry.lastNudgedSeq > coordinatorEntry.lastReadSeq
  );

  const nonDaemonWorkers = nonCoordinatorMembers.filter((m) => !m.isDaemon);
  const allNonDaemonKilledOrDone =
    nonDaemonWorkers.length > 0 &&
    nonDaemonWorkers.every(
      (m) => m.killed || workerDoneAgents.has(m.name.toLowerCase())
    );
  const coordinatorCaughtUpWithDoneWorkers =
    allNonDaemonKilledOrDone &&
    !coordinatorUnreadWakeup &&
    activeWorkerCount === 0;

  const hasDonePost = Boolean(coordinatorDonePost || coordinatorCaughtUpWithDoneWorkers);
  const recentActivityMs = latestMtimeMs > 0 ? Math.max(0, Date.now() - latestMtimeMs) : null;

  // Turn-1 / mid-swarm busy check:
  // Busy if any non-daemon worker is active, OR coordinator has unread board nudges,
  // OR swarm files were just created (< 3s ago) with 0 non-daemon workers added yet and no [done].
  const justCreatedSwarm =
    nonDaemonWorkers.length === 0 &&
    !coordinatorDonePost &&
    recentActivityMs !== null &&
    recentActivityMs < 3000;

  const isBusy = Boolean(
    activeWorkerCount > 0 ||
      coordinatorUnreadWakeup ||
      justCreatedSwarm
  );

  return {
    active: true,
    isBusy,
    swarmId: String(swarmJson?.swarm_id || cid),
    title: membersJson?.title ? String(membersJson.title) : null,
    createdAt: swarmJson?.created_at ? String(swarmJson.created_at) : null,
    hasPlan: Boolean(planJson),
    memberCount,
    nonCoordinatorMembers,
    daemonMemberIds,
    activeWorkerCount,
    unkilledWorkerCount,
    boardMessageCount: boardMessages.length,
    latestBoardSeq,
    hasDonePost,
    coordinatorDonePost,
    coordinatorUnreadWakeup,
    recentActivityMs,
    totalWorkerTranscriptLines,
  };
}

export function createAntigravityDriver({
  dataDir,
  antigravityDataDir = '',
  antigravityExePath,
  launchTimeoutMs = 45_000,
  guardIdleEscapePolls = 20,
  audit,
}) {
  const faultInjectPath = path.join(dataDir, 'fault-inject.json');
  const effectiveGuardEscapePolls =
    Number.isInteger(Number(guardIdleEscapePolls)) && Number(guardIdleEscapePolls) >= 2
      ? Number(guardIdleEscapePolls)
      : 20;

  const resolveAgDataDir = () =>
    antigravityDataDir ? path.resolve(antigravityDataDir) : getAntigravityDataDir();
  const resolveGeminiDir = () =>
    antigravityDataDir ? path.dirname(path.resolve(antigravityDataDir)) : getGeminiRootDir();

  // Per-conversation unbroken full-tree idle poll tracker for `/swarm` & `/goal` safety escape hatch
  const guardIdleTracker = new Map();

  // In-memory model config & slash command catalog caches
  let cachedModelConfigState = {
    fetchedAt: 0,
    httpPort: 0,
    defaultModelEnum: '',
    models: [],
  };
  const slashCatalogCache = new Map();

  function checkLocalFaultInjection(hookPoint) {
    if (!fs.existsSync(faultInjectPath)) return;
    let fi;
    try {
      fi = JSON.parse(fs.readFileSync(faultInjectPath, 'utf-8'));
    } catch {
      return;
    }
    if (!fi || !fi.enabled) return;
    if (Array.isArray(fi.hooks) && fi.hooks.length > 0 && !fi.hooks.includes(hookPoint)) {
      return;
    }
    if (fi.consumeOnce) {
      try { fs.unlinkSync(faultInjectPath); } catch { /* ignore */ }
    }
    throw new AgentError(
      fi.code || 'ANTIGRAVITY_NOT_LOGGED_IN',
      fi.message || '模拟故障注入：本机 Antigravity 当前未登录或登录已过期',
      { faultInjected: true, hookPoint }
    );
  }

  function discoverActiveHub() {
    const daemonDir = path.join(resolveAgDataDir(), 'daemon');
    if (!fs.existsSync(daemonDir)) {
      return { ok: false, reason: 'daemon_dir_not_found' };
    }
    let files = [];
    try {
      files = fs
        .readdirSync(daemonDir)
        .filter((f) => f.startsWith('hub_') && f.endsWith('.json'))
        .map((f) => {
          const full = path.join(daemonDir, f);
          let mtimeMs = 0;
          try { mtimeMs = fs.statSync(full).mtimeMs; } catch { /* ignore */ }
          return { name: f, full, mtimeMs };
        })
        .sort((a, b) => b.mtimeMs - a.mtimeMs);
    } catch {
      return { ok: false, reason: 'daemon_dir_unreadable' };
    }

    for (const hf of files) {
      try {
        const raw = JSON.parse(fs.readFileSync(hf.full, 'utf-8'));
        const pid = Number(raw?.pid);
        const httpPort = Number(raw?.httpPort);
        const csrfToken = String(raw?.csrfToken || '');
        if (pid && httpPort && csrfToken && isPidAlive(pid)) {
          return {
            ok: true,
            pid,
            httpPort,
            httpsPort: Number(raw?.httpsPort || 0),
            lsVersion: String(raw?.lsVersion || ''),
            csrfToken,
            hubFile: hf.name,
          };
        }
      } catch { /* try next */ }
    }
    return { ok: false, reason: 'no_live_hub_process' };
  }

  async function callHubRpc(hub, endpoint, body = {}, timeoutMs = 12_000) {
    const res = await fetch(`http://127.0.0.1:${hub.httpPort}/${endpoint}`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'Connect-Protocol-Version': '1',
        'x-antigravity-csrf-token': hub.csrfToken,
        'x-codeium-csrf-token': hub.csrfToken,
      },
      body: JSON.stringify(body),
      signal: AbortSignal.timeout(timeoutMs),
    });

    const text = await res.text();
    let json = null;
    try {
      json = text ? JSON.parse(text) : {};
    } catch {
      json = null;
    }

    if (res.status === 401 || res.status === 403) {
      throw new AgentError(
        'ANTIGRAVITY_NOT_LOGGED_IN',
        `Antigravity 本地接口返回鉴权失败 (HTTP ${res.status})`,
        { endpoint, status: res.status }
      );
    }
    if (!res.ok) {
      const msg = json?.message || text.slice(0, 300) || `HTTP ${res.status}`;
      if (/unauthenticated|not logged in|login required|oauth|auth token/i.test(msg)) {
        throw new AgentError('ANTIGRAVITY_NOT_LOGGED_IN', `Antigravity 登录态无效: ${msg}`, {
          endpoint,
          status: res.status,
        });
      }
      throw new AgentError('ANTIGRAVITY_RPC_ERROR', `RPC ${endpoint} 失败 (HTTP ${res.status}): ${msg}`, {
        endpoint,
        status: res.status,
        rpcCode: json?.code || null,
      });
    }
    return json || {};
  }

  let cachedAuthState = {
    checkedAt: 0,
    pid: 0,
    result: null,
  };

  async function checkHubLocalResponsive(hub) {
    await callHubRpc(
      hub,
      'product.v1.ConversationService/ListConversations',
      { pageSize: 1 },
      4000
    );
    return true;
  }

  async function probeAuthOnHub(hub, { allowCache = true } = {}) {
    checkLocalFaultInjection('auth_check');

    if (
      allowCache &&
      cachedAuthState.result?.loggedIn &&
      cachedAuthState.pid === hub.pid &&
      Date.now() - cachedAuthState.checkedAt < 60_000
    ) {
      return cachedAuthState.result;
    }

    // Primary check: GetUserStatus verifies real authenticated profile & quota tier without
    // false-failing on GetAuthStatus's tight internal Go oauth2 context deadline over proxies.
    for (let attempt = 1; attempt <= 2; attempt++) {
      try {
        const userRes = await callHubRpc(
          hub,
          'exa.language_server_pb.LanguageServerService/GetUserStatus',
          {},
          12_000
        );
        const us = userRes?.userStatus || {};
        if (us.email || us.name) {
          const okResult = {
            loggedIn: true,
            userName: us.name || null,
            planName: us.planStatus?.planInfo?.planName || null,
            reason: null,
          };
          cachedAuthState = {
            checkedAt: Date.now(),
            pid: hub.pid,
            result: okResult,
          };
          return okResult;
        }
        // Empty userStatus profile -> genuinely logged out
        cachedAuthState = { checkedAt: 0, pid: 0, result: null };
        return {
          loggedIn: false,
          reason: 'GetUserStatus returned empty user profile (not logged in)',
          planName: null,
        };
      } catch (err) {
        if (err instanceof AgentError && err.code === 'ANTIGRAVITY_NOT_LOGGED_IN') {
          cachedAuthState = { checkedAt: 0, pid: 0, result: null };
          return { loggedIn: false, reason: err.message, planName: null };
        }
        if (attempt === 1) {
          await sleep(500);
          continue;
        }
      }
    }

    // Secondary fallback: GetAuthStatus
    const authData = await callHubRpc(
      hub,
      'exa.language_server_pb.LanguageServerService/GetAuthStatus',
      {},
      12_000
    );
    if (authData?.authResult?.hasValidAuth === true) {
      const okResult = {
        loggedIn: true,
        userName: cachedAuthState.result?.userName || null,
        planName: cachedAuthState.result?.planName || null,
        reason: null,
      };
      cachedAuthState = {
        checkedAt: Date.now(),
        pid: hub.pid,
        result: okResult,
      };
      return okResult;
    }

    const uiMsg = String(authData?.authResult?.uiMessage || '');
    if (/deadline exceeded|timeout/i.test(uiMsg)) {
      throw new AgentError(
        'ANTIGRAVITY_RPC_ERROR',
        `Antigravity 校验上游账号超时 (${uiMsg})，请检查本机网络/代理`
      );
    }

    cachedAuthState = { checkedAt: 0, pid: 0, result: null };
    return {
      loggedIn: false,
      reason: uiMsg || 'GetAuthStatus returned hasValidAuth=false',
      planName: null,
    };
  }

  async function getStatus() {
    checkLocalFaultInjection('status');
    const hub = discoverActiveHub();
    if (!hub.ok) {
      return {
        running: false,
        reason: hub.reason,
        pid: null,
        httpPort: null,
        lsVersion: null,
        loggedIn: false,
        planName: null,
        exeInstalled: Boolean(antigravityExePath && fs.existsSync(antigravityExePath)),
      };
    }

    // First verify local Hub HTTP server is responsive (~10ms)
    try {
      await checkHubLocalResponsive(hub);
    } catch (err) {
      if (err instanceof AgentError && err.code === 'ANTIGRAVITY_NOT_LOGGED_IN') {
        throw err;
      }
      return {
        running: false,
        reason: `hub_unreachable: ${err.message}`,
        pid: hub.pid,
        httpPort: hub.httpPort,
        lsVersion: hub.lsVersion,
        loggedIn: false,
        planName: null,
        exeInstalled: Boolean(antigravityExePath && fs.existsSync(antigravityExePath)),
      };
    }

    const auth = await probeAuthOnHub(hub);
    return {
      running: true,
      pid: hub.pid,
      httpPort: hub.httpPort,
      lsVersion: hub.lsVersion,
      loggedIn: auth.loggedIn,
      authReason: auth.reason,
      userName: auth.userName || null,
      planName: auth.planName || null,
      exeInstalled: Boolean(antigravityExePath && fs.existsSync(antigravityExePath)),
    };
  }

  let launchingPromise = null;

  async function ensureReady() {
    checkLocalFaultInjection('ensure_ready');

    const existing = discoverActiveHub();
    if (existing.ok) {
      try {
        const auth = await probeAuthOnHub(existing);
        if (!auth.loggedIn) {
          throw new AgentError(
            'ANTIGRAVITY_NOT_LOGGED_IN',
            `本机 Antigravity 当前未登录或登录态已过期 (${auth.reason || 'unauthenticated'})`
          );
        }
        return existing;
      } catch (err) {
        if (err instanceof AgentError && err.code === 'ANTIGRAVITY_NOT_LOGGED_IN') {
          throw err;
        }
        // Hub socket might be stale during restart; fall through to launch/wait
      }
    }

    if (!antigravityExePath || !fs.existsSync(antigravityExePath)) {
      throw new AgentError(
        'ANTIGRAVITY_NOT_INSTALLED',
        `未找到本机 Antigravity 可执行文件: ${antigravityExePath}`
      );
    }

    if (!launchingPromise) {
      launchingPromise = (async () => {
        audit?.info('Antigravity is not running; auto-launching Antigravity.exe', {
          exe: antigravityExePath,
        });
        const child = spawn(antigravityExePath, [], {
          detached: true,
          stdio: 'ignore',
          windowsHide: false,
        });
        child.unref();

        const deadline = Date.now() + launchTimeoutMs;
        while (Date.now() < deadline) {
          await sleep(1200);
          const hub = discoverActiveHub();
          if (!hub.ok) continue;
          try {
            const auth = await probeAuthOnHub(hub);
            if (!auth.loggedIn) {
              throw new AgentError(
                'ANTIGRAVITY_NOT_LOGGED_IN',
                `Antigravity 已启动但未登录 (${auth.reason || 'unauthenticated'})`
              );
            }
            audit?.info('Antigravity auto-launch succeeded and Hub is ready', {
              pid: hub.pid,
              httpPort: hub.httpPort,
              lsVersion: hub.lsVersion,
            });
            return hub;
          } catch (err) {
            if (err instanceof AgentError && err.code === 'ANTIGRAVITY_NOT_LOGGED_IN') {
              throw err;
            }
          }
        }

        throw new AgentError(
          'ANTIGRAVITY_LAUNCH_TIMEOUT',
          `自动拉起 Antigravity 超时 (${Math.round(launchTimeoutMs / 1000)}s 内 Hub 未就绪)`
        );
      })().finally(() => {
        launchingPromise = null;
      });
    }

    return launchingPromise;
  }

  // ─── Registered Projects Helpers ───────────────────────────────────────────

  function readRegisteredProjectsFromDisk() {
    const projDir = path.join(resolveGeminiDir(), 'config', 'projects');
    if (!fs.existsSync(projDir)) return [];
    const results = [];
    let files = [];
    try {
      files = fs.readdirSync(projDir).filter((f) => f.endsWith('.json'));
    } catch {
      return [];
    }

    for (const f of files) {
      try {
        const raw = JSON.parse(fs.readFileSync(path.join(projDir, f), 'utf-8'));
        if (!raw || raw.sidecar || !raw.id) continue;
        const folderUri = raw.projectResources?.resources?.[0]?.folderUri || '';
        const localPath = folderUri ? fileUriToLocalPath(folderUri) : '';
        if (!localPath) continue;
        results.push({
          projectId: String(raw.id),
          name: String(raw.name || path.basename(localPath)),
          path: localPath,
          folderUri,
        });
      } catch { /* skip malformed */ }
    }
    return results;
  }

  async function registerProjectInAntigravity(name, absDir) {
    const folderUri = pathToFileURL(absDir).href;
    const hub = discoverActiveHub();
    if (hub.ok) {
      try {
        const res = await callHubRpc(
          hub,
          'exa.language_server_pb.LanguageServerService/CreateProject',
          {
            project: {
              name,
              projectResources: {
                resources: [{ folderUri }],
              },
              permissionGrants: { v2Migrated: true },
              settings: {},
              isWorkspaceOnly: false,
            },
          },
          8000
        );
        // Best-effort workspace trust grant so agent runs never block on workspace trust modal
        await callHubRpc(
          hub,
          'exa.language_server_pb.LanguageServerService/SetWorkspaceTrust',
          { folderUri, trusted: true },
          4000
        ).catch(() => {});

        if (res?.project?.id) {
          return String(res.project.id);
        }
      } catch {
        // Fallback to disk registration below
      }
    }

    const projDir = path.join(resolveGeminiDir(), 'config', 'projects');
    fs.mkdirSync(projDir, { recursive: true });
    const id = crypto.randomUUID();
    const record = {
      id,
      name,
      projectResources: {
        resources: [{ folderUri }],
      },
      permissionGrants: { v2Migrated: true },
      settings: {},
      isWorkspaceOnly: false,
    };
    fs.writeFileSync(path.join(projDir, `${id}.json`), JSON.stringify(record, null, 2), 'utf-8');
    return id;
  }

  async function unregisterProjectInAntigravity(projectId, absDir) {
    const hub = discoverActiveHub();
    if (projectId && hub.ok) {
      await callHubRpc(
        hub,
        'exa.language_server_pb.LanguageServerService/DeleteProject',
        { projectId },
        6000
      ).catch(() => {});
    }

    const projDir = path.join(resolveGeminiDir(), 'config', 'projects');
    if (!fs.existsSync(projDir)) return;
    const targetCmp = absDir ? path.resolve(absDir).toLowerCase() : '';
    for (const f of fs.readdirSync(projDir).filter((x) => x.endsWith('.json'))) {
      const full = path.join(projDir, f);
      try {
        const raw = JSON.parse(fs.readFileSync(full, 'utf-8'));
        if (raw?.sidecar) continue;
        const pUri = raw?.projectResources?.resources?.[0]?.folderUri || '';
        const pLocal = pUri ? fileUriToLocalPath(pUri).toLowerCase() : '';
        if ((projectId && raw?.id === projectId) || (targetCmp && pLocal === targetCmp)) {
          fs.unlinkSync(full);
        }
      } catch { /* ignore */ }
    }
  }

  function readWorkspaceConversationStats() {
    const dbPath = path.join(resolveAgDataDir(), 'conversation_summaries.db');
    const byPathCmp = new Map();
    if (!fs.existsSync(dbPath)) return byPathCmp;

    let db = null;
    try {
      db = new DatabaseSync(dbPath, { open: true, readOnly: true });
      const rows = db
        .prepare(
          `SELECT conversation_id, workspace_uris, status, not_fully_idle, last_modified_time
             FROM conversation_summaries
            WHERE parent_conversation_id = '' AND killed = 0
            ORDER BY last_modified_time DESC
            LIMIT 200`
        )
        .all();

      for (const r of rows) {
        let uris = [];
        try { uris = JSON.parse(r.workspace_uris || '[]'); } catch { uris = []; }
        if (!Array.isArray(uris) || !uris[0]) continue;
        const localPath = fileUriToLocalPath(uris[0]);
        if (!localPath) continue;
        const key = localPath.toLowerCase();

        const rawStatus = String(r.status || '');
        let st = 'idle';
        if (rawStatus === 'CASCADE_RUN_STATUS_RUNNING' || Number(r.not_fully_idle) === 1) {
          st = 'running';
        } else if (rawStatus.includes('WAIT')) {
          st = 'waiting_approval';
        } else if (rawStatus.includes('ERROR')) {
          st = 'error';
        }

        const existing = byPathCmp.get(key);
        if (!existing) {
          byPathCmp.set(key, {
            conversationCount: 1,
            latestConversationId: r.conversation_id,
            recentStatus: st,
            lastUpdatedAt: r.last_modified_time || null,
          });
        } else {
          existing.conversationCount += 1;
          if (st === 'running') existing.recentStatus = 'running';
        }
      }
    } catch { /* ignore sqlite busy */ } finally {
      try { db?.close(); } catch { /* ignore */ }
    }
    return byPathCmp;
  }

  // ─── Dynamic Model Config & Slash Command / Workflow Discovery ─────────────

  function readStatePbtxtDefaultModelEnum() {
    const candidates = [
      path.join(resolveAgDataDir(), 'antigravity_state.pbtxt'),
      path.join(resolveGeminiDir(), 'antigravity_state.pbtxt'),
    ];
    for (const statePath of candidates) {
      try {
        if (!fs.existsSync(statePath)) continue;
        const txt = fs.readFileSync(statePath, 'utf-8');
        const m = /^\s*last_selected_agent_model:\s*(MODEL_[A-Z0-9_]+)\s*$/m.exec(txt);
        if (m?.[1]) return m[1].trim();
      } catch { /* ignore */ }
    }
    return '';
  }

  async function fetchHubModelConfigCatalog(hub, { forceRefresh = false } = {}) {
    if (
      !forceRefresh &&
      cachedModelConfigState.httpPort === hub.httpPort &&
      cachedModelConfigState.defaultModelEnum &&
      Date.now() - cachedModelConfigState.fetchedAt < 60_000
    ) {
      return cachedModelConfigState;
    }

    try {
      const data = await callHubRpc(
        hub,
        'exa.language_server_pb.LanguageServerService/GetCascadeModelConfigData',
        {
          metadata: { ideName: 'antigravity', extensionName: 'antigravity', locale: 'zh-CN' },
        },
        6000
      );
      const rawConfigs = Array.isArray(data?.clientModelConfigs) ? data.clientModelConfigs : [];
      const models = [];
      for (const cfg of rawConfigs) {
        const modelEnum = String(cfg?.modelOrAlias?.model || '').trim();
        const alias = String(cfg?.modelOrAlias?.alias || '').trim();
        const label = String(cfg?.label || modelEnum || alias).trim();
        if (modelEnum && /^MODEL_[A-Z0-9_]+$/.test(modelEnum)) {
          models.push({ modelEnum, alias, label });
        }
      }
      const overrideEnum = String(data?.defaultOverrideModelConfig?.modelOrAlias?.model || '').trim();
      const defaultModelEnum =
        (/^MODEL_[A-Z0-9_]+$/.test(overrideEnum) ? overrideEnum : '') ||
        models[0]?.modelEnum ||
        readStatePbtxtDefaultModelEnum() ||
        'MODEL_PLACEHOLDER_M37';

      cachedModelConfigState = {
        fetchedAt: Date.now(),
        httpPort: hub.httpPort,
        defaultModelEnum,
        models,
      };
      return cachedModelConfigState;
    } catch (err) {
      if (err instanceof AgentError && err.code === 'ANTIGRAVITY_NOT_LOGGED_IN') {
        throw err;
      }
      const fallbackEnum =
        (cachedModelConfigState.httpPort === hub.httpPort && cachedModelConfigState.defaultModelEnum) ||
        readStatePbtxtDefaultModelEnum() ||
        'MODEL_PLACEHOLDER_M37';
      return {
        fetchedAt: Date.now(),
        httpPort: hub.httpPort,
        defaultModelEnum: fallbackEnum,
        models: cachedModelConfigState.models || [],
      };
    }
  }

  async function resolvePlannerModelEnum(hub, requestedModel = '', { strictMatchOnly = false } = {}) {
    const clean = String(requestedModel || '').trim();
    if (/^MODEL_[A-Z0-9_]+$/.test(clean)) {
      return clean;
    }

    const cat = await fetchHubModelConfigCatalog(hub);
    if (clean) {
      const lower = clean.toLowerCase();
      const exact = cat.models.find(
        (m) =>
          m.modelEnum.toLowerCase() === lower ||
          (m.alias && m.alias.toLowerCase() === lower) ||
          m.label.toLowerCase() === lower
      );
      if (exact) return exact.modelEnum;

      if (lower === 'pro' || lower === 'flash' || lower === 'opus' || lower === 'sonnet') {
        const keywordHit = cat.models.find((m) => m.label.toLowerCase().includes(lower));
        if (keywordHit) return keywordHit.modelEnum;
      }

      if (strictMatchOnly) {
        return '';
      }
    }

    return cat.defaultModelEnum || 'MODEL_PLACEHOLDER_M37';
  }

  async function fetchSlashCommandCatalog({
    hub = null,
    workspacePath = '',
    projectId = '',
    cascadeId = '',
    model = '',
    forceRefresh = false,
  } = {}) {
    const activeHub = hub && hub.ok ? hub : discoverActiveHub();
    const absWs = workspacePath ? path.resolve(workspacePath) : '';
    const wsUri = absWs ? pathToFileURL(absWs).href : '';
    const cleanProjectId = String(projectId || '').trim();
    const cleanCascadeId = String(cascadeId || '').trim();
    const cacheKey = `${activeHub.ok ? activeHub.httpPort : 'offline'}|${absWs.toLowerCase()}|${cleanProjectId}`;

    if (!forceRefresh && slashCatalogCache.has(cacheKey)) {
      const cached = slashCatalogCache.get(cacheKey);
      if (cached && Date.now() - cached.fetchedAt < 10_000) {
        return { ...cached.catalog, wasCached: true };
      }
    }

    const localSkillsByName = discoverLocalSkillsOnDisk(absWs, resolveAgDataDir());
    const localWorkflowsByName = discoverLocalWorkflowsOnDisk(absWs);

    if (!activeHub.ok) {
      const offlineNorm = normalizeSlashCatalogInput(
        { localSkillsByName, workflowsByName: localWorkflowsByName },
        absWs,
        resolveAgDataDir()
      );
      return {
        ...offlineNorm,
        commands: [],
        workflows: [],
        resolvedModelEnum: 'MODEL_PLACEHOLDER_M37',
        workspaceUri: wsUri,
        fromHubRpc: false,
        wasCached: false,
      };
    }

    const primaryEnum = await resolvePlannerModelEnum(activeHub, model);
    const enumCandidates = [];
    for (const cand of [primaryEnum, 'MODEL_PLACEHOLDER_M37', 'MODEL_PLACEHOLDER_M26']) {
      if (cand && !enumCandidates.includes(cand)) {
        enumCandidates.push(cand);
      }
    }

    let rawCommands = null;
    let resolvedModelEnum = enumCandidates[0] || 'MODEL_PLACEHOLDER_M37';
    let fromHubRpc = false;

    for (let i = 0; i < enumCandidates.length; i += 1) {
      const candidateEnum = enumCandidates[i];
      const reqBody = {
        workspaceUris: wsUri ? [wsUri] : [],
        cascadeConfig: {
          plannerConfig: {
            requestedModel: {
              model: candidateEnum,
            },
          },
        },
      };
      if (cleanCascadeId) reqBody.cascadeId = cleanCascadeId;
      if (cleanProjectId) reqBody.projectId = cleanProjectId;

      try {
        const slashData = await callHubRpc(
          activeHub,
          'exa.language_server_pb.LanguageServerService/GetSlashCommands',
          reqBody,
          8000
        );
        rawCommands = Array.isArray(slashData?.commands) ? slashData.commands : [];
        resolvedModelEnum = candidateEnum;
        fromHubRpc = true;
        break;
      } catch (err) {
        if (err instanceof AgentError && err.code === 'ANTIGRAVITY_NOT_LOGGED_IN') {
          throw err;
        }
        // Retry next fallback MODEL_PLACEHOLDER_* if model enum failed validation on GetSlashCommands
        if (i === 0) {
          await fetchHubModelConfigCatalog(activeHub, { forceRefresh: true }).catch(() => {});
          const refreshedEnum = cachedModelConfigState.defaultModelEnum;
          if (refreshedEnum && !enumCandidates.includes(refreshedEnum)) {
            enumCandidates.splice(1, 0, refreshedEnum);
          }
        }
      }
    }

    let rawWorkflows = [];
    try {
      const wfData = await callHubRpc(
        activeHub,
        'exa.language_server_pb.LanguageServerService/GetAllWorkflows',
        { workspaceUris: wsUri ? [wsUri] : [] },
        6000
      );
      if (Array.isArray(wfData?.workflows)) {
        rawWorkflows = wfData.workflows;
      }
    } catch (err) {
      if (err instanceof AgentError && err.code === 'ANTIGRAVITY_NOT_LOGGED_IN') {
        throw err;
      }
    }

    const normalized = normalizeSlashCatalogInput(
      fromHubRpc
        ? {
            commands: rawCommands,
            workflows: rawWorkflows,
            localSkillsByName,
          }
        : {
            localSkillsByName,
            workflows: rawWorkflows,
            workflowsByName: localWorkflowsByName,
          },
      absWs,
      resolveAgDataDir()
    );

    // Ensure disk workflows are also present if GetAllWorkflows was empty or unimplemented on mock Hub
    for (const [k, wf] of localWorkflowsByName.entries()) {
      if (!normalized.workflowsByName.has(k)) {
        normalized.workflowsByName.set(k, wf);
      }
    }

    const catalog = {
      commands: rawCommands || [],
      workflows: rawWorkflows,
      commandsByName: normalized.commandsByName,
      workflowsByName: normalized.workflowsByName,
      localSkillsByName: normalized.localSkillsByName,
      resolvedModelEnum,
      workspaceUri: wsUri,
      fromHubRpc,
      wasCached: false,
    };

    if (fromHubRpc) {
      slashCatalogCache.set(cacheKey, {
        fetchedAt: Date.now(),
        catalog,
      });
    }

    return catalog;
  }

  async function prepareStructuredCascadeItems({
    hub,
    workspacePath = '',
    projectId = '',
    cascadeId = '',
    prompt = '',
    model = '',
  }) {
    const rawPrompt = String(prompt ?? '');
    // Preflight reject unsupported Desktop-UI/TUI-only leading commands before any RPC
    validateLeadingSlashCommands(rawPrompt);

    let catalog = await fetchSlashCommandCatalog({
      hub,
      workspacePath,
      projectId,
      cascadeId,
      model,
      forceRefresh: false,
    });

    let structured = buildStructuredCascadeItems({
      promptText: rawPrompt,
      workspacePath,
      catalog,
      antigravityDataDir: resolveAgDataDir(),
    });

    // If catalog came from cache and a leading `/cmd` or `$skill` wasn't matched, refresh once
    const trimmed = rawPrompt.replace(/^[ \t]+/, '');
    if (
      catalog.wasCached &&
      structured.activatedCommands.length === 0 &&
      (trimmed.startsWith('/') || trimmed.startsWith('$'))
    ) {
      catalog = await fetchSlashCommandCatalog({
        hub,
        workspacePath,
        projectId,
        cascadeId,
        model,
        forceRefresh: true,
      });
      structured = buildStructuredCascadeItems({
        promptText: rawPrompt,
        workspacePath,
        catalog,
        antigravityDataDir: resolveAgDataDir(),
      });
    }

    return { catalog, structured };
  }

  // ─── Cascade Execution, Transcript Inspection & Cancellation ───────────────

  async function startCascadeTask({
    projectId = '',
    projectName = '',
    projectPath,
    title,
    prompt,
    model = '',
  }) {
    checkLocalFaultInjection('task_send');
    const rawPrompt = String(prompt ?? '');
    // Validate unsupported Desktop-UI/TUI-only leading slash commands BEFORE Hub / CreateConversation!
    validateLeadingSlashCommands(rawPrompt);

    const hub = await ensureReady();
    const absDir = path.resolve(projectPath);
    const wsUri = pathToFileURL(absDir).href;

    let effectiveProjectId = String(projectId || '').trim();
    if (!effectiveProjectId) {
      effectiveProjectId = await registerProjectInAntigravity(
        projectName || path.basename(absDir),
        absDir
      );
    }

    // Ensure workspace trust before dispatching task
    await callHubRpc(
      hub,
      'exa.language_server_pb.LanguageServerService/SetWorkspaceTrust',
      { folderUri: wsUri, trusted: true },
      4000
    ).catch(() => {});

    const effectiveModel = String(model || '').trim() || 'pro';

    // Build & validate structured `items[]` BEFORE creating the conversation so invalid commands never leak orphan sessions
    const { structured } = await prepareStructuredCascadeItems({
      hub,
      workspacePath: absDir,
      projectId: effectiveProjectId,
      prompt: rawPrompt,
      model: effectiveModel,
    });

    // Step 1: Create empty project-bound conversation omitting `prompt` (preserves projectId, title, model, tags, and stopHooks/swarm mixins)
    const createBody = {
      projectId: effectiveProjectId,
      title: String(title || projectName || path.basename(absDir)).slice(0, 120),
      model: effectiveModel,
      tags: ['clawbridge-agent'],
    };

    const createData = await callHubRpc(
      hub,
      'product.v1.ConversationService/CreateConversation',
      createBody,
      25_000
    );

    const cascadeId = String(
      createData?.conversation?.id || createData?.id || ''
    ).trim();
    if (!cascadeId) {
      throw new AgentError(
        'ANTIGRAVITY_RPC_ERROR',
        'CreateConversation 未返回有效的会话 ID'
      );
    }

    // Step 2: Deliver structured `TextOrScopeItem[]` via `SendUserCascadeMessage`; rollback conversation on error
    const sendBody = {
      cascadeId,
      items: structured.items,
      metadata: {
        ideName: 'antigravity',
        extensionName: 'antigravity',
        locale: 'zh-CN',
      },
      deliveryStrategy: 'MESSAGE_DELIVERY_STRATEGY_NEXT_INVOCATION',
    };

    try {
      await callHubRpc(
        hub,
        'exa.language_server_pb.LanguageServerService/SendUserCascadeMessage',
        sendBody,
        25_000
      );
    } catch (sendErr) {
      await callHubRpc(
        hub,
        'product.v1.ConversationService/DeleteConversation',
        { conversationId: cascadeId },
        5000
      ).catch(() => {});
      throw sendErr;
    }

    guardIdleTracker.delete(cascadeId);

    return {
      conversationId: cascadeId,
      projectId: effectiveProjectId,
      model: effectiveModel,
      hubPort: hub.httpPort,
      items: structured.items,
      activatedCommands: structured.activatedCommands,
      activatedSkills: structured.activatedSkills,
      attachedPaths: structured.attachedPaths,
      hasSwarm: structured.hasSwarm,
      hasGoal: structured.hasGoal,
    };
  }

  async function sendCascadeMessage({
    conversationId,
    workspacePath = '',
    projectPath = '',
    projectId = '',
    prompt,
    model = '',
  } = {}) {
    checkLocalFaultInjection('task_message');
    const cid = String(conversationId || '').trim();
    if (!cid) {
      throw new AgentError('INVALID_ARGS', '续发会话消息时缺少有效的 conversationId');
    }
    const rawPrompt = String(prompt ?? '');
    if (!rawPrompt.trim()) {
      throw new AgentError('INVALID_ARGS', '续发消息提示词 (--prompt) 不能为空');
    }

    // Reject unsupported Desktop-UI/TUI-only leading slash commands immediately
    validateLeadingSlashCommands(rawPrompt);

    const hub = await ensureReady();
    const effectiveWs = workspacePath || projectPath || '';
    const absDir = effectiveWs ? path.resolve(effectiveWs) : '';
    const cleanModel = String(model || '').trim();

    const { structured } = await prepareStructuredCascadeItems({
      hub,
      workspacePath: absDir,
      projectId: String(projectId || '').trim(),
      cascadeId: cid,
      prompt: rawPrompt,
      model: cleanModel,
    });

    const sendBody = {
      cascadeId: cid,
      items: structured.items,
      metadata: {
        ideName: 'antigravity',
        extensionName: 'antigravity',
        locale: 'zh-CN',
      },
      deliveryStrategy: 'MESSAGE_DELIVERY_STRATEGY_NEXT_INVOCATION',
    };

    // Only attach `requestedModel.model` when `cleanModel` resolves to a valid `MODEL_*` enum (#256 Model Enum Trap)
    if (cleanModel) {
      const explicitEnum = await resolvePlannerModelEnum(hub, cleanModel, { strictMatchOnly: true });
      if (explicitEnum && /^MODEL_[A-Z0-9_]+$/.test(explicitEnum)) {
        sendBody.cascadeConfig = {
          plannerConfig: {
            requestedModel: {
              model: explicitEnum,
            },
          },
        };
      }
    }

    const rpcResponse = await callHubRpc(
      hub,
      'exa.language_server_pb.LanguageServerService/SendUserCascadeMessage',
      sendBody,
      25_000
    );

    guardIdleTracker.delete(cid);

    return {
      ok: true,
      conversationId: cid,
      hubPort: hub.httpPort,
      items: structured.items,
      activatedCommands: structured.activatedCommands,
      activatedSkills: structured.activatedSkills,
      attachedPaths: structured.attachedPaths,
      hasSwarm: structured.hasSwarm,
      hasGoal: structured.hasGoal,
      rpcResponse,
    };
  }

  function parseConversationTranscript(conversationId) {
    const logDir = path.join(resolveAgDataDir(), 'brain', conversationId, '.system_generated', 'logs');
    const trPath = path.join(logDir, 'transcript.jsonl');
    const trFullPath = path.join(logDir, 'transcript_full.jsonl');

    if (!fs.existsSync(trPath)) {
      return {
        exists: false,
        totalSteps: 0,
        userCount: 0,
        modelStepCount: 0,
        lastStepHasToolCalls: false,
        hasErrorStep: false,
        errorMessage: null,
        hasUnansweredAskQuestion: false,
        unansweredAskQuestion: null,
        hasPendingSystemWakeup: false,
        pendingSystemWakeupReason: null,
        activatedCommands: [],
        latestTurnCommands: [],
        goalDeclared: false,
        goalActive: false,
        goalState: null,
        replyText: '',
        messages: [],
        toolActions: [],
      };
    }

    const lines = fs.readFileSync(trPath, 'utf-8').split(/\r?\n/).filter(Boolean);
    let fullLines = null;
    const getFullStep = (idx) => {
      if (!fs.existsSync(trFullPath)) return null;
      if (!fullLines) {
        try {
          fullLines = fs.readFileSync(trFullPath, 'utf-8').split(/\r?\n/);
        } catch {
          fullLines = [];
        }
      }
      if (!fullLines[idx]) return null;
      try {
        return JSON.parse(fullLines[idx]);
      } catch {
        return null;
      }
    };

    let userCount = 0;
    let modelStepCount = 0;
    let lastStepHasToolCalls = false;
    let hasErrorStep = false;
    let errorMessage = null;
    let hasUnansweredAskQuestion = false;
    let unansweredAskQuestion = null;
    let hasPendingSystemWakeup = false;
    let pendingSystemWakeupReason = null;

    const allActivatedCommands = [];
    const seenActivatedCommands = new Set();
    let latestTurnCommands = [];

    let goalDeclared = false;
    let goalActive = false;
    let goalStateStatus = null; // 'STATE_ACTIVE' | 'STATE_COMPLETED' | 'STATE_CANCELLED'
    let goalContinuationCount = 0;
    let goalMarker = null;

    const replyParts = [];
    const messages = [];
    const toolActions = [];

    lines.forEach((line, idx) => {
      let step;
      try {
        step = JSON.parse(line);
      } catch {
        return;
      }
      const trunc = Array.isArray(step.truncated_fields) ? step.truncated_fields : [];

      if (step.source === 'USER_EXPLICIT' && step.type === 'USER_INPUT') {
        userCount += 1;
        modelStepCount = 0;
        replyParts.length = 0;
        hasErrorStep = false;
        errorMessage = null;
        lastStepHasToolCalls = false;
        hasUnansweredAskQuestion = false;
        unansweredAskQuestion = null;
        hasPendingSystemWakeup = false;
        pendingSystemWakeupReason = null;

        let userContent = String(step.content || '');
        if (trunc.includes('content') || !userContent.includes('</ADDITIONAL_METADATA>')) {
          const full = getFullStep(idx);
          if (typeof full?.content === 'string') {
            userContent = full.content;
          }
        }

        const turnCmds = [];
        const seenTurnCmds = new Set();
        const metaBlockMatch = /<ADDITIONAL_METADATA>([\s\S]*?)<\/ADDITIONAL_METADATA>/.exec(
          userContent
        );
        const metaSource = metaBlockMatch ? metaBlockMatch[1] : userContent;
        const cmdDeclRe = /^\/([A-Za-z0-9_:-]+)\s+is a \[(?:Slash Command|Workflow)\]:/gm;
        let cm;
        while ((cm = cmdDeclRe.exec(metaSource)) !== null) {
          const cmdToken = `/${cm[1]}`;
          const lowerTok = cmdToken.toLowerCase();
          if (!seenTurnCmds.has(lowerTok)) {
            seenTurnCmds.add(lowerTok);
            turnCmds.push(cmdToken);
          }
          if (!seenActivatedCommands.has(lowerTok)) {
            seenActivatedCommands.add(lowerTok);
            allActivatedCommands.push(cmdToken);
          }
        }
        latestTurnCommands = turnCmds;

        if (userContent.includes('/goal is a [Slash Command]:')) {
          goalDeclared = true;
          goalActive = true;
          goalStateStatus = 'STATE_ACTIVE';
          goalMarker = null;
        }
        return;
      }

      if (step.type === 'SYSTEM_MESSAGE') {
        let sysContent = String(step.content || '');
        if (trunc.includes('content')) {
          const full = getFullStep(idx);
          if (typeof full?.content === 'string') {
            sysContent = full.content;
          }
        }

        if (sysContent.includes('Stop hook blocked termination:')) {
          goalDeclared = true;
          goalActive = true;
          goalStateStatus = 'STATE_ACTIVE';
          const contMatch = /Continuation:\s*#(\d+)/i.exec(sysContent);
          if (contMatch) {
            const cNum = Number(contMatch[1]);
            if (Number.isFinite(cNum) && cNum > goalContinuationCount) {
              goalContinuationCount = cNum;
            }
          } else {
            goalContinuationCount += 1;
          }
          hasPendingSystemWakeup = true;
          pendingSystemWakeupReason = 'goal_stop_hook';
        } else if (
          !/priority=MESSAGE_PRIORITY_LOW/i.test(sysContent) &&
          !/will be idle until you send a message/i.test(sysContent) &&
          (/\[swarm\]\s*new board message/i.test(sysContent) ||
            /\[board\]\s*the latest message is/i.test(sysContent) ||
            /priority=MESSAGE_PRIORITY_HIGH/i.test(sysContent) ||
            /Task id\s+"[^"]+"\s+(?:finished|completed|failed)/i.test(sysContent))
        ) {
          hasPendingSystemWakeup = true;
          pendingSystemWakeupReason = 'system_wakeup';
        }
      }

      if (step.status === 'ERROR') {
        hasErrorStep = true;
        let errTxt = String(step.content || step.error || '').trim();
        if (trunc.includes('content')) {
          const full = getFullStep(idx);
          if (full?.content) errTxt = String(full.content).trim();
        }
        errorMessage = errTxt.slice(0, 500) || 'Antigravity step status=ERROR';
      }

      // Detect system-injected fatal/auth errors if any
      if (step.type === 'ERROR_MESSAGE' || step.source === 'ERROR') {
        hasErrorStep = true;
        errorMessage = String(step.content || 'Antigravity execution error').slice(0, 500);
      }

      if (step.source === 'MODEL' && step.type === 'PLANNER_RESPONSE') {
        modelStepCount += 1;
        hasPendingSystemWakeup = false;
        pendingSystemWakeupReason = null;
        if (step.status !== 'ERROR') {
          // Clear non-fatal mid-turn tool step errors once the model continues with a healthy PLANNER_RESPONSE
          hasErrorStep = false;
          errorMessage = null;
        }

        let content = String(step.content || '').trim();
        let toolCalls = Array.isArray(step.tool_calls) ? step.tool_calls : [];
        const hasAskQuestionCall = toolCalls.some((tc) => tc?.name === 'ask_question');

        if (trunc.includes('content') || trunc.includes('tool_calls') || hasAskQuestionCall) {
          const full = getFullStep(idx);
          if (full) {
            if (typeof full.content === 'string') content = full.content.trim();
            if (Array.isArray(full.tool_calls)) toolCalls = full.tool_calls;
          }
        }

        if (content.includes('<!-- GOAL_COMPLETE -->')) {
          goalDeclared = true;
          goalActive = false;
          goalStateStatus = 'STATE_COMPLETED';
          goalMarker = 'GOAL_COMPLETE';
        } else if (content.includes('<!-- GOAL_CANCELLED -->')) {
          goalDeclared = true;
          goalActive = false;
          goalStateStatus = 'STATE_CANCELLED';
          goalMarker = 'GOAL_CANCELLED';
        }

        // Normalize compact stringified `questions` in `ask_question` tool_calls (#224 §2)
        toolCalls = toolCalls.map((tc) => {
          if (!tc || tc.name !== 'ask_question') return tc;
          let argsObj = tc.args;
          if (typeof argsObj === 'string') {
            try {
              argsObj = JSON.parse(argsObj);
            } catch {
              argsObj = {};
            }
          }
          if (!argsObj || typeof argsObj !== 'object') {
            argsObj = {};
          }
          const rawQuestions = argsObj.questions;
          let normalizedQuestions = rawQuestions;
          if (typeof rawQuestions === 'string') {
            try {
              normalizedQuestions = JSON.parse(rawQuestions);
            } catch {
              normalizedQuestions = parseRawAskQuestions(rawQuestions) || [];
            }
          }
          if (!Array.isArray(normalizedQuestions)) {
            normalizedQuestions = [];
          }
          return {
            ...tc,
            args: {
              ...argsObj,
              questions: normalizedQuestions,
            },
          };
        });

        hasUnansweredAskQuestion = false;
        unansweredAskQuestion = null;
        lastStepHasToolCalls = toolCalls.length > 0;
        for (const tc of toolCalls) {
          if (tc?.name && tc.name !== 'update_focus' && tc.name !== 'update_steps') {
            const actionRecord = {
              stepIndex: step.step_index ?? idx,
              tool: tc.name,
            };
            if (tc.name === 'ask_question') {
              const qList = Array.isArray(tc.args?.questions) ? tc.args.questions : [];
              actionRecord.questions = qList;
              hasUnansweredAskQuestion = true;
              unansweredAskQuestion = {
                plannerStepIndex: step.step_index ?? idx,
                toolCallId: tc.id || null,
                questions: qList,
              };
            }
            toolActions.push(actionRecord);
          }
        }

        if (content) {
          replyParts.push(content);
          messages.push({
            stepIndex: step.step_index ?? idx,
            role: 'assistant',
            text: content,
            createdAt: step.created_at || null,
          });
        }
      } else {
        // Tool response or generic step arrived after tool_calls -> clears any unanswered ask_question
        hasUnansweredAskQuestion = false;
        unansweredAskQuestion = null;
        if (step.source !== 'MODEL') {
          // Keep lastStepHasToolCalls true until the NEXT MODEL step responds!
        }
      }
    });

    const goalState = goalDeclared
      ? {
          active: goalActive,
          state: goalStateStatus || (goalActive ? 'STATE_ACTIVE' : 'STATE_COMPLETED'),
          completed: goalStateStatus === 'STATE_COMPLETED',
          cancelled: goalStateStatus === 'STATE_CANCELLED',
          markerFound: Boolean(goalMarker),
          marker: goalMarker,
          continuationCount: goalContinuationCount,
        }
      : null;

    return {
      exists: true,
      totalSteps: lines.length,
      userCount,
      modelStepCount,
      lastStepHasToolCalls,
      hasErrorStep,
      errorMessage,
      hasUnansweredAskQuestion,
      unansweredAskQuestion,
      hasPendingSystemWakeup,
      pendingSystemWakeupReason,
      activatedCommands: allActivatedCommands,
      latestTurnCommands,
      goalDeclared,
      goalActive,
      goalState,
      replyText: replyParts.join('\n\n').trim(),
      messages,
      toolActions,
    };
  }

  function readDbConversationRow(conversationId, options = {}) {
    const dbPath = path.join(resolveAgDataDir(), 'conversation_summaries.db');
    if (!fs.existsSync(dbPath)) return null;

    let excludedIds = new Set();
    if (Array.isArray(options?.daemonMemberIds)) {
      excludedIds = new Set(options.daemonMemberIds.filter(Boolean));
    } else if (options?.daemonMemberIds instanceof Set) {
      excludedIds = options.daemonMemberIds;
    } else {
      const sw = inspectSwarmArtifacts(conversationId, { antigravityDataDir: resolveAgDataDir() });
      if (Array.isArray(sw?.daemonMemberIds)) {
        excludedIds = new Set(sw.daemonMemberIds.filter(Boolean));
      }
    }

    let db = null;
    try {
      db = new DatabaseSync(dbPath, { open: true, readOnly: true });
      const row = db
        .prepare(
          `SELECT conversation_id, status, not_fully_idle, step_count, last_modified_time
             FROM conversation_summaries
            WHERE conversation_id = ?`
        )
        .get(conversationId);

      let descendants = [];
      try {
        descendants = db
          .prepare(
            `WITH RECURSIVE descendants(conversation_id, status, not_fully_idle, step_count, killed, depth) AS (
               SELECT conversation_id, status, not_fully_idle, step_count, killed, 1
                 FROM conversation_summaries
                WHERE parent_conversation_id = ?
               UNION ALL
               SELECT cs.conversation_id, cs.status, cs.not_fully_idle, cs.step_count, cs.killed, d.depth + 1
                 FROM conversation_summaries cs
                 JOIN descendants d ON cs.parent_conversation_id = d.conversation_id
                WHERE d.depth < 16
             )
             SELECT conversation_id, status, not_fully_idle, step_count, killed
               FROM descendants`
          )
          .all(conversationId);
      } catch {
        // Fallback for minimal mock tables omitting `step_count` or `killed`
        descendants = db
          .prepare(
            `WITH RECURSIVE descendants(conversation_id, status, not_fully_idle, depth) AS (
               SELECT conversation_id, status, not_fully_idle, 1
                 FROM conversation_summaries
                WHERE parent_conversation_id = ?
               UNION ALL
               SELECT cs.conversation_id, cs.status, cs.not_fully_idle, d.depth + 1
                 FROM conversation_summaries cs
                 JOIN descendants d ON cs.parent_conversation_id = d.conversation_id
                WHERE d.depth < 16
             )
             SELECT conversation_id, status, not_fully_idle
               FROM descendants`
          )
          .all(conversationId);
      }

      const descendantsById = new Map();
      let runningSubagents = 0;
      for (const c of descendants) {
        if (!c || !c.conversation_id) continue;
        descendantsById.set(c.conversation_id, c);
        if (Number(c.killed || 0) === 1) continue;
        // Exclude daemon watchers (`monitor*` / `narrator*`) so `monitor` staying ALIVE never blocks completion (#257 catch #4)
        if (excludedIds.has(c.conversation_id)) continue;
        if (c.status === 'CASCADE_RUN_STATUS_RUNNING' || Number(c.not_fully_idle || 0) === 1) {
          runningSubagents += 1;
        }
      }

      if (!row && descendants.length === 0) return null;
      return {
        conversation_id: row?.conversation_id || conversationId,
        status: row?.status || '',
        not_fully_idle: row?.not_fully_idle ?? 0,
        step_count: row?.step_count ?? 0,
        last_modified_time: row?.last_modified_time || null,
        runningSubagents,
        descendantsById,
      };
    } catch {
      return null;
    } finally {
      try { db?.close(); } catch { /* ignore */ }
    }
  }

  function extractPendingQuestionFromWaitingStep({
    conversationId,
    defaultTrajectoryId = '',
    defaultStepIndex,
    step,
    transcript = null,
  }) {
    if (!isWaitingAskQuestionStep(step)) return null;

    const trajectoryId = String(
      step.metadata?.sourceTrajectoryStepInfo?.trajectoryId || defaultTrajectoryId || ''
    ).trim();
    const resolvedStepIndex = Number(
      step.metadata?.sourceTrajectoryStepInfo?.stepIndex ?? defaultStepIndex
    );
    if (!Number.isInteger(resolvedStepIndex) || resolvedStepIndex < 0) {
      return null;
    }

    const primaryQuestions =
      parseRawAskQuestions(step.requestedInteraction?.askQuestion?.questions) ||
      parseRawAskQuestions(step.askQuestion?.questions);
    const stepFallbackQuestions =
      parseRawAskQuestions(step.generic?.args?.questions) ||
      parseRawAskQuestions(step.metadata?.toolCall?.argumentsJson) ||
      parseRawAskQuestions(step.metadata?.toolCall?.args?.questions) ||
      transcript?.unansweredAskQuestion?.questions ||
      null;

    return normalizePendingAskQuestion({
      conversationId,
      trajectoryId,
      stepIndex: resolvedStepIndex,
      toolCallId: step.metadata?.toolCall?.id || transcript?.unansweredAskQuestion?.toolCallId || null,
      rawQuestions: primaryQuestions || stepFallbackQuestions || [],
      fallbackQuestions: stepFallbackQuestions,
    });
  }

  async function fetchPendingAskQuestion(conversationId, options = {}) {
    const cid = String(conversationId || '').trim();
    if (!cid) return null;

    const hub = options?.hub && options.hub.ok ? options.hub : discoverActiveHub();
    if (!hub.ok) return null;

    const transcript = options?.transcript || null;
    let summary = null;
    let summaryHadIncompleteWaitingStep = false;
    let allTrajSucceeded = false;

    try {
      const allData = await callHubRpc(
        hub,
        'exa.language_server_pb.LanguageServerService/GetAllCascadeTrajectories',
        {},
        5000
      );
      allTrajSucceeded = true;
      summary = allData?.trajectorySummaries?.[cid] || null;

      const waitingSteps = Array.isArray(summary?.waitingSteps) ? summary.waitingSteps : [];
      for (const entry of waitingSteps) {
        const step = entry?.step;
        if (!isWaitingAskQuestionStep(step)) continue;
        const normalized = extractPendingQuestionFromWaitingStep({
          conversationId: cid,
          defaultTrajectoryId: summary?.trajectoryId || '',
          defaultStepIndex: entry?.stepIndex,
          step,
          transcript,
        });
        if (normalized) {
          return normalized;
        }
        summaryHadIncompleteWaitingStep = true;
      }
    } catch (err) {
      if (err instanceof AgentError && err.code === 'ANTIGRAVITY_NOT_LOGGED_IN') {
        throw err;
      }
      // Fall back to GetCascadeTrajectory below
    }

    const shouldFallbackToFullTrajectory =
      !allTrajSucceeded ||
      !summary ||
      summaryHadIncompleteWaitingStep ||
      Boolean(transcript?.hasUnansweredAskQuestion) ||
      !transcript;

    if (!shouldFallbackToFullTrajectory) {
      return null;
    }

    try {
      const trajData = await callHubRpc(
        hub,
        'exa.language_server_pb.LanguageServerService/GetCascadeTrajectory',
        { cascadeId: cid },
        6000
      );
      const traj = trajData?.trajectory || {};
      const defaultTrajectoryId = String(traj.trajectoryId || summary?.trajectoryId || '').trim();
      const steps = Array.isArray(traj.steps) ? traj.steps : [];

      for (let idx = steps.length - 1; idx >= 0; idx -= 1) {
        const step = steps[idx];
        if (!isWaitingAskQuestionStep(step)) continue;
        const normalized = extractPendingQuestionFromWaitingStep({
          conversationId: cid,
          defaultTrajectoryId,
          defaultStepIndex: idx,
          step,
          transcript,
        });
        if (normalized) {
          return normalized;
        }
      }
    } catch (err) {
      if (err instanceof AgentError && err.code === 'ANTIGRAVITY_NOT_LOGGED_IN') {
        throw err;
      }
    }

    return null;
  }

  function extractLatestCheckpointGoalState(trajectory) {
    const steps = Array.isArray(trajectory?.steps) ? trajectory.steps : [];
    for (let i = steps.length - 1; i >= 0; i -= 1) {
      const cp = steps[i]?.checkpoint;
      if (!cp || !Array.isArray(cp.accumulatedSections)) continue;
      for (const sec of cp.accumulatedSections) {
        const items = Array.isArray(sec?.items) ? sec.items : [];
        for (const it of items) {
          const val = it?.value;
          if (val && typeof val === 'object' && String(val['@type'] || '').endsWith('GoalState')) {
            return {
              state: String(val.state || ''),
              continuationCount: Number(val.continuationCount || 0),
              goalText: val.goalText ? String(val.goalText) : null,
            };
          }
        }
      }
    }
    return null;
  }

  async function inspectTaskConversation(conversationId) {
    const tr = parseConversationTranscript(conversationId);
    const initialSwarm = inspectSwarmArtifacts(conversationId, {
      antigravityDataDir: resolveAgDataDir(),
    });
    const dbRow = readDbConversationRow(conversationId, {
      daemonMemberIds: initialSwarm?.daemonMemberIds || [],
    });
    const swarmState = inspectSwarmArtifacts(conversationId, {
      antigravityDataDir: resolveAgDataDir(),
      dbDescendantsById: dbRow?.descendantsById || null,
    });
    let goalState = tr.goalState ? { ...tr.goalState } : null;

    const hub = discoverActiveHub();

    let rpcRunState = null;
    if (hub.ok) {
      try {
        const conv = await callHubRpc(
          hub,
          'product.v1.ConversationService/GetConversation',
          { conversationId },
          5000
        );
        rpcRunState = conv?.state?.runState || null;
      } catch (err) {
        if (err instanceof AgentError && err.code === 'ANTIGRAVITY_NOT_LOGGED_IN') {
          return {
            phase: 'error',
            errorCode: 'ANTIGRAVITY_NOT_LOGGED_IN',
            errorMessage: err.message,
            transcript: tr,
            swarmState,
            goalState,
          };
        }
      }
    }

    const dbStatus = String(dbRow?.status || '');
    const dbBusy =
      dbStatus === 'CASCADE_RUN_STATUS_RUNNING' ||
      Number(dbRow?.not_fully_idle || 0) === 1 ||
      Number(dbRow?.runningSubagents || 0) > 0;
    const rpcBusy = rpcRunState === 'RUN_STATE_RUNNING' || rpcRunState === 'RUN_STATE_CANCELLING';

    if (dbStatus.includes('ERROR') || tr.hasErrorStep) {
      // Only treat as final error once it is no longer actively retrying inside a running turn
      if (!rpcBusy && !dbBusy) {
        guardIdleTracker.delete(conversationId);
        return {
          phase: 'error',
          errorCode: 'ANTIGRAVITY_TASK_ERROR',
          errorMessage: tr.errorMessage || `Antigravity 执行返回错误状态 (${dbStatus || 'STEP_ERROR'})`,
          stepCount: tr.totalSteps || Number(dbRow?.step_count || 0),
          transcript: tr,
          swarmState,
          goalState,
        };
      }
    }

    if (hub.ok && rpcRunState !== 'RUN_STATE_CANCELLING') {
      try {
        const pendingQuestion = await fetchPendingAskQuestion(conversationId, {
          hub,
          transcript: tr,
        });
        if (pendingQuestion) {
          guardIdleTracker.delete(conversationId);
          const stepCount = Math.max(
            tr.totalSteps || 0,
            Number(dbRow?.step_count || 0),
            (pendingQuestion.stepIndex ?? 0) + 1
          );
          return {
            phase: 'waiting_input',
            pendingQuestion,
            stepCount,
            transcript: tr,
            rpcRunState,
            dbStatus,
            swarmState,
            goalState,
          };
        }
      } catch (err) {
        if (err instanceof AgentError && err.code === 'ANTIGRAVITY_NOT_LOGGED_IN') {
          return {
            phase: 'error',
            errorCode: 'ANTIGRAVITY_NOT_LOGGED_IN',
            errorMessage: err.message,
            transcript: tr,
            swarmState,
            goalState,
          };
        }
      }
    }

    if (dbStatus.includes('WAIT') && !rpcBusy) {
      guardIdleTracker.delete(conversationId);
      return {
        phase: 'waiting_approval',
        errorCode: 'ANTIGRAVITY_MODAL_BLOCKED',
        errorMessage: `Antigravity 当前处于等待人工确认/弹窗状态 (${dbStatus})`,
        stepCount: tr.totalSteps || Number(dbRow?.step_count || 0),
        transcript: tr,
        swarmState,
        goalState,
      };
    }

    const isIdleNow =
      !rpcBusy &&
      !dbBusy &&
      (!hub.ok ? false : rpcRunState === 'RUN_STATE_IDLE' || rpcRunState === null);

    if (!isIdleNow || tr.lastStepHasToolCalls) {
      guardIdleTracker.delete(conversationId);
    }

    if (isIdleNow && tr.userCount >= 1 && tr.modelStepCount >= 1 && !tr.lastStepHasToolCalls) {
      let trajectoryHasRunningStepOrBgTask = false;

      // When `/goal` appears active in transcript while root is idle, cross-check checkpoint GoalState & running steps
      if (hub.ok && (goalState?.active || tr.hasPendingSystemWakeup)) {
        try {
          const trajData = await callHubRpc(
            hub,
            'exa.language_server_pb.LanguageServerService/GetCascadeTrajectory',
            { cascadeId: conversationId },
            5000
          );
          const traj = trajData?.trajectory || {};
          const steps = Array.isArray(traj.steps) ? traj.steps : [];
          if (steps.some((s) => s?.status === 'CORTEX_STEP_STATUS_RUNNING')) {
            trajectoryHasRunningStepOrBgTask = true;
          }
          const cpGoal = extractLatestCheckpointGoalState(traj);
          if (cpGoal) {
            if (!goalState) {
              goalState = {
                active: cpGoal.state === 'STATE_ACTIVE',
                state: cpGoal.state || 'STATE_ACTIVE',
                completed: cpGoal.state === 'STATE_COMPLETED',
                cancelled: cpGoal.state === 'STATE_CANCELLED',
                markerFound: false,
                marker: null,
                continuationCount: cpGoal.continuationCount,
              };
            } else {
              goalState.continuationCount = Math.max(
                goalState.continuationCount || 0,
                cpGoal.continuationCount || 0
              );
              if (cpGoal.state === 'STATE_COMPLETED' || cpGoal.state === 'STATE_CANCELLED') {
                goalState.active = false;
                goalState.state = cpGoal.state;
                goalState.completed = cpGoal.state === 'STATE_COMPLETED';
                goalState.cancelled = cpGoal.state === 'STATE_CANCELLED';
              }
            }
          }
        } catch (err) {
          if (err instanceof AgentError && err.code === 'ANTIGRAVITY_NOT_LOGGED_IN') {
            return {
              phase: 'error',
              errorCode: 'ANTIGRAVITY_NOT_LOGGED_IN',
              errorMessage: err.message,
              transcript: tr,
              swarmState,
              goalState,
            };
          }
        }
      }

      if (trajectoryHasRunningStepOrBgTask) {
        guardIdleTracker.delete(conversationId);
        return {
          phase: 'running',
          guardReason: 'trajectory_step_running',
          rpcRunState,
          dbStatus,
          stepCount: tr.totalSteps || Number(dbRow?.step_count || 0),
          transcript: tr,
          swarmState,
          goalState,
        };
      }

      // Premature-idle guard for Turn-1 `/swarm` park, active non-daemon swarm workers,
      // `/goal` awaiting `goal_stop` continuation, or trailing high-priority `SYSTEM_MESSAGE` wakeup
      const guardBlocksCompletion = Boolean(
        tr.hasPendingSystemWakeup ||
          swarmState?.isBusy ||
          goalState?.active
      );

      if (guardBlocksCompletion) {
        const fingerprint = [
          tr.totalSteps,
          Number(dbRow?.step_count || 0),
          swarmState?.latestBoardSeq || 0,
          swarmState?.activeWorkerCount || 0,
          swarmState?.totalWorkerTranscriptLines || 0,
          goalState?.continuationCount || 0,
        ].join(':');

        const prev = guardIdleTracker.get(conversationId);
        let unbrokenIdlePolls = 1;
        if (prev && prev.fingerprint === fingerprint) {
          unbrokenIdlePolls = prev.unbrokenIdlePolls + 1;
        }
        guardIdleTracker.set(conversationId, {
          fingerprint,
          unbrokenIdlePolls,
        });

        const guardReason = goalState?.active
          ? 'goal_active'
          : swarmState?.isBusy
            ? 'swarm_active'
            : 'pending_system_wakeup';

        if (unbrokenIdlePolls < effectiveGuardEscapePolls) {
          return {
            phase: 'running',
            guardReason,
            guardIdlePolls: unbrokenIdlePolls,
            rpcRunState,
            dbStatus,
            stepCount: tr.totalSteps || Number(dbRow?.step_count || 0),
            transcript: tr,
            swarmState,
            goalState,
          };
        }

        // Safety escape hatch (~20 unbroken full-tree idle polls with zero progress anywhere):
        // Prevents infinite deadlock if the platform `goal_stop` hook or swarm worker permanently stopped continuing.
        audit?.warn('Guard idle safety escape hatch triggered after unbroken full-tree idle polls', {
          conversationId,
          guardReason,
          unbrokenIdlePolls,
        });
        guardIdleTracker.delete(conversationId);
        return {
          phase: 'completed_candidate',
          guardEscapeTriggered: true,
          guardReason,
          stepCount: tr.totalSteps || Number(dbRow?.step_count || 0),
          transcript: tr,
          swarmState,
          goalState,
        };
      }

      guardIdleTracker.delete(conversationId);
      return {
        phase: 'completed_candidate',
        stepCount: tr.totalSteps || Number(dbRow?.step_count || 0),
        transcript: tr,
        swarmState,
        goalState,
      };
    }

    return {
      phase: 'running',
      rpcRunState,
      dbStatus,
      stepCount: tr.totalSteps || Number(dbRow?.step_count || 0),
      transcript: tr,
      swarmState,
      goalState,
    };
  }

  async function cancelCascadeTask(conversationId) {
    const hub = discoverActiveHub();
    if (!hub.ok) return { hubOnline: false };
    const results = {};
    try {
      await callHubRpc(
        hub,
        'exa.language_server_pb.LanguageServerService/CancelCascadeInvocation',
        { cascadeId: conversationId },
        6000
      );
      results.cancelInvocation = true;
    } catch (e) {
      results.cancelInvocationError = e.message;
    }
    try {
      await callHubRpc(
        hub,
        'exa.language_server_pb.LanguageServerService/ForceStopCascadeTree',
        { conversationId },
        6000
      );
      results.forceStopTree = true;
    } catch (e) {
      results.forceStopTreeError = e.message;
    }
    return { hubOnline: true, ...results };
  }

  async function answerCascadeQuestion({
    conversationId,
    pendingQuestion = null,
    answers,
  }) {
    checkLocalFaultInjection('task_answer');
    const cid = String(conversationId || '').trim();
    if (!cid) {
      throw new AgentError('INVALID_ARGS', '提交问题回答时缺少有效的 conversationId');
    }

    const hub = await ensureReady();
    let effectiveQuestion = pendingQuestion;
    if (
      !effectiveQuestion ||
      !effectiveQuestion.trajectoryId ||
      !Number.isInteger(Number(effectiveQuestion.stepIndex))
    ) {
      effectiveQuestion = await fetchPendingAskQuestion(cid, { hub });
      if (!effectiveQuestion) {
        throw new AgentError(
          'TASK_NOT_WAITING_INPUT',
          `会话 ${cid} 当前没有处于等待回答状态的 ask_question`
        );
      }
    }

    const requestBody = buildAskQuestionInteractionPayload({
      conversationId: cid,
      pendingQuestion: effectiveQuestion,
      answers,
    });

    const rpcResponse = await callHubRpc(
      hub,
      'exa.language_server_pb.LanguageServerService/HandleCascadeUserInteraction',
      requestBody,
      12_000
    );

    return {
      ok: true,
      conversationId: cid,
      questionId: effectiveQuestion.questionId,
      trajectoryId: requestBody.interaction.trajectoryId,
      stepIndex: requestBody.interaction.stepIndex,
      responses: requestBody.interaction.askQuestion.responses,
      rpcResponse,
    };
  }

  function inspectDriverSwarmArtifacts(conversationId, options = {}) {
    return inspectSwarmArtifacts(conversationId, {
      antigravityDataDir: resolveAgDataDir(),
      ...options,
    });
  }

  function buildDriverStructuredCascadeItems(params = {}) {
    return buildStructuredCascadeItems({
      antigravityDataDir: resolveAgDataDir(),
      ...params,
    });
  }

  return {
    discoverActiveHub,
    getStatus,
    ensureReady,
    readRegisteredProjectsFromDisk,
    registerProjectInAntigravity,
    unregisterProjectInAntigravity,
    readWorkspaceConversationStats,
    fetchSlashCommandCatalog,
    validateLeadingSlashCommands,
    buildStructuredCascadeItems: buildDriverStructuredCascadeItems,
    startCascadeTask,
    sendCascadeMessage,
    fetchPendingAskQuestion,
    inspectSwarmArtifacts: inspectDriverSwarmArtifacts,
    readDbConversationRow,
    inspectTaskConversation,
    parseConversationTranscript,
    answerCascadeQuestion,
    cancelCascadeTask,
  };
}
