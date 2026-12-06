#!/usr/bin/env python3
"""session_rescue.py - deterministic diagnosis and repair of Claude Code session files.

Modes:
  --diagnose   read-only report (default mode)
  --fix        compute a repair plan; with --execute write a repaired clone
  --execute    required before anything is written; always clone mode
  --dry-run    default before --execute; prints the plan only

Safety:
  * diagnose never writes to any session file.
  * --fix without --execute only simulates the repair in memory.
  * --fix --execute writes a byte-identical ".orig" backup outside any
    "projects" folder, then a clone with a NEW session UUID and NEW chain
    UUIDs. The source file is never modified.
  * Output of settings checks lists env variable NAMES only, never values.

Only the Python standard library is used.
"""
import argparse
import collections
import datetime
import hashlib
import json
import os
import re
import shutil
import sys
import uuid

TOOL_CHANGE_TYPES = ("tool_addition", "tool_removal")
TOOL_REF_TYPES = ("tool_definition", "tool_reference")
DEEPSEEK_FORBIDDEN = ("redacted_thinking", "mcp_tool_use", "mcp_tool_result",
                      "search_result", "code_execution_tool_result",
                      "container_upload")
THINKING_TYPES = ("thinking", "redacted_thinking")
DEFERRED_TYPES = {"deferred_tools_delta", "deferred_tools_record",
                  "mcp_instructions_delta"}
CHAIN_FIELDS = ("uuid", "parentUuid", "logicalParentUuid", "leafUuid",
                "sourceToolAssistantUUID")
UUID_RE = re.compile(r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-"
                     r"[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")
ERROR_PATTERNS = (
    ("deepseek", re.compile(
        r"tool_definition|tool_addition|tool_removal|tool_reference|"
        r"unknown variant .*tool_", re.I)),
    ("claude", re.compile(
        r"Invalid signature in thinking block|"
        r"thinking or redacted_thinking blocks in the latest assistant message|"
        r"bound to a different conversation|signature.*thinking", re.I)),
    ("gateway", re.compile(
        r"Unexpected role system|system content must contain at least one block",
        re.I)),
)


# ---------------------------------------------------------------- basic I/O

def sha256_file(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def sha256_json(value):
    text = json.dumps(value, ensure_ascii=False, separators=(",", ":"),
                      sort_keys=True)
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def read_jsonl(path):
    records = []
    with open(path, "r", encoding="utf-8", errors="replace") as handle:
        for line in handle:
            line = line.strip()
            if not line:
                continue
            records.append(json.loads(line))
    return records


def write_jsonl(path, records):
    with open(path, "w", encoding="utf-8", newline="\n") as handle:
        for record in records:
            handle.write(json.dumps(record, ensure_ascii=False,
                                    separators=(",", ":")) + "\n")


# ------------------------------------------------------------- path helpers

def active_config_dir(value):
    if value:
        return os.path.abspath(os.path.expanduser(value))
    env = os.environ.get("CLAUDE_CONFIG_DIR")
    if env:
        return os.path.abspath(os.path.expanduser(env))
    return os.path.join(os.path.expanduser("~"), ".claude")


def all_config_dirs(active):
    dirs = [active]
    home = os.path.expanduser("~")
    try:
        names = os.listdir(home)
    except OSError:
        names = []
    for name in sorted(names):
        if not name.startswith(".claude"):
            continue
        candidate = os.path.join(home, name)
        if os.path.isdir(os.path.join(candidate, "projects")):
            candidate = os.path.abspath(candidate)
            if candidate not in dirs:
                dirs.append(candidate)
    return dirs


def slug_for_path(path):
    return re.sub(r"[^A-Za-z0-9]", "-", os.path.abspath(path))


def session_files(directory):
    try:
        names = os.listdir(directory)
    except OSError:
        return []
    files = [os.path.join(directory, name) for name in names
             if name.endswith(".jsonl") and os.path.isfile(
                 os.path.join(directory, name))]
    files.sort(key=os.path.getmtime, reverse=True)
    return files


def find_session_by_id(session_id, config_dirs):
    hits = []
    for config_dir in config_dirs:
        projects = os.path.join(config_dir, "projects")
        if not os.path.isdir(projects):
            continue
        for entry in sorted(os.listdir(projects)):
            candidate = os.path.join(projects, entry, session_id + ".jsonl")
            if os.path.isfile(candidate):
                hits.append((candidate, config_dir))
    return hits


def resolve_source(source, config_dir):
    notes = []
    if source is None:
        return None, None, notes
    path = os.path.abspath(os.path.expanduser(source))
    if os.path.isfile(path):
        return path, os.path.dirname(path), notes
    if os.path.isdir(path):
        files = session_files(path)
        if files:
            notes.append("project folder with %d session file(s)" % len(files))
            return files[0], path, notes
        slug = slug_for_path(path)
        for config_dir2 in all_config_dirs(config_dir):
            project_dir = os.path.join(config_dir2, "projects", slug)
            files = session_files(project_dir)
            if files:
                notes.append("resolved project path via slug %s in %s"
                             % (slug, config_dir2))
                return files[0], project_dir, notes
        raise SystemExit("no session folder found for project: " + path)
    if UUID_RE.match(source):
        hits = find_session_by_id(source, all_config_dirs(config_dir))
        if not hits:
            raise SystemExit("session id not found: " + source)
        if len(hits) > 1:
            raise SystemExit("session id found more than once:\n" + "\n".join(
                "  %s (config %s)" % (hit[0], hit[1]) for hit in hits))
        notes.append("resolved session id in " + hits[0][1])
        return hits[0][0], os.path.dirname(hits[0][0]), notes
    raise SystemExit("not a file, folder or session id: " + source)


# ------------------------------------------------------------------ analysis

def extract_text(content):
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        parts = []
        for block in content:
            if isinstance(block, dict) and block.get("type") == "text":
                parts.append(str(block.get("text", "")))
        if parts:
            return " ".join(parts)
    try:
        return json.dumps(content, ensure_ascii=True)[:600]
    except (TypeError, ValueError):
        return ""


def classify_error(text):
    for name, pattern in ERROR_PATTERNS:
        if pattern.search(text):
            return name
    return None


def walk_blocks(content, visit, path="message.content"):
    if not isinstance(content, list):
        return
    for index, block in enumerate(content):
        if not isinstance(block, dict):
            continue
        visit(block, path + "[%d]" % index)
        if block.get("type") == "tool_result":
            inner = block.get("content")
            if isinstance(inner, list):
                walk_blocks(inner, visit, path + "[%d].content" % index)


def collect_session_ids(records):
    found = set()

    def walk(value):
        if isinstance(value, dict):
            for key, child in value.items():
                if key in ("sessionId", "session_id") and isinstance(child, str):
                    found.add(child)
                else:
                    walk(child)
        elif isinstance(value, list):
            for child in value:
                walk(child)

    for record in records:
        walk(record)
    return found


def collect_tool_ids(records):
    tool_use_ids = set()
    tool_result_ids = set()
    for record in records:
        # api-request blobs are snapshots, not conversation rows; counting
        # them here would hide a broken tool pair in the visible history.
        if record.get("type") not in ("user", "assistant"):
            continue
        message = record.get("message")
        if not isinstance(message, dict):
            continue
        content = message.get("content")
        if not isinstance(content, list):
            continue
        for block in content:
            if not isinstance(block, dict):
                continue
            if block.get("type") == "tool_use" and isinstance(block.get("id"), str):
                tool_use_ids.add(block["id"])
            if (block.get("type") == "tool_result"
                    and isinstance(block.get("tool_use_id"), str)):
                tool_result_ids.add(block["tool_use_id"])
    return tool_use_ids, tool_result_ids


def settings_env_names(config_dir, project_dir):
    result = collections.OrderedDict()
    if project_dir:
        settings = os.path.join(project_dir, ".claude", "settings.json")
        if os.path.isfile(settings):
            result[settings] = read_env_names(settings)
    settings = os.path.join(config_dir, "settings.json")
    if os.path.isfile(settings):
        result[settings] = read_env_names(settings)
    return result


def read_env_names(path):
    try:
        with open(path, "r", encoding="utf-8") as handle:
            data = json.load(handle)
    except (OSError, ValueError) as error:
        return {"<parse error>": str(error)[:120]}
    env = data.get("env") if isinstance(data, dict) else None
    if not isinstance(env, dict):
        return {}
    return {name: "(value hidden)" for name in sorted(env)}


def diagnose(path, profile_hint, config_dir):
    records = read_jsonl(path)
    report = {
        "file": path,
        "file_sha256": sha256_file(path),
        "file_size": os.path.getsize(path),
        "records": len(records),
        "unique_uuids": 0,
        "record_types": collections.Counter(),
        "session_ids": sorted(collect_session_ids(records)),
        "errors": [],
        "error_profiles": collections.Counter(),
        "block_types": collections.Counter(),
        "tool_use_ids": 0,
        "tool_result_ids": 0,
        "orphan_tool_uses": 0,
        "orphan_tool_results": 0,
        "dangling": collections.Counter(),
        "dangling_examples": [],
        "duplicate_uuids": 0,
        "blob_hash_mismatch": 0,
        "deferred_attachments": 0,
        "tool_changes": 0,
        "tool_refs": 0,
        "forbidden_blocks": 0,
        "thinking_blocks": 0,
        "thinking_without_signature": 0,
        "assistant_without_thinking": 0,
        "gateway_system_records": 0,
        "empty_system_records": 0,
        "snapshot_system_roles": 0,
        "progress_records": 0,
        "progress_leaf_records": 0,
        "compact_boundaries": 0,
        "compact_summaries": 0,
        "assistant_message_groups": 0,
        "multi_line_assistant_rows": 0,
        "artifact_mentions": 0,
        "findings": [],
    }

    def finding(code, severity, detail):
        report["findings"].append({"code": code, "severity": severity,
                                   "detail": detail})

    uuids = collections.Counter()
    tool_use_ids, tool_result_ids = collect_tool_ids(records)
    report["tool_use_ids"] = len(tool_use_ids)
    report["tool_result_ids"] = len(tool_result_ids)
    report["orphan_tool_uses"] = len(tool_use_ids - tool_result_ids)
    report["orphan_tool_results"] = len(tool_result_ids - tool_use_ids)
    parent_values = []
    progress_uuids = set()
    assistant_ids = collections.Counter()
    for record in records:
        record_type = record.get("type")
        report["record_types"][record_type] += 1
        record_uuid = record.get("uuid")
        if isinstance(record_uuid, str):
            uuids[record_uuid] += 1
        parent_value = record.get("parentUuid")
        if isinstance(parent_value, str):
            parent_values.append(parent_value)
        if record_type == "compact_boundary":
            report["compact_boundaries"] += 1
        if record.get("isCompactSummary"):
            report["compact_summaries"] += 1
        if record_type == "progress":
            report["progress_records"] += 1
            if isinstance(record_uuid, str):
                progress_uuids.add(record_uuid)
        if record.get("isApiErrorMessage") or record_type == "error":
            text = extract_text(record.get("message", {}).get("content")
                                if isinstance(record.get("message"), dict) else "")
            profile = classify_error(text)
            if profile:
                report["error_profiles"][profile] += 1
            report["errors"].append({
                "line": len(report["errors"]) + 1,
                "timestamp": record.get("timestamp"),
                "profile": profile,
                "text": " ".join(text.split())[:500],
            })
        message = record.get("message")
        if isinstance(message, dict):
            role = message.get("role")
            if role == "system":
                if record_type in ("user", "assistant"):
                    report["gateway_system_records"] += 1
                    content = message.get("content")
                    if content in (None, "", []) or (
                            isinstance(content, list) and not content):
                        report["empty_system_records"] += 1
                else:
                    report["snapshot_system_roles"] += 1
            if role == "assistant":
                message_id = message.get("id")
                if isinstance(message_id, str):
                    assistant_ids[message_id] += 1
                content = message.get("content")
                has_thinking = False
                if isinstance(content, list):
                    for block in content:
                        if (isinstance(block, dict)
                                and block.get("type") in THINKING_TYPES):
                            has_thinking = True
                            break
                if isinstance(content, list) and content and not has_thinking:
                    report["assistant_without_thinking"] += 1
            content = message.get("content")
            if isinstance(content, list):
                def visit(block, _path_label):
                    block_type = block.get("type")
                    report["block_types"][block_type] += 1
                    if block_type in TOOL_CHANGE_TYPES:
                        report["tool_changes"] += 1
                    if block_type in TOOL_REF_TYPES:
                        report["tool_refs"] += 1
                        tool_name = block.get("name")
                        definition = block.get("definition")
                        if isinstance(definition, dict) and definition.get("name"):
                            tool_name = definition["name"]
                        if tool_name == "Artifact":
                            report["artifact_mentions"] += 1
                    if block_type == "tool_use" and block.get("name") == "Artifact":
                        report["artifact_mentions"] += 1
                    if block_type in DEEPSEEK_FORBIDDEN:
                        report["forbidden_blocks"] += 1
                    if block_type in THINKING_TYPES:
                        report["thinking_blocks"] += 1
                        signature = block.get("signature")
                        if not isinstance(signature, str) or not signature:
                            report["thinking_without_signature"] += 1
                walk_blocks(content, visit)
        if (record_type == "attachment"
                and isinstance(record.get("attachment"), dict)):
            attachment_type = record["attachment"].get("type")
            if attachment_type in DEFERRED_TYPES:
                report["deferred_attachments"] += 1
        if record_type == "api-request-blob" and isinstance(
                record.get("message"), dict):
            expected = sha256_json(record["message"])
            if expected != record.get("hash"):
                report["blob_hash_mismatch"] += 1

    report["duplicate_uuids"] = sum(
        1 for count in uuids.values() if count > 1)
    uuid_set = set(uuids)
    report["unique_uuids"] = len(uuid_set)
    for record in records:
        for field in CHAIN_FIELDS:
            value = record.get(field)
            if isinstance(value, str) and value not in uuid_set:
                report["dangling"][field] += 1
                if len(report["dangling_examples"]) < 10:
                    report["dangling_examples"].append(
                        "%s=%s" % (field, value))
    report["progress_leaf_records"] = sum(
        1 for uuid_value in progress_uuids
        if uuid_value not in parent_values)
    split_groups = [count for count in assistant_ids.values() if count > 1]
    report["assistant_message_groups"] = len(split_groups)
    report["multi_line_assistant_rows"] = sum(split_groups)

    if report["duplicate_uuids"]:
        finding("E_DUP_UUID", "high",
                "%d duplicate chain UUID(s)" % report["duplicate_uuids"])
    if sum(report["dangling"].values()):
        finding("E_DANGLING", "high",
                "%d dangling chain reference(s): %s"
                % (sum(report["dangling"].values()),
                   ", ".join(report["dangling_examples"][:4])))
    if len(report["session_ids"]) > 1:
        finding("E_SESSION_MIX", "medium",
                "%d different session ids in one file"
                % len(report["session_ids"]))
    if report["tool_changes"]:
        finding("E_TOOL_CHANGE", "high",
                "%d tool_addition/tool_removal block(s); DeepSeek rejects them"
                % report["tool_changes"])
    if report["tool_refs"]:
        finding("E_TOOL_REF", "high",
                "%d tool_definition/tool_reference block(s)"
                % report["tool_refs"])
    if report["deferred_attachments"]:
        finding("W_DEFERRED", "medium",
                "%d deferred/MCP attachment record(s) can be replayed as "
                "mid-conversation tool changes at request time"
                % report["deferred_attachments"])
    if report["forbidden_blocks"]:
        finding("E_FORBIDDEN", "medium",
                "%d block(s) DeepSeek does not support" %
                report["forbidden_blocks"])
    if report["orphan_tool_uses"] or report["orphan_tool_results"]:
        finding("E_ORPHAN_TOOL", "medium",
                "%d tool_use without result, %d tool_result without call"
                % (report["orphan_tool_uses"],
                   report["orphan_tool_results"]))
    if report["blob_hash_mismatch"]:
        finding("E_BLOB_HASH", "low",
                "%d api-request blob hash mismatch(es)"
                % report["blob_hash_mismatch"])
    if report["thinking_without_signature"]:
        finding("W_THINKING_SIG", "medium",
                "%d thinking block(s) without signature; Claude rejects "
                "foreign signatures" % report["thinking_without_signature"])
    if report["gateway_system_records"]:
        finding("W_GATEWAY_SYSTEM", "medium",
                "%d message record(s) with role system"
                % report["gateway_system_records"])
    if report["empty_system_records"]:
        finding("E_EMPTY_SYSTEM", "medium",
                "%d empty system message(s)" % report["empty_system_records"])
    if report["progress_leaf_records"]:
        finding("W_PROGRESS_LEAF", "low",
                "%d progress record(s) without children"
                % report["progress_leaf_records"])
    if report["artifact_mentions"]:
        finding("I_ARTIFACT", "info",
                "%d Artifact tool reference(s); interactive DeepSeek may reject "
                "its schema with 400. Launch with "
                "CLAUDE_CODE_DISABLE_ARTIFACT=1 (transient)."
                % report["artifact_mentions"])
    if not report["findings"]:
        finding("OK", "info", "no blocking structural problem found")

    profile_counts = report["error_profiles"]
    suggested = None
    if profile_counts:
        suggested = profile_counts.most_common(1)[0][0]
    elif report["tool_changes"] or report["tool_refs"]:
        suggested = "deepseek"
    elif report["gateway_system_records"] or report["empty_system_records"]:
        suggested = "gateway"
    elif report["thinking_without_signature"]:
        suggested = "claude"
    report["suggested_target"] = profile_hint or suggested
    report["settings_env"] = settings_env_names(config_dir,
                                                 os.path.dirname(path))
    report["other_config_copies"] = []
    basename = os.path.basename(path)
    for config_dir2 in all_config_dirs(config_dir):
        projects = os.path.join(config_dir2, "projects")
        if not os.path.isdir(projects):
            continue
        for entry in sorted(os.listdir(projects)):
            candidate = os.path.join(projects, entry, basename)
            if os.path.isfile(candidate) and os.path.abspath(candidate) != os.path.abspath(path):
                report["other_config_copies"].append(candidate)
    return report


def print_diagnosis(report):
    print("SESSION RESCUE - DIAGNOSE (read only)")
    print("  file:     %s" % report["file"])
    print("  sha256:   %s" % report["file_sha256"])
    print("  size:     %d bytes, %d records" % (report["file_size"],
                                                report["records"]))
    print("  session:  %s" % ", ".join(report["session_ids"]) or "(none)")
    print("  target:   %s" % (report["suggested_target"] or "unknown"))
    print("  record types: %s" % dict(report["record_types"].most_common()))
    print("  block types:  %s" % dict(report["block_types"].most_common()))
    print("")
    print("FINDINGS")
    for item in report["findings"]:
        print("  [%s] %s: %s" % (item["severity"].upper(), item["code"],
                                 item["detail"]))
    if report["errors"]:
        print("")
        print("API ERROR ROWS (%d)" % len(report["errors"]))
        for entry in report["errors"]:
            print("  profile=%s text=%s" % (entry["profile"],
                                            entry["text"][:200]))
    print("")
    print("STRUCTURE")
    print("  unique chain uuids:    %d (records %d)"
          % (report["unique_uuids"], report["records"]))
    print("  dangling refs:         %s"
          % dict(report["dangling"].most_common()))
    print("  duplicate uuids:       %d" % report["duplicate_uuids"])
    print("  tool_use/tool_result:  %d / %d (orphans %d / %d)"
          % (report["tool_use_ids"], report["tool_result_ids"],
             report["orphan_tool_uses"], report["orphan_tool_results"]))
    print("  tool change blocks:    %d" % report["tool_changes"])
    print("  tool ref/def blocks:   %d" % report["tool_refs"])
    print("  deferred attachments:  %d" % report["deferred_attachments"])
    print("  forbidden blocks:      %d" % report["forbidden_blocks"])
    print("  thinking blocks:       %d (without signature %d)"
          % (report["thinking_blocks"], report["thinking_without_signature"]))
    print("  system-role records:   %d (empty %d); snapshots %d"
          % (report["gateway_system_records"],
             report["empty_system_records"],
             report["snapshot_system_roles"]))
    print("  progress records:      %d (leaves %d)"
          % (report["progress_records"], report["progress_leaf_records"]))
    print("  compact boundaries:    %d (summaries %d)"
          % (report["compact_boundaries"], report["compact_summaries"]))
    print("  assistant groups:      %d (%d rows share a message.id)"
          % (report["assistant_message_groups"],
             report["multi_line_assistant_rows"]))
    print("  Artifact references:   %d" % report["artifact_mentions"])
    print("  blob hash mismatches:  %d" % report["blob_hash_mismatch"])
    if report["settings_env"]:
        print("")
        print("SETTINGS ENV NAMES (values hidden)")
        for path, names in report["settings_env"].items():
            print("  %s: %s" % (path, ", ".join(names) if names else "(none)"))
    if report["other_config_copies"]:
        print("")
        print("SAME FILE NAME IN OTHER CONFIG DIRS")
        for path in report["other_config_copies"]:
            print("  " + path)
    print("")
    print("NOTE: diagnose did not modify any file.")


# ------------------------------------------------------------------- repair

def new_uuid(existing):
    value = str(uuid.uuid4())
    while value in existing:
        value = str(uuid.uuid4())
    return value


def convert_block(block, profile, stats):
    block_type = block.get("type")
    if profile == "deepseek":
        if block_type in TOOL_CHANGE_TYPES:
            stats["removed_" + block_type] += 1
            return None
        if block_type == "tool_definition":
            stats["converted_tool_definition"] += 1
            definition = block.get("definition")
            name = block.get("name") or "unknown"
            if isinstance(definition, dict) and definition.get("name"):
                name = definition["name"]
            return {"type": "text", "text": "[tool definition: %s]" % name}
        if block_type == "tool_reference":
            stats["converted_tool_reference"] += 1
            name = block.get("tool_name") or block.get("name") or "unknown"
            return {"type": "text", "text": "[tool reference: %s]" % name}
        if block_type in DEEPSEEK_FORBIDDEN:
            stats["removed_" + str(block_type)] += 1
            return None
    elif profile == "claude":
        if block_type in THINKING_TYPES:
            stats["removed_" + str(block_type)] += 1
            return None
    return block


def transform_message(record, profile, stats, fix_missing_thinking,
                      orphan_uses, orphan_results):
    message = record.get("message")
    if not isinstance(message, dict):
        return
    role = message.get("role")
    content = message.get("content")
    if (profile == "gateway" and role == "system"
            and record.get("type") in ("user", "assistant")):
        if content in (None, "", []) or (
                isinstance(content, list) and not content):
            stats["gateway_empty_system"] += 1
            message["role"] = "user"
            message["content"] = [{"type": "text",
                                   "text": "[empty system message removed]"}]
            return
        stats["gateway_system_to_user"] += 1
        message["role"] = "user"
        if isinstance(content, list):
            for block in content:
                if (isinstance(block, dict) and block.get("type") == "text"
                        and isinstance(block.get("text"), str)
                        and not block["text"].startswith("[System] ")):
                    block["text"] = "[System] " + block["text"]
        elif isinstance(content, str):
            message["content"] = "[System] " + content
        return
    if not isinstance(content, list):
        return
    new_content = []
    for block in content:
        if not isinstance(block, dict):
            new_content.append(block)
            continue
        if block.get("type") == "tool_use" and block.get("id") in orphan_uses:
            stats["converted_orphan_tool_use"] += 1
            new_content.append({"type": "text",
                                "text": "[tool call removed: %s]"
                                % block.get("name", "unknown")})
            continue
        if (block.get("type") == "tool_result"
                and block.get("tool_use_id") in orphan_results):
            stats["converted_orphan_tool_result"] += 1
            new_content.append({"type": "text",
                                "text": "[tool result without matching call removed]"})
            continue
        if block.get("type") == "tool_result":
            inner = block.get("content")
            if isinstance(inner, list):
                new_inner = []
                for item in inner:
                    if not isinstance(item, dict):
                        new_inner.append(item)
                        continue
                    converted = convert_block(item, profile, stats)
                    if converted is None:
                        continue
                    new_inner.append(converted)
                block = dict(block)
                block["content"] = new_inner
            new_content.append(block)
            continue
        if block.get("type") == "image" and profile == "deepseek" and role == "assistant":
            stats["removed_assistant_image"] += 1
            continue
        converted = convert_block(block, profile, stats)
        if converted is not None:
            new_content.append(converted)
    message["content"] = new_content
    if (profile == "deepseek" and fix_missing_thinking and role == "assistant"
            and new_content):
        has_thinking = any(isinstance(block, dict)
                           and block.get("type") in THINKING_TYPES
                           for block in new_content)
        if not has_thinking:
            stats["inserted_empty_thinking"] += 1
            message["content"] = ([{"type": "thinking", "thinking": "",
                                    "signature": ""}] + new_content)


def strip_nested(value, stats):
    if isinstance(value, dict):
        value_type = value.get("type")
        if isinstance(value_type, str) and value_type in DEFERRED_TYPES:
            stats["stripped_" + value_type] += 1
            return None
        new_value = {}
        for key, child in value.items():
            new_child = strip_nested(child, stats)
            if new_child is None and isinstance(child, dict) and isinstance(
                    child.get("type"), str) and child["type"] in DEFERRED_TYPES:
                continue
            new_value[key] = new_child
        return new_value
    if isinstance(value, list):
        return strip_nested_list(value, stats)
    return value


def strip_nested_list(value, stats):
    new_value = []
    for child in value:
        new_child = strip_nested(child, stats)
        if (new_child is None and isinstance(child, dict)
                and isinstance(child.get("type"), str)
                and child["type"] in DEFERRED_TYPES):
            continue
        new_value.append(new_child)
    return new_value


def is_deferred_attachment(record):
    if record.get("type") != "attachment":
        return False
    attachment = record.get("attachment")
    if not isinstance(attachment, dict):
        return False
    attachment_type = attachment.get("type")
    return isinstance(attachment_type, str) and attachment_type in DEFERRED_TYPES


def repair(records, profile, fix_missing_thinking):
    stats = collections.defaultdict(int)
    removed_parents = {}

    def note_removed(record):
        record_uuid = record.get("uuid")
        if isinstance(record_uuid, str):
            parent = record.get("parentUuid")
            removed_parents[record_uuid] = parent if isinstance(parent, str) else None

    def resolve(value):
        seen = set()
        while isinstance(value, str) and value in removed_parents and value not in seen:
            seen.add(value)
            value = removed_parents[value]
        return value

    # Phase A: drop deferred attachments and leaf progress records.
    kept = []
    for record in records:
        if profile == "deepseek" and is_deferred_attachment(record):
            note_removed(record)
            stats["removed_attachment_record"] += 1
            continue
        kept.append(record)

    progress_and_children = []
    for _ in range(20):
        parent_values = set()
        for record in kept:
            parent = record.get("parentUuid")
            if isinstance(parent, str):
                parent_values.add(parent)
        dropped = 0
        remaining = []
        for record in kept:
            if (record.get("type") == "progress"
                    and record.get("uuid") not in parent_values):
                note_removed(record)
                stats["removed_progress_leaf"] += 1
                dropped += 1
                continue
            remaining.append(record)
        kept = remaining
        progress_and_children.append(dropped)
        if not dropped:
            break

    for record in kept:
        for field in ("parentUuid", "logicalParentUuid", "leafUuid",
                      "sourceToolAssistantUUID"):
            value = record.get(field)
            if isinstance(value, str) and value in removed_parents:
                record[field] = resolve(value)

    # Phase B: new session id and chain uuids.
    old_session_ids = collect_session_ids(records)
    existing = set()
    new_session_id = new_uuid(existing)
    while new_session_id in old_session_ids:
        new_session_id = new_uuid(existing)
    existing.add(new_session_id)
    old_uuids = [record.get("uuid") for record in records
                 if isinstance(record.get("uuid"), str)]
    if len(old_uuids) != len(set(old_uuids)):
        raise SystemExit("duplicate chain uuids in source; refusing to repair")
    id_map = {}
    for old_uuid in old_uuids:
        id_map[old_uuid] = new_uuid(existing)
        existing.add(id_map[old_uuid])

    for record in kept:
        for field in CHAIN_FIELDS:
            value = record.get(field)
            if isinstance(value, str) and value in id_map:
                record[field] = id_map[value]
        message_id = record.get("messageId")
        if isinstance(message_id, str) and message_id in id_map:
            record["messageId"] = id_map[message_id]
        snapshot = record.get("snapshot")
        if isinstance(snapshot, dict):
            snapshot_id = snapshot.get("messageId")
            if isinstance(snapshot_id, str) and snapshot_id in id_map:
                snapshot["messageId"] = id_map[snapshot_id]
        replace_session_ids(record, new_session_id)
        if profile == "deepseek":
            record_value = strip_nested(record, stats)
            if isinstance(record_value, dict):
                record.clear()
                record.update(record_value)

    # Phase C: block-level transforms for the target profile.
    tool_use_ids, tool_result_ids = collect_tool_ids(kept)
    orphan_uses = tool_use_ids - tool_result_ids
    orphan_results = tool_result_ids - tool_use_ids
    for record in kept:
        transform_message(record, profile, stats, fix_missing_thinking,
                          orphan_uses, orphan_results)

    # Phase D: remove records whose message content became empty.
    removed_parents_new = {}
    remaining = []
    for record in kept:
        message = record.get("message")
        if (isinstance(message, dict) and isinstance(message.get("content"), list)
                and not message["content"]):
            record_uuid = record.get("uuid")
            if record.get("type") == "api-request-blob":
                message["content"] = [{"type": "text",
                                       "text": "[empty message after session repair]"}]
                remaining.append(record)
                continue
            if (record.get("type") == "compact_boundary"
                    or record.get("isCompactSummary")):
                message["content"] = [{"type": "text",
                                       "text": "[compact boundary preserved]"}]
                stats["preserved_empty_compact"] += 1
                remaining.append(record)
                continue
            if isinstance(record_uuid, str):
                parent = record.get("parentUuid")
                removed_parents_new[record_uuid] = parent if isinstance(parent, str) else None
            stats["removed_empty_record"] += 1
            continue
        remaining.append(record)
    kept = remaining

    def resolve_new(value):
        seen = set()
        while (isinstance(value, str) and value in removed_parents_new
               and value not in seen):
            seen.add(value)
            value = removed_parents_new[value]
        return value

    for record in kept:
        for field in ("parentUuid", "logicalParentUuid", "leafUuid",
                      "sourceToolAssistantUUID"):
            value = record.get(field)
            if isinstance(value, str) and value in removed_parents_new:
                record[field] = resolve_new(value)

    # Phase E: repair dangling references.
    uuid_set = set(record.get("uuid") for record in kept
                   if isinstance(record.get("uuid"), str))
    previous_uuid = None
    for record in kept:
        for field in ("parentUuid", "logicalParentUuid",
                      "sourceToolAssistantUUID"):
            value = record.get(field)
            if isinstance(value, str) and value not in uuid_set:
                stats["repaired_dangling_" + field] += 1
                record[field] = previous_uuid if field != "sourceToolAssistantUUID" else None
        value = record.get("leafUuid")
        if isinstance(value, str) and value not in uuid_set:
            stats["repaired_dangling_leafUuid"] += 1
            record["leafUuid"] = kept[-1].get("uuid") if kept else None
        if isinstance(record.get("uuid"), str):
            previous_uuid = record["uuid"]

    # Phase F: refresh api-request-blob hashes.
    for record in kept:
        if record.get("type") == "api-request-blob" and isinstance(
                record.get("message"), dict):
            expected = sha256_json(record["message"])
            if expected != record.get("hash"):
                record["hash"] = expected
                stats["rehashed_blobs"] += 1

    return kept, new_session_id, stats


def replace_session_ids(value, new_session_id):
    if isinstance(value, dict):
        for key in list(value.keys()):
            child = value[key]
            if key in ("sessionId", "session_id") and isinstance(child, str):
                value[key] = new_session_id
            else:
                replace_session_ids(child, new_session_id)
    elif isinstance(value, list):
        for child in value:
            replace_session_ids(child, new_session_id)


def validate(records, new_session_id, profile):
    errors = []
    uuids = collections.Counter()
    for record in records:
        record_uuid = record.get("uuid")
        if isinstance(record_uuid, str):
            uuids[record_uuid] += 1
    duplicates = [value for value, count in uuids.items() if count > 1]
    if duplicates:
        errors.append("duplicate uuids: %d" % len(duplicates))
    uuid_set = set(uuids)
    dangling = 0
    for record in records:
        for field in CHAIN_FIELDS:
            value = record.get(field)
            if isinstance(value, str) and value not in uuid_set:
                dangling += 1
    if dangling:
        errors.append("dangling chain references: %d" % dangling)
    session_ids = collect_session_ids(records)
    if session_ids != {new_session_id}:
        errors.append("session ids not uniform: %s" % sorted(session_ids))

    tool_use_ids, tool_result_ids = collect_tool_ids(records)
    if tool_use_ids != tool_result_ids:
        errors.append("tool pairs differ: %d use, %d result"
                      % (len(tool_use_ids), len(tool_result_ids)))
    for record in records:
        message = record.get("message")
        if not isinstance(message, dict):
            continue
        if (profile == "gateway" and message.get("role") == "system"
                and record.get("type") in ("user", "assistant")):
            errors.append("gateway: remaining role system record")
        content = message.get("content")
        if isinstance(content, list):
            for block in content:
                if not isinstance(block, dict):
                    continue
                block_type = block.get("type")
                if profile == "deepseek":
                    if block_type in TOOL_CHANGE_TYPES or block_type in TOOL_REF_TYPES:
                        errors.append("deepseek: remaining %s block" % block_type)
                    if block_type in DEEPSEEK_FORBIDDEN:
                        errors.append("deepseek: remaining %s block" % block_type)
                    if block_type == "tool_result" and isinstance(
                            block.get("content"), list):
                        for item in block["content"]:
                            if isinstance(item, dict):
                                inner_type = item.get("type")
                                if inner_type in TOOL_CHANGE_TYPES:
                                    errors.append("deepseek: remaining inner %s" % inner_type)
                                if inner_type in TOOL_REF_TYPES:
                                    errors.append("deepseek: remaining inner %s" % inner_type)
                if profile == "claude" and block_type in THINKING_TYPES:
                    errors.append("claude: remaining %s block" % block_type)
    if profile == "deepseek":
        for record in records:
            if is_deferred_attachment(record):
                errors.append("deepseek: remaining deferred attachment")
                break

    return {"ok": not errors, "errors": errors[:20],
            "records": len(records), "session_id": new_session_id}


# --------------------------------------------------------------------- main

def load_and_repair(path, profile, fix_missing_thinking):
    records = read_jsonl(path)
    if not records:
        raise SystemExit("source has no JSONL records: " + path)
    kept, new_session_id, stats = repair(records, profile,
                                         fix_missing_thinking)
    validation = validate(kept, new_session_id, profile)
    return kept, new_session_id, stats, validation


def default_backup_dir(config_dir):
    stamp = datetime.date.today().isoformat()
    return os.path.join(config_dir, "backups", "session-rescue", stamp)


def print_plan(path, new_session_id, stats, validation, execute, clone_path):
    print("SESSION RESCUE - REPAIR %s" % ("(WRITE)" if execute else "(DRY RUN)"))
    print("  source:     %s" % path)
    print("  new id:     %s" % new_session_id)
    if clone_path:
        print("  clone:      %s" % clone_path)
    print("  actions:")
    if stats:
        for key in sorted(stats):
            print("    %-32s %d" % (key, stats[key]))
    else:
        print("    (nothing to change)")
    print("  validation: %s" % ("OK" if validation["ok"] else "FAILED"))
    for error in validation["errors"]:
        print("    - %s" % error)


def list_sessions(config_dir):
    projects = os.path.join(config_dir, "projects")
    print("SESSION RESCUE - SESSIONS in %s" % projects)
    if not os.path.isdir(projects):
        print("  (no projects folder)")
        return
    for entry in sorted(os.listdir(projects)):
        project_dir = os.path.join(projects, entry)
        if not os.path.isdir(project_dir):
            continue
        files = session_files(project_dir)[:5]
        if not files:
            continue
        print("  %s" % entry)
        for path in files:
            stamp = datetime.datetime.fromtimestamp(
                os.path.getmtime(path)).isoformat(timespec="seconds")
            print("    %s  %10d  %s" % (os.path.basename(path),
                                        os.path.getsize(path), stamp))


def launch_commands(project_path, session_id):
    project = project_path or "<project-path>"
    default = ('Set-Location "%s"; $env:CLAUDE_CODE_DISABLE_ARTIFACT="1"; '
               'claude-ds --resume "%s"; '
               'Remove-Item Env:\\CLAUDE_CODE_DISABLE_ARTIFACT -ErrorAction SilentlyContinue'
               % (project, session_id))
    beta = ('Set-Location "%s"; $env:CLAUDE_CODE_DISABLE_ARTIFACT="1"; '
            '$env:CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS="1"; '
            'claude-ds --resume "%s"; '
            'Remove-Item Env:\\CLAUDE_CODE_DISABLE_ARTIFACT,'
            'Env:\\CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS -ErrorAction SilentlyContinue'
            % (project, session_id))
    fallback = ('claude --settings '
                '"{{HOME_JSON}}\\.claude\\profiles\\deepseek.json" '
                '--resume "%s"' % session_id)
    return default, beta, fallback


def projects_root_for(path):
    marker = os.sep + "projects" + os.sep
    folder = os.path.dirname(os.path.abspath(path)) + os.sep
    if marker in folder:
        return folder.split(marker)[0] + marker
    return None


def main(argv=None):
    parser = argparse.ArgumentParser(
        description="Diagnose and repair Claude Code session .jsonl files.")
    parser.add_argument("source", nargs="?",
                        help="project path, session id or .jsonl file")
    parser.add_argument("--diagnose", action="store_true",
                        help="read-only diagnosis (default)")
    parser.add_argument("--fix", action="store_true",
                        help="compute a repair plan (write only with --execute)")
    parser.add_argument("--execute", action="store_true",
                        help="write backup and repaired clone")
    parser.add_argument("--dry-run", action="store_true",
                        help="explicit dry run; default before --execute")
    parser.add_argument("--target", dest="profile",
                        choices=("deepseek", "claude", "gateway"),
                        help="error profile to repair for")
    parser.add_argument("--fix-missing-thinking", action="store_true",
                        help="optional: insert empty thinking blocks (DeepSeek)")
    parser.add_argument("--config-dir", default=None)
    parser.add_argument("--clone-dir", default=None)
    parser.add_argument("--backup-dir", default=None)
    parser.add_argument("--project-path", default=None,
                        help="project path used in generated launch commands")
    parser.add_argument("--report", default=None,
                        help="write a JSON summary to this path")
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--list", action="store_true")
    args = parser.parse_args(argv)

    if args.diagnose and args.fix:
        parser.error("--diagnose and --fix are mutually exclusive")
    if args.execute and args.dry_run:
        parser.error("--execute and --dry-run are mutually exclusive")
    if args.execute and not args.fix:
        parser.error("--execute requires --fix")
    if args.list:
        list_sessions(active_config_dir(args.config_dir))
        return 0

    config_dir = active_config_dir(args.config_dir)
    path, _project_dir, notes = resolve_source(args.source, config_dir)
    if path is None:
        report = {
            "config_dir": config_dir,
            "config_dirs": all_config_dirs(config_dir),
            "settings_env": settings_env_names(config_dir, None),
            "projects": [],
        }
        projects = os.path.join(config_dir, "projects")
        if os.path.isdir(projects):
            for entry in sorted(os.listdir(projects)):
                project_dir2 = os.path.join(projects, entry)
                if os.path.isdir(project_dir2):
                    files = session_files(project_dir2)
                    report["projects"].append({
                        "project": entry,
                        "session_count": len(files),
                        "newest": [(os.path.basename(item), os.path.getsize(item))
                                   for item in files[:3]],
                    })
        if args.json:
            print(json.dumps(report, indent=2, ensure_ascii=True))
        else:
            print("SESSION RESCUE - CONFIG")
            print("  active config dir: %s" % config_dir)
            print("  other config dirs: %s"
                  % ", ".join(d for d in report["config_dirs"] if d != config_dir))
            for settings, names in report["settings_env"].items():
                print("  %s: %s" % (settings,
                                    ", ".join(names) if names else "(none)"))
            print("  projects: %d" % len(report["projects"]))
            for item in report["projects"]:
                print("    %s: %d session(s), newest %s"
                      % (item["project"], item["session_count"],
                         item["newest"][0][0] if item["newest"] else "-"))
            print("")
            print("Usage: --list, --diagnose <path|id>, --fix [--dry-run|--execute]")
        return 0

    if args.fix:
        profile = args.profile
        if profile is None:
            diagnosis = diagnose(path, None, config_dir)
            profile = diagnosis["suggested_target"] or "deepseek"
        if args.fix_missing_thinking and profile != "deepseek":
            print("WARNING: --fix-missing-thinking is only applied for DeepSeek")
        kept, new_session_id, stats, validation = load_and_repair(
            path, profile, args.fix_missing_thinking)
        clone_dir = os.path.abspath(os.path.expanduser(args.clone_dir)) if args.clone_dir else os.path.dirname(path)
        clone_path = None
        if validation["ok"]:
            clone_path = os.path.join(clone_dir, new_session_id + ".jsonl")
            projects_root = os.path.join(config_dir, "projects") + os.sep
            if not os.path.abspath(clone_dir).startswith(projects_root):
                print("WARNING: clone is outside %s; --resume will not find it "
                      "unless it is placed in the matching projects folder."
                      % projects_root)
        if not args.execute:
            print_plan(path, new_session_id, stats, validation, False, clone_path)
            if args.report:
                with open(args.report, "w", encoding="utf-8") as handle:
                    json.dump({"source": path, "profile": profile,
                               "new_session_id": new_session_id,
                               "actions": dict(stats), "validation": validation},
                              handle, indent=2, ensure_ascii=True)
            return 0 if validation["ok"] else 3
        if not validation["ok"]:
            print_plan(path, new_session_id, stats, validation, True, clone_path)
            print("Refusing to write an invalid clone.")
            return 3
        assert clone_path is not None
        if os.path.exists(clone_path):
            raise SystemExit("clone already exists: " + clone_path)
        source_hash = sha256_file(path)
        backup_dir = os.path.abspath(os.path.expanduser(args.backup_dir)) if args.backup_dir else default_backup_dir(config_dir)
        source_projects_root = projects_root_for(path)
        if (source_projects_root
                and os.path.abspath(backup_dir).startswith(source_projects_root)):
            raise SystemExit("backup directory must be outside "
                             + source_projects_root)
        os.makedirs(backup_dir, exist_ok=True)
        backup_path = os.path.join(backup_dir,
                                   os.path.basename(path) + ".orig")
        if os.path.exists(backup_path):
            if sha256_file(backup_path) != source_hash:
                raise SystemExit("existing backup differs: " + backup_path)
        else:
            shutil.copy2(path, backup_path)
        if sha256_file(backup_path) != source_hash:
            raise SystemExit("backup hash mismatch: " + backup_path)
        if sha256_file(path) != source_hash:
            raise SystemExit("SOURCE CHANGED DURING RUN: " + path)
        os.makedirs(clone_dir, exist_ok=True)
        if os.path.islink(clone_dir) or (
                hasattr(os.path, "isjunction")
                and os.path.isjunction(clone_dir)):
            raise SystemExit("refusing symlink or junction clone directory: "
                             + clone_dir)
        temp_path = clone_path + ".tmp"
        try:
            write_jsonl(temp_path, kept)
            written = read_jsonl(temp_path)
            written_validation = validate(written, new_session_id, profile)
            if not written_validation["ok"]:
                raise SystemExit("written clone failed validation: %s"
                                 % written_validation["errors"][:5])
            os.replace(temp_path, clone_path)
        finally:
            if os.path.exists(temp_path):
                os.remove(temp_path)
        print_plan(path, new_session_id, stats, written_validation, True, clone_path)
        print("  backup:     %s" % backup_path)
        print("  sha256:     %s" % sha256_file(clone_path))
        print("  verify:     run the non-destructive live test from SKILL.md")
        default_launch, beta_launch, fallback_launch = launch_commands(
            args.project_path, new_session_id)
        print("  launch (default):")
        print("    " + default_launch)
        print("  launch (if beta flag was needed):")
        print("    " + beta_launch)
        print("  fallback:")
        print("    " + fallback_launch)
        print("  reminder:   run /rename <clear-name> right after opening")
        if args.report:
            with open(args.report, "w", encoding="utf-8") as handle:
                json.dump({"source": path, "profile": profile,
                           "new_session_id": new_session_id,
                           "clone": clone_path, "backup": backup_path,
                           "project_path": args.project_path,
                           "launch": default_launch,
                           "launch_beta": beta_launch,
                           "launch_fallback": fallback_launch,
                           "actions": dict(stats),
                           "validation": written_validation},
                          handle, indent=2, ensure_ascii=True)
        return 0

    diagnosis = diagnose(path, args.profile, config_dir)
    if args.json:
        print(json.dumps(diagnosis, indent=2, ensure_ascii=True, default=str))
    else:
        print_diagnosis(diagnosis)
        if notes:
            print("NOTES")
            for note in notes:
                print("  " + note)
    if args.report:
        with open(args.report, "w", encoding="utf-8") as handle:
            json.dump(diagnosis, handle, indent=2, ensure_ascii=True,
                      default=str)
    return 0


if __name__ == "__main__":
    sys.exit(main())
