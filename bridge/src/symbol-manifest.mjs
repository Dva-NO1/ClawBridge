/**
 * ClawBridge Dynamic Symbol Autocomplete Manifest Service (`/` Commands, `$` Skills, `@` Files)
 *
 * Provides a single Protocol v1 endpoint (`symbol.manifest.get` -> `symbol.manifest.data`) that
 * dynamically inspects the live desktop environment and active session workspace:
 *   1. `commands`: Desktop built-in slash commands + custom workflow commands discovered on disk
 *   2. `skills`: Installed skills discovered across workspace, global config, plugins & builtin roots
 *   3. `files`: Relative file paths inside the current session's workspace directory
 */

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const BUILTIN_DESKTOP_COMMANDS = [
  { name: 'swarm', description: '以多智能体蜂群模式并行拆解推进复杂任务' },
  { name: 'goal', description: '将后续内容设为本次目标，持续执行验收直至达成' },
  { name: 'plan', description: '在动手执行前先制定清晰的分步实施方案' },
  { name: 'grill-me', description: '通过交互式提问对齐设计决策与关键细节' },
  { name: 'boost', description: '启用深度思考、多视角权衡与严密验证模式' },
  { name: 'teamwork', description: '组建多自治智能体团队协作完成大型工程' },
  { name: 'learn', description: '提炼排错或配置经验并持久化为长期技能规则' },
  { name: 'compact', description: '压缩并摘要当前会话上下文以释放窗口空间' },
  { name: 'schedule', description: '设置一次性延时或周期性定时执行的指令' },
  { name: 'automation', description: '交互式创建后台周期性自动化工作流' },
  { name: 'browser', description: '调用内置浏览器访问网页与操作 Web 应用' },
  { name: 'plugin', description: '管理、启用、禁用或创建扩展插件包' },
  { name: 'usage', description: '查看当前模型配额余量与上下文消耗状态' },
  { name: 'mcp', description: '查看与管理 MCP 服务连接及可用工具' },
  { name: 'skills', description: '查看与管理桌面端当前已安装的技能清单' },
];

const IGNORED_WORKSPACE_DIRS = new Set([
  '.git',
  '.hg',
  '.svn',
  'node_modules',
  'build',
  '.gradle',
  '.kotlin',
  'dist',
  'out',
  'target',
  '.next',
  '.nuxt',
  'coverage',
  '__pycache__',
  '.pytest_cache',
  '.mypy_cache',
  '.venv',
  'venv',
  '.idea',
  '.vscode',
  'deriveddata',
  'pods',
  '.build',
  '.antigravity_tools',
  '.ssh',
  '.gnupg',
  '$recycle.bin',
  'system volume information',
]);

const SENSITIVE_FILE_EXT_RE = /\.(jks|keystore|pem|key|pfx|p12)$/i;

function getHomeDir() {
  return process.env.USERPROFILE || process.env.HOME || os.homedir() || '.';
}

function normalizeCandidateWorkspaceDir(rawPath) {
  const s = String(rawPath || '').trim();
  if (!s) return '';
  let cleaned = s.replace(/^file:\/\/\//i, '').replace(/^file:\/\//i, '');
  try {
    cleaned = decodeURIComponent(cleaned);
  } catch { /* ignore */ }
  if (/^\/[A-Za-z]:\//.test(cleaned)) {
    cleaned = cleaned.slice(1);
  }
  try {
    const resolved = path.resolve(cleaned);
    const parsed = path.parse(resolved);
    if (resolved === parsed.root) return '';
    const lower = resolved.toLowerCase().replace(/\//g, '\\');
    const blocked = [
      'c:\\windows',
      'c:\\program files',
      'c:\\program files (x86)',
      'c:\\programdata',
      'c:\\$recycle.bin',
    ];
    if (blocked.some((b) => lower === b || lower.startsWith(`${b}\\`))) {
      return '';
    }
    if (fs.existsSync(resolved) && fs.statSync(resolved).isDirectory()) {
      return resolved;
    }
  } catch { /* ignore */ }
  return '';
}

/**
 * Condense a multi-sentence skill/workflow description into a crisp one-line summary for mobile UI.
 */
export function condenseOneLineDescription(rawDesc, maxLen = 92) {
  const singleLine = String(rawDesc || '')
    .replace(/\r?\n+/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
  if (!singleLine) return '';

  const cnIdx = singleLine.indexOf('。');
  if (cnIdx >= 6 && cnIdx + 1 <= maxLen) {
    return singleLine.slice(0, cnIdx + 1).trim();
  }
  const enMatch = singleLine.match(/^(.{10,}?\.)(?:\s|$)/);
  if (enMatch && enMatch[1].length <= maxLen) {
    return enMatch[1].trim();
  }
  if (singleLine.length <= maxLen) {
    return singleLine;
  }
  return `${singleLine.slice(0, maxLen - 1).trim()}…`;
}

/**
 * Parse YAML frontmatter from SKILL.md or workflow .md without external dependencies.
 */
export function parseSkillFrontmatter(rawMarkdown, fallbackName = '') {
  const content = String(rawMarkdown || '');
  const fmMatch = content.match(/^---\r?\n([\s\S]*?)\r?\n---(?:\r?\n|$)/);
  let name = String(fallbackName || '').trim();
  let description = '';
  let disableSlashCommand = false;

  if (fmMatch) {
    const lines = fmMatch[1].split(/\r?\n/);
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i];
      const keyMatch = line.match(/^([A-Za-z0-9_-]+)\s*:\s*(.*)$/);
      if (!keyMatch) continue;
      const key = keyMatch[1].toLowerCase();
      let val = keyMatch[2].trim();

      if (key === 'name') {
        val = val.replace(/^['"]|['"]$/g, '').trim();
        if (val) name = val;
      } else if (key === 'disable-slash-command' || key === 'disableslashcommand') {
        if (/^true$/i.test(val.replace(/^['"]|['"]$/g, ''))) {
          disableSlashCommand = true;
        }
      } else if (key === 'description') {
        if (val === '>-' || val === '>' || val === '|' || val === '|-') {
          const folded = [];
          while (i + 1 < lines.length && /^[ \t]+\S/.test(lines[i + 1])) {
            i++;
            folded.push(lines[i].trim());
          }
          description = folded.join(' ');
        } else {
          val = val.replace(/^['"]|['"]$/g, '').trim();
          const cont = [val];
          while (i + 1 < lines.length && /^[ \t]+\S/.test(lines[i + 1]) && !/^[A-Za-z0-9_-]+\s*:/.test(lines[i + 1])) {
            i++;
            cont.push(lines[i].trim());
          }
          description = cont.filter(Boolean).join(' ');
        }
      }
    }
  }

  if (!description) {
    const body = fmMatch ? content.slice(fmMatch[0].length) : content;
    const para = body
      .split(/\r?\n/)
      .map((l) => l.trim())
      .find((l) => l && !l.startsWith('#') && !l.startsWith('<!--') && !l.startsWith('```'));
    if (para) description = para;
  }

  const internalOnly =
    /^ONLY for the (coordinator|native-swarm worker|narrator)/i.test(description);

  return {
    name,
    description: condenseOneLineDescription(description) || '已安装桌面技能',
    disableSlashCommand,
    internalOnly,
  };
}

function readDisabledAntigravityPlugins(homeDir) {
  const disabled = new Set();
  try {
    const cfgPath = path.join(homeDir, '.gemini', 'config', 'config.json');
    if (fs.existsSync(cfgPath)) {
      const parsed = JSON.parse(fs.readFileSync(cfgPath, 'utf-8'));
      if (parsed && typeof parsed.plugins === 'object' && parsed.plugins !== null) {
        for (const [pluginKey, meta] of Object.entries(parsed.plugins)) {
          if (meta && meta.enabled === false) {
            disabled.add(pluginKey.toLowerCase());
            const tail = pluginKey.split('/').pop();
            if (tail) disabled.add(tail.toLowerCase());
          }
        }
      }
    }
  } catch { /* ignore */ }
  return disabled;
}

function collectSkillsFromSkillsDir(skillsDir, outMap, { skipInternal = false } = {}) {
  if (!skillsDir || !fs.existsSync(skillsDir)) return;
  let entries;
  try {
    entries = fs.readdirSync(skillsDir, { withFileTypes: true });
  } catch {
    return;
  }
  entries.sort((a, b) => a.name.localeCompare(b.name));
  for (const ent of entries) {
    if (!ent.isDirectory() || ent.name.startsWith('.')) continue;
    const skillMdPath = path.join(skillsDir, ent.name, 'SKILL.md');
    if (!fs.existsSync(skillMdPath)) continue;
    try {
      const raw = fs.readFileSync(skillMdPath, 'utf-8');
      const parsed = parseSkillFrontmatter(raw, ent.name);
      if (skipInternal && parsed.internalOnly) continue;
      const cleanName = String(parsed.name || ent.name).trim();
      if (!cleanName || /\s/.test(cleanName)) continue;
      const key = cleanName.toLowerCase();
      if (!outMap.has(key)) {
        outMap.set(key, {
          name: cleanName,
          description: parsed.description,
        });
      }
    } catch { /* ignore unreadable skill file */ }
  }
}

function collectPluginSkillsFromPluginsRoot(pluginsRoot, outMap, disabledPlugins) {
  if (!pluginsRoot || !fs.existsSync(pluginsRoot)) return;
  let pluginDirs;
  try {
    pluginDirs = fs.readdirSync(pluginsRoot, { withFileTypes: true });
  } catch {
    return;
  }
  pluginDirs.sort((a, b) => a.name.localeCompare(b.name));
  for (const pEnt of pluginDirs) {
    if (!pEnt.isDirectory() || pEnt.name.startsWith('.')) continue;
    if (disabledPlugins.has(pEnt.name.toLowerCase())) continue;
    const pluginRoot = path.join(pluginsRoot, pEnt.name);
    try {
      const pjPath = path.join(pluginRoot, 'plugin.json');
      if (fs.existsSync(pjPath)) {
        const pj = JSON.parse(fs.readFileSync(pjPath, 'utf-8'));
        const pid = String(pj?.name || pj?.id || '').toLowerCase();
        if (pid && disabledPlugins.has(pid)) continue;
      }
    } catch { /* ignore */ }
    collectSkillsFromSkillsDir(path.join(pluginRoot, 'skills'), outMap);
  }
}

function collectWorkspaceAncestorDirs(workspaceDir, maxLevels = 4) {
  const dirs = [];
  if (!workspaceDir) return dirs;
  let cur = workspaceDir;
  for (let i = 0; i < maxLevels; i++) {
    dirs.push(cur);
    if (fs.existsSync(path.join(cur, '.git'))) break;
    const parent = path.dirname(cur);
    if (!parent || parent === cur || parent === path.parse(parent).root) break;
    cur = parent;
  }
  return dirs;
}

/**
 * Discover installed desktop skills dynamically (workspace -> global -> plugins -> source/builtin).
 */
export function discoverInstalledSkills({ workspaceDir = '', source = 'antigravity', homeDir = getHomeDir() } = {}) {
  const outMap = new Map();
  const src = String(source || 'antigravity').trim().toLowerCase();
  const disabledPlugins = readDisabledAntigravityPlugins(homeDir);

  // 1. Workspace customizations (highest priority)
  const wsAncestors = collectWorkspaceAncestorDirs(workspaceDir);
  for (const anc of wsAncestors) {
    for (const marker of ['.agents', '.agent', '_agents', '_agent']) {
      collectSkillsFromSkillsDir(path.join(anc, marker, 'skills'), outMap);
    }
  }

  // 2. Source-primary global skills + Antigravity global skills
  if (src === 'codex') {
    collectSkillsFromSkillsDir(path.join(homeDir, '.codex', 'skills'), outMap);
    collectSkillsFromSkillsDir(path.join(homeDir, '.codex', 'skills', '.system'), outMap);
  }

  collectSkillsFromSkillsDir(path.join(homeDir, '.gemini', 'config', 'skills'), outMap);
  collectSkillsFromSkillsDir(path.join(homeDir, '.gemini', 'skills'), outMap);

  // 3. Enabled plugins
  collectPluginSkillsFromPluginsRoot(path.join(homeDir, '.gemini', 'config', 'plugins'), outMap, disabledPlugins);
  collectPluginSkillsFromPluginsRoot(path.join(homeDir, '.gemini', 'plugins'), outMap, disabledPlugins);
  collectPluginSkillsFromPluginsRoot(
    path.join(homeDir, '.gemini', 'antigravity', 'builtin', 'plugins'),
    outMap,
    disabledPlugins
  );

  // 4. Antigravity built-in skills (skipping internal-only swarm helper skills)
  collectSkillsFromSkillsDir(
    path.join(homeDir, '.gemini', 'antigravity', 'builtin', 'skills'),
    outMap,
    { skipInternal: true }
  );

  return Array.from(outMap.values()).sort((a, b) => a.name.localeCompare(b.name));
}

function collectWorkflowCommandsFromDir(workflowsDir, cmdMap) {
  if (!workflowsDir || !fs.existsSync(workflowsDir)) return;
  let entries;
  try {
    entries = fs.readdirSync(workflowsDir, { withFileTypes: true });
  } catch {
    return;
  }
  entries.sort((a, b) => a.name.localeCompare(b.name));
  for (const ent of entries) {
    if (!ent.isFile() || !ent.name.toLowerCase().endsWith('.md')) continue;
    const stem = ent.name.slice(0, -3).trim();
    if (!stem || /\s/.test(stem)) continue;
    const key = stem.toLowerCase();
    if (cmdMap.has(key)) continue;
    try {
      const raw = fs.readFileSync(path.join(workflowsDir, ent.name), 'utf-8');
      const parsed = parseSkillFrontmatter(raw, stem);
      cmdMap.set(key, {
        name: stem,
        description: parsed.description || '自定义工作流命令',
      });
    } catch { /* ignore */ }
  }
}

/**
 * Discover built-in desktop commands + any custom workflow slash commands on disk.
 */
export function discoverDesktopCommands({ workspaceDir = '', source = 'antigravity', homeDir = getHomeDir() } = {}) {
  const cmdMap = new Map();
  for (const item of BUILTIN_DESKTOP_COMMANDS) {
    cmdMap.set(item.name.toLowerCase(), { ...item });
  }

  const wsAncestors = collectWorkspaceAncestorDirs(workspaceDir);
  for (const anc of wsAncestors) {
    for (const marker of ['.agents', '.agent', '_agents', '_agent']) {
      collectWorkflowCommandsFromDir(path.join(anc, marker, 'workflows'), cmdMap);
    }
  }
  collectWorkflowCommandsFromDir(path.join(homeDir, '.gemini', 'antigravity', 'global_workflows'), cmdMap);
  collectWorkflowCommandsFromDir(path.join(homeDir, '.gemini', 'config', 'workflows'), cmdMap);
  if (String(source || '').toLowerCase() === 'codex') {
    collectWorkflowCommandsFromDir(path.join(homeDir, '.codex', 'prompts'), cmdMap);
  }

  return Array.from(cmdMap.values());
}

/**
 * Fast breadth-first scan of workspace files returning normalized relative forward-slash paths.
 */
export function scanWorkspaceRelativeFiles(
  workspaceDir,
  { maxFiles = 1500, maxDepth = 8 } = {}
) {
  const validRoot = normalizeCandidateWorkspaceDir(workspaceDir);
  if (!validRoot) return [];

  const results = [];
  const queue = [{ absDir: validRoot, relPrefix: '', depth: 0 }];

  while (queue.length > 0 && results.length < maxFiles) {
    const { absDir, relPrefix, depth } = queue.shift();
    let entries;
    try {
      entries = fs.readdirSync(absDir, { withFileTypes: true });
    } catch {
      continue;
    }

    const subDirs = [];
    const files = [];
    for (const ent of entries) {
      const name = ent.name;
      if (!name || name === '.' || name === '..') continue;
      if (ent.isDirectory()) {
        const lower = name.toLowerCase();
        if (IGNORED_WORKSPACE_DIRS.has(lower)) continue;
        if (name.startsWith('.') && lower !== '.github' && lower !== '.agents') continue;
        subDirs.push(name);
      } else if (ent.isFile()) {
        if (SENSITIVE_FILE_EXT_RE.test(name)) continue;
        if (name.toLowerCase() === '.ds_store' || name.toLowerCase() === 'thumbs.db') continue;
        files.push(name);
      }
    }

    files.sort((a, b) => a.localeCompare(b));
    for (const fName of files) {
      const rel = relPrefix ? `${relPrefix}/${fName}` : fName;
      results.push(rel);
      if (results.length >= maxFiles) break;
    }

    if (depth < maxDepth && results.length < maxFiles) {
      subDirs.sort((a, b) => a.localeCompare(b));
      for (const dName of subDirs) {
        queue.push({
          absDir: path.join(absDir, dName),
          relPrefix: relPrefix ? `${relPrefix}/${dName}` : dName,
          depth: depth + 1,
        });
      }
    }
  }

  return results;
}

/**
 * Resolve session workspace path and assemble the complete `{ commands, skills, files }` manifest.
 */
export function buildSymbolManifest({
  sessionId = '',
  source = 'antigravity',
  workspacePath = '',
  sessionService = null,
  homeDir = getHomeDir(),
} = {}) {
  const sid = String(sessionId || '').trim();
  const src = String(source || 'antigravity').trim().toLowerCase() || 'antigravity';

  let resolvedWorkspace = '';
  if (sid && sessionService) {
    try {
      const detail = sessionService.getSessionDetail?.(sid, src);
      if (detail?.session?.workspacePath) {
        resolvedWorkspace = normalizeCandidateWorkspaceDir(detail.session.workspacePath);
      }
    } catch { /* ignore */ }

    if (!resolvedWorkspace) {
      try {
        const listed = sessionService.listSessions?.()?.sessions || [];
        const matched = listed.find((s) => s.id === sid && (!src || s.source === src)) ||
          listed.find((s) => s.id === sid);
        if (matched?.workspacePath) {
          resolvedWorkspace = normalizeCandidateWorkspaceDir(matched.workspacePath);
        }
      } catch { /* ignore */ }
    }
  }

  if (!resolvedWorkspace && workspacePath) {
    resolvedWorkspace = normalizeCandidateWorkspaceDir(workspacePath);
  }

  const commands = discoverDesktopCommands({ workspaceDir: resolvedWorkspace, source: src, homeDir });
  const skills = discoverInstalledSkills({ workspaceDir: resolvedWorkspace, source: src, homeDir });
  const files = resolvedWorkspace ? scanWorkspaceRelativeFiles(resolvedWorkspace) : [];

  return {
    ok: true,
    sessionId: sid,
    source: src,
    workspacePath: resolvedWorkspace ? resolvedWorkspace.replace(/\\/g, '/') : '',
    fetchedAt: Date.now(),
    commands,
    skills,
    files,
  };
}
