#!/usr/bin/env python3
"""PreToolUse guard of the /pickup skill: active only until the next message of the user.

The turn comes from the transcript; a small ledger file books the reads. Any error allows the call (never lock out).
Without a task after /pickup only reading and read-only helpers are allowed, because old
orders are in the context. With a task everything is allowed except browser/PC control.
In both cases the main agent's own reading is limited; helpers read freely.
"""
import json, os, re, sys, time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from pickup import config_dirs, is_prompt, norm, typed_by_person

COMMAND = re.compile(r"<command-name>/?pickup</command-name>")
SHORT_FILE = 15_000       # characters; without a task: one file of this size besides the pickup files
TASK_BUDGET = 60_000      # characters in total the main agent may read itself while doing a task
IMAGE_COST = 5_000        # an image costs a few thousand tokens whatever its size on disk
DESKTOP = ("mcp__claude-in-chrome__", "mcp__Claude_Browser__", "mcp__computer-use__", "mcp__windows-mcp__")
HARMLESS = ("Glob", "Grep", "SendUserFile", "ToolSearch", "AskUserQuestion", "Agent", "mcp__mode__deepseek",
            "mcp__ccd_turn__update_plan", "mcp__ccd_session__mark_chapter")
HELPERS = ("pickup-reader",)  # a name no project overrides with a writing agent
HELPER = "Give it to ONE read-only helper (agent pickup-reader, or the read-only worker of the active mode) with a short report."
BLOCKED = "Browser and PC control are blocked in the /pickup turn. They work after the user's next message."


def content_of(rec):
    c = (rec.get("message") or {}).get("content")
    return c if isinstance(c, str) else "".join(b.get("text", "") for b in c or [] if isinstance(b, dict) and b.get("type") == "text")


def current_turn(transcript):
    """(arguments, id of the invocation), or None when this is not the /pickup turn."""
    with open(transcript, encoding="utf-8-sig", errors="replace") as fh:
        lines = fh.read().split("\n")
    for i in range(len(lines) - 1, -1, -1):
        if "pickup</command-name>" not in lines[i]:
            continue
        try:
            rec = json.loads(lines[i])
        except ValueError:
            continue
        text = content_of(rec).lstrip()
        if not (rec.get("type") == "user" and typed_by_person(rec) and text.startswith("<command-") and COMMAND.search(text)):
            continue
        for line in lines[i + 1:]:
            if not line.startswith("{"):
                continue
            try:
                r = json.loads(line)
            except ValueError:
                continue
            # a slash command without text is the next message too, although pickup.py ignores it
            command = r.get("type") == "user" and typed_by_person(r) and content_of(r).lstrip().startswith("<command-")
            if not r.get("isSidechain") and (command or is_prompt(r)):
                return None
        args = re.search(r"<command-args>(.*?)</command-args>", text, re.S)
        return (args.group(1).strip() if args else ""), re.sub(r"[^A-Za-z0-9-]", "_", str(rec.get("uuid") or i))
    return None


def count_arg(value):
    """A limit or offset as a count; a negative or non-number value counts as no limit (0)."""
    try:
        return max(int(value), 0)
    except (TypeError, ValueError):
        return 0


def is_pickup_file(path):
    path = os.path.expanduser(str(path))
    if re.match(r"\d{4}-\d\d-\d\d ", os.path.basename(path)):
        return False  # the long record for the user: counts like any other file
    return any(norm(path).startswith(norm(str(d / "pickup")) + os.sep) for d in config_dirs())


def in_transcripts(path):
    path = os.path.expanduser(str(path))
    return any((norm(path) + os.sep).startswith(norm(str(d / "projects")) + os.sep) for d in config_dirs())


def read_cost(inp):
    """Characters this Read would put into the context."""
    path = os.path.expanduser(str(inp.get("file_path") or ""))
    if not os.path.isfile(path) or is_pickup_file(path):
        return 0
    if path.lower().endswith((".png", ".jpg", ".jpeg", ".gif", ".webp")):
        return IMAGE_COST
    offset, limit = count_arg(inp.get("offset")), count_arg(inp.get("limit"))
    if not (offset or limit):
        return os.path.getsize(path)
    with open(path, encoding="utf-8", errors="replace") as fh:
        lines = fh.readlines()
    start = max(offset - 1, 0)
    return sum(map(len, lines[start:start + (limit or 2000)]))


def read_allowed(ledger, cost, has_task):
    """Book this read if it still fits. Parallel calls each run their own hook, and appending is
    not atomic on Windows, so one at a time: a lock file (given up after 2 s, never lock out)."""
    ledger.parent.mkdir(parents=True, exist_ok=True)
    lock = ledger.with_suffix(".lock")
    mine = False
    for _ in range(200):
        try:
            os.close(os.open(lock, os.O_CREAT | os.O_EXCL))
            mine = True
            break
        except OSError:
            time.sleep(0.01)
    try:
        done = [int(x) for x in ledger.read_text(encoding="utf-8").split()] if ledger.exists() else []
        fits = sum(done) + cost <= TASK_BUDGET if has_task else (not done and cost <= SHORT_FILE)
        if fits:
            ledger.write_text("".join(f"{x}\n" for x in done + [cost]), encoding="utf-8")
        return fits
    finally:
        if mine:
            lock.unlink(missing_ok=True)


def grep_cost(inp):
    """Upper estimate of a content search in one file; None when the size cannot be bounded."""
    path = os.path.expanduser(str(inp.get("path") or ""))
    if is_pickup_file(path):
        return 0
    if not os.path.isfile(path):
        return None
    return min(os.path.getsize(path), (count_arg(inp.get("head_limit")) or 250) * 200)


def book(data, turn_id, cost, has_task):
    session = re.sub(r"[^A-Za-z0-9-]", "_", str(data.get("session_id") or "none"))
    return read_allowed(config_dirs()[0] / "pickup" / f"reads-{session}-{turn_id}.txt", cost, has_task)


def judge(data):
    """Reason for a refusal, or None."""
    if data.get("agent_id"):
        return None
    turn = current_turn(data.get("transcript_path") or "")
    if turn is None:
        return None
    args, turn_id = turn
    has_task = bool(re.search(r"[^\W_]", re.sub(r"^\d+\b", "", args)))
    name, inp = data.get("tool_name") or "", data.get("tool_input") or {}
    if name.startswith(DESKTOP) or (name in ("Bash", "PowerShell") and "playwright-cli" in str(inp.get("command") or "")):
        return BLOCKED
    if name == "Read":
        cost = read_cost(inp)
        if not cost:
            return None
        if str(inp.get("file_path")).lower().endswith(".jsonl") and in_transcripts(str(inp.get("file_path"))):
            return "A raw transcript is too large for the main context. " + HELPER
        return None if book(data, turn_id, cost, has_task) else "Read budget of the /pickup turn used up (history files stay readable). " + HELPER
    if name == "Grep" and inp.get("output_mode") == "content":
        cost = grep_cost(inp)
        if cost == 0:
            return None
        if cost is None or in_transcripts(str(inp.get("path"))):
            return "Grep content of a folder or transcript is unbounded. Use files_with_matches, or: " + HELPER
        if not book(data, turn_id, cost, has_task):
            return "Read budget of the /pickup turn used up. " + HELPER
    if has_task:
        return None
    wait = "No task was given with /pickup, so nothing is changed until the user's next message."
    if name not in HARMLESS:
        return wait
    if name == "Agent" and inp.get("subagent_type") not in HELPERS:
        return wait + " Only the read-only agent pickup-reader may run."
    if name == "mcp__mode__deepseek":
        jobs = inp.get("tasks") or [inp]
        if not all(j.get("readonly", inp.get("readonly")) is True for j in jobs if isinstance(j, dict)):
            return wait + " Only readonly=true jobs may run."
    return None


if __name__ == "__main__":
    try:
        reason = judge(json.loads(sys.stdin.buffer.read().decode("utf-8-sig")))
        if reason:
            print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "deny",
                                                     "permissionDecisionReason": "[pickup guard] " + reason}}))
    except BaseException as e:  # never lock the agent out
        print(f"pickup guard error: {type(e).__name__}", file=sys.stderr)
    sys.exit(0)
