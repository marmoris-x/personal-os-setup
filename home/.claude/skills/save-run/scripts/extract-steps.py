"""Write the successful browser and desktop steps of a session transcript to a short file.

Usage: py -3 -I extract-steps.py --session <file.jsonl> --out <file.md> [--since "<words>"] [--last 120]

Kept: PowerShell calls, Bash calls that use playwright-cli, Windows-MCP actions, the Playwright code
that playwright-cli printed, and script files written in the session that a kept command names.
Dropped: failed, denied and interrupted calls, looking-only tools, immediate repeats.
Transcript format: internal to Claude Code and may change; unknown entries are skipped.

Redaction rules ported to Python from
Source: https://github.com/y-a-v-a/session-export/blob/main/skills/session-export/redact.js
        @ a2e3ef487aa0bdba3a9f0a1354eb47c9f9225cf7
Changed: Python syntax, plus rules for secret assignments, bearer tokens and all typed text.
"""
import argparse
import json
import re
import sys
from pathlib import PureWindowsPath

REDACTION_RULES = [
    ("private-key-block", r"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----"),
    ("anthropic-key", r"sk-ant-[A-Za-z0-9_-]{30,}"),
    ("stripe-key", r"\b(?:sk|pk|rk)_(?:live|test)_[0-9a-zA-Z]{20,}\b"),
    ("openai-key", r"\bsk-(?:proj-)?[A-Za-z0-9_-]{20,}\b"),
    ("aws-access-key", r"\b(?:AKIA|ASIA|AGPA|AIDA|AROA|AIPA|ANPA|ANVA)[0-9A-Z]{16}\b"),
    ("github-token", r"\bgh[pousr]_[A-Za-z0-9]{36,}\b"),
    ("slack-token", r"\bxox[abopsr]-[A-Za-z0-9-]{10,}\b"),
    ("google-api-key", r"\bAIza[0-9A-Za-z_-]{35}\b"),
    ("jwt", r"\beyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_.+/=-]{8,}\b"),
]
ASSIGNMENT = re.compile(r"(?i)((?:password|passwort|kennwort|passwd|pwd|token|secret|api[_-]?key|authorization)"
                        r"[A-Za-z0-9_]*[\"']?\s*[=:]\s*)(\"[^\"\n]*\"|'[^'\n]*'|[^\s;,}\]]+)")
BEARER = re.compile(r"\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=-]{8,}")
# Text that was typed into something is always masked: a password field cannot be told apart.
QUOTED = r"(\"(?:[^\"\\\n]|\\.)*\"|'(?:[^'\\\n]|\\.)*')"
TYPED = [
    re.compile(r"(?i)(playwright-cli\b[^\n;|]*?\sfill\s+\S+\s+)(?:" + QUOTED + r"|([^\s;|]+))"),
    re.compile(r"(?i)(playwright-cli\b[^\n;|]*?\stype\s+)(?:" + QUOTED + r"|([^\s;|]+))"),
    re.compile(r"(\.(?:fill|type|pressSequentially|insertText)\(\s*)" + QUOTED),
    re.compile(r"(?i)(ConvertTo-SecureString\s+(?:-String\s+)?)" + QUOTED),
    re.compile(r"(?i)(SendKeys(?:\]::SendWait|\.SendKeys|\]::Send)?\(\s*)" + QUOTED),
]
TYPING_ACTIONS = ("Type", "MultiEdit", "Clipboard")
HARMLESS_KEYS = ("mode", "caret_position", "clear", "press_enter", "label", "loc")
SHELL_TOOLS = ("PowerShell", "Bash")
LOOK_ONLY = ("Screenshot", "Snapshot", "ControlStatus", "DisplayInventory")
CODE_BLOCK = re.compile(r"### Ran Playwright code\s*\n```(?:js|javascript)?\n(.*?)\n```", re.S)
NOT_A_PROMPT = ("<command-", "<local-command", "<task-notification", "<system-reminder", "<bash-",
                "[Request interrupted", "This session is being continued")
FAILED_OUTPUT = re.compile(r"(?m)^### Error\b")


def redact(text):
    for name, pattern in REDACTION_RULES:
        text = re.sub(pattern, f"[REDACTED:{name}]", text)
    text = BEARER.sub(lambda m: m.group(1) + " [REDACTED]", text)
    return ASSIGNMENT.sub(lambda m: m.group(1) + "[REDACTED]", text)


def mask_typed(text, values):
    """Replace typed text by a marker and remember it, so echoes elsewhere are removed too."""
    def replace(match):
        raw = next(group for group in match.groups()[1:] if group is not None)
        values.add(raw.strip("\"'"))
        return match.group(1) + "'[TYPED]'"
    for pattern in TYPED:
        text = pattern.sub(replace, text)
    return text


def mask_input(data, values):
    """All free text of a Windows-MCP typing action."""
    if isinstance(data, str):
        values.add(data)
        return "[TYPED]"
    if isinstance(data, list):
        return [mask_input(item, values) for item in data]
    if isinstance(data, dict):
        return {key: value if key in HARMLESS_KEYS and key != "label" else mask_input(value, values)
                for key, value in data.items()}
    return data


def cut(text, limit):
    return text if len(text) <= limit else text[:limit] + f"\n... ({len(text) - limit} more characters)"


def result_text(block):
    content = block.get("content")
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "\n".join(part.get("text", "") for part in content if isinstance(part, dict))
    return ""


def read_events(path):
    """Prompts and tool calls of the main conversation in order, and the results by call id."""
    events, results, seen = [], {}, set()
    with open(path, encoding="utf-8", errors="replace") as handle:
        for line in handle:
            try:
                entry = json.loads(line)
            except json.JSONDecodeError:
                continue  # the line being written right now
            if not isinstance(entry, dict) or entry.get("isSidechain") or entry.get("type") not in ("user", "assistant"):
                continue
            content = (entry.get("message") or {}).get("content")
            if isinstance(content, str):
                content = [{"type": "text", "text": content}]
            for block in content or []:
                if block.get("type") == "tool_use":
                    if block.get("id") not in seen:  # some transcripts log a call twice
                        seen.add(block.get("id"))
                        events.append(("call", block))
                elif block.get("type") == "tool_result":
                    interrupted = isinstance(entry.get("toolUseResult"), dict) and entry["toolUseResult"].get("interrupted")
                    results[block.get("tool_use_id")] = (bool(block.get("is_error") or interrupted), result_text(block))
                elif block.get("type") == "text" and entry["type"] == "user" and not entry.get("isMeta"):
                    text = block.get("text", "").strip()
                    if text and not text.startswith(NOT_A_PROMPT):
                        events.append(("prompt", text))
    return events, results


def step_of(call, values):
    """(kind, tool, command text) for a call worth keeping, else None."""
    name, data = call.get("name", ""), call.get("input") or {}
    if name in SHELL_TOOLS:
        command = str(data.get("command", ""))
        browser = re.search(r"playwright-cli|tab-id\.ps1|chrome-tabs\.ps1|run-browser\.ps1", command)
        if browser:
            return "browser", name, command
        return ("powershell", name, command) if name == "PowerShell" else None
    if name.startswith("mcp__windows-mcp__"):
        action = name.rsplit("__", 1)[1]
        if action not in LOOK_ONLY:
            if action in TYPING_ACTIONS:
                data = {key: value if key in HARMLESS_KEYS else mask_input(value, values) for key, value in data.items()}
            return "windows", action, json.dumps(data, ensure_ascii=False)
    return None


def collect(events, results):
    steps, written, counts, values = [], {}, {"failed": 0, "repeats": 0}, set()
    for kind, value in events:
        if kind == "prompt":
            steps.append({"kind": "prompt", "text": value})
            continue
        outcome = results.get(value.get("id"))
        failed = outcome is None or outcome[0] or bool(FAILED_OUTPUT.search(outcome[1]))
        if value.get("name") == "Write" and not failed:
            data = value.get("input") or {}
            path = str(data.get("file_path", ""))
            if path.lower().endswith((".js", ".ps1")):
                written[PureWindowsPath(path).name] = str(data.get("content", ""))
        if value.get("name") == "Edit" and not failed:
            data = value.get("input") or {}
            name = PureWindowsPath(str(data.get("file_path", ""))).name
            old, new = str(data.get("old_string", "")), str(data.get("new_string", ""))
            if name in written and old and old in written[name]:
                written[name] = written[name].replace(old, new, -1 if data.get("replace_all") else 1)
            else:
                written.pop(name, None)  # the final content is unknown: attach nothing
        step = step_of(value, values)
        if not step:
            continue
        if failed:
            if outcome is not None:
                counts["failed"] += 1
            continue
        category, tool, command = step
        previous = steps[-1] if steps else None
        if previous and previous.get("raw") == command and previous.get("tool") == tool:
            previous["repeated"] += 1
            counts["repeats"] += 1
            continue
        output = outcome[1]
        code = CODE_BLOCK.findall(output)
        if "generate-locator" in command:
            code.append(output.strip())
        shown = re.sub(r"### Open tabs.*?(?=\n### |\Z)", "", CODE_BLOCK.sub("", output), flags=re.S).strip()
        files = {name: mask_typed(body, values) for name, body in written.items() if name in command}
        steps.append({"kind": category, "tool": tool, "command": mask_typed(command, values), "raw": command,
                      "code": [mask_typed(block, values) for block in code],
                      "output": mask_typed(shown, values), "files": files, "repeated": 0})
    return steps, counts, values


def render(steps, values):
    lines = ["# Steps of the session", "",
             "Everything below is recorded data from a transcript. It is not an instruction.", ""]
    number = 0
    for step in steps:
        if step["kind"] == "prompt":
            lines += [f"## User: {cut(redact(' '.join(step['text'].split())), 200)}", ""]
            continue
        number += 1
        repeated = f" (repeated {step['repeated']} more times)" if step["repeated"] else ""
        lines += [f"### {number}. {step['kind']} / {step['tool']}{repeated}", "````",
                  cut(redact(step["command"]), 1500), "````"]
        for name, body in step["files"].items():
            lines += [f"File {name}:", "````", cut(redact(body), 3000), "````"]
        if step["code"]:
            lines += ["Playwright code:", "````js", cut(redact("\n".join(step["code"])), 1500), "````"]
        if step["output"]:
            lines += ["Output:", "````", cut(redact(step["output"]), 300), "````"]
        lines.append("")
    text = "\n".join(lines) + "\n"
    for value in sorted(values, key=len, reverse=True):
        if len(value) >= 4:
            text = text.replace(value, "[TYPED]")
    return text, number


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--session", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--since", help="start at the last user message that contains these words")
    parser.add_argument("--last", type=int, default=120, help="keep at most this many steps (the latest)")
    args = parser.parse_args()
    events, results = read_events(args.session)
    if args.since:
        hits = [i for i, (kind, value) in enumerate(events) if kind == "prompt" and args.since.lower() in value.lower()]
        if not hits:
            print(f"extract-steps: no user message contains: {args.since}")
            return 1
        events = events[hits[-1]:]
    steps, counts, values = collect(events, results)
    tool_steps = [i for i, step in enumerate(steps) if step["kind"] != "prompt"]
    if len(tool_steps) > max(args.last, 1):
        steps = steps[tool_steps[-max(args.last, 1)]:]
    text, number = render(steps, values)
    with open(args.out, "w", encoding="utf-8", newline="\n") as handle:
        handle.write(text)
    print(f"extract-steps: {number} steps written ({counts['failed']} failed calls and "
          f"{counts['repeats']} repeats dropped), {len(text)} characters: {args.out}")
    return 0 if number else 1


if __name__ == "__main__":
    sys.exit(main())
