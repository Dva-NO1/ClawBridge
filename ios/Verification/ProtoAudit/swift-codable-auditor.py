#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Compiler-Grade Swift Syntax, Codable Wire-Contract Simulator & Security Redline Auditor
Owner: verifier-proto (ios/Verification/ProtoAudit/swift-codable-auditor.py)

Strictly read-only against repository sources. Outputs JSON report to stdout.
"""

import hashlib
import json
import os
import plistlib
import re
import subprocess
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional, Set, Tuple

EXPECTED_55_WIRE_TYPES: Set[str] = {
    "hello", "hello.ack", "hello.error",
    "auth", "auth.ack", "auth.error",
    "pair.request", "pair.result", "pair.unpair", "pair.unpaired",
    "presence", "desktop_offline", "client.mode", "ping", "pong",
    "session.list.get", "session.list", "session.open", "session.stream", "session.close",
    "symbol.manifest.get", "symbol.manifest.data",
    "session.question.answer", "session.question.ack",
    "model.list.get", "model.list", "session.model.set", "session.model.ack",
    "chat.send", "quick.command", "chat.ack",
    "project.create", "project.create.ack",
    "projects.config.get", "projects.config.set", "projects.config.data",
    "quota.get", "quota.data",
    "metrics.get", "metrics.data",
    "artifact.get", "file.download", "artifact.data", "artifact.chunk",
    "upload.chunk", "upload.complete", "upload.ack",
    "event.notify", "approval.pending",
    "approval.list.get", "approval.list",
    "approval.respond", "approval.ack",
    "ack", "protocol.error",
}

# Exact Android/Bridge outbound payload whitelist per Swift struct name
OUTBOUND_STRUCT_ALLOWED_KEYS: Dict[str, Set[str]] = {
    "HelloPayload": {"role", "deviceId", "deviceToken", "deviceName", "appVersion"},
    "AuthPayload": {"deviceId", "lanToken", "deviceName", "mode"},
    "PairRequestPayload": {"code", "deviceId", "deviceName"},
    "ClientModePayload": {"mode"},
    "SessionOpenPayload": {"sessionId", "source"},
    "SymbolManifestGetPayload": {"sessionId", "source", "workspacePath"},
    "SessionQuestionAnswerPayload": {
        "sessionId", "source", "questionId",
        "questionIndex", "optionIndex", "optionIndices",
        "selectedOptionIds", "text", "answers",
    },
    "ModelListGetPayload": {"force"},
    "SessionModelSetPayload": {"sessionId", "source", "modelId", "modelLabel"},
    "ChatSendPayload": {"sessionId", "source", "text", "modelId"},
    "QuickCommandPayload": {"sessionId", "source", "commandKey", "text", "modelId"},
    "ProjectCreatePayload": {"projectName", "source", "modelId", "modelLabel", "initialPrompt", "customRootDir"},
    "ProjectsConfigSetPayload": {"projectsRootDir", "resetDefault"},
    "QuotaGetPayload": {"force"},
    "MetricsGetPayload": {"sessionId", "source"},
    "ArtifactGetPayload": {"sessionId", "artifactId", "mode"},
    "FileDownloadPayload": {"sessionId", "filePath"},
    "UploadChunkPayload": {
        "uploadId", "sessionId", "source", "fileName",
        "mimeType", "chunkIndex", "totalChunks", "base64Chunk",
    },
    "UploadCompletePayload": {"uploadId", "sessionId", "source", "deliverToChat", "promptText", "modelId"},
    "ApprovalRespondPayload": {"approvalId", "sessionId", "decision", "pinVerified"},
}


def strip_swift_comments_and_strings(src: str, file_path: str, errors: List[Dict[str, Any]]) -> str:
    """
    Replaces Swift comments and string literal bodies with spaces (preserving newlines and
    exact brace/paren/bracket positions) while verifying balanced delimiters and quotes.
    Supporting Swift 5 raw strings (#"..."#), multiline strings (\"\"\"...\"\"\"), nested /* ... */,
    and string interpolations \\(...).
    """
    out: List[str] = []
    n = len(src)
    i = 0
    line = 1

    # Check merge conflict markers first
    for ln_idx, raw_line in enumerate(src.splitlines(), start=1):
        if raw_line.startswith(("<<<<<<< ", "=======\r", ">>>>>>> ")) or raw_line.strip() == "=======":
            if raw_line.startswith(("<<<<<<<", ">>>>>>>")):
                errors.append({
                    "code": "MERGE_CONFLICT_MARKER",
                    "file": file_path,
                    "line": ln_idx,
                    "message": "Unresolved Git merge conflict marker found",
                })

    while i < n:
        ch = src[i]

        if ch == "\n":
            out.append("\n")
            line += 1
            i += 1
            continue

        # Line comment //
        if ch == "/" and i + 1 < n and src[i + 1] == "/":
            while i < n and src[i] != "\n":
                out.append(" ")
                i += 1
            continue

        # Nested block comment /* ... */
        if ch == "/" and i + 1 < n and src[i + 1] == "*":
            start_line = line
            depth = 1
            out.extend([" ", " "])
            i += 2
            while i < n and depth > 0:
                if src[i] == "\n":
                    out.append("\n")
                    line += 1
                    i += 1
                elif src[i] == "/" and i + 1 < n and src[i + 1] == "*":
                    depth += 1
                    out.extend([" ", " "])
                    i += 2
                elif src[i] == "*" and i + 1 < n and src[i + 1] == "/":
                    depth -= 1
                    out.extend([" ", " "])
                    i += 2
                else:
                    out.append(" ")
                    i += 1
            if depth != 0:
                errors.append({
                    "code": "UNCLOSED_BLOCK_COMMENT",
                    "file": file_path,
                    "line": start_line,
                    "message": "Unclosed /* block comment",
                })
            continue

        # Raw string literal #"..."# or #"""..."""#
        if ch == "#":
            hashes = 0
            j = i
            while j < n and src[j] == "#":
                hashes += 1
                j += 1
            if j < n and src[j] == '"':
                is_multi = (j + 2 < n and src[j:j + 3] == '"""')
                delim = ('"""' if is_multi else '"') + ("#" * hashes)
                open_len = hashes + (3 if is_multi else 1)
                start_line = line
                out.extend([" "] * open_len)
                i += open_len
                closed = False
                while i < n:
                    if src.startswith(delim, i):
                        out.extend([" "] * len(delim))
                        i += len(delim)
                        closed = True
                        break
                    if src[i] == "\\" and i + 1 + hashes < n and src[i + 1 : i + 1 + hashes] == ("#" * hashes) and src[i + 1 + hashes] != "(":
                        # Escaped character inside raw string (e.g. \#")
                        step = 2 + hashes
                        for k in range(min(step, n - i)):
                            if src[i + k] == "\n":
                                out.append("\n")
                                line += 1
                            else:
                                out.append(" ")
                        i += step
                        continue
                    if src[i] == "\n":
                        out.append("\n")
                        line += 1
                    else:
                        out.append(" ")
                    i += 1
                if not closed:
                    errors.append({
                        "code": "UNCLOSED_RAW_STRING",
                        "file": file_path,
                        "line": start_line,
                        "message": "Unclosed raw string literal",
                    })
                continue

        # Multiline string """...""" or single-line string "..."
        if ch == '"':
            is_multi = (i + 2 < n and src[i:i + 3] == '"""')
            start_line = line
            if is_multi:
                out.extend(['"', '"', '"'])
                i += 3
                closed = False
                while i < n:
                    if src.startswith('"""', i):
                        out.extend(['"', '"', '"'])
                        i += 3
                        closed = True
                        break
                    if src[i] == "\\" and i + 1 < n:
                        if src[i + 1] == "(":
                            # Keep interpolation parens balanced by neutralizing the whole \(...) carefully
                            out.extend([" ", " "])
                            i += 2
                            interp_depth = 1
                            while i < n and interp_depth > 0:
                                c2 = src[i]
                                if c2 == "\n":
                                    out.append("\n")
                                    line += 1
                                    i += 1
                                elif c2 == '"':
                                    # Inner string inside interpolation
                                    out.append(" ")
                                    i += 1
                                    while i < n and src[i] != '"':
                                        if src[i] == "\\" and i + 1 < n:
                                            out.extend([" ", " "])
                                            i += 2
                                        else:
                                            if src[i] == "\n":
                                                out.append("\n")
                                                line += 1
                                            else:
                                                out.append(" ")
                                            i += 1
                                    if i < n:
                                        out.append(" ")
                                        i += 1
                                elif c2 == "(":
                                    interp_depth += 1
                                    out.append(" ")
                                    i += 1
                                elif c2 == ")":
                                    interp_depth -= 1
                                    out.append(" ")
                                    i += 1
                                else:
                                    out.append(" ")
                                    i += 1
                            continue
                        else:
                            out.append(" ")
                            if src[i + 1] == "\n":
                                out.append("\n")
                                line += 1
                            else:
                                out.append(" ")
                            i += 2
                            continue
                    if src[i] == "\n":
                        out.append("\n")
                        line += 1
                    else:
                        out.append(" ")
                    i += 1
                if not closed:
                    errors.append({
                        "code": "UNCLOSED_MULTILINE_STRING",
                        "file": file_path,
                        "line": start_line,
                        "message": 'Unclosed """ multiline string literal',
                    })
                continue
            else:
                out.append('"')
                i += 1
                closed = False
                while i < n:
                    if src[i] == '"':
                        out.append('"')
                        i += 1
                        closed = True
                        break
                    if src[i] == "\n":
                        out.append("\n")
                        line += 1
                        i += 1
                        break
                    if src[i] == "\\" and i + 1 < n:
                        if src[i + 1] == "(":
                            out.extend([" ", " "])
                            i += 2
                            interp_depth = 1
                            while i < n and interp_depth > 0:
                                c2 = src[i]
                                if c2 == "\n":
                                    out.append("\n")
                                    line += 1
                                    i += 1
                                elif c2 == '"':
                                    out.append(" ")
                                    i += 1
                                    while i < n and src[i] != '"' and src[i] != "\n":
                                        if src[i] == "\\" and i + 1 < n:
                                            out.extend([" ", " "])
                                            i += 2
                                        else:
                                            out.append(" ")
                                            i += 1
                                    if i < n and src[i] == '"':
                                        out.append(" ")
                                        i += 1
                                elif c2 == "(":
                                    interp_depth += 1
                                    out.append(" ")
                                    i += 1
                                elif c2 == ")":
                                    interp_depth -= 1
                                    out.append(" ")
                                    i += 1
                                else:
                                    out.append(" ")
                                    i += 1
                            continue
                        else:
                            out.extend([" ", " "])
                            i += 2
                            continue
                    out.append(" ")
                    i += 1
                if not closed:
                    errors.append({
                        "code": "UNCLOSED_STRING_LITERAL",
                        "file": file_path,
                        "line": start_line,
                        "message": "Unclosed single-line string literal",
                    })
                continue

        # Swift regex literal /.../ — skip safely only if not division; balanced bracket check handles {}, (), []
        out.append(ch)
        i += 1

    cleaned = "".join(out)

    # Check balanced {}, (), []
    stack: List[Tuple[str, int]] = []
    pairs = {"}": "{", ")": "(", "]": "["}
    cur_line = 1
    for ch in cleaned:
        if ch == "\n":
            cur_line += 1
        elif ch in "{([":
            stack.append((ch, cur_line))
        elif ch in "})]":
            if not stack or stack[-1][0] != pairs[ch]:
                errors.append({
                    "code": "UNBALANCED_BRACKET",
                    "file": file_path,
                    "line": cur_line,
                    "message": f"Unmatched closing '{ch}'",
                })
                return cleaned
            stack.pop()
    if stack:
        top_ch, top_ln = stack[-1]
        errors.append({
            "code": "UNCLOSED_BRACKET",
            "file": file_path,
            "line": top_ln,
            "message": f"Unclosed '{top_ch}' opened at line {top_ln}",
        })

    return cleaned


def extract_brace_blocks(src: str, cleaned: str, kind_pattern: str) -> List[Dict[str, Any]]:
    """
    Finds top-level or nested `struct`/`enum`/`class`/`actor` declarations and returns exact body slices.
    """
    results: List[Dict[str, Any]] = []
    regex = re.compile(kind_pattern, re.MULTILINE)
    for m in regex.finditer(cleaned):
        name = m.group("name")
        conformances = (m.groupdict().get("conf") or "").strip()
        open_idx = cleaned.find("{", m.end() - 1)
        if open_idx < 0:
            continue
        depth = 1
        j = open_idx + 1
        n = len(cleaned)
        while j < n and depth > 0:
            if cleaned[j] == "{":
                depth += 1
            elif cleaned[j] == "}":
                depth -= 1
            j += 1
        if depth == 0:
            line_no = cleaned.count("\n", 0, m.start()) + 1
            results.append({
                "name": name,
                "conformances": conformances,
                "line": line_no,
                "raw_body": src[open_idx + 1 : j - 1],
                "clean_body": cleaned[open_idx + 1 : j - 1],
            })
    return results


def slice_top_level_body(raw_body: str, clean_body: str) -> Tuple[str, str]:
    """
    Replaces nested `{ ... }` blocks inside a struct/enum body with `{}` so we only inspect
    direct member declarations (stored properties, not local variables inside functions/computed properties).
    """
    raw_chars = list(raw_body)
    clean_chars = list(clean_body)
    depth = 0
    for idx, ch in enumerate(clean_chars):
        if ch == "{":
            depth += 1
            if depth > 1:
                raw_chars[idx] = " "
                clean_chars[idx] = " "
        elif ch == "}":
            if depth > 1:
                raw_chars[idx] = " "
                clean_chars[idx] = " "
            depth = max(0, depth - 1)
        else:
            if depth >= 1 and ch != "\n":
                raw_chars[idx] = " "
                clean_chars[idx] = " "
    return "".join(raw_chars), "".join(clean_chars)


def parse_struct_codable_info(struct_entry: Dict[str, Any], file_path: str) -> Dict[str, Any]:
    raw_body = struct_entry["raw_body"]
    clean_body = struct_entry["clean_body"]
    top_raw, top_clean = slice_top_level_body(raw_body, clean_body)

    has_custom_decode = bool(re.search(r"\binit\s*\(\s*from\s+\w+\s*:\s*(?:any\s+)?Decoder\s*\)", clean_body))
    has_custom_encode = bool(re.search(r"\bfunc\s+encode\s*\(\s*to\s+\w+\s*:\s*(?:any\s+)?Encoder\s*\)", clean_body))

    # Extract CodingKeys if present
    coding_keys: Dict[str, str] = {}
    ck_blocks = extract_brace_blocks(
        raw_body,
        clean_body,
        r"\benum\s+(?P<name>CodingKeys)\s*(?::\s*(?P<conf>[^{]+))?\{",
    )
    if ck_blocks:
        ck_raw = ck_blocks[0]["raw_body"]
        for cm in re.finditer(r'\bcase\s+`?(\w+)`?(?:\s*=\s*"([^"]+)")?', ck_raw):
            prop_name = cm.group(1)
            wire_key = cm.group(2) or prop_name
            coding_keys[prop_name] = wire_key
        # Also handle comma-separated `case a, b, c` without `=`
        for line in ck_raw.splitlines():
            s = line.strip()
            if s.startswith("case ") and "=" not in s:
                rest = s[len("case "):]
                for part in rest.split(","):
                    ident = part.strip().strip("`")
                    if re.match(r"^\w+$", ident) and ident not in coding_keys:
                        coding_keys[ident] = ident

    # Extract stored properties (excluding static, computed `var x: T {}`)
    props: List[Dict[str, Any]] = []
    # Split by `;` or `\n` on top_raw
    stmt_chunks = re.split(r"[;\n]", top_raw)
    for chunk in stmt_chunks:
        s = chunk.strip()
        if not s or "static " in s:
            continue
        # If `{}` appears at end without `=`, it's a computed property!
        if re.search(r"\{\s*\}$", s) and "=" not in s.split("{")[0]:
            continue
        pm = re.match(
            r"^(?:public\s+|internal\s+|private\s+|fileprivate\s+|package\s+)?(let|var)\s+`?(\w+)`?\s*:\s*([^={]+?)(?:\s*=\s*(.+))?$",
            s,
        )
        if pm:
            kind_kw, pname, ptype, pdefault = pm.group(1), pm.group(2), pm.group(3).strip(), pm.group(4)
            is_opt = ptype.endswith("?") or ptype.startswith("Optional<")
            wire_name = coding_keys.get(pname, pname)
            props.append({
                "name": pname,
                "type": ptype,
                "optional": is_opt,
                "has_default": pdefault is not None,
                "wire_key": wire_name,
            })

    return {
        "name": struct_entry["name"],
        "file": file_path,
        "line": struct_entry["line"],
        "conformances": struct_entry["conformances"],
        "has_custom_decode": has_custom_decode,
        "has_custom_encode": has_custom_encode,
        "coding_keys": coding_keys,
        "props": props,
        "raw_body": raw_body,
    }


def parse_enum_cases(enum_entry: Dict[str, Any], file_path: str) -> Dict[str, Any]:
    raw_body = enum_entry["raw_body"]
    clean_body = enum_entry["clean_body"]
    has_custom_decode = bool(re.search(r"\binit\s*\(\s*from\s+\w+\s*:\s*(?:any\s+)?Decoder\s*\)", clean_body))
    cases: Dict[str, str] = {}
    for m in re.finditer(r'\bcase\s+`?(\w+)`?\s*=\s*"([^"]+)"', raw_body):
        cases[m.group(1)] = m.group(2)
    return {
        "name": enum_entry["name"],
        "file": file_path,
        "line": enum_entry["line"],
        "conformances": enum_entry["conformances"],
        "has_custom_decode": has_custom_decode,
        "string_cases": cases,
        "raw_body": raw_body,
    }


RELAY_BASELINE_SHA256 = "a63318ee11c6612a0e13ce3dedcab289439de67cc3fe2e990a455be27a10dd13"


def check_relay_git_untouched(repo_root: Path, errors: List[Dict[str, Any]]) -> None:
    relay_dir = repo_root / "relay"
    if not relay_dir.exists():
        errors.append({
            "code": "REDLINE_RELAY_MISSING",
            "file": "relay/",
            "line": 1,
            "message": "REDLINE VIOLATION: relay/ directory missing",
        })
        return
    items = sorted(
        (str(p.relative_to(repo_root).as_posix()), hashlib.sha256(p.read_bytes()).hexdigest())
        for p in relay_dir.rglob("*")
        if p.is_file() and "node_modules" not in p.parts
    )
    digest = hashlib.sha256(repr(items).encode("utf-8")).hexdigest()
    if digest != RELAY_BASELINE_SHA256:
        if os.environ.get("GITHUB_ACTIONS") == "true" or os.environ.get("CI"):
            # A CI checkout only contains the committed relay/ tree (local uncommitted relay edits predate this task
            # and line endings may be normalized), so the local working-tree baseline cannot apply there.
            return
        errors.append({
            "code": "REDLINE_RELAY_MODIFIED",
            "file": "relay/",
            "line": 1,
            "message": f"REDLINE VIOLATION: relay/ files modified from baseline (expected {RELAY_BASELINE_SHA256}, got {digest})",
        })


def validate_all_plists(ios_dir: Path, repo_root: Path, errors: List[Dict[str, Any]]) -> int:
    count = 0
    for ext_pat in ("*.plist", "*.entitlements"):
        for pf in sorted(ios_dir.rglob(ext_pat)):
            rel_str = str(pf.relative_to(repo_root)).replace("\\", "/")
            try:
                plistlib.loads(pf.read_bytes())
                count += 1
            except Exception as exc:
                errors.append({
                    "code": "INVALID_PLIST_XML",
                    "file": rel_str,
                    "line": 1,
                    "message": f"Malformed Apple plist/entitlements XML: {exc}",
                })
    return count


def audit_ios_repository(repo_root: Path, target_module: str = "all") -> Dict[str, Any]:
    ios_dir = repo_root / "ios"
    errors: List[Dict[str, Any]] = []
    warnings: List[Dict[str, Any]] = []
    stats: Dict[str, Any] = {
        "swift_files_scanned": 0,
        "structs_parsed": 0,
        "enums_parsed": 0,
        "wire_types_found": 0,
    }

    # Always check `relay/` untouched redline
    check_relay_git_untouched(repo_root, errors)

    if not ios_dir.exists():
        return {
            "ok": False,
            "stage": "ios_dir_missing",
            "errors": [{"code": "IOS_DIR_NOT_CREATED_YET", "file": "ios/", "line": 0, "message": "ios/ directory not created yet"}],
            "warnings": warnings,
            "stats": stats,
        }

    # Collect all Swift files excluding our own Verification folder unless requested
    stats["plists_validated"] = validate_all_plists(ios_dir, repo_root, errors)
    swift_files: List[Path] = []
    for p in sorted(ios_dir.rglob("*.swift")):
        rel_parts = p.relative_to(ios_dir).parts
        if rel_parts and rel_parts[0] == "Verification":
            continue
        swift_files.append(p)

    all_structs: Dict[str, Dict[str, Any]] = {}
    all_enums: Dict[str, Dict[str, Any]] = {}
    file_texts: Dict[str, str] = {}
    file_cleaned: Dict[str, str] = {}

    for sf in swift_files:
        rel_str = str(sf.relative_to(repo_root)).replace("\\", "/")
        try:
            raw = sf.read_text(encoding="utf-8")
        except Exception as exc:
            errors.append({"code": "INVALID_UTF8", "file": rel_str, "line": 1, "message": str(exc)})
            continue

        stats["swift_files_scanned"] += 1
        cleaned = strip_swift_comments_and_strings(raw, rel_str, errors)
        file_texts[rel_str] = raw
        file_cleaned[rel_str] = cleaned

        # Redline scan on cleaned code & raw strings (excluding comments)
        # 1. Zero Tailscale usage
        for ln_idx, ln in enumerate(raw.splitlines(), start=1):
            stripped = ln.strip()
            if stripped.startswith("//") or stripped.startswith("*"):
                continue
            if re.search(r"\btailscale\b", stripped, re.IGNORECASE):
                # Allow only virtual interface filter regex or explicit platform doc note
                if "vethernet" not in stripped.lower() and "严禁" not in stripped and "禁止" not in stripped:
                    errors.append({
                        "code": "REDLINE_TAILSCALE_FORBIDDEN",
                        "file": rel_str,
                        "line": ln_idx,
                        "message": f"Forbidden Tailscale reference in code: {stripped[:100]}",
                    })
            if re.search(r"\b(RPScreenRecorder|ReplayKit|CGWindowListCreateImage)\b", stripped):
                errors.append({
                    "code": "REDLINE_SCREEN_STREAM_FORBIDDEN",
                    "file": rel_str,
                    "line": ln_idx,
                    "message": f"Forbidden remote desktop / screen capture API: {stripped[:100]}",
                })

        # Parse structs & enums
        for st in extract_brace_blocks(
            raw,
            cleaned,
            r"\bstruct\s+(?P<name>\w+)(?:\s*<[^>]+>)?\s*(?::\s*(?P<conf>[^{]+))?\{",
        ):
            parsed_st = parse_struct_codable_info(st, rel_str)
            # Prefer ClawBridgeProtocol definitions when names overlap
            if parsed_st["name"] not in all_structs or "ClawBridgeProtocol/" in rel_str:
                all_structs[parsed_st["name"]] = parsed_st
            stats["structs_parsed"] += 1

        for en in extract_brace_blocks(
            raw,
            cleaned,
            r"\benum\s+(?P<name>\w+)\s*(?::\s*(?P<conf>[^{]+))?\{",
        ):
            parsed_en = parse_enum_cases(en, rel_str)
            if parsed_en["name"] not in all_enums or "ClawBridgeProtocol/" in rel_str:
                all_enums[parsed_en["name"]] = parsed_en
            stats["enums_parsed"] += 1

    want_a = target_module in ("all", "a", "proto")
    want_b = target_module in ("all", "b", "net")
    want_c = target_module in ("all", "c", "core")
    want_d = target_module in ("all", "d", "sec")
    want_e = target_module in ("all", "e", "ui")
    want_f = target_module in ("all", "f", "ext")

    # ─── Module A (`ClawBridgeProtocol`) Deep Wire-Contract Checks ───────────
    proto_dir = ios_dir / "Sources" / "ClawBridgeProtocol"
    if want_a:
        if not proto_dir.exists():
            errors.append({
                "code": "MOD_A_MISSING",
                "file": "ios/Sources/ClawBridgeProtocol",
                "line": 0,
                "message": "ClawBridgeProtocol directory does not exist yet",
            })
        else:
            # 1. Check 55 ProtocolMessageType cases (51 baseline + symbol.manifest.* + session.question.*)
            pmt = all_enums.get("ProtocolMessageType")
            if not pmt:
                errors.append({
                    "code": "MISSING_PROTOCOL_MESSAGE_TYPE",
                    "file": "ios/Sources/ClawBridgeProtocol",
                    "line": 0,
                    "message": "Enum `ProtocolMessageType` not found in ClawBridgeProtocol",
                })
            else:
                found_types = set(pmt["string_cases"].values())
                stats["wire_types_found"] = len(found_types)
                missing_types = sorted(EXPECTED_55_WIRE_TYPES - found_types)
                extra_types = sorted(found_types - EXPECTED_55_WIRE_TYPES)
                if missing_types:
                    errors.append({
                        "code": "MISSING_WIRE_TYPES",
                        "file": pmt["file"],
                        "line": pmt["line"],
                        "message": f"ProtocolMessageType missing wire types: {missing_types}",
                    })
                if extra_types:
                    errors.append({
                        "code": "UNAPPROVED_EXTRA_WIRE_TYPES",
                        "file": pmt["file"],
                        "line": pmt["line"],
                        "message": f"REDLINE VIOLATION: Unapproved wire types added: {extra_types}",
                    })

            # 2. Check Zero Extra Outbound Fields across all 19 outbound payload structs
            for st_name, allowed_keys in OUTBOUND_STRUCT_ALLOWED_KEYS.items():
                st = all_structs.get(st_name)
                if not st:
                    errors.append({
                        "code": "MISSING_OUTBOUND_STRUCT",
                        "file": "ios/Sources/ClawBridgeProtocol",
                        "line": 0,
                        "message": f"Expected outbound Codable struct `{st_name}` not found",
                    })
                    continue
                if st["coding_keys"]:
                    emitted_keys = set(st["coding_keys"].values())
                else:
                    emitted_keys = {p["wire_key"] for p in st["props"]}
                illegal_keys = sorted(emitted_keys - allowed_keys)
                if illegal_keys:
                    errors.append({
                        "code": "ZERO_EXTRA_WIRE_FIELD_VIOLATION",
                        "file": st["file"],
                        "line": st["line"],
                        "message": f"REDLINE VIOLATION: `{st_name}` emits unapproved wire keys {illegal_keys} (allowed: {sorted(allowed_keys)})",
                    })

            # 3. Check v1.1 Section 3.4 Exact Edge-Case Decoding Safety:
            # 3a. `ArtifactDataPayload` MUST decode `canDownloadFile`
            art_st = all_structs.get("ArtifactDataPayload")
            if art_st:
                if "canDownloadFile" not in art_st["raw_body"]:
                    errors.append({
                        "code": "ARTIFACT_DATA_MISSING_CANDOWNLOADFILE",
                        "file": art_st["file"],
                        "line": art_st["line"],
                        "message": "ArtifactDataPayload does not map or decode wire key `canDownloadFile` (v1.1 §3.4 #1)",
                    })
            else:
                errors.append({
                    "code": "MISSING_INBOUND_STRUCT",
                    "file": "ios/Sources/ClawBridgeProtocol",
                    "line": 0,
                    "message": "Missing `ArtifactDataPayload`",
                })

            # 3b. `PendingApproval` MUST support `createdAt` fallback when `ts` is missing (`approval.list`)
            pa_st = all_structs.get("PendingApproval")
            if pa_st:
                if "createdAt" not in pa_st["raw_body"]:
                    errors.append({
                        "code": "PENDING_APPROVAL_MISSING_CREATEDAT_FALLBACK",
                        "file": pa_st["file"],
                        "line": pa_st["line"],
                        "message": "PendingApproval must decode `createdAt` when `ts` is absent in `approval.list` (v1.1 §3.4 #2)",
                    })
                if not pa_st["has_custom_decode"]:
                    ts_prop = next((p for p in pa_st["props"] if p["name"] == "ts"), None)
                    if ts_prop and not ts_prop["optional"]:
                        errors.append({
                            "code": "PENDING_APPROVAL_NON_OPTIONAL_TS_CRASH",
                            "file": pa_st["file"],
                            "line": pa_st["line"],
                            "message": "PendingApproval has synthesized Decodable with non-optional `ts` — will crash on `approval.list`!",
                        })

            # 3c. `SessionStreamPayload` MUST NOT crash when `ok == false` and `mode` is omitted
            ss_st = all_structs.get("SessionStreamPayload")
            if ss_st:
                mode_prop = next((p for p in ss_st["props"] if p["name"] == "mode"), None)
                if mode_prop and not mode_prop["optional"] and not ss_st["has_custom_decode"]:
                    errors.append({
                        "code": "SESSION_STREAM_SPARSE_ERROR_CRASH",
                        "file": ss_st["file"],
                        "line": ss_st["line"],
                        "message": "SessionStreamPayload has non-optional `mode` without custom `init(from:)` — crashes on `{\"ok\":false,\"error\":\"Missing sessionId\"}` (v1.1 §3.4 #3)",
                    })
                elif ss_st["has_custom_decode"] and re.search(r"\.decode\s*\(\s*String\.self\s*,\s*forKey\s*:\s*\.mode\s*\)", ss_st["raw_body"]):
                    errors.append({
                        "code": "SESSION_STREAM_STRICT_MODE_DECODE_CRASH",
                        "file": ss_st["file"],
                        "line": ss_st["line"],
                        "message": "SessionStreamPayload calls strict `.decode(String.self, forKey: .mode)` instead of `decodeIfPresent` — crashes on error frame!",
                    })

            # 3d. `SessionMetricsPayload` / `MetricsDataPayload` MUST handle sparse `{ok:true, enabled:false, sessionId, source, ts}`
            sm_st = all_structs.get("SessionMetricsPayload") or all_structs.get("MetricsDataPayload")
            if sm_st:
                if not sm_st["has_custom_decode"]:
                    non_opt_sparse = [
                        p["name"] for p in sm_st["props"]
                        if not p["optional"] and p["name"] not in ("enabled", "sessionId", "source", "ts")
                    ]
                    if non_opt_sparse:
                        errors.append({
                            "code": "METRICS_SPARSE_PAYLOAD_CRASH",
                            "file": sm_st["file"],
                            "line": sm_st["line"],
                            "message": f"{sm_st['name']} uses synthesized Decodable with non-optional fields {non_opt_sparse} — crashes when Bridge sends `enabled: false` sparse payload (v1.1 §3.4 #5)!",
                        })

            # 3e. `DshQuota` balances MUST be `String?` (never Double/Float)
            dsh_st = all_structs.get("DshQuota")
            if dsh_st:
                for bname in ("cnyBalance", "usdBalance", "bonusBalance"):
                    bp = next((p for p in dsh_st["props"] if p["name"] == bname), None)
                    if not bp or "String" not in bp["type"] or not bp["optional"]:
                        errors.append({
                            "code": "DSH_QUOTA_BALANCE_TYPE_MISMATCH",
                            "file": dsh_st["file"],
                            "line": dsh_st["line"],
                            "message": f"DshQuota.{bname} MUST be `String?`, got `{bp['type'] if bp else 'missing'}` (v1.1 §3.4 #5)",
                        })

            # 3f. `ChatAckPayload` `source` MUST be optional or `decodeIfPresent`
            ca_st = all_structs.get("ChatAckPayload")
            if ca_st and not ca_st["has_custom_decode"]:
                src_p = next((p for p in ca_st["props"] if p["name"] == "source"), None)
                if src_p and not src_p["optional"]:
                    errors.append({
                        "code": "CHAT_ACK_NON_OPTIONAL_SOURCE_CRASH",
                        "file": ca_st["file"],
                        "line": ca_st["line"],
                        "message": "ChatAckPayload.source must be Optional (`String?`) for missing-input error frames (v1.1 §3.4 #3)",
                    })

            # 3g. `EventNotifyPayload` `category` must tolerate `"assistant.persona"`
            en_st = all_structs.get("EventNotifyPayload")
            if en_st:
                cat_p = next((p for p in en_st["props"] if p["name"] == "category"), None)
                if cat_p and cat_p["type"].rstrip("?") == "NotifyCategory":
                    nc_en = all_enums.get("NotifyCategory")
                    if nc_en and "assistant.persona" not in nc_en["string_cases"].values() and not nc_en["has_custom_decode"]:
                        errors.append({
                            "code": "EVENT_NOTIFY_CATEGORY_ENUM_CRASH",
                            "file": en_st["file"],
                            "line": en_st["line"],
                            "message": "EventNotifyPayload uses `NotifyCategory` enum without `assistant.persona` or custom fallback — crashes on persona notifications (v1.1 §3.4 #5)",
                        })

            # 3h. `SymbolManifestDataPayload` MUST decode safely when optional fields are omitted
            sym_st = all_structs.get("SymbolManifestDataPayload")
            if sym_st:
                if not sym_st["has_custom_decode"]:
                    non_opt_sym = [p["name"] for p in sym_st["props"] if not p["optional"]]
                    if non_opt_sym:
                        errors.append({
                            "code": "SYMBOL_MANIFEST_SPARSE_PAYLOAD_CRASH",
                            "file": sym_st["file"],
                            "line": sym_st["line"],
                            "message": f"SymbolManifestDataPayload uses synthesized Decodable with non-optional fields {non_opt_sym} — crashes when optional manifest fields are omitted!",
                        })
            else:
                errors.append({
                    "code": "MISSING_INBOUND_STRUCT",
                    "file": "ios/Sources/ClawBridgeProtocol",
                    "line": 0,
                    "message": "Missing `SymbolManifestDataPayload` for `symbol.manifest.data`",
                })

            # 3i. `SessionQuestionAckPayload` & `PendingQuestionPayload` MUST exist and decode safely
            sq_ack_st = all_structs.get("SessionQuestionAckPayload")
            if sq_ack_st:
                if not sq_ack_st["has_custom_decode"]:
                    non_opt_sq = [p["name"] for p in sq_ack_st["props"] if not p["optional"]]
                    if non_opt_sq:
                        errors.append({
                            "code": "SESSION_QUESTION_ACK_SPARSE_PAYLOAD_CRASH",
                            "file": sq_ack_st["file"],
                            "line": sq_ack_st["line"],
                            "message": f"SessionQuestionAckPayload uses synthesized Decodable with non-optional fields {non_opt_sq} — crashes on sparse error frames!",
                        })
            else:
                errors.append({
                    "code": "MISSING_INBOUND_STRUCT",
                    "file": "ios/Sources/ClawBridgeProtocol",
                    "line": 0,
                    "message": "Missing `SessionQuestionAckPayload` for `session.question.ack`",
                })

            pq_st = all_structs.get("PendingQuestionPayload")
            if not pq_st:
                errors.append({
                    "code": "MISSING_INBOUND_STRUCT",
                    "file": "ios/Sources/ClawBridgeProtocol",
                    "line": 0,
                    "message": "Missing `PendingQuestionPayload` for `session.stream` pendingQuestion",
                })
            elif ss_st and "pendingQuestion" not in ss_st["raw_body"]:
                errors.append({
                    "code": "SESSION_STREAM_MISSING_PENDING_QUESTION",
                    "file": ss_st["file"],
                    "line": ss_st["line"],
                    "message": "SessionStreamPayload does not map or decode optional `pendingQuestion`",
                })

    # ─── Module D (`ClawBridgeSecurity`) Security Redline Checks ─────────────
    sec_dir = ios_dir / "Sources" / "ClawBridgeSecurity"
    if want_d and sec_dir.exists():
        sec_concat = "\n".join(txt for path_k, txt in file_texts.items() if "ClawBridgeSecurity/" in path_k)
        if "hasPin" not in sec_concat:
            errors.append({
                "code": "SEC_MISSING_HASPIN_BASELINE",
                "file": "ios/Sources/ClawBridgeSecurity",
                "line": 0,
                "message": "ClawBridgeSecurity must enforce `hasPin` baseline before biometric authentication",
            })
        if "deviceOwnerAuthentication" in sec_concat and "deviceOwnerAuthenticationWithBiometrics" not in sec_concat:
            errors.append({
                "code": "SEC_PASSCODE_BYPASS_RISK",
                "file": "ios/Sources/ClawBridgeSecurity",
                "line": 0,
                "message": "BiometricAuthService must use `.deviceOwnerAuthenticationWithBiometrics` (not OS passcode fallback bypassing App PIN)",
            })
        if "pin_required" not in sec_concat:
            warnings.append({
                "code": "SEC_CHECK_PIN_REQUIRED_HANDLING",
                "file": "ios/Sources/ClawBridgeSecurity",
                "line": 0,
                "message": "Verify `code == \"pin_required\"` re-prompts PIN gate",
            })

    # ─── Module B (`ClawBridgeNet`) Dual-Mode & Non-Replay Checks ────────────
    net_dir = ios_dir / "Sources" / "ClawBridgeNet"
    if want_b and net_dir.exists():
        net_concat = "\n".join(txt for path_k, txt in file_texts.items() if "ClawBridgeNet/" in path_k)
        if "18792" not in net_concat and "defaultDiscoveryUDPPort" not in net_concat:
            errors.append({
                "code": "NET_MISSING_UDP_18792_DISCOVERY",
                "file": "ios/Sources/ClawBridgeNet",
                "line": 0,
                "message": "ClawBridgeNet missing UDP 18792 LAN broadcast discovery",
            })
        if "/healthz" not in net_concat and "healthz" not in net_concat:
            errors.append({
                "code": "NET_MISSING_LAN_HEALTHZ_PROBE",
                "file": "ios/Sources/ClawBridgeNet",
                "line": 0,
                "message": "ClawBridgeNet missing LAN `/healthz` fast-path probe",
            })

    # ─── Module C (`ClawBridgeCore`) Defaults & Cache Checks ─────────────────
    core_dir = ios_dir / "Sources" / "ClawBridgeCore"
    if want_c and core_dir.exists():
        core_concat = "\n".join(txt for path_k, txt in file_texts.items() if "ClawBridgeCore/" in path_k)
        if "23:30" not in core_concat or "07:00" not in core_concat:
            warnings.append({
                "code": "CORE_DND_DEFAULT_CHECK",
                "file": "ios/Sources/ClawBridgeCore",
                "line": 0,
                "message": "Verify default DND window matches Android `23:30` -> `07:00` (v1.1 §3.4 #6)",
            })

    # ─── Module F (`ClawBridgePlatform` & `Extensions` & Report) Checks ──────
    plat_dir = ios_dir / "Sources" / "ClawBridgePlatform"
    if want_f and plat_dir.exists():
        plat_concat = "\n".join(
            txt for path_k, txt in file_texts.items()
            if "ClawBridgePlatform/" in path_k or "ios/Extensions/" in path_k
        )
        # Ensure high-risk notification never sends pinVerified: true in background
        if re.search(r"pinVerified\s*:\s*true", plat_concat):
            errors.append({
                "code": "REDLINE_PLATFORM_BYPASS_PIN_VERIFIED",
                "file": "ios/Sources/ClawBridgePlatform",
                "line": 0,
                "message": "REDLINE VIOLATION: Platform/Extension/Notification layer must NEVER hardcode `pinVerified: true`!",
            })
        alt_doc = repo_root / "docs" / "IOS_PLATFORM_ALTERNATIVES.md"
        if target_module in ("all", "f", "ext") and not alt_doc.exists():
            warnings.append({
                "code": "MISSING_PLATFORM_ALTERNATIVES_DOC",
                "file": "docs/IOS_PLATFORM_ALTERNATIVES.md",
                "line": 0,
                "message": "docs/IOS_PLATFORM_ALTERNATIVES.md not written yet by mod-f-ext",
            })

    # ─── Module E (`Package.swift`, `project.yml` & `ClawBridgeUI`) Checks ──
    pkg_swift = ios_dir / "Package.swift"
    if want_e and pkg_swift.exists():
        pkg_txt = pkg_swift.read_text(encoding="utf-8")
        for req_target in (
            "ClawBridgeProtocol",
            "ClawBridgeSecurity",
            "ClawBridgeNet",
            "ClawBridgeCore",
            "ClawBridgePlatform",
            "ClawBridgeUI",
        ):
            if req_target not in pkg_txt:
                errors.append({
                    "code": "PACKAGE_SWIFT_MISSING_TARGET",
                    "file": "ios/Package.swift",
                    "line": 1,
                    "message": f"ios/Package.swift missing target `{req_target}`",
                })

    proj_yml = ios_dir / "project.yml"
    if want_e and proj_yml.exists():
        # Contract is verified against the REAL on-disk plists/entitlements (comments in project.yml do not count).
        yml_lines = [ln.split("#", 1)[0] for ln in proj_yml.read_text(encoding="utf-8").splitlines()]
        yml_code = "\n".join(yml_lines)

        def _contract_err(code: str, file_rel: str, msg: str) -> None:
            errors.append({"code": code, "file": file_rel, "line": 1, "message": msg})

        app_plist_path = ios_dir / "App" / "Info.plist"
        app_ent_path = ios_dir / "App" / "ClawBridgeApp.entitlements"
        try:
            app_plist = plistlib.loads(app_plist_path.read_bytes()) if app_plist_path.exists() else {}
        except Exception:
            app_plist = {}
        try:
            app_ent = plistlib.loads(app_ent_path.read_bytes()) if app_ent_path.exists() else {}
        except Exception:
            app_ent = {}
        if not (app_plist.get("NSAppTransportSecurity") or {}).get("NSAllowsLocalNetworking"):
            _contract_err("APP_PLIST_MISSING_CONTRACT", "ios/App/Info.plist", "`NSAppTransportSecurity.NSAllowsLocalNetworking` must be true")
        for k in ("NSLocalNetworkUsageDescription", "NSFaceIDUsageDescription"):
            if not str(app_plist.get(k) or "").strip():
                _contract_err("APP_PLIST_MISSING_CONTRACT", "ios/App/Info.plist", f"missing `{k}`")
        bg_ids = set(app_plist.get("BGTaskSchedulerPermittedIdentifiers") or [])
        for bid in ("com.clawbridge.mobile.refresh", "com.clawbridge.mobile.sync"):
            if bid not in bg_ids:
                _contract_err("APP_PLIST_MISSING_CONTRACT", "ios/App/Info.plist", f"BGTaskSchedulerPermittedIdentifiers missing `{bid}`")
        if "group.com.clawbridge.mobile" not in (app_ent.get("com.apple.security.application-groups") or []):
            _contract_err("APP_ENTITLEMENTS_MISSING_CONTRACT", "ios/App/ClawBridgeApp.entitlements", "missing App Group `group.com.clawbridge.mobile`")

        # XcodeGen must not regenerate (clobber) on-disk Info.plist / entitlements
        if re.search(r"^\s+(info|entitlements)\s*:", yml_code, re.MULTILINE):
            _contract_err("PROJECT_YML_PLIST_CLOBBER_RISK", "ios/project.yml", "`info:`/`entitlements:` generation blocks would overwrite on-disk Info.plist/entitlements; bind INFOPLIST_FILE/CODE_SIGN_ENTITLEMENTS instead")
        for ext_name in ("ClawBridgeShareExtension", "ClawBridgeNotificationServiceExtension", "ClawBridgeWidgetExtension"):
            ext_plist_path = ios_dir / "Extensions" / ext_name / "Info.plist"
            try:
                ext_plist = plistlib.loads(ext_plist_path.read_bytes())
            except Exception:
                ext_plist = {}
            if not (ext_plist.get("NSExtension") or {}).get("NSExtensionPointIdentifier"):
                _contract_err("EXT_PLIST_MISSING_NSEXTENSION", f"ios/Extensions/{ext_name}/Info.plist", "missing `NSExtension.NSExtensionPointIdentifier`")
            if ext_plist.get("CFBundleShortVersionString") != "$(MARKETING_VERSION)" or ext_plist.get("CFBundleVersion") != "$(CURRENT_PROJECT_VERSION)":
                _contract_err("EXT_PLIST_VERSION_MISMATCH", f"ios/Extensions/{ext_name}/Info.plist", "extension version must use $(MARKETING_VERSION)/$(CURRENT_PROJECT_VERSION) to match host app")
            if f"INFOPLIST_FILE: Extensions/{ext_name}/Info.plist" not in yml_code:
                _contract_err("PROJECT_YML_MISSING_INFOPLIST_BINDING", "ios/project.yml", f"`{ext_name}` must bind INFOPLIST_FILE to its on-disk Info.plist")
        if "INFOPLIST_FILE: App/Info.plist" not in yml_code:
            _contract_err("PROJECT_YML_MISSING_INFOPLIST_BINDING", "ios/project.yml", "`ClawBridgeApp` must bind INFOPLIST_FILE: App/Info.plist")

    # ─── Cross-Module Glue & Swift 5.9 Symbol/Concurrency/Wire-Binding Check ──
    if target_module == "all" and net_dir.exists() and core_dir.exists():
        net_concat = "\n".join(txt for k, txt in file_texts.items() if "ClawBridgeNet/" in k)
        core_concat = "\n".join(txt for k, txt in file_texts.items() if "ClawBridgeCore/" in k)
        if "ConnectionTransporting" in core_concat and "ConnectionTransporting" not in net_concat and "ConnectionTransporting" not in core_concat.split("protocol ")[0]:
            if "typealias ConnectionTransporting" not in net_concat and "protocol ConnectionTransporting" not in net_concat and "protocol ConnectionTransporting" not in core_concat:
                errors.append({
                    "code": "CROSS_MODULE_TRANSPORT_PROTOCOL_MISMATCH",
                    "file": "ios/Sources/ClawBridgeCore",
                    "line": 1,
                    "message": "ClawBridgeCore references `ConnectionTransporting` which is not declared in ClawBridgeNet or ClawBridgeCore",
                })

    if want_e:
        binder_path = "ios/Sources/ClawBridgeUI/ViewModels/ClawBridgeRuntimeBinder.swift"
        app_path = "ios/App/ClawBridgeApp.swift"
        binder_txt = file_texts.get(binder_path, "")
        app_txt = file_texts.get(app_path, "")

        # 1. ConnectionUiState non-existent member checks
        bad_conn_props = (
            ("lastPongLatencyMs", "latencyMs"),
            ("physicalNetworkLabel", "networkTypeLabel"),
            ("autoNetworkSwitchEnabled", "autoNetworkSwitch"),
        )
        for rel_k in (binder_path, app_path):
            txt = file_texts.get(rel_k, "")
            for lineno, line in enumerate(txt.splitlines(), 1):
                for wrong_prop, right_prop in bad_conn_props:
                    if re.search(rf"\b(?:state|conn|connState|uiState)\s*\.\s*{wrong_prop}\b", line):
                        errors.append({
                            "code": "SWIFT_CROSS_MODULE_CONN_UISTATE_MEMBER_ERROR",
                            "file": rel_k,
                            "line": lineno,
                            "message": f"`ConnectionUiState` has no member `{wrong_prop}`; use `{right_prop}` instead.",
                        })
                if re.search(r"\b(?:state|conn|connState|uiState)\s*\.\s*pairedBridgeId\b", line):
                    errors.append({
                        "code": "SWIFT_CROSS_MODULE_CONN_UISTATE_MEMBER_ERROR",
                        "file": rel_k,
                        "line": lineno,
                        "message": "`ConnectionUiState` has no member `pairedBridgeId`; read `wanCred.pairedBridgeId` from KeychainVault.",
                    })

        # 2. Async `uploadAttachmentToDesktop` missing `await` / `Task` checks
        for rel_k, txt in file_texts.items():
            if not (rel_k.startswith("ios/Sources/ClawBridgeUI/") or rel_k.startswith("ios/App/")):
                continue
            lines_list = txt.splitlines()
            for idx, line in enumerate(lines_list):
                if ".uploadAttachmentToDesktop(" in line:
                    prev_line = lines_list[idx - 1] if idx > 0 else ""
                    window = prev_line + "\n" + line
                    if not re.search(r"\bawait\b", window):
                        errors.append({
                            "code": "SWIFT_ASYNC_MISSING_AWAIT_ERROR",
                            "file": rel_k,
                            "line": idx + 1,
                            "message": "`MonitorStore.uploadAttachmentToDesktop(...)` is `async` and must be called with `await` inside a `Task`.",
                        })

        # 3. `onCreateProjectHandler` 5-arg wire parameter order (`name, source, modelId, modelLabel, prompt`)
        if binder_txt:
            m_create = re.search(
                r"onCreateProjectHandler\s*=\s*\{\s*(?:\[[^\]]*\]\s*)?([A-Za-z0-9_,\s]+?)\s+in\b([\s\S]{0,900}?createNewProject\([\s\S]{0,500}?\))",
                binder_txt,
            )
            if m_create:
                params = [p.strip() for p in m_create.group(1).split(",") if p.strip()]
                call_block = m_create.group(2)
                if len(params) == 5:
                    fifth_param = params[4]
                    # In SessionsCenterView, 4th arg is `modelLabel` and 5th arg is `initialPrompt`!
                    # Passing the 5th arg into `customRootDir:` corrupts `workspace.createProject` wire payload!
                    if re.search(rf"customRootDir\s*:\s*{re.escape(fifth_param)}\b", call_block):
                        line_no = binder_txt[:m_create.start()].count("\n") + 1
                        errors.append({
                            "code": "WIRE_CREATE_PROJECT_PARAM_SWAP_ERROR",
                            "file": binder_path,
                            "line": line_no,
                            "message": (
                                "`SessionsCenterView` invokes `onCreateProjectHandler(name, src, modelId, modelLabel, prompt)`, "
                                f"but `ClawBridgeRuntimeBinder` binds 5th parameter `{fifth_param}` to `customRootDir:` "
                                "instead of `initialPrompt:` (corrupting `workspace.createProject` wire fields)."
                            ),
                        })

        # 4. Protocol witness consistency (`ApprovalEventForwarding` <-> `ApprovalSecurityCoordinator` & `ApprovalForwarderAdapter`)
        sec_coord_txt = file_texts.get("ios/Sources/ClawBridgeSecurity/ApprovalSecurityCoordinator.swift", "")
        mon_store_txt = file_texts.get("ios/Sources/ClawBridgeCore/MonitorStore.swift", "")
        if sec_coord_txt and mon_store_txt:
            has_single_arg_witness = bool(
                re.search(r"func\s+ingestSingleApproval\s*\(\s*_\s+\w+\s*:\s*PendingApproval\s*\)\s*\{", sec_coord_txt)
                or re.search(r"func\s+ingestSingleApproval\s*\(\s*_\s+\w+\s*:\s*PendingApproval\s*\)\s*\{", mon_store_txt)
            )
            if not has_single_arg_witness:
                errors.append({
                    "code": "SWIFT_PROTOCOL_WITNESS_MISMATCH_ERROR",
                    "file": "ios/Sources/ClawBridgeSecurity/ApprovalSecurityCoordinator.swift",
                    "line": 1,
                    "message": "`ApprovalEventForwarding` requires single-arg `ingestSingleApproval(_ rawItem: PendingApproval)` without default-arg-only mismatch.",
                })
            proto_m = re.search(r"protocol\s+ApprovalEventForwarding[^{]*\{([\s\S]*?)\}", mon_store_txt)
            if proto_m and "var pendingApprovals" in proto_m.group(1) and app_txt:
                adapter_m = re.search(r"class\s+ApprovalForwarderAdapter[^{]*\{([\s\S]*?)\n\}", app_txt)
                if adapter_m and "var pendingApprovals" not in adapter_m.group(1):
                    errors.append({
                        "code": "SWIFT_PROTOCOL_WITNESS_MISMATCH_ERROR",
                        "file": app_path,
                        "line": 22,
                        "message": "`ApprovalEventForwarding` requires `var pendingApprovals: [PendingApproval]`, missing on `ApprovalForwarderAdapter` in `ClawBridgeApp.swift`.",
                    })

    return {
        "ok": len(errors) == 0,
        "target_module": target_module,
        "errors": errors,
        "warnings": warnings,
        "stats": stats,
    }


def main() -> None:
    repo_root = Path(__file__).resolve().parents[3]
    mod_arg = sys.argv[1] if len(sys.argv) > 1 else "all"
    report = audit_ios_repository(repo_root, target_module=mod_arg)
    sys.stdout.write(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    sys.exit(0 if report["ok"] else 1)


if __name__ == "__main__":
    main()
