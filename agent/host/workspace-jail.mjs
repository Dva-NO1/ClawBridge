/**
 * Strict Workspace Root Path Jail (`workspaceRootDir`)
 *
 * Guarantees `projects create` and `projects delete` ONLY operate on strict child paths
 * inside the configured `workspaceRootDir` — never on `workspaceRootDir` itself, never via `..`,
 * never via symlinks/junctions, and never on arbitrary system directories.
 */

import fs from 'node:fs';
import path from 'node:path';
import { AgentError } from '../shared/errors.mjs';

const WINDOWS_RESERVED_NAMES = /^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\..*)?$/i;

function normalizeComparePath(p) {
  const resolved = path.resolve(p);
  return process.platform === 'win32' ? resolved.toLowerCase() : resolved;
}

export function ensureWorkspaceRootExists(workspaceRootDir) {
  const resolvedRoot = path.resolve(workspaceRootDir);
  const parsed = path.parse(resolvedRoot);
  if (resolvedRoot === parsed.root) {
    throw new AgentError(
      'WORKSPACE_PATH_FORBIDDEN',
      `workspaceRootDir 不能设置为磁盘根目录 (${resolvedRoot})`
    );
  }
  fs.mkdirSync(resolvedRoot, { recursive: true });
  return fs.realpathSync(resolvedRoot);
}

export function validateProjectName(rawName) {
  const name = String(rawName || '').trim();
  if (!name) {
    throw new AgentError('INVALID_ARGS', '项目名称 (--name) 不能为空');
  }
  if (name.length > 80) {
    throw new AgentError('INVALID_ARGS', '项目名称长度不能超过 80 个字符');
  }
  if (name === '.' || name === '..' || /[<>:"/\\|?*\x00-\x1f]/.test(name)) {
    throw new AgentError('INVALID_ARGS', `非法项目名称: "${name}"（禁止包含路径分隔符或特殊控制字符）`);
  }
  if (WINDOWS_RESERVED_NAMES.test(name)) {
    throw new AgentError('INVALID_ARGS', `非法项目名称: "${name}"（Windows 保留设备名）`);
  }
  if (name.endsWith('.') || name.endsWith(' ')) {
    throw new AgentError('INVALID_ARGS', `非法项目名称: "${name}"（末尾不能为句点或空格）`);
  }
  return name;
}

/**
 * Resolves `candidateInput` (optional `--path` or default `<workspaceRoot>/<name>`)
 * and enforces that it is strictly a descendant inside `workspaceRootDir`.
 */
export function resolveJailedProjectPath(workspaceRootDir, projectName, customPathInput = '') {
  const realRoot = ensureWorkspaceRootExists(workspaceRootDir);
  const rootCmp = normalizeComparePath(realRoot);
  const rootPrefix = rootCmp.endsWith(path.sep) ? rootCmp : rootCmp + path.sep;

  let targetAbs;
  const trimmedCustom = String(customPathInput || '').trim();
  if (!trimmedCustom) {
    targetAbs = path.resolve(realRoot, projectName);
  } else {
    if (trimmedCustom.includes('\x00') || trimmedCustom.startsWith('\\\\')) {
      throw new AgentError('WORKSPACE_PATH_FORBIDDEN', `禁止访问 UNC 或非法路径: ${trimmedCustom}`);
    }
    // Remap absolute path through realRoot if it pointed to un-realpathed workspaceRootDir
    const rawRootAbs = path.resolve(workspaceRootDir);
    const rawRootCmp = normalizeComparePath(rawRootAbs);
    const rawTarget = path.isAbsolute(trimmedCustom)
      ? path.resolve(trimmedCustom)
      : path.resolve(realRoot, trimmedCustom);
    const rawTargetCmp = normalizeComparePath(rawTarget);
    if (rawTargetCmp.startsWith(rawRootCmp + path.sep)) {
      const rel = path.relative(rawRootAbs, rawTarget);
      targetAbs = path.resolve(realRoot, rel);
    } else {
      targetAbs = rawTarget;
    }
  }

  const targetCmp = normalizeComparePath(targetAbs);
  if (targetCmp === rootCmp || !targetCmp.startsWith(rootPrefix)) {
    throw new AgentError(
      'WORKSPACE_PATH_FORBIDDEN',
      `安全拦截：目标路径 "${targetAbs}" 不在约定的工作区根目录 "${realRoot}" 之下`,
      { workspaceRootDir: realRoot, requestedPath: targetAbs }
    );
  }

  // Validate every path segment inside workspaceRootDir
  const relSegments = path.relative(realRoot, targetAbs).split(path.sep);
  for (const seg of relSegments) {
    if (!seg || seg === '.' || seg === '..' || WINDOWS_RESERVED_NAMES.test(seg)) {
      throw new AgentError(
        'WORKSPACE_PATH_FORBIDDEN',
        `安全拦截：路径包含非法段 "${seg}"`,
        { workspaceRootDir: realRoot, requestedPath: targetAbs }
      );
    }
  }

  // Walk existing ancestors up to realRoot to prevent symlink/junction escape
  let cursor = targetAbs;
  while (normalizeComparePath(cursor).startsWith(rootPrefix)) {
    if (fs.existsSync(cursor)) {
      const cursorReal = fs.realpathSync(cursor);
      const cursorRealCmp = normalizeComparePath(cursorReal);
      if (cursorRealCmp !== rootCmp && !cursorRealCmp.startsWith(rootPrefix)) {
        throw new AgentError(
          'WORKSPACE_PATH_FORBIDDEN',
          `安全拦截：检测到符号链接/目录联接逃逸至工作区根目录之外 (${cursorReal})`,
          { workspaceRootDir: realRoot, realPath: cursorReal }
        );
      }
      break;
    }
    const parent = path.dirname(cursor);
    if (parent === cursor) break;
    cursor = parent;
  }

  return targetAbs;
}

export function isStrictlyInsideWorkspaceRoot(workspaceRootDir, targetPath) {
  try {
    const realRoot = ensureWorkspaceRootExists(workspaceRootDir);
    const rootCmp = normalizeComparePath(realRoot);
    const rootPrefix = rootCmp.endsWith(path.sep) ? rootCmp : rootCmp + path.sep;

    let checkPath = path.resolve(targetPath);
    if (fs.existsSync(checkPath)) {
      checkPath = fs.realpathSync(checkPath);
    }
    const targetCmp = normalizeComparePath(checkPath);
    return targetCmp !== rootCmp && targetCmp.startsWith(rootPrefix);
  } catch {
    return false;
  }
}
